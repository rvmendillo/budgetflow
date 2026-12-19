import { createPrivateKey, createPublicKey, sign, verify, generateKeyPairSync } from 'node:crypto';

/**
 * License tokens: base64url(JSON payload) + "." + base64url(Ed25519 signature over the payload bytes).
 * Payload: { v, sub, email, plan, ent, iat, exp, kid }. The app embeds the public key(s) and verifies offline.
 */
export const LICENSE_TTL_SECONDS = 35 * 86_400;

const b64u = (buf) => Buffer.from(buf).toString('base64url');

export function loadSigningKey(env = process.env) {
  if (!env.LICENSE_SIGNING_KEY) return null;
  const pem = Buffer.from(env.LICENSE_SIGNING_KEY, 'base64').toString('utf8');
  const privateKey = createPrivateKey(pem);
  if (privateKey.asymmetricKeyType !== 'ed25519') throw new Error('LICENSE_SIGNING_KEY must be an Ed25519 private key (PKCS#8 PEM, base64).');
  return { privateKey, publicKey: createPublicKey(privateKey), kid: env.LICENSE_KEY_ID || 'k1' };
}

/** Raw 32-byte public key, base64 — the value to paste into the app (LicenseKeys.swift). */
export function rawPublicKey(publicKey) {
  const der = publicKey.export({ format: 'der', type: 'spki' });
  return der.subarray(der.length - 32).toString('base64');
}

export function generateSigningKey() {
  const { privateKey, publicKey } = generateKeyPairSync('ed25519');
  return {
    env: Buffer.from(privateKey.export({ format: 'pem', type: 'pkcs8' })).toString('base64'),
    publicRaw: rawPublicKey(publicKey),
  };
}

export function issueLicense(key, { user, plan, ent, ttl = LICENSE_TTL_SECONDS, now = Math.floor(Date.now() / 1000) }) {
  const expiry = user.period_end ? Math.min(now + ttl, user.period_end + 3 * 86_400) : now + ttl;
  const payload = { v: 1, sub: user.id, email: user.email, plan, ent, iat: now, exp: Math.max(now + 3600, expiry), kid: key.kid };
  const bytes = Buffer.from(JSON.stringify(payload), 'utf8');
  return `${b64u(bytes)}.${b64u(sign(null, bytes, key.privateKey))}`;
}

/** Returns the payload when the signature is valid (expiry is the caller's decision), else null. */
export function verifyLicense(key, token) {
  const parts = String(token || '').split('.');
  if (parts.length !== 2) return null;
  try {
    const bytes = Buffer.from(parts[0], 'base64url');
    if (!verify(null, bytes, key.publicKey, Buffer.from(parts[1], 'base64url'))) return null;
    const payload = JSON.parse(bytes.toString('utf8'));
    return payload.kid === key.kid ? payload : null;
  } catch { return null; }
}
