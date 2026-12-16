// JChat 3.0 load test — shared helpers. LOCAL ONLY.
//
// The guard below runs when the script is LOADED (k6's init stage): if API_URL is not localhost / 127.0.0.1 / [::1] k6 stops with an
// error before a single request is made. The tokens are minted here with the LOCAL stack's JWT secret (never a cloud project's).
import { hmac } from 'k6/crypto';
import encoding from 'k6/encoding';

export function assertLocal(url) {
  if (!/^(https?|wss?):\/\/(\[::1\]|localhost|127\.0\.0\.1)(:\d+)?(\/|$)/.test(url)) {
    throw new Error(`REFUSING to run: ${url} is not localhost / 127.0.0.1. The load tests only run against the local Supabase.`);
  }
}

export const API = __ENV.API_URL || 'http://127.0.0.1:54321';
assertLocal(API);
export const WS = API.replace(/^http/, 'ws');
export const ANON_KEY = __ENV.ANON_KEY || '';
const JWT_SECRET = __ENV.JWT_SECRET || '';
if (!ANON_KEY || !JWT_SECRET) throw new Error('ANON_KEY / JWT_SECRET missing: start through loadtest/run.sh (it reads them from the local stack).');

// 1000 for seed.sql's scenarios; the flow scenarios (venue, dms, feed, orders, realtime-dms) run on seed-scale.sql's 10,000 people.
export const USERS = parseInt(__ENV.LOADTEST_USERS || '1000', 10);
export const BUSINESS_ID = 'b0000000-0000-4000-8000-000000000001';
export const ROOM_ID = 'c0000000-0000-4000-8000-000000000001';
export const userId = (i) => `a0000000-0000-4000-8000-${String(i).padStart(12, '0')}`;
/** The virtual user's own account (1..USERS), stable across iterations. */
export const myIndex = () => ((__VU - 1) % USERS) + 1;
export const peerIndex = (i) => (i % USERS) + 1;

const b64 = (s) => encoding.b64encode(s, 'rawurl');
export function mintToken(sub) {
  const now = Math.floor(Date.now() / 1000);
  const head = b64(JSON.stringify({ alg: 'HS256', typ: 'JWT' }));
  const body = b64(JSON.stringify({ sub, role: 'authenticated', aud: 'authenticated', iat: now, exp: now + 7200 }));
  const sig = encoding.b64encode(hmac('sha256', JWT_SECRET, `${head}.${body}`, 'binary'), 'rawurl');
  return `${head}.${body}.${sig}`;
}

let cached = null;
/** Headers of the calling VU's own session (token minted once per VU). */
export function headers() {
  if (!cached) {
    const token = mintToken(userId(myIndex()));
    cached = { token, h: { apikey: ANON_KEY, Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' } };
  }
  return cached.h;
}
export const token = () => { headers(); return cached.token; };

/** The server side of a flow that the app reaches through an Edge Function (e.g. the Stripe webhook): a LOCAL service_role token. */
let service = null;
export function serviceHeaders() {
  if (!service) {
    const now = Math.floor(Date.now() / 1000);
    const head = b64(JSON.stringify({ alg: 'HS256', typ: 'JWT' }));
    const body = b64(JSON.stringify({ role: 'service_role', iss: 'supabase', iat: now, exp: now + 7200 }));
    const sig = encoding.b64encode(hmac('sha256', JWT_SECRET, `${head}.${body}`, 'binary'), 'rawurl');
    const t = `${head}.${body}.${sig}`;
    service = { apikey: ANON_KEY, Authorization: `Bearer ${t}`, 'Content-Type': 'application/json' };
  }
  return service;
}

/** seed-scale.sql: users 1..1000 are present in venue 1, user n > 1000 in venue 2 + (n % 49). LOADTEST_HOT=1 puts every VU in venue 1. */
export const pad12 = (n) => String(n).padStart(12, '0');
export const venueOf = (n) => (__ENV.LOADTEST_HOT === '1' || n <= 1000 ? 1 : 2 + (n % 49));
export const businessId = (v) => `b0000000-0000-4000-8000-${pad12(v)}`;
export const roomId = (v) => `c0000000-0000-4000-8000-${pad12(v)}`;
export const venueLat = (v) => 40 + v / 100;
export const venueLng = -74.0;
export const menuItemId = (v, i) => (v === 1 ? `e0000000-0000-4000-8000-${pad12(i)}` : `e0000000-0000-4000-${String(v).padStart(4, '0')}-${pad12(i)}`);

/** Shorter default levels for the flow matrix: LOADTEST_RAMP / LOADTEST_HOLD still win. */
export function flowOptions(vus, thresholds) {
  const o = loadOptions(vus, { thresholds });
  o.scenarios.load.stages = [
    { duration: __ENV.LOADTEST_RAMP || '30s', target: vus },
    { duration: __ENV.LOADTEST_HOLD || '90s', target: vus },
  ];
  return o;
}

/** 1 min ramp, then hold (defaults 3 min), as asked. LOADTEST_RAMP / LOADTEST_HOLD override for quick checks. */
export function loadOptions(vus, extra = {}) {
  return {
    scenarios: {
      load: {
        executor: 'ramping-vus',
        startVUs: 0,
        stages: [
          { duration: __ENV.LOADTEST_RAMP || '1m', target: vus },
          { duration: __ENV.LOADTEST_HOLD || '3m', target: vus },
        ],
        gracefulRampDown: '10s',
        gracefulStop: '30s',
      },
    },
    summaryTrendStats: ['avg', 'min', 'med', 'p(90)', 'p(95)', 'p(99)', 'max'],
    ...extra,
  };
}

export const VUS = parseInt(__ENV.VUS || '10', 10);

/** The flow scenarios' person for this VU: spread over the 10,000 seeded people (VU → (37·VU mod 10,000) + 1, one-to-one), so with
 *  1,000 VUs about 100 are in venue 1 and ~18 in each other venue. LOADTEST_HOT=1: VU n is person n (all in venue 1, n ≤ 1000). */
export const flowIndex = () => (__ENV.LOADTEST_HOT === '1' ? ((__VU - 1) % 1000) + 1 : ((__VU * 37) % 10000) + 1);
let flowCached = null;
export function flowHeaders() {
  if (!flowCached) flowCached = { apikey: ANON_KEY, Authorization: `Bearer ${mintToken(userId(flowIndex()))}`, 'Content-Type': 'application/json' };
  return flowCached;
}
export const flowToken = () => flowHeaders().Authorization.slice(7);
