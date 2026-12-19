import { mkdirSync } from 'node:fs';
import { join } from 'node:path';
import { randomBytes, createHash, timingSafeEqual } from 'node:crypto';

// node:sqlite is built into Node ≥ 22.5. It prints an ExperimentalWarning on Node 22; silence only that one.
const origEmit = process.emitWarning;
process.emitWarning = function (warning, ...args) {
  const text = typeof warning === 'string' ? warning : warning?.message;
  if (text && text.includes('SQLite is an experimental feature')) return;
  return origEmit.call(process, warning, ...args);
};
const { DatabaseSync } = await import('node:sqlite');

const SCHEMA = `
PRAGMA journal_mode = WAL;
PRAGMA foreign_keys = ON;
CREATE TABLE IF NOT EXISTS users (
  id TEXT PRIMARY KEY, email TEXT NOT NULL, plan TEXT NOT NULL, status TEXT NOT NULL,
  stripe_customer TEXT, stripe_subscription TEXT, period_end INTEGER, created_at INTEGER NOT NULL);
CREATE UNIQUE INDEX IF NOT EXISTS users_email ON users(email);
CREATE INDEX IF NOT EXISTS users_sub ON users(stripe_subscription);
CREATE TABLE IF NOT EXISTS api_keys (
  id TEXT PRIMARY KEY, user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE, name TEXT NOT NULL,
  hash TEXT NOT NULL, scopes TEXT NOT NULL, created_at INTEGER NOT NULL, last_used INTEGER, revoked_at INTEGER);
CREATE TABLE IF NOT EXISTS usage (
  user_id TEXT NOT NULL, month TEXT NOT NULL, count INTEGER NOT NULL, PRIMARY KEY (user_id, month));
CREATE TABLE IF NOT EXISTS checkout_sessions (
  id TEXT PRIMARY KEY, user_id TEXT, license TEXT, created_at INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS idempotency (
  key TEXT PRIMARY KEY, status INTEGER NOT NULL, body TEXT NOT NULL, created_at INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS webhook_events (id TEXT PRIMARY KEY, created_at INTEGER NOT NULL);
`;

export const KEY_SCOPES = ['forecast', 'analytics', 'crypto'];
const sha256 = (s) => createHash('sha256').update(s).digest('hex');
const now = () => Math.floor(Date.now() / 1000);
export const monthKey = (t = Date.now()) => new Date(t).toISOString().slice(0, 7);

/** Multi-tenant platform store: users, hashed API keys, monthly usage, checkout hand-off and idempotency. */
export class PlatformDB {
  constructor(dataDir) {
    const file = dataDir === ':memory:' ? ':memory:' : (mkdirSync(dataDir, { recursive: true }), join(dataDir, 'platform.sqlite'));
    this.db = new DatabaseSync(file);
    this.db.exec(SCHEMA);
  }

  close() { this.db.close(); }

  // ---------------------------------------------------------------- users
  userByID(id) { return this.db.prepare('SELECT * FROM users WHERE id = ?').get(id) || null; }
  userByEmail(email) { return this.db.prepare('SELECT * FROM users WHERE email = ?').get(String(email).toLowerCase()) || null; }
  userBySubscription(sub) { return this.db.prepare('SELECT * FROM users WHERE stripe_subscription = ?').get(sub) || null; }

  upsertUser({ email, plan, status = 'active', customer = null, subscription = null, periodEnd = null }) {
    const e = String(email).toLowerCase();
    const existing = this.userByEmail(e);
    if (existing) {
      this.db.prepare(`UPDATE users SET plan = ?, status = ?, stripe_customer = COALESCE(?, stripe_customer),
        stripe_subscription = COALESCE(?, stripe_subscription), period_end = COALESCE(?, period_end) WHERE id = ?`)
        .run(plan, status, customer, subscription, periodEnd, existing.id);
      return this.userByID(existing.id);
    }
    const id = 'usr_' + randomBytes(10).toString('hex');
    this.db.prepare('INSERT INTO users (id, email, plan, status, stripe_customer, stripe_subscription, period_end, created_at) VALUES (?,?,?,?,?,?,?,?)')
      .run(id, e, plan, status, customer, subscription, periodEnd, now());
    return this.userByID(id);
  }

  setUserStatus(id, status, periodEnd = null) {
    this.db.prepare('UPDATE users SET status = ?, period_end = COALESCE(?, period_end) WHERE id = ?').run(status, periodEnd, id);
  }

