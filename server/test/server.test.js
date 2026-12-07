import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { mkdtempSync, rmSync, readFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { generateKeyPairSync, createVerify, randomBytes } from 'node:crypto';

import { createApp, isAllowedAppRedirect } from '../src/app.js';
import { LinkStore } from '../src/store.js';
import { fromMinorUnits, decimalString, negate } from '../src/http.js';
import { brankasAmount, normalizeStatement } from '../src/providers/brankas.js';
import { normalizeFinverse } from '../src/providers/finverse.js';
import { signatureHeaders, normalizeSaltEdge } from '../src/providers/saltedge.js';
import { readConfig } from '../src/config.js';

// ---------------------------------------------------------------- helpers

function listen(handler) {
  return new Promise((resolve) => {
    const s = createServer(handler);
    s.listen(0, '127.0.0.1', () => resolve({ server: s, url: `http://127.0.0.1:${s.address().port}` }));
  });
}

async function readJSON(req) {
  const chunks = [];
  for await (const c of req) chunks.push(c);
  const raw = Buffer.concat(chunks).toString('utf8');
  if (!raw) return {};
  if ((req.headers['content-type'] || '').includes('x-www-form-urlencoded')) return Object.fromEntries(new URLSearchParams(raw));
  return JSON.parse(raw);
}

function reply(res, status, obj) {
  res.writeHead(status, { 'Content-Type': 'application/json' });
  res.end(JSON.stringify(obj));
}

const TOKEN = 'test-token-' + 'x'.repeat(24);
let tmp;
let upstream; // mock provider APIs
let appServer;
const calls = [];

const brankasStatement = {
  statement_id: 'st_1', status: 'COMPLETED', bank_code: 'METROBANK_PERSONAL', end_date: '2026-11-27T00:00:00Z', account_link_id: 'alink_9',
  account_statements: [{
    account: { account_id: 'acc_1', type: 'SAVINGS', account_number: '001234567890', nick: 'Metro Savings',
      balance: { cur: 'PHP', num: '1523450', decimal: { places: 2, num: '15234.50' } } },
    transactions: [
      { transaction_id: 'tx_1', date: '2026-11-20T03:00:00Z', type: 'DEBIT', status: 'SUCCESS', amount: { cur: 'PHP', num: '150000' }, descriptor: 'MERALCO' },
      { transaction_id: 'tx_2', date: '2026-11-24T05:00:00Z', type: 'CREDIT', status: 'SUCCESS', amount: { cur: 'PHP', num: '2150000', decimal: { places: 2, num: '21500.00' } }, descriptor: 'PAYROLL', fields: { name: 'ACME INC' } },
      { transaction_id: 'tx_3', date: '2026-11-26T05:00:00Z', type: 'DEBIT', status: 'TRANSACTIONSTATUS_PENDING', amount: { cur: 'PHP', num: '25000' }, descriptor: 'GRAB' },
    ],
  }],
};

before(async () => {
  tmp = mkdtempSync(join(tmpdir(), 'bf-server-'));
  upstream = await listen(async (req, res) => {
    const u = new URL(req.url, 'http://x');
    const body = req.method === 'POST' || req.method === 'PUT' ? await readJSON(req) : null;
    calls.push({ method: req.method, path: u.pathname, search: u.search, headers: req.headers, body });
    // ---- Brankas
    if (u.pathname === '/brankas/v1/statement-banks') {
      if (req.headers['x-api-key'] !== 'brankas-key') return reply(res, 401, { message: 'bad key' });
      return reply(res, 200, { bank_codes: ['UNKNOWN_BANK', 'BPI_PERSONAL', 'METROBANK_PERSONAL', 'GCASH_PERSONAL'] });
    }
    if (u.pathname === '/brankas/v1/statement-init' && req.method === 'POST') {
      return reply(res, 200, { statement_id: 'st_1', redirect_uri: 'https://tap.example/flow/st_1' });
    }
    if (u.pathname === '/brankas/v1/statements') {
      return reply(res, 200, { statements: [brankasStatement], next_page_token: '', total_count: 1 });
    }
    // ---- Finverse
    if (u.pathname === '/finverse/auth/customer/token') return reply(res, 200, { access_token: 'cust-token', token_type: 'Bearer', expires_in: 3600 });
    if (u.pathname === '/finverse/link/token') {
      if (req.headers.authorization !== 'Bearer cust-token') return reply(res, 401, {});
      return reply(res, 200, { access_token: 'lt', token_type: 'Bearer', expires_in: 600, issued_at: '', link_url: 'https://link.finverse.example/?token=lt' });
    }
    if (u.pathname === '/finverse/auth/token') {
      if (body.grant_type !== 'authorization_code' || body.code !== 'auth-code') return reply(res, 400, { error: 'invalid_grant' });
      return reply(res, 200, { access_token: 'li-token', login_identity_id: 'li_1', token_type: 'Bearer', expires_in: 3600, refresh_token: 'rt', issued_at: '' });
    }
    if (u.pathname === '/finverse/login_identity') {
      return reply(res, 200, { login_identity: { login_identity_id: 'li_1', status: 'DATA_RETRIEVAL_COMPLETE' }, institution: { institution_id: 'bpi', institution_name: 'BPI' } });
    }
    if (u.pathname === '/finverse/accounts') {
      return reply(res, 200, { accounts: [
        { account_id: 'fa_1', group_id: 'g', account_name: 'Savings', is_parent: false, is_closed: false, is_excluded: false, account_currency: 'PHP',
          balance: { currency: 'PHP', value: 5000.5 }, account_type: { type: 'DEPOSIT', subtype: 'SAVINGS' }, account_number_masked: 'XXXX1111', metadata: {} },
        { account_id: 'fa_2', group_id: 'g', account_name: 'Visa', is_parent: false, is_closed: false, is_excluded: false, account_currency: 'PHP',
          balance: { currency: 'PHP', value: 1200 }, account_type: { type: 'CARD', subtype: 'CREDIT_CARD' }, metadata: {} },
      ] });
    }
    if (u.pathname === '/finverse/transactions') {
      const offset = Number(u.searchParams.get('offset'));
      const all = Array.from({ length: 3 }, (_, i) => ({ transaction_id: `ft_${i}`, account_id: 'fa_1', is_pending: false, posted_date: `2026-11-2${i}`,
        amount: { currency: 'PHP', value: i === 2 ? 1000 : -(i + 1) * 100 }, description: `TX ${i}` }));
      return reply(res, 200, { transactions: offset === 0 ? all.slice(0, 2) : all.slice(2), total_transactions: 3 });
    }
    // ---- Salt Edge
    if (u.pathname.startsWith('/saltedge/')) {
      if (req.headers['app-id'] !== 'se-app' || req.headers.secret !== 'se-secret') return reply(res, 401, { error: { class: 'ClientDisabled' } });
    }
    if (u.pathname === '/saltedge/customers' && req.method === 'POST') return reply(res, 201, { data: { customer_id: '777', identifier: body.data.identifier } });
    if (u.pathname === '/saltedge/connections/connect') return reply(res, 200, { data: { connect_url: 'https://www.saltedge.com/connect?token=abc', expires_at: '2026-11-28T00:00:00Z', customer_id: '777' } });
    if (u.pathname === '/saltedge/connections/555' && req.method === 'GET') return reply(res, 200, { data: { id: '555', status: 'active', provider_name: 'Fake Bank', last_attempt: { finished: true } } });
    if (u.pathname === '/saltedge/connections/555' && req.method === 'DELETE') return reply(res, 200, { data: { id: '555', removed: true } });
    if (u.pathname === '/saltedge/accounts') {
      return reply(res, 200, { data: [{ id: '91', connection_id: '555', name: 'Card', nature: 'credit_card', balance: -2500.75, currency_code: 'PHP', extra: { account_number: '4111 1111 1111 9999' } }], meta: { next_id: null } });
    }
    if (u.pathname === '/saltedge/transactions') {
      const from = u.searchParams.get('from_id');
      if (!from) return reply(res, 200, { data: [{ id: '1', account_id: '91', duplicated: false, mode: 'normal', status: 'posted', made_on: '2026-11-20', amount: -500, currency_code: 'PHP', description: 'SHOP', category: 'shopping', extra: {} }], meta: { next_id: '2' } });
      return reply(res, 200, { data: [
        { id: '2', account_id: '91', duplicated: false, mode: 'normal', status: 'pending', made_on: '2026-11-21', amount: -75.5, currency_code: 'PHP', description: 'CAFE', category: 'cafes', extra: { time: '10:15:00' } },
        { id: '3', account_id: '91', duplicated: true, mode: 'normal', status: 'posted', made_on: '2026-11-21', amount: -75.5, currency_code: 'PHP', description: 'CAFE', category: 'cafes', extra: {} },
      ], meta: { next_id: null } });
    }
    reply(res, 404, { error: 'mock: unknown ' + u.pathname });
  });

  const config = {
    token: TOKEN, encryptionKey: randomBytes(32), publicBaseURL: 'https://bf.example.com', port: 0, dataDir: join(tmp, 'data'), demo: true,
    brankas: { apiKey: 'brankas-key', baseURL: upstream.url + '/brankas', country: 'PH' },
    finverse: { clientID: 'fv-client', clientSecret: 'fv-secret', baseURL: upstream.url + '/finverse', countries: [], flipSign: false },
    saltedge: { appID: 'se-app', secret: 'se-secret', baseURL: upstream.url + '/saltedge', privateKeyPEM: null, country: 'PH' },
  };
  const app = createApp(config);
  appServer = await listen(app.handler);
});

after(() => {
  appServer.server.close();
  upstream.server.close();
  rmSync(tmp, { recursive: true, force: true });
});

const api = (path, { method = 'GET', body, token = TOKEN, form } = {}) => fetch(appServer.url + path, {
  method,
  redirect: 'manual',
  headers: { ...(token ? { Authorization: `Bearer ${token}` } : {}), ...(body ? { 'Content-Type': 'application/json' } : {}),
    ...(form ? { 'Content-Type': 'application/x-www-form-urlencoded' } : {}) },
  body: body ? JSON.stringify(body) : (form ? new URLSearchParams(form).toString() : undefined),
});

// ---------------------------------------------------------------- unit tests

test('decimal helpers', () => {
  assert.equal(fromMinorUnits('10000', 2), '100.00');
  assert.equal(fromMinorUnits('-5', 2), '-0.05');
  assert.equal(fromMinorUnits('7', 0), '7');
  assert.equal(fromMinorUnits('abc', 2), null);
  assert.equal(decimalString(1200), '1200');
  assert.equal(decimalString(-75.5), '-75.5');
  assert.equal(decimalString('15234.50'), '15234.50');
  assert.equal(decimalString('1e5'), null);
  assert.equal(negate('12.5'), '-12.5');
  assert.equal(negate('-12.5'), '12.5');
  assert.equal(negate('0.00'), '0.00');
});

test('brankas amounts and statement normalization', () => {
  assert.equal(brankasAmount({ cur: 'PHP', num: '1523450', decimal: { places: 2, num: '15234.50' } }), '15234.50');
  assert.equal(brankasAmount({ cur: 'PHP', num: '150000' }), '1500.00');
  const n = normalizeStatement(brankasStatement);
  assert.equal(n.accounts.length, 1);
  assert.deepEqual(n.accounts[0], { id: 'acc_1', name: 'Metro Savings', kind: 'savings', currency: 'PHP', balance: '15234.50', balanceAsOf: '2026-11-27T00:00:00Z', mask: '7890' });
  assert.deepEqual(n.transactions.map((t) => t.amount), ['-1500.00', '21500.00', '-250.00']);
  assert.equal(n.transactions[2].pending, true);
  assert.equal(n.transactions[1].description, 'PAYROLL · ACME INC');
});

test('finverse normalization: card debt negative, DEBIT/CREDIT and excluded accounts', () => {
  const n = normalizeFinverse({
    accounts: [{ account_id: 'c', account_name: 'Card', is_excluded: false, balance: { value: 99.9 }, account_type: { type: 'CARD', subtype: 'CREDIT_CARD' } },
      { account_id: 'x', account_name: 'Hidden', is_excluded: true, balance: { value: 1 } }],
    transactions: [{ transaction_id: 't', account_id: 'c', is_pending: true, posted_date: '2026-11-01', amount: { value: 10, currency: 'PHP' }, transaction_type: 'DEBIT' }],
  });
  assert.equal(n.accounts.length, 1);
  assert.equal(n.accounts[0].balance, '-99.9');
  assert.equal(n.accounts[0].kind, 'card');
  assert.equal(n.transactions[0].amount, '-10');
  assert.equal(n.transactions[0].pending, true);
  const flipped = normalizeFinverse({ transactions: [{ transaction_id: 't', account_id: 'a', amount: { value: -5 } }] }, { flipSign: true });
  assert.equal(flipped.transactions[0].amount, '5');
});

test('salt edge signature verifies with the public key', () => {
  const { publicKey, privateKey } = generateKeyPairSync('rsa', { modulusLength: 2048 });
  const pem = privateKey.export({ type: 'pkcs1', format: 'pem' });
  const url = 'https://www.saltedge.com/api/v6/customers';
  const body = '{"data":{"identifier":"my_unique_identifier"}}';
  const h = signatureHeaders(pem, 'post', url, body, 1_413_802_658_000);
  assert.equal(h['Expires-at'], '1413802718');
  const v = createVerify('RSA-SHA256');
  v.update(`1413802718|POST|${url}|${body}`);
  assert.ok(v.verify(publicKey, h.Signature, 'base64'));
});

test('salt edge normalization skips duplicates and keeps time', () => {
  const n = normalizeSaltEdge([{ id: 1, name: 'x', nature: 'debit_card', balance: 10, currency_code: 'PHP' }],
    [{ id: 5, account_id: 1, duplicated: false, status: 'posted', made_on: '2026-01-02', amount: 3, extra: { time: '09:00:00' } },
     { id: 6, account_id: 1, duplicated: true, status: 'posted', made_on: '2026-01-02', amount: 3, extra: {} }]);
  assert.equal(n.accounts[0].kind, 'bank');
  assert.equal(n.transactions.length, 1);
  assert.equal(n.transactions[0].date, '2026-01-02T09:00:00');
});

test('store encrypts secrets at rest and detects tampering', () => {
  const dir = mkdtempSync(join(tmpdir(), 'bf-store-'));
  const key = randomBytes(32);
  const s = new LinkStore(dir, key);
  s.put({ id: 'lnk_1', provider: 'x', status: 'active', secret: { accessToken: 'super-secret-token' } });
  const raw = readFileSync(join(dir, 'links.json'), 'utf8');
  assert.ok(!raw.includes('super-secret-token'));
  assert.equal(new LinkStore(dir, key).get('lnk_1').secret.accessToken, 'super-secret-token');
  assert.throws(() => new LinkStore(dir, randomBytes(32)).get('lnk_1'));
  rmSync(dir, { recursive: true, force: true });
});

test('config validation', () => {
  assert.throws(() => readConfig({}), /BUDGETFLOW_TOKEN/);
  assert.throws(() => readConfig({ BUDGETFLOW_TOKEN: 'x'.repeat(30), BUDGETFLOW_ENCRYPTION_KEY: 'short' }), /ENCRYPTION_KEY/);
  const c = readConfig({ BUDGETFLOW_TOKEN: 'x'.repeat(30), BUDGETFLOW_ENCRYPTION_KEY: randomBytes(32).toString('base64'), PUBLIC_BASE_URL: 'https://a.b/' });
  assert.equal(c.publicBaseURL, 'https://a.b');
  assert.equal(c.brankas, null);
});

test('app redirect allow-list', () => {
  assert.ok(isAllowedAppRedirect('budgetflow://bank-callback'));
  assert.ok(!isAllowedAppRedirect('https://evil.example/'));
  assert.ok(!isAllowedAppRedirect('javascript:alert(1)'));
});

// ---------------------------------------------------------------- HTTP flows

test('auth is required', async () => {
  assert.equal((await api('/v1/health', { token: null })).status, 401);
  assert.equal((await api('/v1/health', { token: 'wrong' })).status, 401);
  const h = await (await api('/v1/health')).json();
  assert.equal(h.ok, true);
  assert.deepEqual(h.providers.map((p) => p.id).sort(), ['brankas', 'demo', 'finverse', 'saltedge']);
});

test('brankas: institutions, link, callback, sync', async () => {
  const inst = await (await api('/v1/providers/brankas/institutions')).json();
  assert.deepEqual(inst.map((i) => i.id), ['BPI_PERSONAL', 'METROBANK_PERSONAL', 'GCASH_PERSONAL']);
  assert.equal(inst[2].kinds[0], 'ewallet');

  assert.equal((await api('/v1/links', { method: 'POST', body: { provider: 'brankas', appRedirect: 'https://evil' } })).status, 400);
  const created = await (await api('/v1/links', { method: 'POST', body: { provider: 'brankas', institutionID: 'METROBANK_PERSONAL', appRedirect: 'budgetflow://bank-callback', fromDate: '2026-09-01' } })).json();
  assert.equal(created.authURL, 'https://tap.example/flow/st_1');
  const init = calls.find((c) => c.path === '/brankas/v1/statement-init');
  assert.equal(init.headers['x-api-key'], 'brankas-key');
  assert.equal(init.body.country, 'PH');
  assert.deepEqual(init.body.bank_codes, ['METROBANK_PERSONAL']);
  assert.equal(init.body.start_date, '2026-09-01');
  assert.equal(init.body.external_id, created.linkID);
  assert.ok(init.body.app_redirect_uri.startsWith('https://bf.example.com/v1/callback/brankas?state=lnk_'));

  // Syncing before the user finishes the bank login is refused.
  assert.equal((await api(`/v1/links/${created.linkID}/sync`, { method: 'POST' })).status, 409);

  const cb = await api(`/v1/callback/brankas?state=${created.linkID}`, { token: null });
  assert.equal(cb.status, 302);
  assert.equal(cb.headers.get('location'), `budgetflow://bank-callback?link=${created.linkID}&status=ok`);

  const sync = await (await api(`/v1/links/${created.linkID}/sync`, { method: 'POST' })).json();
  assert.equal(sync.status, 'active');
  assert.equal(sync.institutionName, 'Metrobank');
  assert.equal(sync.accounts[0].balance, '15234.50');
  assert.equal(sync.transactions.length, 3);
  const st = calls.find((c) => c.path === '/brankas/v1/statements');
  assert.equal(new URLSearchParams(st.search).get('statement_ids'), 'st_1');
});

test('finverse: link token, form_post callback code exchange, paginated sync', async () => {
  const created = await (await api('/v1/links', { method: 'POST', body: { provider: 'finverse', appRedirect: 'budgetflow://bank-callback' } })).json();
  assert.equal(created.authURL, 'https://link.finverse.example/?token=lt');
  const lt = calls.find((c) => c.path === '/finverse/link/token');
  assert.equal(lt.body.response_mode, 'form_post');
  assert.equal(lt.body.response_type, 'code');
  assert.equal(lt.body.grant_type, 'client_credentials');
  assert.equal(lt.body.state, created.linkID);

  const cb = await api('/v1/callback/finverse', { method: 'POST', token: null, form: { code: 'auth-code', state: created.linkID } });
  assert.equal(cb.status, 302);
  assert.match(cb.headers.get('location'), /status=ok/);
  const exchange = calls.find((c) => c.path === '/finverse/auth/token');
  assert.equal(exchange.headers['content-type'], 'application/x-www-form-urlencoded');
  assert.equal(exchange.body.redirect_uri, `https://bf.example.com/v1/callback/finverse?state=${created.linkID}`);

  const sync = await (await api(`/v1/links/${created.linkID}/sync`, { method: 'POST' })).json();
  assert.equal(sync.institutionName, 'BPI');
  assert.equal(sync.transactions.length, 3);
  assert.deepEqual(sync.transactions.map((t) => t.amount), ['-100', '-200', '1000']);
  assert.equal(sync.accounts.find((a) => a.id === 'fa_2').balance, '-1200');
  const dataCall = calls.find((c) => c.path === '/finverse/accounts');
  assert.equal(dataCall.headers.authorization, 'Bearer li-token');

  // A replayed callback does not re-run the exchange.
  const before = calls.filter((c) => c.path === '/finverse/auth/token').length;
  await api('/v1/callback/finverse', { method: 'POST', token: null, form: { code: 'auth-code', state: created.linkID } });
  assert.equal(calls.filter((c) => c.path === '/finverse/auth/token').length, before);
});

test('finverse: failed exchange returns the user to the app with an error', async () => {
  const created = await (await api('/v1/links', { method: 'POST', body: { provider: 'finverse', appRedirect: 'budgetflow://bank-callback' } })).json();
  const cb = await api('/v1/callback/finverse', { method: 'POST', token: null, form: { code: 'wrong', state: created.linkID } });
  assert.equal(cb.status, 302);
  assert.match(cb.headers.get('location'), /status=error/);
  const status = await (await api(`/v1/links/${created.linkID}`)).json();
  assert.equal(status.status, 'error');
});

test('salt edge: customer, connect, return with connection_id, paginated transactions, delete', async () => {
  const created = await (await api('/v1/links', { method: 'POST', body: { provider: 'saltedge', appRedirect: 'budgetflow://bank-callback' } })).json();
  assert.equal(created.authURL, 'https://www.saltedge.com/connect?token=abc');
  const connect = calls.find((c) => c.path === '/saltedge/connections/connect');
  assert.equal(connect.body.data.customer_id, '777');
  assert.deepEqual(connect.body.data.consent.scopes, ['accounts', 'transactions']);
  assert.equal(connect.body.data.return_connection_id, true);
  assert.ok(connect.body.data.attempt.return_to.includes(created.linkID));

  const cb = await api(`/v1/callback/saltedge?state=${created.linkID}&connection_id=555`, { token: null });
  assert.equal(cb.status, 302);
  const sync = await (await api(`/v1/links/${created.linkID}/sync`, { method: 'POST' })).json();
  assert.equal(sync.institutionName, 'Fake Bank');
  assert.equal(sync.accounts[0].kind, 'card');
  assert.equal(sync.accounts[0].balance, '-2500.75');
  assert.equal(sync.accounts[0].mask, '9999');
  assert.deepEqual(sync.transactions.map((t) => t.id), ['1', '2']);
  assert.equal(sync.transactions[1].pending, true);

  const del = await api(`/v1/links/${created.linkID}`, { method: 'DELETE' });
  assert.equal(del.status, 200);
  assert.ok(calls.some((c) => c.path === '/saltedge/connections/555' && c.method === 'DELETE'));
  assert.equal((await api(`/v1/links/${created.linkID}`)).status, 404);
});

test('demo provider full flow and unknown state', async () => {
  const created = await (await api('/v1/links', { method: 'POST', body: { provider: 'demo', appRedirect: 'budgetflow://bank-callback' } })).json();
  assert.ok(created.authURL.startsWith('https://bf.example.com/v1/demo/authorize'));
  const page = await api(new URL(created.authURL).pathname + new URL(created.authURL).search, { token: null });
  assert.equal(page.status, 200);
  const cb = await api(`/v1/callback/demo?state=${created.linkID}`, { token: null });
  assert.equal(cb.status, 302);
  const sync = await (await api(`/v1/links/${created.linkID}/sync`, { method: 'POST' })).json();
  assert.equal(sync.accounts.length, 2);
  assert.ok(sync.transactions.length > 60);
  assert.equal((await api('/v1/callback/demo?state=lnk_nope', { token: null })).status, 400);
});

test('provider auth failures surface without leaking secrets', async () => {
  const bad = createApp({ token: TOKEN, encryptionKey: randomBytes(32), publicBaseURL: 'https://bf.example.com', dataDir: join(tmp, 'bad'), demo: false,
    brankas: { apiKey: 'WRONG-KEY-123', baseURL: upstream.url + '/brankas', country: 'PH' }, finverse: null, saltedge: null });
  const s = await listen(bad.handler);
  const r = await fetch(s.url + '/v1/providers/brankas/institutions', { headers: { Authorization: `Bearer ${TOKEN}` } });
  const body = await r.json();
  s.server.close();
  assert.equal(r.status, 502);
  assert.equal(body.error, 'provider_auth');
  assert.ok(!JSON.stringify(body).includes('WRONG-KEY-123'));
});

test('widget feed: push with token, read with key, rotate', async () => {
  const tmp = mkdtempSync(join(tmpdir(), 'bf-widget-'));
  const app = createApp({ token: TOKEN, encryptionKey: randomBytes(32), publicBaseURL: 'https://bf.example.com', dataDir: tmp, demo: false }, { providers: {} });
  const { server, url } = await listen(app.handler);
  try {
    const auth = { Authorization: `Bearer ${TOKEN}`, 'Content-Type': 'application/json' };
    const feed = { currency: 'PHP', updated: '2026-12-07T04:00:00Z', elements: [{ id: 'builtin-networth', title: 'Net worth', text: '₱467,307', short: '₱467K', value: 467307 }] };
    assert.equal((await fetch(`${url}/v1/widget`, { method: 'PUT', body: JSON.stringify(feed) })).status, 401);
    const put = await (await fetch(`${url}/v1/widget`, { method: 'PUT', headers: auth, body: JSON.stringify(feed) })).json();
    assert.match(put.path, /^\/widget\/[a-f0-9]{32}$/);
    assert.equal(put.url, 'https://bf.example.com' + put.path);
    const v = await (await fetch(`${url}${put.path}/value/net%20worth`)).json();
    assert.equal(v.text, '₱467,307');
    assert.equal(v.value, 467307);
    assert.equal((await (await fetch(`${url}${put.path}/elements`)).json()).length, 1);
    assert.equal(await (await fetch(`${url}${put.path}/value/Net%20worth/text`)).text(), '₱467,307');
    assert.equal(await (await fetch(`${url}${put.path}/elements/builtin-networth/value`)).text(), '467307');
    assert.equal(await (await fetch(`${url}${put.path}/dashboard/currency`)).text(), 'PHP');
    assert.equal((await fetch(`${url}${put.path}/value/Net%20worth/nope`)).status, 404);
    assert.equal((await fetch(`${url}/widget/${'0'.repeat(32)}/dashboard`)).status, 404);
    const rot = await (await fetch(`${url}/v1/widget/rotate`, { method: 'POST', headers: auth })).json();
    assert.notEqual(rot.path, put.path);
    assert.equal((await fetch(`${url}${put.path}/dashboard`)).status, 404);
    assert.equal((await fetch(`${url}${rot.path}/dashboard`)).status, 200);
  } finally {
    server.close();
    rmSync(tmp, { recursive: true, force: true });
  }
});
