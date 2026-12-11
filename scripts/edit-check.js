'use strict'
// Rehearsal write check (#10; runbook steps 4.3 and 5.3), through the Wiki.js 2.x API as the
// administrator, at WIKI_URL through public DNS (whichever backend answers):
//   save    append a marker comment (MARKER) to EDIT_PAGE's content, then read it back. On the
//           target after the cutover, this is the write a mode A rollback loses; on legacy after
//           the rollback, it proves legacy takes writes again
//   absent  check that MARKER is not in EDIT_PAGE's content (on legacy after the rollback: the
//           target's write did not come back)
// Every API answer must come from EXPECT (cloudfront = the target, caddy = legacy; the same
// rules as scripts/lib.sh `backend`), so the check can't pass against the wrong side.
// Prints one JSON line. Run by scripts/edit-check.sh (`make edit-check`), which reads the login.
// Environment: WIKI_URL, WIKI_ADMIN_EMAIL, WIKI_ADMIN_PASSWORD, WIKI_CA_FILE (as seed/load.js),
//   MODE, MARKER, EXPECT (cloudfront | caddy | any), EDIT_PAGE (on-call/post-incident-review).
const seed = require('../seed/load.js')

const MARKER_RE = /\n<!-- rehearsal-edit [^>]* -->$/

function backend (headers = {}) {
  const h = Object.fromEntries(Object.entries(headers).map(([k, v]) => [k.toLowerCase(), String(v).toLowerCase()]))
  if ('x-amz-cf-id' in h || (h.via || '').includes('(cloudfront)')) return 'cloudfront'
  if ((h.server || '').includes('caddy') || (h.via || '').includes('caddy')) return 'caddy'
  return 'other'
}

// The edge WAF's managed Common rule set blocks a request without a User-Agent
// (NoUserAgent_HEADER: 403 from CloudFront), and Node sends none, so every request names this tool.
const USER_AGENT = 'wikijs-aws-migration-edit-check'

function withUserAgent (transport, agent = USER_AGENT) {
  return (method, pathname, opts = {}) => transport(method, pathname, { ...opts, headers: { 'user-agent': agent, ...(opts.headers || {}) } })
}

// A transport that records which backend answered each request, and refuses a wrong one.
function watched (transport, expect, seen) {
  return async (method, pathname, opts) => {
    const res = await transport(method, pathname, opts)
    const who = backend(res.headers)
    seen.add(who)
    if (expect !== 'any' && who !== expect) throw new Error(`${method} ${pathname} answered by ${who}, not ${expect}`)
    return res
  }
}

async function run (env, transport, sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))) {
  const mode = env.MODE
  const marker = env.MARKER
  const expect = env.EXPECT || 'any'
  const pagePath = env.EDIT_PAGE || 'on-call/post-incident-review'
  if (!['save', 'absent'].includes(mode)) throw new Error('set MODE to save or absent')
  if (!marker || !/^[a-z0-9-]+$/.test(marker)) throw new Error('set MARKER (lowercase letters, digits and -)')
  // Who answers, before logging in: authenticate() reads a failed /healthz as "not up yet" and
  // retries, so a wrong backend found there would only show up as a timeout.
  transport = withUserAgent(transport)
  const health = await transport('GET', '/healthz')
  const first = backend(health.headers)
  if (expect !== 'any' && first !== expect) throw new Error(`${env.WIKI_URL} answered by ${first}, not ${expect}`)
  if (health.status !== 200) throw new Error(`${env.WIKI_URL}/healthz answered ${health.status} (from ${first})`)
  const seen = new Set()
  const t = watched(transport, expect, seen)
  const { token } = await seed.authenticate({ ...env, WIKI_WAIT_S: env.WIKI_WAIT_S || '60' }, t, sleep)
  const list = (await seed.gql(t, token, seed.LIST_PAGES, { locale: seed.LOCALE })).pages.list
  const found = list.find((p) => p.path === pagePath)
  if (!found) throw new Error(`no page ${pagePath}`)
  const read = async () => (await seed.gql(t, token, seed.GET_PAGE, { id: found.id })).pages.single
  const page = await read()
  const line = `<!-- rehearsal-edit ${marker} -->`
  if (mode === 'absent') {
    if (page.content.includes(line)) throw new Error(`${pagePath} still holds ${marker}`)
    return { mode, page: pagePath, marker, backend: [...seen].join(','), absent: true }
  }
  const content = page.content.replace(MARKER_RE, '') + `\n${line}`
  seed.check(`update ${pagePath}`, (await seed.gql(t, token, seed.UPDATE_PAGE, {
    id: found.id, title: page.title, description: page.description, content, tags: page.tags.map((x) => x.tag)
  })).pages.update)
  if (!(await read()).content.includes(line)) throw new Error(`${pagePath} saved, but ${marker} is not in it`)
  return { mode, page: pagePath, marker, backend: [...seen].join(','), saved: true }
}

if (require.main === module) {
  run(process.env, seed.nodeTransport(process.env))
    .then((r) => console.log(JSON.stringify(r)))
    .catch((err) => { console.error(`edit-check: ${err.message}`); process.exit(1) })
}

module.exports = { run, backend, withUserAgent, watched }
