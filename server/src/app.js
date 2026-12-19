import { randomBytes, timingSafeEqual, createHash } from 'node:crypto';
import { LinkStore } from './store.js';
import { ProviderError } from './http.js';
import { createBrankas } from './providers/brankas.js';
import { createFinverse } from './providers/finverse.js';
import { createSaltEdge } from './providers/saltedge.js';
import { createDemo } from './providers/demo.js';
import { createPlatform } from './platform/routes.js';

export const VERSION = '2.0.0';
const MAX_BODY = 1_000_000;

function sendJSON(res, status, obj) {
  const body = JSON.stringify(obj);
  res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store', 'Content-Length': Buffer.byteLength(body) });
  res.end(body);
}

function sendHTML(res, status, html) {
  res.writeHead(status, { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store', 'Content-Security-Policy': "default-src 'none'; style-src 'unsafe-inline'" });
  res.end(html);
}

function redirect(res, location) {
  res.writeHead(302, { Location: location, 'Cache-Control': 'no-store' });
  res.end();
}

async function readBody(req) {
  const chunks = [];
  let size = 0;
  for await (const chunk of req) {
    size += chunk.length;
    if (size > MAX_BODY) throw new ProviderError('Request body too large.', { status: 413, code: 'too_large' });
    chunks.push(chunk);
  }
  const raw = Buffer.concat(chunks).toString('utf8');
  const type = req.headers['content-type'] || '';
  if (!raw) return {};
  if (type.includes('application/x-www-form-urlencoded')) return Object.fromEntries(new URLSearchParams(raw));
  try { return JSON.parse(raw); } catch { throw new ProviderError('Body must be JSON.', { status: 400, code: 'bad_json' }); }
}

function authorized(req, token) {
  const header = req.headers.authorization || '';
  const m = header.match(/^Bearer (.+)$/);
  if (!m) return false;
  const a = createHash('sha256').update(m[1]).digest();
  const b = createHash('sha256').update(token).digest();
  return timingSafeEqual(a, b);
}

function escapeHTML(s) {
  return String(s).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
}

/** Validates the app's return address: only the BudgetFlow URL scheme is accepted (no open redirects). */
export function isAllowedAppRedirect(u) {
  return typeof u === 'string' && /^budgetflow:\/\/[a-z0-9/_-]*(\?.*)?$/i.test(u) && u.length < 300;
}

export function createApp(config, { providers: injected, platform: platformOptions = {} } = {}) {
  const store = new LinkStore(config.dataDir, config.encryptionKey);
  const platform = createPlatform({ dataDir: config.dataDir, adminToken: config.token, publicBaseURL: config.publicBaseURL,
    log: process.env.LOG_REQUESTS === '0' ? () => {} : undefined, ...platformOptions });
  if (!store.getMeta('install')) store.setMeta('install', { id: randomBytes(8).toString('hex') });
  const providers = injected || {};
  if (!injected) {
    if (config.demo) providers.demo = createDemo(config.publicBaseURL);
    if (config.brankas) providers.brankas = createBrankas(config.brankas);
    if (config.finverse) providers.finverse = createFinverse(config.finverse);
    if (config.saltedge) providers.saltedge = createSaltEdge(config.saltedge, store);
  }
  const callbackURL = (provider, linkID) => `${config.publicBaseURL}/v1/callback/${provider}?state=${encodeURIComponent(linkID)}`;

  function publicLink(link) {
    return { linkID: link.id, provider: link.provider, institutionName: link.institutionName || null, status: link.status, error: link.error || null };
  }

  async function handle(req, res) {
    const url = new URL(req.url, 'http://localhost');
    const path = url.pathname.replace(/\/+$/, '') || '/';
    const method = req.method || 'GET';

    // Browser-facing routes (no bearer token; protected by single-use link state).
    let m;
    if ((m = path.match(/^\/v1\/callback\/([a-z]+)$/)) && (method === 'GET' || method === 'POST')) {
      const body = method === 'POST' ? await readBody(req) : {};
      const params = { ...Object.fromEntries(url.searchParams), ...body };
      const linkID = params.state;
      const link = linkID ? store.get(linkID) : null;
      if (!link || link.provider !== m[1]) return sendHTML(res, 400, page('Link not found', 'This connection request is unknown or expired. Start again from BudgetFlow.'));
      if (link.status !== 'pending') return redirect(res, appReturn(link, 'ok'));
      try {
        await providers[link.provider].completeLink({ link, params });
        link.error = null;
        store.put(link);
        return redirect(res, appReturn(link, 'ok'));
      } catch (e) {
        link.status = 'error';
        link.error = e.message;
        store.put(link);
        return redirect(res, appReturn(link, 'error', e.message));
      }
    }
    if (path === '/v1/demo/authorize' && method === 'GET' && providers.demo) {
      const state = url.searchParams.get('state') || '';
      const next = url.searchParams.get('next') || '';
      if (!next.startsWith(`${config.publicBaseURL}/v1/callback/demo`)) return sendHTML(res, 400, page('Invalid request', 'Unknown return address.'));
      return sendHTML(res, 200, page('Demo Bank', `<p>This is a fake bank for trying BudgetFlow's connection flow. No real data is used.</p>
        <p><a href="${escapeHTML(next)}" style="display:inline-block;padding:12px 20px;background:#0F9D8A;color:#fff;border-radius:10px;text-decoration:none">Allow access (demo ${escapeHTML(state.slice(0, 8))})</a></p>`, true));
    }
    if (path === '/' && method === 'GET') return sendJSON(res, 200, { name: 'BudgetFlow companion server', version: VERSION });

    // Widget feed: read-only, keyed URL so widget apps (SuperWidget API, Scriptable, Pythonista…) can fetch it
    // while the iPhone app is closed. The key only reads the dashboard the app last pushed; it can't touch links.
    if ((m = path.match(/^\/widget\/([a-f0-9]{32})(?:\/(dashboard|elements|value)(?:\/(.+))?)?$/)) && method === 'GET') {
      const key = store.getMeta('widgetKey');
      const given = Buffer.from(m[1]);
      if (!key || given.length !== key.length || !timingSafeEqual(given, Buffer.from(key))) return sendJSON(res, 404, { error: 'not_found' });
      const feed = store.getMeta('widget');
      if (!feed) return sendJSON(res, 503, { error: 'no_data', message: 'Open BudgetFlow once to publish the dashboard.' });
      const elements = Array.isArray(feed.elements) ? feed.elements : [];
      const find = (k) => { const d = k.toLowerCase(); return elements.find((e) => e.id === k || String(e.title).toLowerCase() === d); };
      const kind = m[2] || 'dashboard';
      const parts = (m[3] || '').split('/').filter(Boolean).map((p) => decodeURIComponent(p));
      let node; let keys;
      if (kind === 'dashboard') { node = feed; keys = parts; }
      else if (kind === 'elements' && parts.length === 0) return sendJSON(res, 200, elements.map((e) => ({ id: e.id, title: e.title, text: e.text })));
      else {
        const e = find(parts[0]);
        if (!e) return sendJSON(res, 404, { error: 'no_element' });
        node = kind === 'elements' ? e : { title: e.title, text: e.text, short: e.short, value: e.value ?? null, change: e.change ?? null,
          changeText: e.changeText ?? null, caption: e.caption ?? null, updated: feed.updated };
        keys = parts.slice(1);
      }
      // Trailing keys drill in: /value/Net worth/text → plain "₱467,307" (no JSON parsing needed).
      for (const k of keys) {
        if (Array.isArray(node)) {
          const i = Number(k);
          node = Number.isInteger(i) ? node[i] : node.find((p) => p && String(p.label).toLowerCase() === k.toLowerCase());
        } else if (node && typeof node === 'object' && Object.hasOwn(node, k)) node = node[k];
        else node = undefined;
        if (node === undefined) return sendJSON(res, 404, { error: 'no_key', message: `No key ${k}` });
      }
      if (node === null || typeof node !== 'object') {
        const text = node === null ? '' : String(node);
        res.writeHead(200, { 'Content-Type': 'text/plain; charset=utf-8', 'Cache-Control': 'no-store', 'Content-Length': Buffer.byteLength(text) });
        return res.end(text);
      }
      return sendJSON(res, 200, node);
    }

    // App API.
    if (!path.startsWith('/v1/')) return sendJSON(res, 404, { error: 'not_found' });
    if (!authorized(req, config.token)) return sendJSON(res, 401, { error: 'unauthorized', message: 'Missing or wrong server token.' });

    if (path === '/v1/health' && method === 'GET') {
      return sendJSON(res, 200, {
        ok: true, version: VERSION,
        providers: Object.values(providers).map((p) => ({ id: p.id, name: p.name, environment: p.environment, countries: p.countries, supportsCards: p.supportsCards })),
      });
    }
    if ((m = path.match(/^\/v1\/providers\/([a-z]+)\/institutions$/)) && method === 'GET') {
      const p = providers[m[1]];
      if (!p) return sendJSON(res, 404, { error: 'unknown_provider' });
      return sendJSON(res, 200, await p.institutions());
    }
    if (path === '/v1/widget' && method === 'PUT') {
      const body = await readBody(req);
      if (!body || !Array.isArray(body.elements)) return sendJSON(res, 400, { error: 'bad_feed', message: 'Expected {elements: [...]}.' });
      store.setMeta('widget', body);
      let key = store.getMeta('widgetKey');
      if (!key) { key = randomBytes(16).toString('hex'); store.setMeta('widgetKey', key); }
      return sendJSON(res, 200, { ok: true, path: `/widget/${key}`, url: `${config.publicBaseURL}/widget/${key}` });
    }
    if (path === '/v1/widget/rotate' && method === 'POST') {
      const key = randomBytes(16).toString('hex');
      store.setMeta('widgetKey', key);
      return sendJSON(res, 200, { ok: true, path: `/widget/${key}`, url: `${config.publicBaseURL}/widget/${key}` });
    }
    if (path === '/v1/widget' && method === 'DELETE') {
      store.setMeta('widget', null);
      store.setMeta('widgetKey', null);
      return sendJSON(res, 200, { ok: true });
    }
    if (path === '/v1/links' && method === 'GET') {
      return sendJSON(res, 200, store.list().map(publicLink));
    }
    if (path === '/v1/links' && method === 'POST') {
      const body = await readBody(req);
      const p = providers[body.provider];
      if (!p) return sendJSON(res, 400, { error: 'unknown_provider', message: `Provider ${body.provider} is not configured on this server.` });
      if (!isAllowedAppRedirect(body.appRedirect)) return sendJSON(res, 400, { error: 'bad_redirect', message: 'appRedirect must use the budgetflow:// scheme.' });
      if (body.fromDate && !/^\d{4}-\d{2}-\d{2}$/.test(body.fromDate)) return sendJSON(res, 400, { error: 'bad_date' });
      const link = { id: 'lnk_' + randomBytes(12).toString('hex'), provider: p.id, status: 'pending', institutionName: null,
        createdAt: new Date().toISOString(), appRedirect: body.appRedirect, secret: {} };
      const created = await p.createLink({ link, institutionID: body.institutionID || null, callbackURL: callbackURL(p.id, link.id), fromDate: body.fromDate || null });
      store.put(link);
      return sendJSON(res, 201, { linkID: link.id, authURL: created.authURL, expiresAt: created.expiresAt || null });
    }
    if ((m = path.match(/^\/v1\/links\/(lnk_[a-f0-9]+)(\/sync|\/refresh)?$/))) {
      const link = store.get(m[1]);
      if (!link) return sendJSON(res, 404, { error: 'unknown_link' });
      const p = providers[link.provider];
      if (!p) return sendJSON(res, 409, { error: 'provider_disabled', message: `Provider ${link.provider} is no longer configured.` });
      if (!m[2] && method === 'GET') return sendJSON(res, 200, publicLink(link));
      if (!m[2] && method === 'DELETE') {
        try { await p.remove({ link }); } catch { /* still forget it locally */ }
        store.delete(link.id);
        return sendJSON(res, 200, { ok: true });
      }
      if (m[2] === '/sync' && method === 'POST') {
        if (link.status === 'pending') return sendJSON(res, 409, { error: 'not_authorized', message: 'Finish the bank login first.' });
        try {
          const result = await p.sync({ link });
          link.error = null;
          store.put(link);
          return sendJSON(res, 200, { linkID: link.id, status: result.status, institutionName: result.institutionName || link.institutionName,
            accounts: result.accounts, transactions: result.transactions, syncedAt: new Date().toISOString(), warnings: result.warnings || [] });
        } catch (e) {
          link.error = e.message;
          store.put(link);
          throw e;
        }
      }
      if (m[2] === '/refresh' && method === 'POST') {
        if (!p.refresh) return sendJSON(res, 400, { error: 'unsupported' });
        const body = await readBody(req);
        if (body.appRedirect && isAllowedAppRedirect(body.appRedirect)) link.appRedirect = body.appRedirect;
        const r = await p.refresh({ link, callbackURL: callbackURL(p.id, link.id) });
        link.status = r.authURL ? 'pending' : link.status;
        store.put(link);
        return sendJSON(res, 200, { linkID: link.id, authURL: r.authURL, expiresAt: r.expiresAt || null });
      }
    }
    return sendJSON(res, 404, { error: 'not_found' });
  }

  function appReturn(link, status, message) {
    const u = new URL(link.appRedirect || 'budgetflow://bank-callback');
    u.searchParams.set('link', link.id);
    u.searchParams.set('status', status);
    if (message) u.searchParams.set('message', message.slice(0, 200));
    return u.toString();
  }

  function page(title, body, raw = false) {
    return `<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>${escapeHTML(title)}</title></head><body style="font-family:-apple-system,system-ui,sans-serif;max-width:520px;margin:48px auto;padding:0 20px;color:#10233F">
<h1 style="font-size:24px">${escapeHTML(title)}</h1>${raw ? body : `<p>${escapeHTML(body)}</p>`}</body></html>`;
  }

  return {
    store,
    providers,
    platform,
    async handler(req, res) {
      try {
        if (await platform.handle(req, res)) return;
        await handle(req, res);
      } catch (e) {
        const status = e instanceof ProviderError ? e.status : 500;
        const message = e instanceof ProviderError ? e.message : 'Internal error.';
        if (!(e instanceof ProviderError)) console.error('[budgetflow]', e);
        if (!res.headersSent) sendJSON(res, status, { error: e.code || 'internal', message });
      }
    },
  };
}