  // ---------------------------------------------------------------- API keys
  /** Returns the full key once; only its hash is stored. Format: bf_live_<id>_<secret>. */
  createKey(userID, name, scopes) {
    const bad = scopes.filter((s) => !KEY_SCOPES.includes(s));
    if (bad.length || !scopes.length) throw Object.assign(new Error(`Scopes must be some of ${KEY_SCOPES.join(', ')}.`), { status: 400, code: 'bad_scopes' });
    const id = randomBytes(6).toString('hex');
    const secret = randomBytes(24).toString('base64url');
    this.db.prepare('INSERT INTO api_keys (id, user_id, name, hash, scopes, created_at) VALUES (?,?,?,?,?,?)')
      .run(id, userID, String(name || 'API key').slice(0, 60), sha256(secret), scopes.join(','), now());
    return { key: `bf_live_${id}_${secret}`, ...this.publicKey(this.db.prepare('SELECT * FROM api_keys WHERE id = ?').get(id)) };
  }

  publicKey(k) {
    return { id: k.id, name: k.name, scopes: k.scopes.split(','), prefix: `bf_live_${k.id}_…`, created_at: k.created_at, last_used: k.last_used, revoked: !!k.revoked_at };
  }

  listKeys(userID) { return this.db.prepare('SELECT * FROM api_keys WHERE user_id = ? ORDER BY created_at').all(userID).map((k) => this.publicKey(k)); }

  revokeKey(userID, id) {
    return this.db.prepare('UPDATE api_keys SET revoked_at = ? WHERE id = ? AND user_id = ? AND revoked_at IS NULL').run(now(), id, userID).changes > 0;
  }

  /** Resolves a presented key to {key, user}, or null. Constant-time hash comparison. */
  authenticateKey(presented) {
    const m = /^bf_live_([a-f0-9]{12})_([A-Za-z0-9_-]{20,})$/.exec(presented || '');
    if (!m) return null;
    const k = this.db.prepare('SELECT * FROM api_keys WHERE id = ?').get(m[1]);
    if (!k || k.revoked_at) return null;
    const a = Buffer.from(sha256(m[2]), 'hex'), b = Buffer.from(k.hash, 'hex');
    if (a.length !== b.length || !timingSafeEqual(a, b)) return null;
    this.db.prepare('UPDATE api_keys SET last_used = ? WHERE id = ?').run(now(), k.id);
    return { key: this.publicKey(k), user: this.userByID(k.user_id) };
  }

  // ---------------------------------------------------------------- usage
  usage(userID, month = monthKey()) {
    return this.db.prepare('SELECT count FROM usage WHERE user_id = ? AND month = ?').get(userID, month)?.count || 0;
  }

  incrementUsage(userID, month = monthKey()) {
    this.db.prepare('INSERT INTO usage (user_id, month, count) VALUES (?,?,1) ON CONFLICT(user_id, month) DO UPDATE SET count = count + 1').run(userID, month);
  }

  // ---------------------------------------------------------------- checkout hand-off
  saveCheckout(sessionID, userID, license) {
    this.db.prepare('INSERT OR REPLACE INTO checkout_sessions (id, user_id, license, created_at) VALUES (?,?,?,?)').run(sessionID, userID, license, now());
  }

  /** License pickup by checkout session id (an unguessable Stripe id) within 24 h of payment. */
  takeCheckout(sessionID) {
    const row = this.db.prepare('SELECT * FROM checkout_sessions WHERE id = ?').get(sessionID);
    if (!row || now() - row.created_at > 86_400) return null;
    return row;
  }

  // ---------------------------------------------------------------- idempotency & webhook de-dup
  idempotent(key) { return this.db.prepare('SELECT * FROM idempotency WHERE key = ? AND created_at > ?').get(key, now() - 86_400) || null; }
  saveIdempotent(key, status, body) {
    this.db.prepare('INSERT OR REPLACE INTO idempotency (key, status, body, created_at) VALUES (?,?,?,?)').run(key, status, body, now());
  }

  /** true the first time an event id is seen. */
  firstSeen(eventID) {
    return this.db.prepare('INSERT OR IGNORE INTO webhook_events (id, created_at) VALUES (?, ?)').run(eventID, now()).changes > 0;
  }
}
