import { createServer } from 'node:http';
import { loadDotEnv, readConfig, ConfigError } from './config.js';
import { createApp, VERSION } from './app.js';

loadDotEnv();
let config;
try {
  config = readConfig();
} catch (e) {
  if (e instanceof ConfigError) {
    console.error(`Configuration error: ${e.message}\nSee server/.env.example.`);
    process.exit(1);
  }
  throw e;
}
const app = createApp(config);
const server = createServer(app.handler);
server.requestTimeout = 60_000;
server.headersTimeout = 20_000;
for (const sig of ['SIGTERM', 'SIGINT']) {
  process.on(sig, () => {
    console.log(`Received ${sig}; finishing in-flight requests…`);
    server.close(() => { app.platform.db.close(); process.exit(0); });
    setTimeout(() => process.exit(1), 15_000).unref();
  });
}
server.listen(config.port, () => {
  const names = Object.keys(app.providers);
  console.log(`BudgetFlow companion server ${VERSION} on :${config.port} — providers: ${names.length ? names.join(', ') : 'none configured'}`);
  if (!config.publicBaseURL.startsWith('https://')) {
    console.warn('PUBLIC_BASE_URL is not HTTPS. Bank providers require HTTPS redirect URLs outside local testing.');
  }
});
