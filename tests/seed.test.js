// Tests for seed/load.js (Issue #4), against an in-memory fake of the Wiki.js 2.x API, plus a
// real local HTTP/TLS server for the transport. tests/seed_local_test.sh runs the real Wiki.js.
const test = require('node:test')
const assert = require('node:assert/strict')
const { execFileSync } = require('node:child_process')
const fs = require('node:fs')
const http = require('node:http')
const https = require('node:https')
const os = require('node:os')
const path = require('node:path')
const tls = require('node:tls')
const { X509Certificate } = require('node:crypto')

const seed = require('../seed/load.js')

const REPO_SEED = path.join(__dirname, '..', 'seed')
const ADMIN = { WIKI_ADMIN_EMAIL: 'admin@techhealth.example', WIKI_ADMIN_PASSWORD: 'local-test-only' }
const noSleep = async () => {}

const PAGE = `---
title: "Security Awareness: Phishing"
path: hipaa/training/phishing
description: Spotting phishing.
tags: [hipaa, training]
---

> **${seed.BANNER}.** Demo content.

# Body
`

// An in-memory Wiki.js 2.x: setup mode, /finalize, login, API keys, pages and root assets.
function fakeWiki ({ setup = false, apiKey = 'api-key-1' } = {}) {
  const s = { setup, restarting: 0, admin: { ...ADMIN }, pages: [], assets: [], nextId: 1, calls: [], finalize: null }
  const tokens = new Set([apiKey])
  const reply = (status, body) => ({ status, body: typeof body === 'string' ? body : JSON.stringify(body) })
  const ok = { succeeded: true, errorCode: 0, message: 'ok' }

  function graphql (query, v, token) {
    if (query.includes('login(')) {
      const good = v.username === s.admin.WIKI_ADMIN_EMAIL && v.password === s.admin.WIKI_ADMIN_PASSWORD
      if (good) tokens.add('jwt-1')
      return { authentication: { login: good ? { jwt: 'jwt-1', responseResult: ok } : { jwt: null, responseResult: { succeeded: false, errorCode: 1002, message: 'Invalid email / username or password.' } } } }
    }
    if (!tokens.has(token)) return null
    if (query.includes('list(locale')) return { pages: { list: s.pages.map(({ id, path }) => ({ id, path })) } }
    if (query.includes('single(id')) {
      const p = s.pages.find((x) => x.id === v.id)
      return { pages: { single: p && { title: p.title, description: p.description, content: p.content, tags: p.tags.map((tag) => ({ tag })) } } }
    }
    if (query.includes('create(')) {
      if (s.pages.some((x) => x.path === v.path)) {
        return { pages: { create: { responseResult: { succeeded: false, errorCode: 6002, message: 'Cannot create this page because an entry already exists at the same path.' } } } }
      }
      s.pages.push({ id: s.nextId++, path: v.path, title: v.title, description: v.description, content: v.content, tags: v.tags })
      return { pages: { create: { responseResult: ok } } }
    }
    if (query.includes('update(')) {
      Object.assign(s.pages.find((x) => x.id === v.id), { title: v.title, description: v.description, content: v.content, tags: v.tags })
      return { pages: { update: { responseResult: ok } } }
    }
    if (query.includes('assets { list')) return { assets: { list: s.assets.map((a) => ({ ...a })) } }
    throw new Error(`fake wiki: unexpected query ${query}`)
  }

  async function transport (method, p, { headers = {}, body } = {}) {
    s.calls.push(`${method} ${p}`)
    if (s.restarting > 0) { s.restarting--; throw new Error('connect ECONNREFUSED') }
    if (p === '/healthz') return s.setup ? reply(200, '<!DOCTYPE html><html><body>Wiki.js Setup</body></html>') : reply(200, { ok: true })
    if (s.setup) {
      if (p !== '/finalize') return reply(200, '<html>setup</html>')
      const b = JSON.parse(body)
      s.finalize = b
      s.admin = { WIKI_ADMIN_EMAIL: b.adminEmail, WIKI_ADMIN_PASSWORD: b.adminPassword }
      s.setup = false
      s.restarting = 2 // Wiki.js restarts out of setup mode
      return reply(200, { ok: true })
    }
    const token = (headers.authorization || '').replace(/^Bearer /, '')
    if (p === '/u') {
      if (!tokens.has(token)) return reply(403, { succeeded: false, message: 'You are not authorized to upload files.' })
      const text = body.toString('latin1')
      const filename = /filename="([^"]+)"/.exec(text)[1]
      const start = text.indexOf('\r\n\r\n', text.indexOf('filename=')) + 4
      const end = text.lastIndexOf('\r\n--')
      const found = s.assets.find((a) => a.filename === filename)
      if (found) found.fileSize = end - start
      else s.assets.push({ filename, fileSize: end - start })
      return reply(200, 'ok')
    }
    if (p === '/graphql') {
      const { query, variables } = JSON.parse(body)
      const data = graphql(query, variables || {}, token)
      return data ? reply(200, { data }) : reply(200, { errors: [{ message: 'Forbidden' }] })
    }
    return reply(404, 'not found')
  }
  return { s, transport }
}

