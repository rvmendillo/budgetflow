import { createHmac, timingSafeEqual } from 'node:crypto';

/** Minimal Stripe client over fetch (form-encoded, no SDK). */
export function createStripe(secretKey, { fetchImpl = fetch, base = 'https://api.stripe.com' } = {}) {
  async function call(method, path, params) {
    const body = params ? new URLSearchParams(flatten(params)).toString() : undefined;
    const res = await fetchImpl(`${base}${path}`, {
      method,
      headers: { Authorization: `Bearer ${secretKey}`, 'Content-Type': 'application/x-www-form-urlencoded', 'Stripe-Version': '2024-06-20' },
      body,
    });
    const json = await res.json().catch(() => ({}));
    if (!res.ok) throw Object.assign(new Error(`Stripe: ${json?.error?.message || res.status}`), { status: 502, code: 'billing_provider' });
    return json;
  }
  return {
    createCheckout: ({ price, email, successURL, cancelURL, plan }) => call('POST', '/v1/checkout/sessions', {
      mode: 'subscription', 'line_items[0][price]': price, 'line_items[0][quantity]': 1,
      customer_email: email, success_url: successURL, cancel_url: cancelURL,
      'metadata[plan]': plan, 'subscription_data[metadata][plan]': plan, allow_promotion_codes: 'true',
    }),
    createPortal: ({ customer, returnURL }) => call('POST', '/v1/billing_portal/sessions', { customer, return_url: returnURL }),
    getSubscription: (id) => call('GET', `/v1/subscriptions/${encodeURIComponent(id)}`),
  };
}

function flatten(obj) {
  return Object.fromEntries(Object.entries(obj).filter(([, v]) => v !== undefined && v !== null).map(([k, v]) => [k, String(v)]));
}

/**
 * Verifies a Stripe-Signature header (t=…,v1=…) against the raw body.
 * Returns the parsed event or throws { status: 400 }.
 */
export function verifyWebhook(rawBody, header, secret, { toleranceSeconds = 300, now = Math.floor(Date.now() / 1000) } = {}) {
  const parts = Object.fromEntries(String(header || '').split(',').map((p) => p.split('=')).filter((p) => p.length === 2).map(([k, v]) => [k.trim(), v.trim()]));
  const sigs = String(header || '').split(',').filter((p) => p.trim().startsWith('v1=')).map((p) => p.trim().slice(3));
  const t = Number(parts.t);
  const fail = (m) => { throw Object.assign(new Error(m), { status: 400, code: 'bad_signature' }); };
  if (!t || !sigs.length) fail('Missing Stripe signature.');
  if (Math.abs(now - t) > toleranceSeconds) fail('Stale Stripe signature.');
  const expected = createHmac('sha256', secret).update(`${t}.${rawBody}`).digest();
  const ok = sigs.some((s) => {
    const b = Buffer.from(s, 'hex');
    return b.length === expected.length && timingSafeEqual(b, expected);
  });
  if (!ok) fail('Invalid Stripe signature.');
  return JSON.parse(rawBody);
}

export function signWebhook(rawBody, secret, t = Math.floor(Date.now() / 1000)) {
  return `t=${t},v1=${createHmac('sha256', secret).update(`${t}.${rawBody}`).digest('hex')}`;
}
