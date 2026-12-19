/**
 * Sellable plans. Prices live in Stripe; this file maps a plan to what it unlocks.
 * - ent: entitlements written into the license token (checked by the app).
 * - quota: API calls per calendar month; rpm: sustained requests per minute per key.
 * Stripe price ids come from env so test and live mode can differ without code changes.
 */
export function plans(env = process.env) {
  return {
    pro_monthly: { name: 'BudgetFlow Pro · monthly', ent: ['pro'], quota: 1_000, rpm: 30, price: env.STRIPE_PRICE_PRO_MONTHLY || null },
    pro_yearly: { name: 'BudgetFlow Pro · yearly', ent: ['pro'], quota: 1_000, rpm: 30, price: env.STRIPE_PRICE_PRO_YEARLY || null },
    api_starter: { name: 'API Starter', ent: ['api'], quota: 10_000, rpm: 60, price: env.STRIPE_PRICE_API_STARTER || null },
    api_scale: { name: 'API Scale', ent: ['pro', 'api'], quota: 200_000, rpm: 300, price: env.STRIPE_PRICE_API_SCALE || null },
    owner: { name: 'Owner', ent: ['pro', 'api', 'owner'], quota: Infinity, rpm: 1_000, price: null },
  };
}