function tmpSeed (files) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'seed-test-'))
  for (const [name, content] of Object.entries(files)) {
    fs.mkdirSync(path.dirname(path.join(dir, name)), { recursive: true })
    fs.writeFileSync(path.join(dir, name), content)
  }
  return dir
}

// --- Seed files -----------------------------------------------------------------------------

test('parsePage reads the front-matter (quotes, colons, inline tags) and keeps the Markdown', () => {
  const p = seed.parsePage('x.md', PAGE.replace(/\n/g, '\r\n'))
  assert.equal(p.title, 'Security Awareness: Phishing')
  assert.equal(p.path, 'hipaa/training/phishing')
  assert.equal(p.description, 'Spotting phishing.')
  assert.deepEqual(p.tags, ['hipaa', 'training'])
  assert.ok(p.content.startsWith(`> **${seed.BANNER}`), 'content starts at the banner, CRLF normalized')
  assert.ok(!p.content.includes('---'))
})

test('reservedPath matches Wiki.js 2.5 isReservedPath on the first segment only', () => {
  for (const p of ['it/runbooks/x', 'en-us/x', 'EN/x', 'e/x', 'h', 'js/x', 'svg', 'login/x']) assert.ok(seed.reservedPath(p), p)
  for (const p of ['it-ops/runbooks/x', 'hipaa/it/x', 'home', 'on-call/x', 'ops', 'logins/x', 'en-usa/x']) assert.ok(!seed.reservedPath(p), p)
})

