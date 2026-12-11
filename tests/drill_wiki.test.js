// Tests for scripts/drill-wiki.js (Issue #22), against an in-memory fake of the Wiki.js 2.x API
// whose answers carry a backend's headers (CloudFront's or Caddy's).
const test = require('node:test')
const assert = require('node:assert/strict')
const path = require('node:path')
const seed = require('../seed/load.js')
const { run, CANARY } = require('../scripts/drill-wiki.js')

const SEED_DIR = path.join(__dirname, '..', 'seed')
const SEED_PATHS = seed.loadSeed(SEED_DIR).pages.map((p) => p.path)
const ENV = { WIKI_URL: 'https://wiki.example.dev', WIKI_ADMIN_EMAIL: 'admin@techhealth.example', WIKI_ADMIN_PASSWORD: 'test-only', SEED_DIR }
const HEADERS = {
  cloudfront: { via: '1.1 abc.cloudfront.net (CloudFront)', 'x-amz-cf-id': 'abc==' },
  caddy: { via: '1.1 Caddy' }
}

// fakeWiki({who, paths}): a wiki holding a page at each of `paths` (ids from 1).
function fakeWiki ({ who = 'cloudfront', paths = SEED_PATHS } = {}) {
  const s = { pages: paths.map((p, i) => ({ id: i + 1, path: p, content: 'Body' })), creates: 0, updates: 0, agents: [] }
  const reply = (body) => ({ status: 200, headers: HEADERS[who], body: JSON.stringify(body) })
  const ok = { responseResult: { succeeded: true } }
  const transport = async (method, p, { body, headers = {} } = {}) => {
    s.agents.push(headers['user-agent'])
    if (p === '/healthz') return reply({ ok: true })
    const { query, variables: v } = JSON.parse(body)
    if (query.includes('login(')) return reply({ data: { authentication: { login: { jwt: 'jwt', ...ok } } } })
    if (query.includes('list(')) return reply({ data: { pages: { list: s.pages.map(({ id, path }) => ({ id, path })) } } })
    if (query.includes('single(')) {
      const page = s.pages.find((x) => x.id === v.id)
      return reply({ data: { pages: { single: { title: 't', description: 'd', content: page.content, tags: [] } } } })
    }
    if (query.includes('create(')) {
      s.creates++
      s.pages.push({ id: s.pages.length + 1, path: v.path, content: v.content, tags: v.tags })
      return reply({ data: { pages: { create: ok } } })
    }
    if (query.includes('update(')) {
      s.updates++
      s.pages.find((x) => x.id === v.id).content = v.content
      return reply({ data: { pages: { update: ok } } })
    }
    throw new Error(`unexpected query ${query}`)
  }
  return { s, transport }
}
const noSleep = async () => {}

test('canary creates canary-after-backup with the marker and reads it back', async () => {
  const w = fakeWiki()
  const r = await run({ ...ENV, MODE: 'canary', MARKER: '20261210t170000z-1' }, w.transport, noSleep)
  assert.deepEqual(r, { mode: 'canary', page: CANARY, marker: '20261210t170000z-1', created: true, backend: 'cloudfront' })
  assert.equal(CANARY, 'canary-after-backup')
  const page = w.s.pages.find((p) => p.path === CANARY)
  assert.match(page.content, /restore-drill-canary 20261210t170000z-1/)
  assert.ok(page.content.includes(seed.BANNER), 'the canary is marked synthetic like the seed')
  assert.deepEqual(page.tags, ['restore-drill'])
  assert.equal(w.s.creates, 1)
  assert.ok(w.s.agents.every((a) => a === 'wikijs-aws-migration-restore-drill'), 'every request names a User-Agent (the WAF blocks none)')
})

test('a second canary run updates the page instead of creating another', async () => {
  const w = fakeWiki({ paths: [...SEED_PATHS, CANARY] })
  const r = await run({ ...ENV, MODE: 'canary', MARKER: 'again-2' }, w.transport, noSleep)
  assert.equal(r.created, false)
  assert.deepEqual([w.s.creates, w.s.updates], [0, 1])
  assert.equal(w.s.pages.filter((p) => p.path === CANARY).length, 1)
})

test('an answer from legacy fails before anything is written', async () => {
  const w = fakeWiki({ who: 'caddy' })
  await assert.rejects(run({ ...ENV, MODE: 'canary', MARKER: 'm-1' }, w.transport, noSleep), /answered by caddy, not cloudfront/)
  assert.equal(w.s.creates + w.s.updates, 0)
})

test('verify after a good restore: every seed page once, the canary absent', async () => {
  const w = fakeWiki()
  const r = await run({ ...ENV, MODE: 'verify' }, w.transport, noSleep)
  assert.deepEqual(r, {
    mode: 'verify', seed_pages: SEED_PATHS.length, missing: [], duplicated: [], canary: CANARY, canary_absent: true, pages: SEED_PATHS.length, backend: 'cloudfront'
  })
  assert.ok(SEED_PATHS.length >= 20, 'the real seed is checked')
  assert.equal(w.s.creates + w.s.updates, 0, 'verify writes nothing')
})

test('verify reports a canary that came back and a seed page that did not', async () => {
  const [gone, ...rest] = SEED_PATHS
  const r = await run({ ...ENV, MODE: 'verify' }, fakeWiki({ paths: [...rest, CANARY] }).transport, noSleep)
  assert.equal(r.canary_absent, false)
  assert.deepEqual(r.missing, [gone])
})

test('MODE and MARKER are checked', async () => {
  const w = fakeWiki()
  await assert.rejects(run({ ...ENV, MODE: 'restore' }, w.transport, noSleep), /MODE/)
  await assert.rejects(run({ ...ENV, MODE: 'canary', MARKER: 'x -->' }, w.transport, noSleep), /MARKER/)
  await assert.rejects(run({ ...ENV, MODE: 'canary' }, w.transport, noSleep), /MARKER/)
})
