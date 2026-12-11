'use strict'
// The restore drill's Wiki.js checks (#22, ADR-001 Amendment 2), through the Wiki.js 2.x API as
// the administrator, on the target only (every answer must come from EXPECT, default
// cloudfront; scripts/drill-wiki.sh pins the connection to the distribution):
//   canary  step 3: write the page canary-after-backup after the backup, the data the
//           "incident" loses. Creates it, or updates it if a re-run finds it there, then reads
//           it back
//   verify  step 7, after the restore: every seed page (seed/pages) is listed exactly once, and
//           canary-after-backup is not there
// Prints one JSON line. Run by scripts/drill-wiki.sh (`make drill-canary`, `make drill-verify`).
// Environment: WIKI_URL, WIKI_ADMIN_EMAIL, WIKI_ADMIN_PASSWORD, WIKI_CA_FILE, WIKI_CONNECT_IP (as
//   seed/load.js), MODE, MARKER (canary: written into the page), EXPECT, SEED_DIR (seed).
const path = require('node:path')
const seed = require('../seed/load.js')
const { backend, withUserAgent, watched } = require('./edit-check.js')

const CANARY = 'canary-after-backup'
const USER_AGENT = 'wikijs-aws-migration-restore-drill'

async function run (env, transport, sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))) {
  const mode = env.MODE
  const expect = env.EXPECT || 'cloudfront'
  if (!['canary', 'verify'].includes(mode)) throw new Error('set MODE to canary or verify')
  if (mode === 'canary' && !/^[a-z0-9-]+$/.test(env.MARKER || '')) throw new Error('set MARKER (lowercase letters, digits and -)')
  // The seed's paths first, so a bad seed file fails before anything touches the wiki.
  const wanted = mode === 'verify' ? seed.loadSeed(env.SEED_DIR || path.join(__dirname, '..', 'seed')).pages.map((p) => p.path) : []

  // Who answers, before logging in (as edit-check.js: authenticate() would retry a wrong one).
  transport = withUserAgent(transport, USER_AGENT)
  const health = await transport('GET', '/healthz')
  const first = backend(health.headers)
  if (expect !== 'any' && first !== expect) throw new Error(`${env.WIKI_URL} answered by ${first}, not ${expect}`)
  if (health.status !== 200) throw new Error(`${env.WIKI_URL}/healthz answered ${health.status} (from ${first})`)
  const seen = new Set()
  const t = watched(transport, expect, seen)
  const { token } = await seed.authenticate({ ...env, WIKI_WAIT_S: env.WIKI_WAIT_S || '60' }, t, sleep)
  const list = async () => (await seed.gql(t, token, seed.LIST_PAGES, { locale: seed.LOCALE })).pages.list
  const pages = await list()
  const found = pages.find((p) => p.path === CANARY)

  if (mode === 'verify') {
    const { missing, duplicated } = seed.pathCheck(pages, wanted)
    return {
      mode,
      seed_pages: wanted.length,
      missing,
      duplicated,
      canary: CANARY,
      canary_absent: !found,
      pages: pages.length,
      backend: [...seen].join(',')
    }
  }

  const line = `restore-drill-canary ${env.MARKER}`
  const vars = {
    title: 'Restore drill canary',
    description: 'Written after the backup; the restore must not bring it back',
    content: `> ${seed.BANNER}\n\n# Restore drill canary\n\nWritten after the drill's backup (Issue #22). ` +
      `The restore drill passes only if this page is gone afterwards.\n\n<!-- ${line} -->\n`,
    tags: ['restore-drill']
  }
  if (found) {
    seed.check(`update ${CANARY}`, (await seed.gql(t, token, seed.UPDATE_PAGE, { ...vars, id: found.id })).pages.update)
  } else {
    seed.check(`create ${CANARY}`, (await seed.gql(t, token, seed.CREATE_PAGE, { ...vars, path: CANARY })).pages.create)
  }
  const saved = (await list()).find((p) => p.path === CANARY)
  if (!saved) throw new Error(`${CANARY} saved, but it is not in the page list`)
  const page = (await seed.gql(t, token, seed.GET_PAGE, { id: saved.id })).pages.single
  if (!page.content.includes(line)) throw new Error(`${CANARY} saved, but ${env.MARKER} is not in it`)
  return { mode, page: CANARY, marker: env.MARKER, created: !found, backend: [...seen].join(',') }
}

if (require.main === module) {
  run(process.env, seed.nodeTransport(process.env))
    .then((r) => console.log(JSON.stringify(r)))
    .catch((err) => { console.error(`drill-wiki: ${err.message}`); process.exit(1) })
}

module.exports = { run, CANARY }
