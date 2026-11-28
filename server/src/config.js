import { readFileSync, existsSync } from 'node:fs';

/** Reads a dotenv-style file into process.env without overriding existing variables. */
export function loadDotEnv(path = '.env') {
  if (!existsSync(path)) return;
  for (const line of readFileSync(path, 'utf8').split(/\r?\n/)) {
    const m = line.match(/^\s*([A-Z0-9_]+)\s*=\s*(.*)\s*$/);
    if (!m || line.trim().startsWith('#')) continue;
    let value = m[2];
    if ((value.startsWith('"') && value.endsWith('"')) || (value.startsWith("'") && value.endsWith("'"))) value = value.slice(1, -1);
    if (process.env[m[1]] === undefined) process.env[m[1]] = value;
  }
}

export class ConfigError extends Error {}

export function readConfig(env = process.env) {
  const token = env.BUDGETFLOW_TOKEN || '';
  if (token.length < 24) throw new ConfigError('BUDGETFLOW_TOKEN must be set to a random string of at least 24 characters.');
  const keyB64 = env.BUDGETFLOW_ENCRYPTION_KEY || '';
  const key = Buffer.from(keyB64, 'base64');
  if (key.length !== 32) throw new ConfigError('BUDGETFLOW_ENCRYPTION_KEY must be 32 random bytes encoded as base64.');
  const publicBaseURL = (env.PUBLIC_BASE_URL || '').replace(/\/+$/, '');
  if (!/^https?:\/\//.test(publicBaseURL)) throw new ConfigError('PUBLIC_BASE_URL must be the http(s) address of this server.');
  return {
    token,
    encryptionKey: key,
    publicBaseURL,
    port: Number(env.PORT || 8787),
    dataDir: env.DATA_DIR || './data',
    demo: env.DEMO_PROVIDER === '1',
    brankas: env.BRANKAS_API_KEY ? {
      apiKey: env.BRANKAS_API_KEY,
      baseURL: (env.BRANKAS_BASE_URL || 'https://statement.sandbox.bnk.to').replace(/\/+$/, ''),
      country: env.BRANKAS_COUNTRY || 'PH',
    } : null,
    finverse: env.FINVERSE_CLIENT_ID && env.FINVERSE_CLIENT_SECRET ? {
      clientID: env.FINVERSE_CLIENT_ID,
      clientSecret: env.FINVERSE_CLIENT_SECRET,
      baseURL: (env.FINVERSE_BASE_URL || 'https://api.prod.finverse.net').replace(/\/+$/, ''),
      countries: (env.FINVERSE_COUNTRIES || '').split(',').map((s) => s.trim()).filter(Boolean),
      flipSign: env.FINVERSE_FLIP_SIGN === '1',
    } : null,
    saltedge: env.SALTEDGE_APP_ID && env.SALTEDGE_SECRET ? {
      appID: env.SALTEDGE_APP_ID,
      secret: env.SALTEDGE_SECRET,
      baseURL: (env.SALTEDGE_BASE_URL || 'https://www.saltedge.com/api/v6').replace(/\/+$/, ''),
      privateKeyPEM: env.SALTEDGE_PRIVATE_KEY_PATH ? readFileSync(env.SALTEDGE_PRIVATE_KEY_PATH, 'utf8') : (env.SALTEDGE_PRIVATE_KEY_PEM || null),
      country: env.SALTEDGE_COUNTRY || '',
    } : null,
  };
}
