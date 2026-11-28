// A self-contained fake institution so the app's connect → sync flow can be tried without real credentials.
// Its data is clearly labelled "Demo" and generated deterministically.

function seeded(seed) {
  let s = seed >>> 0;
  return () => { s = (s * 1664525 + 1013904223) >>> 0; return s / 2 ** 32; };
}

export function demoData(today = new Date()) {
  const rand = seeded(42);
  const day = (offset) => new Date(Date.UTC(today.getUTCFullYear(), today.getUTCMonth(), today.getUTCDate() - offset)).toISOString().slice(0, 10);
  const txns = [];
  for (let i = 1; i <= 60; i++) {
    const d = day(i);
    txns.push({ id: `demo-food-${d}`, accountID: 'demo-savings', date: d, amount: (-(150 + Math.floor(rand() * 350))).toFixed(2),
      currency: 'PHP', description: 'DEMO CAFE', merchant: 'Demo Cafe', category: null, pending: false, balanceAfter: null });
    const dom = Number(d.slice(8, 10));
    if (dom === 9 || dom === 24) {
      txns.push({ id: `demo-pay-${d}`, accountID: 'demo-savings', date: d, amount: '21000.00', currency: 'PHP',
        description: 'DEMO PAYROLL', merchant: null, category: null, pending: false, balanceAfter: null });
    }
    txns.push({ id: `demo-int-${d}`, accountID: 'demo-savings', date: d, amount: '4.79', currency: 'PHP',
      description: 'INTEREST EARNED', merchant: null, category: null, pending: false, balanceAfter: null });
    if (i % 7 === 0) {
      txns.push({ id: `demo-card-${d}`, accountID: 'demo-card', date: d, amount: (-(800 + Math.floor(rand() * 1200))).toFixed(2),
        currency: 'PHP', description: 'DEMO SUPERMARKET', merchant: 'Demo Market', category: null, pending: false, balanceAfter: null });
    }
  }
  return {
    accounts: [
      { id: 'demo-savings', name: 'Demo Savings', kind: 'savings', currency: 'PHP', balance: '62500.00', balanceAsOf: today.toISOString(), mask: '4321' },
      { id: 'demo-card', name: 'Demo Credit Card', kind: 'card', currency: 'PHP', balance: '-7450.25', balanceAsOf: today.toISOString(), mask: '8888' },
    ],
    transactions: txns,
  };
}

export function createDemo(publicBaseURL) {
  return {
    id: 'demo',
    name: 'Demo bank (fake data)',
    environment: 'demo',
    countries: ['PH'],
    supportsCards: true,
    async institutions() { return [{ id: 'demo-bank', name: 'Demo Bank', country: 'PH', kinds: ['bank', 'card'] }]; },
    async createLink({ link, callbackURL }) {
      link.institutionName = 'Demo Bank';
      return { authURL: `${publicBaseURL}/v1/demo/authorize?state=${encodeURIComponent(link.id)}&next=${encodeURIComponent(callbackURL)}`, expiresAt: null };
    },
    async completeLink({ link }) { link.status = 'authorized'; },
    async sync({ link }) {
      link.status = 'active';
      return { status: 'active', institutionName: 'Demo Bank', ...demoData(), warnings: ['Demo data — not a real bank.'] };
    },
    async remove() {},
  };
}
