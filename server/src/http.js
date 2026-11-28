/** Error thrown for upstream provider failures; `status` is what the app sees. */
export class ProviderError extends Error {
  constructor(message, { status = 502, upstreamStatus = null, code = 'provider_error' } = {}) {
    super(message);
    this.status = status;
    this.upstreamStatus = upstreamStatus;
    this.code = code;
  }
}

/**
 * fetch with timeout, JSON handling and errors that never echo credentials.
 * Returns the parsed JSON body (or null for empty bodies).
 */
export async function requestJSON(url, { method = 'GET', headers = {}, body, form, timeoutMs = 30_000, provider = 'provider' } = {}) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  const h = { Accept: 'application/json', ...headers };
  let payload;
  if (form) {
    h['Content-Type'] = 'application/x-www-form-urlencoded';
    payload = new URLSearchParams(form).toString();
  } else if (body !== undefined) {
    h['Content-Type'] = 'application/json';
    payload = typeof body === 'string' ? body : JSON.stringify(body);
  }
  let res;
  try {
    res = await fetch(url, { method, headers: h, body: payload, signal: controller.signal });
  } catch (e) {
    throw new ProviderError(`${provider} is unreachable (${e.name === 'AbortError' ? 'timeout' : e.code || e.name}).`, { status: 504, code: 'unreachable' });
  } finally {
    clearTimeout(timer);
  }
  const text = await res.text();
  let json = null;
  if (text) {
    try { json = JSON.parse(text); } catch { json = null; }
  }
  if (!res.ok) {
    const detail = json?.error?.message || json?.message || json?.error_description || json?.error?.class || (typeof json?.error === 'string' ? json.error : '') || '';
    throw new ProviderError(`${provider} returned HTTP ${res.status}${detail ? `: ${String(detail).slice(0, 200)}` : ''}`, {
      status: res.status === 401 || res.status === 403 ? 502 : (res.status === 404 ? 404 : 502),
      upstreamStatus: res.status,
      code: res.status === 401 || res.status === 403 ? 'provider_auth' : 'provider_http',
    });
  }
  if (text && json === null) throw new ProviderError(`${provider} returned a non-JSON response.`);
  return json;
}

/** Formats a number or decimal string as a plain decimal string with up to `places` decimals. */
export function decimalString(value, places = 2) {
  if (value === null || value === undefined || value === '') return null;
  if (typeof value === 'string') {
    const s = value.trim();
    if (!/^[-+]?\d+(\.\d+)?$/.test(s)) return null;
    return s.startsWith('+') ? s.slice(1) : s;
  }
  if (!Number.isFinite(value)) return null;
  return Number(value.toFixed(places)).toString();
}

/** Converts minor units (as integer string or number) to a decimal string. */
export function fromMinorUnits(num, places = 2) {
  if (num === null || num === undefined || num === '') return null;
  const s = String(num).trim();
  if (!/^-?\d+$/.test(s)) return null;
  const negative = s.startsWith('-');
  const digits = (negative ? s.slice(1) : s).padStart(places + 1, '0');
  const whole = digits.slice(0, digits.length - places).replace(/^0+(?=\d)/, '');
  const frac = places > 0 ? '.' + digits.slice(digits.length - places) : '';
  return (negative ? '-' : '') + whole + frac;
}

export function negate(decimal) {
  if (decimal === null) return null;
  if (decimal.startsWith('-')) return decimal.slice(1);
  return /^0+(\.0+)?$/.test(decimal) ? decimal : '-' + decimal;
}

export function abs(decimal) {
  return decimal && decimal.startsWith('-') ? decimal.slice(1) : decimal;
}
