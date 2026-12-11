'use strict'
// Seed loader (Issue #4). Creates or updates the synthetic pages in seed/pages, and uploads the
// files in seed/assets, through the Wiki.js 2.x API. Pages are keyed by path and assets by
// filename. A page whose title, description, tags and content already match is left alone, so a
// second run changes nothing and adds no page history.
//
// Environment:
//   WIKI_URL             base URL, e.g. http://localhost:3000 or https://wiki.chaujason.dev
//   WIKI_API_KEY         an API key (Administration > API Access); or else
//   WIKI_ADMIN_EMAIL     the administrator login. A Wiki.js still in setup mode (a freshly
//   WIKI_ADMIN_PASSWORD  built legacy host, #9) gets its setup finished with it first.
//   WIKI_SITE_URL        optional: the site URL that setup records (default WIKI_URL)
//   WIKI_CONNECT_IP      optional: connect to this address instead of resolving WIKI_URL's
//                        host, like curl --resolve. TLS still checks the certificate's name.
//   WIKI_CA_FILE         optional: PEM roots to trust on top of the system ones
//                        (seed/letsencrypt-staging-roots.pem, for legacy's staging certificate)
//   WIKI_WAIT_S          optional: how long to wait for Wiki.js to answer (default 300)
//   SEED_DIR             optional: the folder holding pages/ and assets/ (default: this one)
// Run: node seed/load.js (`make seed` sets all of this up).

const fs = require('node:fs')
const http = require('node:http')
const https = require('node:https')
const net = require('node:net')
const path = require('node:path')
const tls = require('node:tls')

const BANNER = 'SYNTHETIC — TechHealth Inc. (fictional)'
const LOCALE = 'en'
// DMS copies page content in limited LOB mode capped at 128 KB, and fails the task on anything
// longer (#9). The rendered HTML stored next to it is bigger than the Markdown, hence the margin.
const MAX_CONTENT_BYTES = 64 * 1024
const FIELDS = ['title', 'path', 'description', 'tags']
const SLUG = '[a-z0-9]+(?:-[a-z0-9]+)*'
const PATH_RE = new RegExp(`^${SLUG}(?:/${SLUG})*$`)
const TAG_RE = new RegExp(`^${SLUG}$`)
const ASSET_RE = /^[a-z0-9][a-z0-9._-]*\.[a-z0-9]+$/
// Wiki.js 2.5 (server/helpers/page.js isReservedPath, app/data.yml reservedPaths) won't serve a
// page whose first path segment is one character (its route prefixes: /e/ edit, /h/ history, ...),
// looks like a locale (xx or xx-yy: /it/runbooks/x is page runbooks/x in locale `it`, a 404), or
// is a reserved name. Its API still creates such a page, which then 404s at its own URL.
const LOCALE_SEGMENT_RE = /^[a-z]{2}(-[a-z]{2})?$/i
const RESERVED_SEGMENTS = ['login', 'logout', 'register', 'verify', 'favicons', 'fonts', 'img', 'js', 'svg']

function reservedPath (p) {
  const first = p.split('/')[0]
  return first.length <= 1 || LOCALE_SEGMENT_RE.test(first) || RESERVED_SEGMENTS.includes(first)
}

// --- Seed files -----------------------------------------------------------------------------

