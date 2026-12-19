import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { existsSync, readFileSync } from 'node:fs';
import { generateKeyPairSync } from 'node:crypto';
import { fileURLToPath } from 'node:url';

import { createPlatform } from '../src/platform/routes.js';
import { verifyWebhook, signWebhook } from '../src/platform/billing.js';
import { issueLicense, verifyLicense, rawPublicKey } from '../src/platform/license.js';
import { RateLimiter } from '../src/platform/ratelimit.js';
import { createEngine } from '../src/platform/engine.js';

const ADMIN = 'admin-token-' + 'y'.repeat(24);
const WH = 'whsec_test_secret';

function signingKey() {
  const { privateKey, publicKey } = generateKeyPairSync('ed25519');
  return { privateKey, publicKey, kid: 'k1' };
}

async function setup({ engine, env = {}, clock } = {}) {
  const key = signingKey();
  const calls = [];
  const stripe = {
    createCheckout: async (a) => { calls.push(['checkout', a]); return { id: 'cs_test_123456', url: 'https://checkout.stripe.test/cs_test_123456' }; },
    createPortal: async (a) => { calls.push(['portal', a]); return { url: 'https://billing.stripe.test/p' }; },
    getSubscription: async () => ({ current_period_end: Math.floor(Date.now() / 1000) + 30 * 86400 }),
  };
  const platform = createPlatform({
    env: { STRIPE_WEBHOOK_SECRET: WH, STRIPE_PRICE_PRO_MONTHLY: 'price_pro', STRIPE_PRICE_API_STARTER: 'price_api', ...env },
    dataDir: ':memory:', adminToken: ADMIN, publicBaseURL: 'https://api.example.test', signingKey: key, stripe,
    engine: engine ?? { run: async (r) => ({ echo: r.op, n: (r.transactions || []).length }) }, clock, log: () => {},
  });
  const server = createServer(async (req, res) => { if (!(await platform.handle(req, res))) { res.writeHead(404); res.end(); } });
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  const base = `http://127.0.0.1:${server.address().port}`;
  const call = async (method, path, { token, body, headers = {}, raw } = {}) => {
    const res = await fetch(base + path, { method, headers: { ...(token ? { Authorization: `Bearer ${token}` } : {}), 'Content-Type': 'application/json', ...headers },
      body: raw ?? (body ? JSON.stringify(body) : undefined) });
    const text = await res.text();
    let json = null; try { json = JSON.parse(text); } catch { /* html */ }
    return { status: res.status, json, text, headers: res.headers };
  };
  return { platform, call, key, calls, close: () => new Promise((r) => server.close(r)) };
}

async function buy(t, plan = 'api_starter', email = 'dev@example.com') {
  const event = { id: 'evt_' + Math.random().toString(16).slice(2), type: 'checkout.session.completed',
    data: { object: { id: 'cs_test_paid_' + plan, customer: 'cus_1', subscription: 'sub_' + plan, customer_email: email, metadata: { plan } } } };
  const raw = JSON.stringify(event);
  const r = await t.call('POST', '/v1/billing/webhook', { raw, headers: { 'Stripe-Signature': signWebhook(raw, WH) } });
  assert.equal(r.status, 200);
  const lic = await t.call('GET', `/v1/billing/license?session_id=cs_test_paid_${plan}`);
  assert.equal(lic.status, 200);
  return lic.json.license;
}

test('health, docs, openapi and plans are public', async () => {
  const t = await setup();
  assert.equal((await t.call('GET', '/healthz')).status, 200);
  assert.equal((await t.call('GET', '/readyz')).json.licensing, true);
  assert.match((await t.call('GET', '/docs')).text, /BudgetFlow API/);
  const spec = (await t.call('GET', '/v1/openapi.json')).json;
  assert.equal(spec.openapi, '3.1.0');
  assert.equal(spec.servers[0].url, 'https://api.example.test');
  const plans = (await t.call('GET', '/v1/billing/plans')).json.plans.map((p) => p.id);
  assert.deepEqual(plans.sort(), ['api_starter', 'pro_monthly']);
  await t.close();
});

test('every path in openapi.json is routed', async () => {
  const t = await setup();
  const spec = JSON.parse(readFileSync(new URL('../src/platform/openapi.json', import.meta.url)));
  for (const [path, ops] of Object.entries(spec.paths)) {
    for (const method of Object.keys(ops)) {
      const r = await t.call(method.toUpperCase(), path.replace('{id}', 'aaaaaaaaaaaa'));
      assert.notEqual(r.status, 404 === r.status && !r.json?.error ? 404 : -1, `${method} ${path} unrouted`);
      assert.ok(r.json || r.text.includes('<'), `${method} ${path} answered`);
    }
  }
  await t.close();
});

