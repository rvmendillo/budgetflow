/** In-memory token bucket per key: `rpm` sustained, bursts up to `rpm / 4` (min 5). */
export class RateLimiter {
  constructor(clock = () => Date.now()) { this.buckets = new Map(); this.clock = clock; }

  /** Returns { ok, retryAfter } and spends one token when ok. */
  take(id, rpm) {
    const t = this.clock();
    const capacity = Math.max(5, Math.ceil(rpm / 4));
    const rate = rpm / 60_000;
    const b = this.buckets.get(id) || { tokens: capacity, at: t };
    b.tokens = Math.min(capacity, b.tokens + (t - b.at) * rate);
    b.at = t;
    this.buckets.set(id, b);
    if (b.tokens >= 1) { b.tokens -= 1; return { ok: true, retryAfter: 0 }; }
    return { ok: false, retryAfter: Math.ceil((1 - b.tokens) / rate / 1000) };
  }
}
