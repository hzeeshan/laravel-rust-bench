// EXTENDED COPY of the official k6/benchmark.js (laravel-framework-benchmarking-2026
// at c506879). Only the profiles block below differs; k6/check.sh verifies that.
// The published comparisons use the unchanged benchmark.js (ramp, steady).
import http from 'k6/http';
import { check } from 'k6';
import exec from 'k6/execution';

// The two workloads used in the blog, run with k6 v2.3.0.
// Run from the repository root against your own seeded Chirper deployment:
// k6 run -e BASE_URL=https://your-app.example -e PROFILE=ramp --out json=ramp.json.gz k6/benchmark.js
// k6 run -e BASE_URL=https://your-app.example -e PROFILE=steady --out json=steady.json.gz k6/benchmark.js
//
// Use a fresh k6 config (no option overrides). The blog ran the generator on
// Laravel Cloud; generator placement, app sizing, and seeded data affect results.
// Count only phase=load. HTTP failures, response checks, and dropped iterations
// are separate metrics.

const base = __ENV.BASE_URL;
if (!base || !/^https?:\/\/[^/?#@]+$/.test(base)) {
  throw new Error('Set BASE_URL to an HTTP(S) origin without a path or trailing slash');
}

const profiles = {
  ramp: { startRps: 1, endRps: 2000, duration: '20m' },
  steady: { startRps: 50, endRps: 50, duration: '5m' },
  // Additions. ramp500: the official slope (100 RPS per minute) stopped at 500 RPS,
  // for small servers that fail long before 2,000. ramp4k: the official length
  // with twice the slope, in case an app is still healthy at 2,000.
  // hold: a fixed rate (RATE, DURATION), like the official worker-count holds.
  ramp500: { startRps: 1, endRps: 500, duration: '5m' },
  ramp4k: { startRps: 1, endRps: 4000, duration: '20m' },
  hold: { startRps: Number(__ENV.RATE), endRps: Number(__ENV.RATE), duration: __ENV.DURATION || '3m' },
};
const profile = __ENV.PROFILE;
if (!Object.prototype.hasOwnProperty.call(profiles, profile)) {
  throw new Error('Set PROFILE to one of ' + Object.keys(profiles).join(', '));
}
if (profile === 'hold' && !(Number(__ENV.RATE) > 0)) {
  throw new Error('Set RATE for the hold profile');
}
const { startRps, endRps, duration } = profiles[profile];
const timeout = '5s';

function scenario(operation, share, fn) {
  return {
    executor: 'ramping-arrival-rate',
    exec: fn,
    // Rates per 100 seconds preserve fractional shares (e.g. 0.5 RPS).
    timeUnit: '100s',
    startRate: startRps * share,
    stages: [{ duration, target: endRps * share }],
    // Split the run's 200 preallocated and 1,500 maximum VUs by traffic share.
    preAllocatedVUs: (200 * share) / 100,
    maxVUs: (1500 * share) / 100,
    gracefulStop: timeout,
    tags: { phase: 'load', operation },
  };
}

export const options = {
  scenarios: {
    feed_latest: scenario('feed_latest', 50, 'latest'),
    feed_next: scenario('feed_next', 20, 'older'),
    feed_previous: scenario('feed_previous', 10, 'previous'),
    chirp_detail: scenario('chirp_detail', 20, 'detail'),
  },
  maxRedirects: 0,
  systemTags: ['proto', 'status', 'method', 'name', 'group', 'scenario', 'check',
               'expected_response', 'error', 'error_code', 'tls_version'],
  setupTimeout: '30s',
  // No failure thresholds or abort rules: overload is part of the measurement.
};

function header(headers, name) {
  const key = Object.keys(headers || {}).find((key) => key.toLowerCase() === name.toLowerCase());
  const value = key ? headers[key] : '';
  return Array.isArray(value) ? value.join(', ') : String(value);
}

function get(url, name, phase = 'load') {
  const response = http.get(url, {
    headers: { Accept: 'application/json', 'Accept-Encoding': 'gzip' },
    timeout,
    redirects: 0,
    tags: phase === 'setup' ? { name, phase, operation: name } : { name, phase },
  });
  const responseGzip = header(response.headers, 'Content-Encoding').toLowerCase() === 'gzip';
  const varies = header(response.headers, 'Vary').toLowerCase().split(',').map((value) => value.trim()).includes('accept-encoding');
  // Cloudflare may compress small native responses without Vary when caching
  // is bypassed. Require Vary for other responses, and always require gzip.
  const bypassed = header(response.headers, 'CF-Cache-Status').toLowerCase() === 'bypass';
  const validEncoding = responseGzip && (varies || bypassed);
  check(response, {
    'gzip response encoding': () => validEncoding,
  }, { phase });
  if (phase === 'setup' && !validEncoding) {
    throw new Error('Preflight requires gzip and either Vary: Accept-Encoding or Cloudflare cache bypass');
  }
  // k6 transparently decompresses the response before json() validates it.
  return response;
}

function parsed(response) {
  if (response.status !== 200 ||
      !(response.headers['Content-Type'] || '').toLowerCase().startsWith('application/json')) {
    return null;
  }
  try { return response.json(); } catch (_) { return null; }
}

function validChirp(chirp) {
  return chirp && Number.isSafeInteger(chirp.id) && chirp.id > 0 &&
    typeof chirp.text === 'string' && chirp.author &&
    Number.isSafeInteger(chirp.author.id);
}

function pageData(body) {
  if (!body) return null;
  // Keep each framework's native envelope; normalize only in the load generator.
  if (Array.isArray(body.data) && Number.isSafeInteger(body.current_page)) {
    return { rows: body.data, page: body.current_page,
      next: body.next_page_url, previous: body.prev_page_url };
  }
  if (Array.isArray(body.results) && Number.isSafeInteger(body.count) && body.count >= 0) {
    return { rows: body.results, page: null, next: body.next, previous: body.previous };
  }
  return null;
}

function validPage(body, expectedPage = null) {
  const page = pageData(body);
  return page && page.rows.length === 50 && page.rows.every(validChirp) &&
    (expectedPage === null || page.page === null || page.page === expectedPage);
}

function pageUrl(value, page) {
  // DRF omits ?page=1 on its previous link to the first page.
  const paths = [`/api/v1/chirps?page=${page}`];
  if (page === 1) paths.push('/api/v1/chirps');
  for (const path of paths) {
    if (value === path || value === base + path) return base + path;
  }
  throw new Error('Expected a same-origin, server-issued numbered page link');
}

export function setup() {
  const first = parsed(get(`${base}/api/v1/chirps`, 'setup_feed', 'setup'));
  if (!validPage(first, 1)) throw new Error('Need a populated feed with at least 100 stable chirps');
  const next = pageUrl(pageData(first).next, 2);
  const second = parsed(get(next, 'setup_feed_next', 'setup'));
  if (!validPage(second, 2)) {
    throw new Error('Need a full second page');
  }
  return { next, previous: pageUrl(pageData(second).previous, 1),
           ids: pageData(first).rows.concat(pageData(second).rows).map((chirp) => chirp.id) };
}

function checkPage(response) {
  const body = parsed(response);
  check(response, { 'valid full feed page': () => !!validPage(body) }, { phase: 'load' });
}

export function latest() {
  checkPage(get(`${base}/api/v1/chirps`, 'GET /api/v1/chirps'));
}

export function older(fixture) {
  checkPage(get(fixture.next, 'GET /api/v1/chirps?page=next'));
}

export function previous(fixture) {
  checkPage(get(fixture.previous, 'GET /api/v1/chirps?page=prev'));
}

export function detail(fixture) {
  const iteration = exec.scenario.iterationInTest;
  // Four out of five reads use the first 20 IDs; the fifth cycles through all IDs.
  const group = Math.floor(iteration / 5);
  const poolSize = iteration % 5 < 4 ? 20 : fixture.ids.length;
  const id = fixture.ids[group % poolSize];
  const response = get(`${base}/api/v1/chirps/${id}`, 'GET /api/v1/chirps/{chirp}');
  const body = parsed(response);
  check(response, { 'correct chirp detail': () => !!(validChirp(body) && body.id === id) },
        { phase: 'load' });
}
