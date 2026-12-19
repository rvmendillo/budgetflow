import { randomBytes, createHash, timingSafeEqual } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { PlatformDB, KEY_SCOPES, monthKey } from './db.js';
import { plans as planTable } from './plans.js';
import { issueLicense, verifyLicense, loadSigningKey, rawPublicKey } from './license.js';
import { createStripe, verifyWebhook } from './billing.js';
import { RateLimiter } from './ratelimit.js';
import { createEngine } from './engine.js';

const MAX_BODY = 1_000_000;
const GRACE_SECONDS = 7 * 86_400;
const OPENAPI = JSON.parse(readFileSync(new URL('./openapi.json', import.meta.url), 'utf8'));
const DOCS = readFileSync(new URL('./docs.html', import.meta.url), 'utf8');

class APIError extends Error {
  constructor(status, code, message, headers = {}) { super(message); this.status = status; this.code = code; this.headers = headers; }
}

async function readRaw(req) {
  const chunks = [];
  let size = 0;
  // Drain an oversized body (up to 16 MB) before answering 413, so the client can read the response.
  for await (const c of req) {
    size += c.length;
    if (size > 16 * MAX_BODY) { req.destroy(); break; }
    if (size <= MAX_BODY) chunks.push(c);
  }
  if (size > MAX_BODY) throw new APIError(413, 'too_large', 'Request body is over 1 MB.');
  return Buffer.concat(chunks).toString('utf8');
}

function parseJSON(raw) {
  if (!raw) return {};
  try {
    const v = JSON.parse(raw);
    if (!v || typeof v !== 'object' || Array.isArray(v)) throw new Error();
    return v;
  } catch { throw new APIError(400, 'bad_json', 'Body must be a JSON object.'); }
}

function sameSecret(a, b) {
  const x = createHash('sha256').update(String(a)).digest(), y = createHash('sha256').update(String(b)).digest();
  return timingSafeEqual(x, y);
}

/**
 * Commercial platform: public REST API (/v1/forecast, /v1/analytics, /v1/crypto/forecast), API keys, usage quotas,
 * rate limits, Stripe checkout → signed licenses for the app, health and docs.
 * `handle` returns true when it served the request; other paths fall through to the companion routes.
 */