test('checkout → webhook → license → keys → API call → revoke', async () => {
  const t = await setup();
  const co = await t.call('POST', '/v1/billing/checkout', { body: { plan: 'api_starter', email: 'dev@example.com' } });
  assert.equal(co.status, 200);
  assert.match(co.json.url, /checkout\.stripe\.test/);
  assert.equal(t.calls[0][1].price, 'price_api');
  assert.equal((await t.call('POST', '/v1/billing/checkout', { body: { plan: 'owner' } })).status, 400);

  const license = await buy(t);
  const payload = verifyLicense(t.key, license);
  assert.deepEqual(payload.ent, ['api']);
  assert.equal(payload.email, 'dev@example.com');

  const me = await t.call('GET', '/v1/me', { token: license });
  assert.equal(me.json.plan, 'api_starter');
  assert.equal(me.json.active, true);

  const created = await t.call('POST', '/v1/keys', { token: license, body: { name: 'ci', scopes: ['forecast'] } });
  assert.equal(created.status, 201);
  assert.match(created.json.key, /^bf_live_[a-f0-9]{12}_/);
  const listed = await t.call('GET', '/v1/keys', { token: license });
  assert.equal(listed.json.keys.length, 1);
  assert.ok(!JSON.stringify(listed.json).includes(created.json.key.split('_').pop()), 'secret never listed');

  const ok = await t.call('POST', '/v1/forecast', { token: created.json.key, body: { transactions: [{ date: '2025-01-01', amount: 1 }] } });
  assert.equal(ok.status, 200);
  assert.deepEqual(ok.json, { echo: 'forecast', n: 1 });
  const scope = await t.call('POST', '/v1/analytics', { token: created.json.key, body: {} });
  assert.equal(scope.status, 403);
  assert.equal(scope.json.error.code, 'missing_scope');
  assert.match(scope.json.error.request_id, /^req_/);

  assert.equal((await t.call('DELETE', `/v1/keys/${created.json.id}`, { token: license })).status, 200);
  const revoked = await t.call('POST', '/v1/forecast', { token: created.json.key, body: {} });
  assert.equal(revoked.status, 401);
  await t.close();
});

test('webhook signatures: tampered and stale are rejected; duplicates ignored', async () => {
  const raw = JSON.stringify({ id: 'evt_1', type: 'x', data: { object: {} } });
  const now = 1_700_000_000;
  assert.equal(verifyWebhook(raw, signWebhook(raw, WH, now), WH, { now }).id, 'evt_1');
  assert.throws(() => verifyWebhook(raw + ' ', signWebhook(raw, WH, now), WH, { now }), /Invalid/);
  assert.throws(() => verifyWebhook(raw, signWebhook(raw, WH, now - 1000), WH, { now }), /Stale/);
  assert.throws(() => verifyWebhook(raw, '', WH, { now }), /Missing/);

  const t = await setup();
  const ev = JSON.stringify({ id: 'evt_dup', type: 'invoice.paid', data: { object: {} } });
  const h = { 'Stripe-Signature': signWebhook(ev, WH) };
  assert.equal((await t.call('POST', '/v1/billing/webhook', { raw: ev, headers: h })).json.duplicate, undefined);
  assert.equal((await t.call('POST', '/v1/billing/webhook', { raw: ev, headers: h })).json.duplicate, true);
  assert.equal((await t.call('POST', '/v1/billing/webhook', { raw: ev, headers: { 'Stripe-Signature': 't=1,v1=00' } })).status, 400);
  await t.close();
});

test('cancellation ends access after the grace period; refresh is refused', async () => {
  let now = Date.now();
  const t = await setup({ clock: () => now });
  const license = await buy(t, 'pro_monthly', 'pro@example.com');
  const ev = JSON.stringify({ id: 'evt_cancel', type: 'customer.subscription.deleted',
    data: { object: { id: 'sub_pro_monthly', status: 'canceled', current_period_end: Math.floor(now / 1000) } } });
  await t.call('POST', '/v1/billing/webhook', { raw: ev, headers: { 'Stripe-Signature': signWebhook(ev, WH, Math.floor(now / 1000)) } });
  assert.equal((await t.call('POST', '/v1/license/refresh', { token: license })).status, 200, 'still inside grace');
  now += 8 * 86_400_000;
  const r = await t.call('POST', '/v1/license/refresh', { token: license });
  assert.equal(r.status, 402);
  await t.close();
});

