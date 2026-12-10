// k6 scenario for the cutover (#10): the same read load against legacy before the cutover and
// against the target after it, for p95 latency and error rate. Run by scripts/loadtest.sh
// (`make loadtest LABEL=legacy|target`), which passes:
//   BASE_URL  https://wiki.<domain> (or a local wiki)
//   URLS      comma-separated paths: /, every seed page and the seed logo (lib.sh seed_paths)
//   EXPECT    caddy (legacy), cloudfront (target) or any: the backend every answer must come from
//   RATE      requests per second (default 3), DURATION (default 2m)
// One request per iteration, cycling through URLS, so every seed path is hit the same number of
// times. Keep RATE at 5 or less: the edge WAF blocks an IP over 2000 requests in 5 minutes, and
// the cutover probe adds 1 per second.
import http from 'k6/http'
import { check } from 'k6'
import exec from 'k6/execution'

const BASE = __ENV.BASE_URL
const URLS = (__ENV.URLS || '/').split(',')
const EXPECT = __ENV.EXPECT || 'any'

export const options = {
  scenarios: {
    pages: {
      executor: 'constant-arrival-rate',
      rate: Number(__ENV.RATE || 3),
      timeUnit: '1s',
      duration: __ENV.DURATION || '2m',
      preAllocatedVUs: 10,
      maxVUs: 30,
    },
  },
  discardResponseBodies: true,
  summaryTrendStats: ['avg', 'min', 'med', 'p(90)', 'p(95)', 'p(99)', 'max'],
  thresholds: {
    http_req_failed: ['rate<0.01'],
    checks: ['rate>0.99'],
  },
}

// Same rules as scripts/lib.sh `backend`.
function backend(headers) {
  const h = Object.fromEntries(Object.entries(headers).map(([k, v]) => [k.toLowerCase(), String(v).toLowerCase()]))
  if ('x-amz-cf-id' in h || (h.via || '').includes('(cloudfront)')) return 'cloudfront'
  if ((h.server || '').includes('caddy') || (h.via || '').includes('caddy')) return 'caddy'
  return 'other'
}

export default function () {
  const path = URLS[exec.scenario.iterationInTest % URLS.length]
  const res = http.get(BASE + path, { tags: { name: path } })
  check(res, {
    'status is 200': (r) => r.status === 200,
    [`answered by ${EXPECT}`]: (r) => EXPECT === 'any' || backend(r.headers) === EXPECT,
  })
}
