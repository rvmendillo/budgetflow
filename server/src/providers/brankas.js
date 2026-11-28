import { requestJSON, decimalString, fromMinorUnits, abs, negate, ProviderError } from '../http.js';

// Brankas Statement API (https://statement-swagger.bnk.to). Header auth: x-api-key.
// Flow: POST /v1/statement-init → redirect the user to `redirect_uri` (Brankas Tap; credentials and OTPs are
// entered there, never in BudgetFlow) → GET /v1/statements?statement_ids=… once the retrieval completes.

const NAMES = {
  BDO_PERSONAL: 'BDO', BPI_PERSONAL: 'BPI', BPI_CORPORATE: 'BPI (corporate)', METROBANK_PERSONAL: 'Metrobank',
  UNIONBANK_PERSONAL: 'UnionBank', UNIONBANK_CORPORATE: 'UnionBank (corporate)', PNB_PERSONAL: 'PNB', RCBC_PERSONAL: 'RCBC',
  LANDBANK_PERSONAL: 'LANDBANK', GCASH_PERSONAL: 'GCash', SHOPEE_PERSONAL: 'Shopee', DUMMY_BANK_PERSONAL: 'Brankas test bank (sandbox)',
};

const READY = new Set(['COMPLETED', 'RECORDS_AVAILABLE', 'NOTIFIED']);
const FAILED = new Set(['FAILED', 'CANCELLED', 'INACTIVATED', 'PURGED', 'NO_ACCOUNT']);

export function brankasAmount(amount) {
  if (!amount) return null;
  if (amount.decimal && amount.decimal.num !== undefined && amount.decimal.num !== '') {
    const d = decimalString(String(amount.decimal.num));
    if (d !== null) return d;
  }
  // "num" stores the decimals as digits: PHP 100.00 → "10000".
  const places = Number.isInteger(amount.decimal?.places) ? amount.decimal.places : 2;
  return fromMinorUnits(amount.num, places);
}

function accountKind(account, bankCode) {
  if (/GCASH|SHOPEE|GOPAY|OVO/.test(bankCode || '')) return 'ewallet';
  switch (account?.type) {
    case 'SAVINGS': return 'savings';
    case 'INVESTMENT': return 'investment';
    default: return 'bank';
  }
}

export function normalizeStatement(statement) {
  const accounts = [];
  const transactions = [];
  for (const as of statement.account_statements || []) {
    const a = as.account || {};
    const id = a.account_id || a.account_number || `${statement.bank_code}-${accounts.length}`;
    const number = a.account_number || '';
    accounts.push({
      id,
      name: a.nick || a.account_pocket_name || NAMES[statement.bank_code] || statement.bank_code || 'Bank account',
      kind: accountKind(a, statement.bank_code),
      currency: (a.balance?.cur && a.balance.cur !== 'UNKNOWN_CURRENCY' ? a.balance.cur : 'PHP'),
      balance: brankasAmount(a.balance),
      balanceAsOf: statement.end_date || statement.update || null,
      mask: number ? number.slice(-4) : null,
    });
    for (const t of as.transactions || []) {
      const magnitude = abs(brankasAmount(t.amount));
      if (magnitude === null) continue;
      const signed = t.type === 'DEBIT' ? negate(magnitude) : magnitude;
      transactions.push({
        id: t.transaction_id || t.account_transaction_hash || `${id}-${t.date}-${signed}-${transactions.length}`,
        accountID: id,
        date: t.date,
        amount: signed,
        currency: t.amount?.cur && t.amount.cur !== 'UNKNOWN_CURRENCY' ? t.amount.cur : 'PHP',
        description: [t.descriptor, t.fields?.name, t.fields?.memo].filter(Boolean).join(' · ') || 'Bank transaction',
        merchant: t.fields?.name || null,
        category: Array.isArray(t.merchant_type) && t.merchant_type.length ? t.merchant_type[0] : null,
        pending: t.status === 'TRANSACTIONSTATUS_PENDING',
        balanceAfter: brankasAmount(t.balance),
      });
    }
  }
  return { accounts, transactions };
}