test('parsePage rejects pages the wiki or the rules would not accept', () => {
  const cases = {
    'no front-matter': ['# just markdown\n', /no front-matter/],
    'unknown key': [PAGE.replace('description:', 'author: Charge Nurse\ndescription:'), /unexpected front-matter line: author/],
    'missing banner': [PAGE.replace(seed.BANNER, 'REAL DATA'), /banner .* is missing/],
    'uppercase path': [PAGE.replace('hipaa/training/phishing', 'HIPAA/Phishing'), /path "HIPAA\/Phishing"/],
    'leading slash': [PAGE.replace('path: hipaa', 'path: /hipaa'), /path "\/hipaa/],
    'locale first segment': [PAGE.replace('hipaa/training/phishing', 'it/runbooks/phishing'), /path "it\/runbooks\/phishing": Wiki.js reserves .* would 404/],
    'xx-yy locale first segment': [PAGE.replace('hipaa/training/phishing', 'en-us/phishing'), /path "en-us\/phishing": Wiki.js reserves/],
    'one-character first segment': [PAGE.replace('hipaa/training/phishing', 'e/phishing'), /path "e\/phishing": Wiki.js reserves/],
    'reserved first segment': [PAGE.replace('hipaa/training/phishing', 'login/phishing'), /path "login\/phishing": Wiki.js reserves/],
    'uppercase tag': [PAGE.replace('[hipaa, training]', '[HIPAA]'), /tag "HIPAA"/],
    'no tags': [PAGE.replace('tags: [hipaa, training]', 'tags: []'), /tags is missing/],
    'no description': [PAGE.replace('description: Spotting phishing.\n', ''), /description is missing/],
    'too big for DMS': [PAGE + 'x'.repeat(seed.MAX_CONTENT_BYTES), /bytes; the limit is 65536 \(DMS LOB size/]
  }
  for (const [name, [text, err]] of Object.entries(cases)) {
    assert.throws(() => seed.parsePage('x.md', text), err, name)
  }
})

test('loadSeed rejects two pages with one path, and asset names Wiki.js would rename', () => {
  const dup = tmpSeed({ 'pages/a.md': PAGE, 'pages/b/c.md': PAGE })
  assert.throws(() => seed.loadSeed(dup), /path hipaa\/training\/phishing is also used by/)
  const upper = tmpSeed({ 'pages/a.md': PAGE, 'assets/Logo.PNG': 'x' })
  assert.throws(() => seed.loadSeed(upper), /assets\/Logo.PNG: use a lowercase file name/)
})

test('the repo seed: 25 pages in the five sections the issue asks for, links all resolve', () => {
  const { pages, assets } = seed.loadSeed(REPO_SEED)
  assert.equal(pages.length, 25)
  const bySection = {}
  for (const p of pages) {
    const section = p.file.split(path.sep)[1]
    bySection[section] = (bySection[section] || 0) + 1
  }
  assert.deepEqual(bySection, { 'clinical-sops': 6, 'it-runbooks': 6, 'hipaa-training': 5, onboarding: 4, 'on-call': 4 })
  assert.ok(pages.some((p) => p.path === 'home'), 'a home page, so the site root shows something')

  const targets = new Set([...pages.map((p) => p.path), ...assets.map((a) => a.name)])
  for (const p of pages) {
    for (const [, link] of p.content.matchAll(/\]\(\/([^)#\s]+)\)/g)) {
      assert.ok(targets.has(link), `${p.file} links to /${link}, which is not a seed page or asset`)
    }
  }
  assert.deepEqual(assets.map((a) => a.name), ['techhealth-logo.png'])
  assert.equal(assets[0].data.subarray(1, 4).toString(), 'PNG')
})

test('the Let\'s Encrypt staging bundle holds the four self-signed staging roots, and loads', () => {
  const pem = fs.readFileSync(path.join(REPO_SEED, 'letsencrypt-staging-roots.pem'), 'utf8')
  const certs = pem.match(/-----BEGIN CERTIFICATE-----[\s\S]+?-----END CERTIFICATE-----/g).map((b) => new X509Certificate(b))
  assert.equal(certs.length, 4)
  for (const c of certs) {
    assert.match(c.subject, /CN=\(STAGING\)/)
    assert.equal(c.subject, c.issuer, 'a root is self-signed')
    assert.ok(c.verify(c.publicKey))
  }
  tls.createSecureContext({ ca: [...tls.rootCertificates, pem] })
})

// --- Against the fake wiki ------------------------------------------------------------------

test('a fresh Wiki.js: finishes setup, logs in, loads 25 pages and the asset; a rerun changes nothing', async () => {
  const wiki = fakeWiki({ setup: true })
  const env = { WIKI_URL: 'https://wiki.example.test', SEED_DIR: REPO_SEED, ...ADMIN }
  const first = await seed.main(env, { transport: wiki.transport, sleep: noSleep })
  assert.equal(first.setup, true)
  assert.equal(first.auth, 'admin login')
  assert.deepEqual(wiki.s.finalize, {
    adminEmail: ADMIN.WIKI_ADMIN_EMAIL,
    adminPassword: ADMIN.WIKI_ADMIN_PASSWORD,
    adminPasswordConfirm: ADMIN.WIKI_ADMIN_PASSWORD,
    siteUrl: 'https://wiki.example.test',
    telemetry: false
  })
  assert.deepEqual(first.pages, { created: 25, updated: 0, unchanged: 0, total: 25 })
  assert.deepEqual(first.assets, { uploaded: 1, unchanged: 0 })
  assert.equal(wiki.s.assets[0].fileSize, fs.statSync(path.join(REPO_SEED, 'assets/techhealth-logo.png')).size)

  wiki.s.calls.length = 0
  const second = await seed.main(env, { transport: wiki.transport, sleep: noSleep })
  assert.equal(second.setup, false)
  assert.deepEqual(second.pages, { created: 0, updated: 0, unchanged: 25, total: 25 })
  assert.deepEqual(second.assets, { uploaded: 0, unchanged: 1 })
  assert.ok(!wiki.s.calls.includes('POST /finalize') && !wiki.s.calls.includes('POST /u'))
  assert.equal(wiki.s.pages.length, 25)
})

test('with an API key: updates only the changed page; tag order alone is no change', async () => {
  const wiki = fakeWiki()
  const dir = tmpSeed({ 'pages/a.md': PAGE, 'pages/b.md': PAGE.replace('phishing', 'devices') })
  const env = { WIKI_URL: 'http://localhost:3000', SEED_DIR: dir, WIKI_API_KEY: 'api-key-1' }
  await seed.main(env, { transport: wiki.transport, sleep: noSleep })

  fs.writeFileSync(path.join(dir, 'pages/a.md'), PAGE.replace('# Body', '# Body, revised'))
  fs.writeFileSync(path.join(dir, 'pages/b.md'), PAGE.replace('phishing', 'devices').replace('[hipaa, training]', '[training, hipaa]'))
  const r = await seed.main(env, { transport: wiki.transport, sleep: noSleep })
  assert.equal(r.auth, 'API key')
  assert.deepEqual(r.pages, { created: 0, updated: 1, unchanged: 1, total: 2 })
  assert.match(wiki.s.pages.find((p) => p.path === 'hipaa/training/phishing').content, /# Body, revised/)
})

test('pages that already exist outside the seed are left alone and counted', async () => {
  const wiki = fakeWiki()
  wiki.s.pages.push({ id: 99, path: 'team/notes', title: 'Notes', description: 'd', content: 'c', tags: ['x'] })
  wiki.s.nextId = 100
  const dir = tmpSeed({ 'pages/a.md': PAGE })
  const r = await seed.main({ WIKI_URL: 'http://w', SEED_DIR: dir, WIKI_API_KEY: 'api-key-1' }, { transport: wiki.transport, sleep: noSleep })
  assert.deepEqual(r.pages, { created: 1, updated: 0, unchanged: 0, total: 2 })
  assert.equal(wiki.s.pages.find((p) => p.id === 99).content, 'c')
})

test('a seed path the wiki holds twice is reported, not hidden', async () => {
  const wiki = fakeWiki()
  const dir = tmpSeed({ 'pages/a.md': PAGE })
  const original = wiki.transport
  const transport = async (method, p, opts) => {
    const res = await original(method, p, opts)
    if (p === '/graphql' && JSON.parse(opts.body).query.includes('list(locale') && wiki.s.pages.length) {
      const body = JSON.parse(res.body)
      body.data.pages.list.push({ id: 42, path: 'hipaa/training/phishing' })
      return { status: 200, body: JSON.stringify(body) }
    }
    return res
  }
  await assert.rejects(seed.main({ WIKI_URL: 'http://w', SEED_DIR: dir, WIKI_API_KEY: 'api-key-1' }, { transport, sleep: noSleep }),
    /duplicated: \[hipaa\/training\/phishing\]/)
})

test('credential problems fail with a message that says what to do', async () => {
  const dir = tmpSeed({ 'pages/a.md': PAGE })
  const run = (wiki, env) => seed.main({ WIKI_URL: 'http://w', SEED_DIR: dir, ...env }, { transport: wiki.transport, sleep: noSleep })
  await assert.rejects(run(fakeWiki(), {}), /set WIKI_API_KEY, or WIKI_ADMIN_EMAIL and WIKI_ADMIN_PASSWORD/)
  await assert.rejects(run(fakeWiki({ setup: true }), { WIKI_API_KEY: 'k' }), /still in setup mode, so no API key can exist yet/)
  await assert.rejects(run(fakeWiki(), { WIKI_API_KEY: 'revoked' }), /GraphQL: Forbidden/)
  await assert.rejects(run(fakeWiki(), { ...ADMIN, WIKI_ADMIN_PASSWORD: 'wrong' }), /login failed: Invalid email/)
  await assert.rejects(seed.main({ SEED_DIR: dir }), /WIKI_URL is required/)
})

test('a Wiki.js that never answers times out with its last state', async () => {
  const dir = tmpSeed({ 'pages/a.md': PAGE })
  const down = async () => { throw new Error('connect ECONNREFUSED') }
  await assert.rejects(seed.main({ WIKI_URL: 'http://w', SEED_DIR: dir, WIKI_API_KEY: 'k', WIKI_WAIT_S: '0' }, { transport: down, sleep: noSleep }),
    /Wiki.js not ready or setup after 0 s \(last: down\)/)
})

test('a bad seed file stops the run before anything is sent', async () => {
  const wiki = fakeWiki()
  const dir = tmpSeed({ 'pages/a.md': PAGE.replace(seed.BANNER, 'no banner') })
  await assert.rejects(seed.main({ WIKI_URL: 'http://w', SEED_DIR: dir, WIKI_API_KEY: 'api-key-1' }, { transport: wiki.transport, sleep: noSleep }), /banner/)
  assert.deepEqual(wiki.s.calls, [])
})

// --- Transport ------------------------------------------------------------------------------

test('pinnedLookup answers the pinned address in both lookup calling conventions', () => {
  const lookup = seed.pinnedLookup('198.51.100.10')
  lookup('wiki.example.test', {}, (err, address, family) => assert.deepEqual([err, address, family], [null, '198.51.100.10', 4]))
  lookup('wiki.example.test', { all: true }, (err, list) => assert.deepEqual([err, list], [null, [{ address: '198.51.100.10', family: 4 }]]))
  lookup('wiki.example.test', (err, address) => assert.deepEqual([err, address], [null, '198.51.100.10']))
})

async function listen (server) {
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve))
  return server.address().port
}

test('nodeTransport sends method, body and headers, and WIKI_CONNECT_IP pins the address', async () => {
  let seen
  const server = http.createServer((req, res) => {
    const chunks = []
    req.on('data', (c) => chunks.push(c))
    req.on('end', () => {
      seen = { method: req.method, url: req.url, host: req.headers.host, type: req.headers['content-type'], body: Buffer.concat(chunks).toString() }
      res.end('{"ok":true}')
    })
  })
  const port = await listen(server)
  try {
    // .invalid never resolves, so only the pinned address can be reached.
    const transport = seed.nodeTransport({ WIKI_URL: `http://wiki.invalid:${port}`, WIKI_CONNECT_IP: '127.0.0.1' })
    const res = await transport('POST', '/graphql', { headers: { 'content-type': 'application/json' }, body: '{"query":"x"}' })
    assert.deepEqual({ status: res.status, body: res.body }, { status: 200, body: '{"ok":true}' })
    assert.equal(res.headers['content-length'], '11') // the answer's headers come back too (#10)
    assert.deepEqual(seen, { method: 'POST', url: '/graphql', host: `wiki.invalid:${port}`, type: 'application/json', body: '{"query":"x"}' })
  } finally {
    server.close()
  }
})

test('nodeTransport verifies TLS: trusted with WIKI_CA_FILE, refused without it or for another name', async (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'seed-tls-'))
  const sh = (args) => execFileSync('openssl', args, { cwd: dir, stdio: 'pipe' })
  try {
    sh(['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1', '-subj', '/CN=Seed Test CA',
      '-addext', 'basicConstraints=critical,CA:TRUE', '-addext', 'keyUsage=critical,keyCertSign',
      '-keyout', 'ca.key', '-out', 'ca.pem'])
    sh(['req', '-newkey', 'rsa:2048', '-nodes', '-subj', '/CN=wiki.example.test', '-keyout', 'server.key', '-out', 'server.csr'])
    fs.writeFileSync(path.join(dir, 'ext'), 'subjectAltName=DNS:wiki.example.test\n')
    sh(['x509', '-req', '-in', 'server.csr', '-CA', 'ca.pem', '-CAkey', 'ca.key', '-CAcreateserial', '-days', '1', '-extfile', 'ext', '-out', 'server.pem'])
  } catch (err) {
    t.skip(`openssl unavailable: ${err.message}`)
    return
  }
  const server = https.createServer({ key: fs.readFileSync(path.join(dir, 'server.key')), cert: fs.readFileSync(path.join(dir, 'server.pem')) },
    (req, res) => res.end('{"ok":true}'))
  const port = await listen(server)
  const env = { WIKI_URL: `https://wiki.example.test:${port}`, WIKI_CONNECT_IP: '127.0.0.1' }
  try {
    const trusted = await seed.nodeTransport({ ...env, WIKI_CA_FILE: path.join(dir, 'ca.pem') })('GET', '/healthz')
    assert.equal(trusted.status, 200)
    await assert.rejects(seed.nodeTransport(env)('GET', '/healthz'), /self[- ]signed|unable to verify|unable to get local issuer/i)
    const otherName = { ...env, WIKI_URL: `https://other.example.test:${port}`, WIKI_CA_FILE: path.join(dir, 'ca.pem') }
    await assert.rejects(seed.nodeTransport(otherName)('GET', '/healthz'), /altnames|does not match/i)
  } finally {
    server.close()
  }
})

test('multipart carries the folder field and the file bytes unchanged', () => {
  const data = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x00, 0xff, 0x0d, 0x0a])
  const body = seed.multipart('logo.png', data, 'b0und')
  const text = body.toString('latin1')
  assert.match(text, /^--b0und\r\nContent-Disposition: form-data; name="mediaUpload"\r\n\r\n\{"folderId":0\}\r\n/)
  assert.match(text, /name="mediaUpload"; filename="logo.png"\r\n/)
  const start = text.indexOf('\r\n\r\n', text.indexOf('filename=')) + 4
  assert.deepEqual(body.subarray(start, start + data.length), data)
  assert.ok(text.endsWith('\r\n--b0und--\r\n'))
})