function unquote (s) {
  const m = /^(['"])(.*)\1$/.exec(s)
  return m ? m[2] : s
}

// A page file: a front-matter block of `key: value` lines (tags as an inline list), then Markdown.
function parsePage (file, raw) {
  const text = raw.replace(/\r\n/g, '\n')
  const m = /^---\n([\s\S]*?)\n---\n/.exec(text)
  if (!m) throw new Error(`${file}: no front-matter block (--- ... ---) at the top`)
  const meta = {}
  for (const line of m[1].split('\n')) {
    if (!line.trim()) continue
    const kv = /^([a-z]+):\s*(.*)$/.exec(line)
    if (!kv || !FIELDS.includes(kv[1])) throw new Error(`${file}: unexpected front-matter line: ${line}`)
    if (kv[1] in meta) throw new Error(`${file}: ${kv[1]} is set twice`)
    meta[kv[1]] = kv[2].trim()
  }
  const list = /^\[(.*)\]$/.exec(meta.tags || '')
  const page = {
    file,
    title: unquote(meta.title || ''),
    path: unquote(meta.path || ''),
    description: unquote(meta.description || ''),
    tags: list ? list[1].split(',').map((t) => unquote(t.trim())).filter(Boolean) : [],
    content: text.slice(m[0].length).replace(/^\n+/, '')
  }
  validatePage(page)
  return page
}

function validatePage (p) {
  const bad = (why) => { throw new Error(`${p.file}: ${why}`) }
  if (!p.title) bad('title is missing')
  if (!p.description) bad('description is missing')
  if (!PATH_RE.test(p.path)) bad(`path "${p.path}" must be lowercase words joined by - and /`)
  if (reservedPath(p.path)) {
    bad(`path "${p.path}": Wiki.js reserves a first segment of one character, of two letters or xx-yy (a locale), ` +
      `or one of ${RESERVED_SEGMENTS.join(', ')}; the page would 404 at /${p.path}`)
  }
  if (p.tags.length === 0) bad('tags is missing (an inline list: [a, b])')
  for (const t of p.tags) if (!TAG_RE.test(t)) bad(`tag "${t}" must be lowercase words joined by - (Wiki.js lowercases tags)`)
  if (new Set(p.tags).size !== p.tags.length) bad('a tag is listed twice')
  if (!p.content.includes(BANNER)) bad(`the banner "${BANNER}" is missing`)
  const size = Buffer.byteLength(p.content)
  if (size > MAX_CONTENT_BYTES) bad(`content is ${size} bytes; the limit is ${MAX_CONTENT_BYTES} (DMS LOB size, #9)`)
}

function walk (dir) {
  return fs.readdirSync(dir, { withFileTypes: true }).flatMap((e) => {
    const full = path.join(dir, e.name)
    return e.isDirectory() ? walk(full) : [full]
  })
}

function loadSeed (dir) {
  const pagesDir = path.join(dir, 'pages')
  const pages = walk(pagesDir)
    .filter((f) => f.endsWith('.md'))
    .map((f) => parsePage(path.relative(dir, f), fs.readFileSync(f, 'utf8')))
    .sort((a, b) => a.path.localeCompare(b.path))
  const seen = new Map()
  for (const p of pages) {
    if (seen.has(p.path)) throw new Error(`${p.file}: path ${p.path} is also used by ${seen.get(p.path)}`)
    seen.set(p.path, p.file)
  }
  const assetsDir = path.join(dir, 'assets')
  const assets = fs.existsSync(assetsDir)
    ? fs.readdirSync(assetsDir).sort().map((name) => {
      if (!ASSET_RE.test(name)) throw new Error(`assets/${name}: use a lowercase file name (Wiki.js lowercases it)`)
      return { name, data: fs.readFileSync(path.join(assetsDir, name)) }
    })
    : []
  return { pages, assets }
}

// --- HTTP -----------------------------------------------------------------------------------

// A dns.lookup stand-in that always answers `ip`, in both of its calling conventions.
function pinnedLookup (ip) {
  const family = net.isIPv6(ip) ? 6 : 4
  return (hostname, options, callback) => {
    if (typeof options === 'function') { callback = options; options = {} }
    if (options && options.all) callback(null, [{ address: ip, family }])
    else callback(null, ip, family)
  }
}

// transport(method, path, {headers, body}) -> {status, headers, body}
function nodeTransport (env) {
  const base = new URL(env.WIKI_URL)
  const client = base.protocol === 'https:' ? https : http
  const ca = env.WIKI_CA_FILE ? [...tls.rootCertificates, fs.readFileSync(env.WIKI_CA_FILE, 'utf8')] : undefined
  const lookup = env.WIKI_CONNECT_IP ? pinnedLookup(env.WIKI_CONNECT_IP) : undefined
  return (method, pathname, { headers = {}, body } = {}) => new Promise((resolve, reject) => {
    const req = client.request(new URL(pathname, base), {
      method,
      headers: body === undefined ? headers : { ...headers, 'content-length': Buffer.byteLength(body) },
      ...(ca && { ca }),
      ...(lookup && { lookup }),
      timeout: 60000
    }, (res) => {
      const chunks = []
      res.on('data', (c) => chunks.push(c))
      res.on('end', () => resolve({ status: res.statusCode, headers: res.headers, body: Buffer.concat(chunks).toString('utf8') }))
      res.on('error', reject)
    })
    req.on('timeout', () => req.destroy(new Error(`${method} ${pathname} timed out`)))
    req.on('error', reject)
    if (body !== undefined) req.write(body)
    req.end()
  })
}

function bearer (token) {
  return token ? { authorization: `Bearer ${token}` } : {}
}

async function gql (transport, token, query, variables = {}) {
  const res = await transport('POST', '/graphql', {
    headers: { 'content-type': 'application/json', ...bearer(token) },
    body: JSON.stringify({ query, variables })
  })
  let out
  try { out = JSON.parse(res.body) } catch { out = null }
  if (res.status !== 200 || !out) throw new Error(`GraphQL answered HTTP ${res.status}: ${res.body.slice(0, 200)}`)
  if (out.errors && out.errors.length) throw new Error(`GraphQL: ${out.errors.map((e) => e.message).join('; ')}`)
  return out.data
}

// Wiki.js 2 reports most failures as a 200 with responseResult.succeeded = false.
function check (what, result) {
  const r = result && result.responseResult
  if (!r || !r.succeeded) throw new Error(`${what} failed: ${r ? r.message || r.errorCode : 'no response'}`)
  return result
}

// --- Setup and login ------------------------------------------------------------------------

// ready: Wiki.js is up (/healthz is {"ok":true}). setup: the setup wizard answers every path,
// /healthz included, with its HTML page (docs/notes/wikijs-spike.md). down: anything else.
async function siteState (transport) {
  let res
  try { res = await transport('GET', '/healthz') } catch { return 'down' }
  if (res.status !== 200) return 'down'
  try { if (JSON.parse(res.body).ok === true) return 'ready' } catch { /* not JSON */ }
  return /<html/i.test(res.body) ? 'setup' : 'down'
}

async function waitFor (transport, wanted, waitS, sleep) {
  const deadline = Date.now() + waitS * 1000
  for (;;) {
    const state = await siteState(transport)
    if (wanted.includes(state)) return state
    if (Date.now() >= deadline) throw new Error(`Wiki.js not ${wanted.join(' or ')} after ${waitS} s (last: ${state})`)
    await sleep(2000)
  }
}

const LOGIN = `mutation ($username: String!, $password: String!) {
  authentication { login(username: $username, password: $password, strategy: "local") {
    jwt responseResult { succeeded errorCode message } } } }`

async function authenticate (env, transport, sleep) {
  const waitS = Number(env.WIKI_WAIT_S || 300)
  const state = await waitFor(transport, ['ready', 'setup'], waitS, sleep)
  if (env.WIKI_API_KEY) {
    if (state === 'setup') throw new Error('Wiki.js is still in setup mode, so no API key can exist yet: give WIKI_ADMIN_EMAIL and WIKI_ADMIN_PASSWORD instead')
    return { token: env.WIKI_API_KEY, how: 'API key', setup: false }
  }
  if (!env.WIKI_ADMIN_EMAIL || !env.WIKI_ADMIN_PASSWORD) {
    throw new Error('set WIKI_API_KEY, or WIKI_ADMIN_EMAIL and WIKI_ADMIN_PASSWORD')
  }
  if (state === 'setup') {
    const res = await transport('POST', '/finalize', {
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({
        adminEmail: env.WIKI_ADMIN_EMAIL,
        adminPassword: env.WIKI_ADMIN_PASSWORD,
        adminPasswordConfirm: env.WIKI_ADMIN_PASSWORD,
        siteUrl: env.WIKI_SITE_URL || env.WIKI_URL,
        telemetry: false
      })
    })
    let out
    try { out = JSON.parse(res.body) } catch { out = null }
    if (!out || out.ok !== true) throw new Error(`setup failed: ${out ? out.error : `HTTP ${res.status}`}`)
    await waitFor(transport, ['ready'], waitS, sleep) // Wiki.js restarts out of setup mode
  }
  const login = check('login', (await gql(transport, null, LOGIN, {
    username: env.WIKI_ADMIN_EMAIL, password: env.WIKI_ADMIN_PASSWORD
  })).authentication.login)
  return { token: login.jwt, how: 'admin login', setup: state === 'setup' }
}

// --- Pages ----------------------------------------------------------------------------------

const LIST_PAGES = `query ($locale: String) { pages { list(locale: $locale) { id path } } }`
const GET_PAGE = `query ($id: Int!) { pages { single(id: $id) {
  title description content tags { tag } } } }`
const PAGE_ARGS = `content: $content, description: $description, editor: "markdown",
  isPublished: true, isPrivate: false, locale: "${LOCALE}", tags: $tags, title: $title`
const CREATE_PAGE = `mutation ($path: String!, $title: String!, $description: String!,
  $content: String!, $tags: [String]!) {
  pages { create(path: $path, ${PAGE_ARGS}) { responseResult { succeeded errorCode message } } } }`
const UPDATE_PAGE = `mutation ($id: Int!, $title: String!, $description: String!,
  $content: String!, $tags: [String]!) {
  pages { update(id: $id, ${PAGE_ARGS}) { responseResult { succeeded errorCode message } } } }`

function samePage (current, page) {
  const tags = (current.tags || []).map((t) => t.tag).sort()
  return current.title === page.title &&
    current.description === page.description &&
    current.content === page.content &&
    JSON.stringify(tags) === JSON.stringify([...page.tags].sort())
}

async function listPages (transport, token) {
  return (await gql(transport, token, LIST_PAGES, { locale: LOCALE })).pages.list
}

// How often each seed path appears in `list`: every one must be there exactly once.
function pathCheck (list, wanted) {
  const counts = new Map(wanted.map((p) => [p, 0]))
  for (const item of list) if (counts.has(item.path)) counts.set(item.path, counts.get(item.path) + 1)
  return {
    missing: [...counts].filter(([, n]) => n === 0).map(([p]) => p),
    duplicated: [...counts].filter(([, n]) => n > 1).map(([p]) => p)
  }
}

async function seedPages (transport, token, pages) {
  const ids = new Map((await listPages(transport, token)).map((p) => [p.path, p.id]))
  const result = { created: 0, updated: 0, unchanged: 0 }
  for (const page of pages) {
    const vars = { title: page.title, description: page.description, content: page.content, tags: page.tags }
    const id = ids.get(page.path)
    if (id === undefined) {
      check(`create ${page.path}`, (await gql(transport, token, CREATE_PAGE, { ...vars, path: page.path })).pages.create)
      result.created++
      continue
    }
    const current = (await gql(transport, token, GET_PAGE, { id })).pages.single
    if (current && samePage(current, page)) { result.unchanged++; continue }
    check(`update ${page.path}`, (await gql(transport, token, UPDATE_PAGE, { ...vars, id })).pages.update)
    result.updated++
  }
  const after = await listPages(transport, token)
  const { missing, duplicated } = pathCheck(after, pages.map((p) => p.path))
  if (missing.length || duplicated.length) {
    throw new Error(`after loading, missing: [${missing.join(', ')}], duplicated: [${duplicated.join(', ')}]`)
  }
  return { ...result, total: after.length }
}

// --- Assets ---------------------------------------------------------------------------------

const LIST_ASSETS = 'query { assets { list(folderId: 0, kind: ALL) { filename fileSize } } }'

function multipart (name, data, boundary) {
  return Buffer.concat([
    Buffer.from(`--${boundary}\r\nContent-Disposition: form-data; name="mediaUpload"\r\n\r\n{"folderId":0}\r\n` +
      `--${boundary}\r\nContent-Disposition: form-data; name="mediaUpload"; filename="${name}"\r\n` +
      'Content-Type: application/octet-stream\r\n\r\n'),
    data,
    Buffer.from(`\r\n--${boundary}--\r\n`)
  ])
}

// Root-folder assets, by filename. Wiki.js overwrites an asset uploaded again under the same
// name, so a changed file replaces the old one rather than adding a second.
async function seedAssets (transport, token, assets) {
  const listAssets = async () => (await gql(transport, token, LIST_ASSETS)).assets.list
  const current = await listAssets()
  const result = { uploaded: 0, unchanged: 0 }
  for (const a of assets) {
    const found = current.find((c) => c.filename === a.name)
    if (found && found.fileSize === a.data.length) { result.unchanged++; continue }
    const boundary = `seed-${Date.now().toString(16)}`
    const res = await transport('POST', '/u', {
      headers: { 'content-type': `multipart/form-data; boundary=${boundary}`, ...bearer(token) },
      body: multipart(a.name, a.data, boundary)
    })
    if (res.status !== 200) throw new Error(`upload ${a.name} failed: HTTP ${res.status} ${res.body.slice(0, 200)}`)
    result.uploaded++
  }
  const after = await listAssets()
  for (const a of assets) {
    const n = after.filter((c) => c.filename === a.name).length
    if (n !== 1) throw new Error(`after uploading, asset ${a.name} is there ${n} times`)
  }
  return result
}

// --- Main -----------------------------------------------------------------------------------

async function main (env = process.env, deps = {}) {
  if (!env.WIKI_URL) throw new Error('WIKI_URL is required, e.g. http://localhost:3000')
  const seed = loadSeed(env.SEED_DIR || __dirname) // fail on a bad file before touching the wiki
  const transport = deps.transport || nodeTransport(env)
  const sleep = deps.sleep || ((ms) => new Promise((resolve) => setTimeout(resolve, ms)))
  const auth = await authenticate(env, transport, sleep)
  const assets = await seedAssets(transport, auth.token, seed.assets)
  const pages = await seedPages(transport, auth.token, seed.pages)
  return { url: env.WIKI_URL, auth: auth.how, setup: auth.setup, seedPages: seed.pages.length, pages, assets }
}

if (require.main === module) {
  main().then((r) => {
    console.log(`seed: ${r.url} (${r.auth}${r.setup ? '; finished the setup wizard first' : ''})`)
    console.log(`seed: assets: ${r.assets.uploaded} uploaded, ${r.assets.unchanged} unchanged`)
    console.log(`seed: pages: ${r.pages.created} created, ${r.pages.updated} updated, ${r.pages.unchanged} unchanged; ` +
      `all ${r.seedPages} seed paths present once; the wiki has ${r.pages.total} pages`)
  }).catch((err) => {
    console.error(`seed: ${err.message}`)
    process.exit(1)
  })
}

module.exports = {
  BANNER, LOCALE, MAX_CONTENT_BYTES, reservedPath, parsePage, loadSeed, pinnedLookup, nodeTransport, gql, check,
  siteState, authenticate, seedPages, seedAssets, multipart, pathCheck, main, LIST_PAGES, GET_PAGE, CREATE_PAGE, UPDATE_PAGE
}