export function createBrankas(cfg) {
  const headers = { 'x-api-key': cfg.apiKey };
  const call = (path, opts = {}) => requestJSON(cfg.baseURL + path, { ...opts, headers, provider: 'Brankas' });

  return {
    id: 'brankas',
    name: 'Brankas Statement',
    environment: cfg.baseURL.includes('sandbox') ? 'sandbox' : 'live',
    countries: [cfg.country],
    supportsCards: false,

    async institutions() {
      const res = await call(`/v1/statement-banks?country=${encodeURIComponent(cfg.country)}`);
      return (res?.bank_codes || []).filter((c) => c !== 'UNKNOWN_BANK').map((code) => ({
        id: code, name: NAMES[code] || code.replace(/_/g, ' '), country: cfg.country, kinds: [/GCASH|SHOPEE/.test(code) ? 'ewallet' : 'bank'],
      }));
    },

    async createLink({ link, institutionID, callbackURL, fromDate }) {
      const today = new Date().toISOString().slice(0, 10);
      const body = {
        country: cfg.country,
        external_id: link.id,
        app_redirect_uri: callbackURL,
        app_redirect_error_uri: callbackURL + (callbackURL.includes('?') ? '&' : '?') + 'error=1',
        organization_display_name: 'BudgetFlow',
        include_balance: true,
        end_date: today,
      };
      if (fromDate) body.start_date = fromDate;
      if (institutionID) body.bank_codes = [institutionID];
      if (link.secret.linkID) body.link_id = link.secret.linkID;
      const res = await call('/v1/statement-init', { method: 'POST', body });
      if (!res?.statement_id || !res?.redirect_uri) throw new ProviderError('Brankas did not return a statement id and redirect URL.');
      link.secret.statementID = res.statement_id;
      link.institutionName = NAMES[institutionID] || link.institutionName || 'Bank';
      return { authURL: res.redirect_uri, expiresAt: null };
    },

    async completeLink({ link, params }) {
      if (params.error) throw new ProviderError('The bank login was not completed.', { status: 400, code: 'link_failed' });
      link.status = 'authorized';
    },

    async sync({ link }) {
      if (!link.secret.statementID) throw new ProviderError('This connection has no statement yet. Reconnect the bank.', { status: 409, code: 'not_ready' });
      const res = await call(`/v1/statements?statement_ids=${encodeURIComponent(link.secret.statementID)}&page_size=1`);
      const st = (res?.statements || [])[0];
      if (!st) throw new ProviderError('Brankas has no statement for this connection yet.', { status: 409, code: 'not_ready' });
      if (st.account_link_id) link.secret.linkID = st.account_link_id;
      if (FAILED.has(st.status)) {
        link.status = 'error';
        throw new ProviderError(`Statement retrieval ${st.status.toLowerCase()}${st.error ? `: ${st.error}` : ''}.`, { status: 409, code: 'retrieval_failed' });
      }
      if (!READY.has(st.status)) {
        link.status = 'pending';
        return { status: 'pending', institutionName: NAMES[st.bank_code] || link.institutionName, accounts: [], transactions: [],
          warnings: [`Bank retrieval status: ${st.status}. Try syncing again in a minute.`] };
      }
      link.status = 'active';
      const { accounts, transactions } = normalizeStatement(st);
      return { status: 'active', institutionName: NAMES[st.bank_code] || link.institutionName, accounts, transactions,
        warnings: ['Brankas statements are one-time retrievals; use Reconnect to fetch newer transactions.'] };
    },

    async refresh({ link, callbackURL }) {
      // A new statement retrieval (the browser may remember the login when link_id is known).
      return this.createLink({ link, institutionID: null, callbackURL, fromDate: null });
    },

    async remove() { /* Brankas statements cannot be revoked via the API; nothing stored upstream to delete. */ },
  };
}
