// Tests for scripts/edit-check.js (Issue #10), against an in-memory fake of the Wiki.js 2.x API
// whose answers carry a backend's headers (CloudFront's or Caddy's).
const test = require('node:test')
const assert = require('node:assert/strict')
const { run, backend } = require('../scripts/edit-check.js')

const ENV = { WIKI_URL: 'https://wiki.example.dev', WIKI_ADMIN_EMAIL: 'admin@techhealth.example', WIKI_ADMIN_PASSWORD: 'test-only' }
const HEADERS = {
  cloudfront: { via: '1.1 abc.cloudfront.net (CloudFront)', 'x-amz-cf-id': 'abc==' },
  caddy: { via: '1.1 Caddy' }, // Caddy 2.11: no Server header
  other: {}
}

// fakeWiki({who, content, readOnly}): one page on-call/post-incident-review; `readOnly` makes saves
// fail the way a frozen legacy does.
function fakeWiki ({ who = 'cloudfront', content = 'Body', readOnly = false } = {}) {
  const s = { content, updates: 0 }
  const reply = (body) => ({ status: 200, headers: HEADERS[s.who || who], body: JSON.stringify(body) })
  const transport = async (method, path, { body, headers = {} } = {}) => {
    s.agents = [...(s.agents || []), headers['user-agent']]
    if (path === '/healthz') return s.healthStatus ? { ...reply({}), status: s.healthStatus } : reply({ ok: true })
    const { query, variables: v } = JSON.parse(body)
    if (query.includes('login(')) {
      return reply({ data: { authentication: { login: { jwt: 'jwt', responseResult: { succeeded: true } } } } })
    }
    if (query.includes('list(')) return reply({ data: { pages: { list: [{ id: 7, path: 'on-call/post-incident-review' }, { id: 8, path: 'home' }] } } })
    if (query.includes('single(')) {
      assert.equal(v.id, 7)
      return reply({ data: { pages: { single: { title: 'PIR', description: 'd', content: s.content, tags: [{ tag: 'on-call' }] } } } })
    }
    if (query.includes('update(')) {
      assert.deepEqual([v.id, v.title, v.description, v.tags], [7, 'PIR', 'd', ['on-call']])
      if (readOnly) return reply({ data: { pages: { update: { responseResult: { succeeded: false, message: 'cannot execute INSERT in a read-only transaction' } } } } })
      s.content = v.content; s.updates++
      return reply({ data: { pages: { update: { responseResult: { succeeded: true } } } } })
    }
    throw new Error(`unexpected query ${query}`)
  }
  return { s, transport }
}
const noSleep = async () => {}

test('backend: CloudFront by Via or X-Amz-Cf-Id, legacy by Via or Server naming Caddy', () => {
  assert.equal(backend(HEADERS.cloudfront), 'cloudfront')
  assert.equal(backend({ 'X-Amz-Cf-Id': 'x' }), 'cloudfront')
  assert.equal(backend({ Via: '1.1 Caddy' }), 'caddy')
  assert.equal(backend({ Server: 'Caddy' }), 'caddy')
  assert.equal(backend({}), 'other')
})

test('save appends the marker (replacing an earlier one) and reads it back', async () => {
  const w = fakeWiki({ content: 'Body\n<!-- rehearsal-edit old-1 -->' })
  const r = await run({ ...ENV, MODE: 'save', MARKER: 'new-2', EXPECT: 'cloudfront' }, w.transport, noSleep)
  assert.deepEqual(r, { mode: 'save', page: 'on-call/post-incident-review', marker: 'new-2', backend: 'cloudfront', saved: true })
  assert.equal(w.s.content, 'Body\n<!-- rehearsal-edit new-2 -->')
  assert.equal(w.s.updates, 1)
  assert.ok(w.s.agents.every((a) => a === 'wikijs-aws-migration-edit-check'), 'every request names a User-Agent (the WAF blocks none)')
})

test('a /healthz that is not 200 (a WAF 403) fails at once, naming the status', async () => {
  const w = fakeWiki()
  w.s.healthStatus = 403
  await assert.rejects(run({ ...ENV, MODE: 'save', MARKER: 'm-1', EXPECT: 'cloudfront' }, w.transport, noSleep), /healthz answered 403 \(from cloudfront\)/)
  assert.equal(w.s.updates, 0)
})

test('absent passes without the marker and fails with it', async () => {
  const r = await run({ ...ENV, MODE: 'absent', MARKER: 'gone-1', EXPECT: 'caddy' }, fakeWiki({ who: 'caddy' }).transport, noSleep)
  assert.equal(r.absent, true)
  assert.equal(r.backend, 'caddy')
  const w = fakeWiki({ who: 'caddy', content: 'Body\n<!-- rehearsal-edit kept-1 -->' })
  await assert.rejects(run({ ...ENV, MODE: 'absent', MARKER: 'kept-1', EXPECT: 'caddy' }, w.transport, noSleep), /still holds kept-1/)
})

test('an answer from the wrong backend fails before anything is saved', async () => {
  const w = fakeWiki({ who: 'caddy' })
  await assert.rejects(run({ ...ENV, MODE: 'save', MARKER: 'm-1', EXPECT: 'cloudfront' }, w.transport, noSleep), /answered by caddy, not cloudfront/)
  assert.equal(w.s.updates, 0)
})

test('a refused save (a frozen legacy) fails with Wiki.js\'s message', async () => {
  const w = fakeWiki({ who: 'caddy', readOnly: true })
  await assert.rejects(run({ ...ENV, MODE: 'save', MARKER: 'm-1', EXPECT: 'caddy' }, w.transport, noSleep), /read-only transaction/)
})

test('MODE and MARKER are checked', async () => {
  const w = fakeWiki()
  await assert.rejects(run({ ...ENV, MODE: 'edit', MARKER: 'm-1' }, w.transport, noSleep), /MODE/)
  await assert.rejects(run({ ...ENV, MODE: 'save', MARKER: 'x -->' }, w.transport, noSleep), /MARKER/)
})
