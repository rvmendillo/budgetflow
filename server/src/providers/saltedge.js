import { createSign } from 'node:crypto';
import { requestJSON, decimalString, ProviderError } from '../http.js';

// Salt Edge Account Information API v6 (https://docs.saltedge.com/v6/). Headers App-id + Secret on every
// request; Live clients must also sign: Expires-at + Signature = base64(RSA-SHA256("Expires-at|METHOD|URL|BODY")).
// Flow: POST /customers (once) → POST /connections/connect → user completes Salt Edge Widget → return_to with
// connection_id → GET /accounts, GET /transactions (paginated by meta.next_id / from_id).

export function signatureHeaders(privateKeyPEM, method, url, body, now = Date.now()) {
  const expiresAt = String(Math.floor(now / 1000) + 60);
  const signer = createSign('RSA-SHA256');
  signer.update(`${expiresAt}|${method.toUpperCase()}|${url}|${body || ''}`);
  return { 'Expires-at': expiresAt, Signature: signer.sign(privateKeyPEM, 'base64') };
}

function kindFromNature(nature) {
  switch (nature) {
    case 'credit_card': case 'credit': case 'card': return 'card';
    case 'savings': return 'savings';
    case 'ewallet': return 'ewallet';
    case 'loan': case 'mortgage': return 'loan';
    case 'investment': return 'investment';
    case 'crypto': return 'crypto';
    default: return 'bank';
  }
}

export function normalizeSaltEdge(accounts, transactions) {
  return {
    accounts: accounts.map((a) => ({
      id: String(a.id),
      name: a.extra?.account_name || a.name || 'Account',
      kind: kindFromNature(a.nature),
      currency: a.currency_code || 'PHP',
      balance: decimalString(a.balance),
      availableBalance: decimalString(a.extra?.available_amount ?? null),
      balanceAsOf: a.updated_at || null,
      mask: a.extra?.account_number ? String(a.extra.account_number).replace(/[^0-9]/g, '').slice(-4) || null : null,
    })),
    transactions: transactions.filter((t) => !t.duplicated).map((t) => ({
      id: String(t.id),
      accountID: String(t.account_id),
      date: t.extra?.time ? `${t.made_on}T${t.extra.time}` : t.made_on,
      amount: decimalString(t.amount),
      currency: t.currency_code || 'PHP',
      description: [t.description, t.extra?.additional].filter(Boolean).join(' · ') || 'Transaction',
      merchant: t.extra?.payee_information || t.extra?.payee || null,
      category: t.category || null,
      pending: t.status === 'pending',
      balanceAfter: decimalString(t.extra?.closing_balance ?? null),
    })).filter((t) => t.amount !== null),
  };
}

export function createSaltEdge(cfg, store) {
  async function call(method, path, body) {
    const url = cfg.baseURL + path;
    const raw = body === undefined ? '' : JSON.stringify(body);
    const headers = { 'App-id': cfg.appID, Secret: cfg.secret };
    if (cfg.privateKeyPEM) Object.assign(headers, signatureHeaders(cfg.privateKeyPEM, method, url, raw));
    return requestJSON(url, { method, headers, body: body === undefined ? undefined : raw, provider: 'Salt Edge' });
  }

  async function paginate(path) {
    const out = [];
    let next = path;
    for (let page = 0; page < 100 && next; page++) {
      const res = await call('GET', next);
      out.push(...(res?.data || []));
      const nextID = res?.meta?.next_id;
      next = nextID ? `${path}${path.includes('?') ? '&' : '?'}from_id=${encodeURIComponent(nextID)}` : null;
    }
    return out;
  }

  async function customerID() {
    const saved = store.getMeta('saltedge_customer');
    if (saved?.customerID) return saved.customerID;
    const identifier = `budgetflow-${store.getMeta('install')?.id || 'owner'}`;
    let id;
    try {
      const res = await call('POST', '/customers', { data: { identifier } });
      id = res?.data?.customer_id;
    } catch (e) {
      if (e.upstreamStatus !== 409) throw e;
      const all = await paginate('/customers');
      id = all.find((c) => c.identifier === identifier)?.customer_id;
    }
    if (!id) throw new ProviderError('Salt Edge customer could not be created.');
    store.setMeta('saltedge_customer', { customerID: String(id) });
    return String(id);
  }

  return {
    id: 'saltedge',
    name: 'Salt Edge',
    environment: cfg.privateKeyPEM ? 'live' : 'test',
    countries: cfg.country ? [cfg.country] : [],
    supportsCards: true,

    async institutions() {
      const qs = cfg.country ? `?country_code=${encodeURIComponent(cfg.country)}` : '';
      const list = await paginate('/providers' + qs);
      return list.map((p) => ({ id: p.code, name: p.name, country: p.country_code, kinds: [] }));
    },

    async createLink({ link, institutionID, callbackURL, fromDate }) {
      const data = {
        customer_id: await customerID(),
        consent: { scopes: ['accounts', 'transactions'], ...(fromDate ? { from_date: fromDate } : {}) },
        attempt: { fetch_scopes: ['accounts', 'balance', 'transactions'], return_to: callbackURL, ...(fromDate ? { fetch_from_date: fromDate } : {}) },
        return_connection_id: true,
        return_error_class: true,
      };
      if (institutionID) data.provider = { code: institutionID };
      if (cfg.country) data.widget = { popular_providers_country: cfg.country };
      const res = await call('POST', '/connections/connect', { data });
      if (!res?.data?.connect_url) throw new ProviderError('Salt Edge did not return a connect URL.');
      return { authURL: res.data.connect_url, expiresAt: res.data.expires_at || null };
    },

    async completeLink({ link, params }) {
      if (params.error_class) throw new ProviderError(`Salt Edge: ${params.error_class}`, { status: 400, code: 'link_failed' });
      if (!params.connection_id) throw new ProviderError('Salt Edge did not return a connection id.', { status: 400, code: 'link_failed' });
      link.secret.connectionID = String(params.connection_id);
      link.status = 'authorized';
    },

    async sync({ link }) {
      const cid = link.secret.connectionID;
      if (!cid) throw new ProviderError('This connection is not linked yet.', { status: 409, code: 'not_ready' });
      const conn = await call('GET', `/connections/${encodeURIComponent(cid)}`);
      const c = conn?.data || {};
      const finished = c.last_attempt?.finished !== false;
      const accounts = await paginate(`/accounts?connection_id=${encodeURIComponent(cid)}`);
      const transactions = await paginate(`/transactions?connection_id=${encodeURIComponent(cid)}&per_page=1000`);
      link.status = c.status === 'active' ? 'active' : (c.status || 'active');
      const norm = normalizeSaltEdge(accounts, transactions);
      return { status: link.status, institutionName: c.provider_name || link.institutionName, ...norm,
        warnings: finished ? [] : ['Salt Edge is still fetching; some transactions may arrive on the next sync.'] };
    },

    async refresh({ link, callbackURL }) {
      const cid = link.secret.connectionID;
      const res = await call('POST', `/connections/${encodeURIComponent(cid)}/refresh`, {
        data: { attempt: { fetch_scopes: ['accounts', 'balance', 'transactions'], return_to: callbackURL }, return_connection_id: true },
      });
      return { authURL: res?.data?.connect_url || null, expiresAt: res?.data?.expires_at || null };
    },

    async remove({ link }) {
      if (link.secret.connectionID) await call('DELETE', `/connections/${encodeURIComponent(link.secret.connectionID)}`);
    },
  };
}
