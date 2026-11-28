import { requestJSON, decimalString, negate, abs, ProviderError } from '../http.js';

// Finverse Data API (official SDK @finverse/sdk-typescript). Flow:
// POST /auth/customer/token (client credentials) → POST /link/token → user completes Finverse Link →
// redirect (form_post) with `code` → POST /auth/token (authorization_code) → login-identity token →
// GET /login_identity, /accounts, /transactions (offset/limit, max 1000).

function accountKind(a) {
  const type = a.account_type?.type;
  const sub = a.account_type?.subtype;
  if (type === 'CARD') return sub === 'DEBIT_CARD' ? 'bank' : 'card';
  if (type === 'LOAN') return 'loan';
  if (type === 'INVESTMENT') return 'investment';
  if (sub === 'SAVINGS' || sub === 'TIME_DEPOSIT') return 'savings';
  return 'bank';
}

export function normalizeFinverse({ accounts = [], transactions = [], institutionName = null }, { flipSign = false } = {}) {
  const outAccounts = accounts.filter((a) => !a.is_excluded).map((a) => {
    const kind = accountKind(a);
    let balance = decimalString(a.balance?.value ?? null);
    // Card balances are reported as amounts owed; BudgetFlow stores debt as a negative balance.
    if (kind === 'card' && balance !== null && !balance.startsWith('-')) balance = negate(balance);
    return {
      id: a.account_id,
      name: a.account_nickname || a.account_name || 'Account',
      kind,
      currency: a.account_currency || a.balance?.currency || 'PHP',
      balance,
      balanceAsOf: a.updated_at || null,
      mask: a.account_number_masked ? a.account_number_masked.replace(/[^0-9]/g, '').slice(-4) || null : null,
    };
  });
  const outTxns = [];
  for (const t of transactions) {
    let amount = decimalString(t.amount?.value ?? null);
    if (amount === null) continue;
    const type = (t.transaction_type || '').toUpperCase();
    if (type === 'DEBIT') amount = negate(abs(amount));
    else if (type === 'CREDIT') amount = abs(amount);
    if (flipSign) amount = negate(amount);
    outTxns.push({
      id: t.transaction_id,
      accountID: t.account_id,
      date: t.transaction_time || t.posted_date || t.created_at,
      amount,
      currency: t.amount?.currency || 'PHP',
      description: t.description || t.merchant_name || 'Transaction',
      merchant: t.merchant_name || null,
      category: Array.isArray(t.categories) && t.categories.length ? t.categories[0] : (t.category || null),
      pending: Boolean(t.is_pending),
      balanceAfter: decimalString(t.running_balance?.value ?? null),
    });
  }
  return { accounts: outAccounts, transactions: outTxns, institutionName };
}