test('license tokens: forged or foreign-key tokens fail', () => {
  const a = signingKey(), b = signingKey();
  const tok = issueLicense(a, { user: { id: 'usr_1', email: 'x@y.z' }, plan: 'pro_monthly', ent: ['pro'] });
  assert.ok(verifyLicense(a, tok));
  assert.equal(verifyLicense(b, tok), null);
  const [p, s] = tok.split('.');
  const forged = Buffer.from(JSON.stringify({ ...JSON.parse(Buffer.from(p, 'base64url')), ent: ['pro', 'api', 'owner'] })).toString('base64url');
  assert.equal(verifyLicense(a, `${forged}.${s}`), null);
  assert.equal(Buffer.from(rawPublicKey(a.publicKey), 'base64').length, 32);
});

test('rate limiting and monthly quota return 429 with Retry-After', async () => {
  let t0 = 0;
  const rl = new RateLimiter(() => t0);
  let ok = 0;
  for (let i = 0; i < 20; i++) if (rl.take('k', 60).ok) ok++;
  assert.equal(ok, 15);
  assert.ok(rl.take('k', 60).retryAfter >= 1);
  t0 += 60_000;
  assert.ok(rl.take('k', 60).ok);

  const t = await setup();
  const license = await buy(t);
  const { key } = (await t.call('POST', '/v1/keys', { token: license, body: { scopes: ['forecast'] } })).json;
  const user = t.platform.db.userByEmail('dev@example.com');
  for (let i = 0; i < 10_000; i++) t.platform.db.incrementUsage(user.id);
  const r = await t.call('POST', '/v1/forecast', { token: key, body: {} });
  assert.equal(r.status, 429);
  assert.equal(r.json.error.code, 'quota_exceeded');
  assert.ok(Number(r.headers.get('retry-after')) > 0);
  await t.close();
});

test('idempotency replays the stored response without re-running', async () => {
  let runs = 0;
  const t = await setup({ engine: { run: async () => ({ run: ++runs }) } });
  const h = { 'Idempotency-Key': 'abc' };
  const a = await t.call('POST', '/v1/forecast', { token: ADMIN, body: {}, headers: h });
  const b = await t.call('POST', '/v1/forecast', { token: ADMIN, body: {}, headers: h });
  assert.deepEqual(a.json, { run: 1 });
  assert.deepEqual(b.json, { run: 1 });
  assert.equal(b.headers.get('idempotent-replayed'), 'true');
  await t.close();
});

test('input validation: bad JSON, oversized body, missing auth', async () => {
  const t = await setup();
  assert.equal((await t.call('POST', '/v1/forecast', { body: {} })).status, 401);
  assert.equal((await t.call('POST', '/v1/forecast', { token: ADMIN, raw: '{nope' })).json.error.code, 'bad_json');
  const big = await t.call('POST', '/v1/forecast', { token: ADMIN, raw: JSON.stringify({ x: 'a'.repeat(1_100_000) }) });
  assert.equal(big.status, 413);
  await t.close();
});

const BIN = fileURLToPath(new URL('../../Core/.build/release/bfengine', import.meta.url));
test('real Swift engine end to end', { skip: !existsSync(BIN) && 'bfengine not built' }, async () => {
  const engine = createEngine(BIN);
  const t = await setup({ engine });
  const tx = [];
  for (let i = 0; i < 300; i++) {
    const d = new Date(Date.UTC(2025, 0, 1 + i)).toISOString().slice(0, 10);
    tx.push({ date: d, amount: -300 - (i % 7) * 40, category: 'Food' });
    if (d.endsWith('-15') || d.endsWith('-28')) tx.push({ date: d, amount: 20000, category: 'Salary' });
  }
  const r = await t.call('POST', '/v1/forecast', { token: ADMIN, body: { currency: 'PHP', accounts: [{ id: 'main', balance: 40000 }], transactions: tx, horizon_days: 30 } });
  assert.equal(r.status, 200, r.text);
  assert.equal(r.json.points.length, 30);
  assert.equal(r.json.consensus.converged, true);
  assert.ok(r.json.models.some((m) => m.family.startsWith('Machine learning')));
  const bad = await t.call('POST', '/v1/forecast', { token: ADMIN, body: { transactions: [{ date: 'x', amount: 1 }] } });
  assert.equal(bad.status, 422);
  assert.equal(bad.json.error.code, 'bad_date');
  await t.close();
});
