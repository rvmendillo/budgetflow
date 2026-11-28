import { mkdirSync, readFileSync, writeFileSync, renameSync, existsSync, chmodSync } from 'node:fs';
import { join } from 'node:path';
import { createCipheriv, createDecipheriv, randomBytes } from 'node:crypto';

/**
 * Small JSON store for bank links. Provider tokens/ids ("secrets") are encrypted with AES-256-GCM;
 * the file is written atomically with 0600 permissions.
 */
export class LinkStore {
  constructor(dataDir, key) {
    this.dir = dataDir;
    this.key = key;
    mkdirSync(dataDir, { recursive: true });
    this.path = join(dataDir, 'links.json');
    this.data = { links: {}, meta: {} };
    if (existsSync(this.path)) this.data = JSON.parse(readFileSync(this.path, 'utf8'));
    this.data.links ||= {};
    this.data.meta ||= {};
  }

  encrypt(obj) {
    const iv = randomBytes(12);
    const cipher = createCipheriv('aes-256-gcm', this.key, iv);
    const body = Buffer.concat([cipher.update(JSON.stringify(obj), 'utf8'), cipher.final()]);
    return { iv: iv.toString('base64'), tag: cipher.getAuthTag().toString('base64'), body: body.toString('base64') };
  }

  decrypt(box) {
    if (!box) return {};
    const decipher = createDecipheriv('aes-256-gcm', this.key, Buffer.from(box.iv, 'base64'));
    decipher.setAuthTag(Buffer.from(box.tag, 'base64'));
    const out = Buffer.concat([decipher.update(Buffer.from(box.body, 'base64')), decipher.final()]);
    return JSON.parse(out.toString('utf8'));
  }

  persist() {
    const tmp = this.path + '.tmp';
    writeFileSync(tmp, JSON.stringify(this.data, null, 1), { mode: 0o600 });
    renameSync(tmp, this.path);
    try { chmodSync(this.path, 0o600); } catch { /* best effort on non-POSIX */ }
  }

  /** Returns a link with its decrypted `secret` object. */
  get(id) {
    const raw = this.data.links[id];
    if (!raw) return null;
    return { ...raw, secret: this.decrypt(raw.secret) };
  }

  put(link) {
    const { secret, ...rest } = link;
    this.data.links[link.id] = { ...rest, secret: this.encrypt(secret || {}), updatedAt: new Date().toISOString() };
    this.persist();
  }

  delete(id) {
    delete this.data.links[id];
    this.persist();
  }

  list() {
    return Object.keys(this.data.links).map((id) => this.get(id));
  }

  getMeta(key) {
    const box = this.data.meta[key];
    return box ? this.decrypt(box) : null;
  }

  setMeta(key, value) {
    this.data.meta[key] = this.encrypt(value);
    this.persist();
  }
}