export function createFinverse(cfg) {
  let customer = null; // { token, expiresAt }

  async function customerToken() {
    if (customer && customer.expiresAt > Date.now() + 60_000) return customer.token;
    const res = await requestJSON(cfg.baseURL + '/auth/customer/token', {
      method: 'POST', provider: 'Finverse',
      body: { client_id: cfg.clientID, client_secret: cfg.clientSecret, grant_type: 'client_credentials' },
    });
    if (!res?.access_token) throw new ProviderError('Finverse did not return a customer token.', { code: 'provider_auth' });
    customer = { token: res.access_token, expiresAt: Date.now() + (Number(res.expires_in) || 3600) * 1000 };
    return customer.token;
  }

  async function loginIdentityToken(link) {
    const s = link.secret;
    if (s.accessToken && s.expiresAt > Date.now() + 60_000) return s.accessToken;
    if (!s.refreshToken) throw new ProviderError('This connection needs to be linked again.', { status: 409, code: 'relink' });
    const res = await requestJSON(cfg.baseURL + '/auth/token/refresh', {
      method: 'POST', provider: 'Finverse', body: { refresh_token: s.refreshToken },
    });
    s.accessToken = res.access_token;
    s.refreshToken = res.refresh_token || s.refreshToken;
    s.expiresAt = Date.now() + (Number(res.expires_in) || 3600) * 1000;
    return s.accessToken;
  }

  const data = async (link, path) => requestJSON(cfg.baseURL + path, {
    provider: 'Finverse', headers: { Authorization: `Bearer ${await loginIdentityToken(link)}` },
  });

  return {
    id: 'finverse',
    name: 'Finverse',
    environment: cfg.baseURL.includes('sandbox') ? 'sandbox' : 'live',
    countries: cfg.countries.length ? cfg.countries : ['PH', 'HK', 'SG', 'ID', 'MY', 'VN'],
    supportsCards: true,

    async institutions() {
      const qs = cfg.countries.length ? `?countries=${encodeURIComponent(cfg.countries.join(','))}` : '';
      const res = await requestJSON(cfg.baseURL + '/institutions' + qs, {
        provider: 'Finverse', headers: { Authorization: `Bearer ${await customerToken()}` },
      });
      const list = Array.isArray(res) ? res : (res?.institutions || []);
      return list.filter((i) => i.status !== 'INACTIVE').map((i) => ({
        id: i.institution_id, name: i.institution_name || i.institution_id, country: (i.countries || [])[0] || null,
        kinds: (i.products_supported || []).map(String),
      }));
    },

    async createLink({ link, institutionID, callbackURL }) {
      const body = {
        client_id: cfg.clientID, user_id: link.id, redirect_uri: callbackURL, state: link.id,
        response_mode: 'form_post', response_type: 'code', grant_type: 'client_credentials',
      };
      if (institutionID) body.institution_id = institutionID;
      if (cfg.countries.length) body.countries = cfg.countries;
      const res = await requestJSON(cfg.baseURL + '/link/token', {
        method: 'POST', provider: 'Finverse', body, headers: { Authorization: `Bearer ${await customerToken()}` },
      });
      if (!res?.link_url) throw new ProviderError('Finverse did not return a link URL.');
      link.secret.redirectURI = callbackURL;
      return { authURL: res.link_url, expiresAt: res.expires_in ? new Date(Date.now() + res.expires_in * 1000).toISOString() : null };
    },

    async completeLink({ link, params }) {
      if (params.error) throw new ProviderError(`Finverse Link: ${params.error_description || params.error}`, { status: 400, code: 'link_failed' });
      if (!params.code) throw new ProviderError('Finverse did not return an authorization code.', { status: 400, code: 'link_failed' });
      const res = await requestJSON(cfg.baseURL + '/auth/token', {
        method: 'POST', provider: 'Finverse', headers: { Authorization: `Bearer ${await customerToken()}` },
        form: { grant_type: 'authorization_code', code: params.code, client_id: cfg.clientID, redirect_uri: link.secret.redirectURI },
      });
      link.secret.accessToken = res.access_token;
      link.secret.refreshToken = res.refresh_token;
      link.secret.loginIdentityID = res.login_identity_id;
      link.secret.expiresAt = Date.now() + (Number(res.expires_in) || 3600) * 1000;
      link.status = 'authorized';
    },

    async sync({ link }) {
      const li = await data(link, '/login_identity');
      const status = li?.login_identity?.status || 'UNKNOWN';
      const institutionName = li?.institution?.institution_name || link.institutionName;
      if (status === 'ERROR') throw new ProviderError(`Finverse login error: ${li?.login_identity?.error?.message || 'reconnect the institution'}.`, { status: 409, code: 'retrieval_failed' });
      const ready = ['DATA_RETRIEVAL_COMPLETE', 'DATA_RETRIEVAL_PARTIALLY_SUCCESSFUL', 'CONNECTION_COMPLETE'].includes(status);
      if (!ready) {
        return { status: 'pending', institutionName, accounts: [], transactions: [], warnings: [`Finverse status: ${status}. Try again shortly.`] };
      }
      const acc = await data(link, '/accounts');
      const transactions = [];
      let offset = 0;
      for (let page = 0; page < 50; page++) {
        const res = await data(link, `/transactions?offset=${offset}&limit=500`);
        const batch = res?.transactions || [];
        transactions.push(...batch);
        offset += batch.length;
        if (batch.length === 0 || offset >= (res?.total_transactions ?? offset)) break;
      }
      const norm = normalizeFinverse({ accounts: acc?.accounts || [], transactions, institutionName }, { flipSign: cfg.flipSign });
      link.status = 'active';
      const warnings = status === 'DATA_RETRIEVAL_PARTIALLY_SUCCESSFUL' ? ['Some data could not be retrieved by the institution.'] : [];
      return { status: 'active', ...norm, warnings };
    },

    async remove() { /* Tokens are deleted locally; Finverse access lapses with the consent. */ },
  };
}