export function createPlatform({ env = process.env, dataDir, adminToken, publicBaseURL, engine, stripe, signingKey, clock = () => Date.now(), log = (o) => console.log(JSON.stringify(o)) }) {
  const db = new PlatformDB(dataDir);
  const plans = planTable(env);
  const key = signingKey === undefined ? loadSigningKey(env) : signingKey;
  const billing = stripe || (env.STRIPE_SECRET_KEY ? createStripe(env.STRIPE_SECRET_KEY) : null);
  const webhookSecret = env.STRIPE_WEBHOOK_SECRET || null;
  const runEngine = engine || (env.BFENGINE_PATH ? createEngine(env.BFENGINE_PATH, { concurrency: Number(env.ENGINE_CONCURRENCY || 2) }) : null);
  const limiter = new RateLimiter(clock);
  const nowSec = () => Math.floor(clock() / 1000);
  const ownerEmail = (env.OWNER_EMAIL || 'owner@localhost').toLowerCase();

  function owner() {
    return db.userByEmail(ownerEmail) || db.upsertUser({ email: ownerEmail, plan: 'owner' });
  }

  function send(res, status, obj, rid, headers = {}) {
    const body = JSON.stringify(obj);
    res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store', 'X-Request-Id': rid,
      'Content-Length': Buffer.byteLength(body), ...headers });
    res.end(body);
    return status;
  }

  function bearer(req) { return (/^Bearer (.+)$/.exec(req.headers.authorization || '') || [])[1] || null; }

  function planOf(user) { return plans[user.plan] || plans.pro_monthly; }

  /** Active = paid status, or within grace after the period end. Owner is always active. */
  function active(user) {
    if (user.plan === 'owner') return true;
    if (user.status === 'active' || user.status === 'trialing') return true;
    return user.period_end ? nowSec() < user.period_end + GRACE_SECONDS : false;
  }

  /** Account auth (managing keys, /v1/me): admin token → owner, or a valid license token. */
  function accountUser(req) {
    const tok = bearer(req);
    if (!tok) throw new APIError(401, 'unauthorized', 'Send Authorization: Bearer <license token>.');
    if (adminToken && sameSecret(tok, adminToken)) return owner();
    if (!key) throw new APIError(401, 'unauthorized', 'Licensing is not configured on this server.');
    const p = verifyLicense(key, tok);
    if (!p) throw new APIError(401, 'bad_license', 'License token is invalid.');
    if (nowSec() > p.exp + GRACE_SECONDS) throw new APIError(401, 'license_expired', 'License expired. Refresh it in the app.');
    const user = db.userByID(p.sub);
    if (!user) throw new APIError(401, 'bad_license', 'Unknown account.');
    return user;
  }

  /** API auth: API key (or admin token as owner). Applies scope, plan, rate limit and monthly quota. */
  function apiUser(req, scope) {
    const tok = bearer(req);
    if (!tok) throw new APIError(401, 'unauthorized', 'Send Authorization: Bearer bf_live_….');
    let user, keyID;
    if (adminToken && sameSecret(tok, adminToken)) { user = owner(); keyID = 'owner'; } else {
      const found = db.authenticateKey(tok);
      if (!found) throw new APIError(401, 'bad_key', 'API key is invalid or revoked.');
      if (!found.key.scopes.includes(scope)) throw new APIError(403, 'missing_scope', `This key lacks the "${scope}" scope.`);
      user = found.user; keyID = found.key.id;
    }
    if (!active(user)) throw new APIError(402, 'subscription_inactive', 'Subscription is not active.');
    const plan = planOf(user);
    if (!plan.ent.includes('api') && !plan.ent.includes('pro')) throw new APIError(403, 'no_api_access', 'Your plan has no API access.');
    const rl = limiter.take(keyID, plan.rpm);
    if (!rl.ok) throw new APIError(429, 'rate_limited', 'Too many requests.', { 'Retry-After': String(rl.retryAfter) });
    const used = db.usage(user.id);
    if (used >= plan.quota) throw new APIError(429, 'quota_exceeded', `Monthly quota of ${plan.quota} calls used.`, { 'Retry-After': String(secondsToNextMonth()) });
    return { user, plan, keyID };
  }

  function secondsToNextMonth() {
    const d = new Date(clock());
    return Math.ceil((Date.UTC(d.getUTCFullYear(), d.getUTCMonth() + 1, 1) - d.getTime()) / 1000);
  }

  function license(user) {
    if (!key) throw new APIError(503, 'licensing_disabled', 'Licensing is not configured on this server.');
    const plan = planOf(user);
    return issueLicense(key, { user, plan: user.plan, ent: plan.ent, now: nowSec() });
  }

  function publicPlans() {
    return Object.entries(plans).filter(([id, p]) => id !== 'owner' && p.price).map(([id, p]) => ({
      id, name: p.name, entitlements: p.ent, monthly_quota: p.quota, requests_per_minute: p.rpm,
    }));
  }

  async function engineCall(req, res, rid, scope, op) {
    const { user } = apiUser(req, scope);
    if (!runEngine) throw new APIError(503, 'engine_unavailable', 'The forecasting engine is not installed on this server.');
    const raw = await readRaw(req);
    const body = parseJSON(raw);
    const idem = req.headers['idempotency-key'];
    const idemKey = idem ? `${user.id}:${op}:${String(idem).slice(0, 100)}` : null;
    if (idemKey) {
      const prev = db.idempotent(idemKey);
      if (prev) return send(res, prev.status, JSON.parse(prev.body), rid, { 'Idempotent-Replayed': 'true' });
    }
    const result = await runEngine.run({ ...body, op });
    db.incrementUsage(user.id);
    if (idemKey) db.saveIdempotent(idemKey, 200, JSON.stringify(result));
    return send(res, 200, result, rid, { 'X-Usage-Month': String(db.usage(user.id)) });
  }

  async function webhook(req, res, rid) {
    if (!webhookSecret) throw new APIError(503, 'billing_disabled', 'Billing is not configured.');
    const raw = await readRaw(req);
    const event = verifyWebhook(raw, req.headers['stripe-signature'], webhookSecret, { now: nowSec() });
    if (!db.firstSeen(event.id)) return send(res, 200, { received: true, duplicate: true }, rid);
    const o = event.data?.object || {};
    if (event.type === 'checkout.session.completed') {
      const plan = o.metadata?.plan;
      const email = o.customer_details?.email || o.customer_email;
      if (plans[plan] && email) {
        let periodEnd = null;
        if (billing && o.subscription) {
          try { periodEnd = (await billing.getSubscription(o.subscription)).current_period_end || null; } catch { /* license TTL still bounds access */ }
        }
        const user = db.upsertUser({ email, plan, status: 'active', customer: o.customer || null, subscription: o.subscription || null, periodEnd });
        db.saveCheckout(o.id, user.id, key ? license(user) : null);
      }
    } else if (event.type === 'invoice.paid' && o.subscription) {
      const user = db.userBySubscription(o.subscription);
      const end = o.lines?.data?.[0]?.period?.end || null;
      if (user) db.setUserStatus(user.id, 'active', end);
    } else if ((event.type === 'customer.subscription.deleted' || event.type === 'customer.subscription.updated') && o.id) {
      const user = db.userBySubscription(o.id);
      if (user) db.setUserStatus(user.id, o.status === 'active' || o.status === 'trialing' ? 'active' : (o.status || 'canceled'), o.current_period_end || null);
    }
    return send(res, 200, { received: true }, rid);
  }

  async function route(req, res, path, method, url, rid) {
    let m;
    if (path === '/healthz' && method === 'GET') return send(res, 200, { ok: true }, rid);
    if (path === '/readyz' && method === 'GET') {
      db.usage('readyz');
      return send(res, 200, { ok: true, engine: !!runEngine, billing: !!billing, licensing: !!key }, rid);
    }
    if (path === '/docs' && method === 'GET') {
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'public, max-age=300',
        'Content-Security-Policy': "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; connect-src 'self'" });
      res.end(DOCS);
      return 200;
    }
    if (path === '/v1/openapi.json' && method === 'GET') return send(res, 200, { ...OPENAPI, servers: [{ url: publicBaseURL }] }, rid);
    if (path === '/v1/license/public-key' && method === 'GET') {
      if (!key) throw new APIError(503, 'licensing_disabled', 'Licensing is not configured.');
      return send(res, 200, { kid: key.kid, alg: 'Ed25519', public_key: rawPublicKey(key.publicKey) }, rid);
    }
    if (path === '/v1/billing/plans' && method === 'GET') return send(res, 200, { plans: publicPlans() }, rid);
    if (path === '/v1/billing/checkout' && method === 'POST') {
      if (!billing) throw new APIError(503, 'billing_disabled', 'Billing is not configured.');
      const body = parseJSON(await readRaw(req));
      const plan = plans[body.plan];
      if (!plan || !plan.price || body.plan === 'owner') throw new APIError(400, 'bad_plan', 'Unknown plan.');
      if (body.email !== undefined && !/^[^@\s]{1,64}@[^@\s]{1,190}$/.test(String(body.email))) throw new APIError(400, 'bad_email', 'Invalid email.');
      const session = await billing.createCheckout({
        price: plan.price, email: body.email || undefined, plan: body.plan,
        successURL: `${publicBaseURL}/billing/success?session_id={CHECKOUT_SESSION_ID}`, cancelURL: `${publicBaseURL}/billing/cancel`,
      });
      return send(res, 200, { url: session.url, id: session.id }, rid);
    }
    if (path === '/v1/billing/webhook' && method === 'POST') return webhook(req, res, rid);
    if ((path === '/v1/billing/license' || path === '/billing/success') && method === 'GET') {
      const sid = url.searchParams.get('session_id') || '';
      if (!/^cs_[A-Za-z0-9_]{6,200}$/.test(sid)) throw new APIError(400, 'bad_session', 'Unknown checkout session.');
      const row = db.takeCheckout(sid);
      if (path === '/v1/billing/license') {
        if (!row?.license) throw new APIError(404, 'not_ready', 'Payment not confirmed yet, or the 24-hour pickup window has passed.');
        return send(res, 200, { license: row.license }, rid);
      }
      const deep = row?.license ? `budgetflow://license?token=${encodeURIComponent(row.license)}` : null;
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store', 'Content-Security-Policy': "default-src 'none'; style-src 'unsafe-inline'" });
      res.end(`<!doctype html><meta name="viewport" content="width=device-width,initial-scale=1"><body style="font-family:system-ui;max-width:520px;margin:48px auto;padding:0 20px">
<h1>Thank you!</h1>${deep ? `<p><a href="${deep}" style="display:inline-block;padding:14px 20px;background:#0E8C83;color:#fff;border-radius:12px;text-decoration:none">Open BudgetFlow to activate</a></p><p style="color:#666">Or copy your license key in the app with “Restore”.</p>` : '<p>Payment is being confirmed. In BudgetFlow, open More › License › Restore in a minute.</p>'}</body>`);
      return 200;
    }
    if (path === '/billing/cancel' && method === 'GET') {
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
      res.end('<!doctype html><body style="font-family:system-ui;margin:48px auto;max-width:520px">Checkout cancelled. You can close this page.</body>');
      return 200;
    }
    if (path === '/v1/billing/portal' && method === 'POST') {
      const user = accountUser(req);
      if (!billing || !user.stripe_customer) throw new APIError(400, 'no_customer', 'No billing account for this license.');
      const s = await billing.createPortal({ customer: user.stripe_customer, returnURL: `${publicBaseURL}/billing/cancel` });
      return send(res, 200, { url: s.url }, rid);
    }
    if (path === '/v1/license/refresh' && method === 'POST') {
      const user = accountUser(req);
      if (!active(user)) throw new APIError(402, 'subscription_inactive', 'Subscription is not active.');
      return send(res, 200, { license: license(user) }, rid);
    }
    if (path === '/v1/me' && method === 'GET') {
      const user = accountUser(req);
      const plan = planOf(user);
      return send(res, 200, { id: user.id, email: user.email, plan: user.plan, status: user.status, active: active(user),
        entitlements: plan.ent, usage: { month: monthKey(clock()), calls: db.usage(user.id), quota: Number.isFinite(plan.quota) ? plan.quota : null } }, rid);
    }
    if (path === '/v1/keys' && method === 'GET') return send(res, 200, { keys: db.listKeys(accountUser(req).id) }, rid);
    if (path === '/v1/keys' && method === 'POST') {
      const user = accountUser(req);
      if (!active(user)) throw new APIError(402, 'subscription_inactive', 'Subscription is not active.');
      const body = parseJSON(await readRaw(req));
      if (db.listKeys(user.id).filter((k) => !k.revoked).length >= 20) throw new APIError(400, 'too_many_keys', 'At most 20 active keys.');
      try { return send(res, 201, db.createKey(user.id, body.name, Array.isArray(body.scopes) ? body.scopes : KEY_SCOPES), rid); }
      catch (e) { throw new APIError(e.status || 400, e.code || 'bad_request', e.message); }
    }
    if ((m = path.match(/^\/v1\/keys\/([a-f0-9]{12})$/)) && method === 'DELETE') {
      if (!db.revokeKey(accountUser(req).id, m[1])) throw new APIError(404, 'unknown_key', 'No such active key.');
      return send(res, 200, { revoked: true }, rid);
    }
    if (path === '/v1/forecast' && method === 'POST') return engineCall(req, res, rid, 'forecast', 'forecast');
    if (path === '/v1/analytics' && method === 'POST') return engineCall(req, res, rid, 'analytics', 'analytics');
    if (path === '/v1/crypto/forecast' && method === 'POST') return engineCall(req, res, rid, 'crypto', 'crypto_forecast');
    return null;
  }

  return {
    db,
    plans,
    /** Returns true when handled. */
    async handle(req, res) {
      const url = new URL(req.url, 'http://localhost');
      const path = url.pathname.replace(/\/+$/, '') || '/';
      const method = req.method || 'GET';
      const rid = 'req_' + randomBytes(8).toString('hex');
      const started = clock();
      let status;
      try {
        status = await route(req, res, path, method, url, rid);
        if (status === null) return false;
      } catch (e) {
        const api = e instanceof APIError ? e : new APIError(e.status && e.status < 600 ? e.status : 500, e.code || 'internal', e.status ? e.message : 'Internal error.');
        if (!(e instanceof APIError) && !e.status) console.error('[platform]', rid, e);
        status = res.headersSent ? 500 : send(res, api.status, { error: { code: api.code, message: api.message, request_id: rid } }, rid, api.headers);
      }
      log({ t: new Date(clock()).toISOString(), rid, method, path: path.replace(/[a-f0-9]{12}$/, ':id'), status, ms: clock() - started });
      return true;
    },
  };
}
