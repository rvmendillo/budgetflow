// Generates an Ed25519 license signing key. Put LICENSE_SIGNING_KEY in the server's environment (never in git)
// and paste the public key into App/Sources/Support/LicenseKeys.swift.
import { generateSigningKey } from '../src/platform/license.js';
const k = generateSigningKey();
console.log(`LICENSE_SIGNING_KEY=${k.env}`);
console.log(`LICENSE_KEY_ID=k1`);
console.log(`\nPublic key (raw Ed25519, base64) for the app:\n${k.publicRaw}`);
