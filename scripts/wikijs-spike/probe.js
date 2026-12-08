// Issue #7 spike probe. Runs inside the spike network (Node 24 fetch, no dependencies).
//   status <host>              HTTP codes for /healthz and / (e.g. during setup mode)
//   wait <host> [seconds]      poll /healthz until 200 {ok:true}
//   setup <host>               finish the setup wizard (synthetic admin)
//   ha <writer> <reader>       edit a page on <writer>, poll <reader> for the new text
//   egress                     try to reach the internet (must fail)
'use strict'

const ADMIN = { email: 'spike-admin@example.com', password: 'spike-Admin-password-1' }
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))

async function get (url, opts = {}) {
  try {
    const res = await fetch(url, { signal: AbortSignal.timeout(5000), ...opts })
    return { code: res.status, body: await res.text() }
  } catch (err) {
    return { code: 0, body: String(err.cause || err) }
  }
}

async function gql (host, query, jwt) {
  const res = await fetch(`http://${host}:3000/graphql`, {
    method: 'POST',
    headers: { 'content-type': 'application/json', ...(jwt ? { authorization: `Bearer ${jwt}` } : {}) },
    body: JSON.stringify({ query })
  })
  const json = await res.json()
  if (json.errors) throw new Error(JSON.stringify(json.errors))
  return json.data
}

const commands = {
  async status (host) {
    const health = await get(`http://${host}:3000/healthz`)
    const root = await get(`http://${host}:3000/`)
    return { host, healthz: health.code, healthz_body: health.body.slice(0, 80), root: root.code }
  },

  async wait (host, seconds = '120') {
    const start = Date.now()
    while (Date.now() - start < Number(seconds) * 1000) {
      const r = await get(`http://${host}:3000/healthz`)
      if (r.code === 200 && r.body.includes('"ok":true')) {
        return { host, healthy_after_s: Math.round((Date.now() - start) / 1000) }
      }
      await sleep(1000)
    }
    throw new Error(`${host} not healthy after ${seconds}s`)
  },

  async setup (host) {
    const res = await fetch(`http://${host}:3000/finalize`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({
        adminEmail: ADMIN.email,
        adminPassword: ADMIN.password,
        adminPasswordConfirm: ADMIN.password,
        siteUrl: 'https://wiki.example.com',
        telemetry: false
      })
    })
    const json = await res.json()
    if (!json.ok) throw new Error(`setup failed: ${json.error}`)
    return { host, setup: 'ok' }
  },

  async ha (writer, reader) {
    const login = await gql(writer, `mutation { authentication { login(username: "${ADMIN.email}",
      password: "${ADMIN.password}", strategy: "local") { jwt responseResult { succeeded message } } } }`)
    const jwt = login.authentication.login.jwt
    if (!jwt) throw new Error(`login failed: ${JSON.stringify(login)}`)

    const path = `spike/ha-${Date.now()}`
    const v1 = `marker-v1-${Date.now()}`
    const created = await gql(writer, `mutation { pages { create(content: "${v1}", description: "",
      editor: "markdown", isPublished: true, isPrivate: false, locale: "en", path: "${path}",
      tags: [], title: "HA spike") { responseResult { succeeded message } page { id } } } }`, jwt)
    const id = created.pages.create.page.id

    // updatePage treats a missing isPublished as false, so every field is passed again.
    // Read v1 on the reader first, so it holds the page in its local render cache.
    let read = await get(`http://${reader}:3000/${path}`)
    if (!read.body.includes(v1)) throw new Error(`reader did not serve v1 (HTTP ${read.code})`)

    const v2 = `marker-v2-${Date.now()}`
    const updated = await gql(writer, `mutation { pages { update(id: ${id}, content: "${v2}", description: "",
      editor: "markdown", isPublished: true, isPrivate: false, locale: "en", path: "${path}",
      tags: [], title: "HA spike") {
      responseResult { succeeded message } } } }`, jwt)
    if (!updated.pages.update.responseResult.succeeded) throw new Error(JSON.stringify(updated))

    const start = Date.now()
    while (Date.now() - start < 15000) {
      read = await get(`http://${reader}:3000/${path}`)
      if (read.body.includes(v2)) return { writer, reader, path, reader_fresh: true, after_ms: Date.now() - start }
      await sleep(500)
    }
    return { writer, reader, path, reader_fresh: false, stale_for_ms: Date.now() - start, still_v1: read.body.includes(v1) }
  },

  async egress () {
    const out = {}
    for (const url of ['https://graph.requarks.io', 'https://example.com', 'https://registry-1.docker.io/v2/']) {
      const r = await get(url)
      out[url] = r.code === 0 ? `blocked (${r.body.slice(0, 60)})` : `REACHABLE HTTP ${r.code}`
    }
    return out
  }
}

const [cmd, ...args] = process.argv.slice(2)
if (!commands[cmd]) {
  console.error(`usage: probe.js ${Object.keys(commands).join('|')} ...`)
  process.exit(2)
}
commands[cmd](...args)
  .then((r) => console.log(JSON.stringify(r)))
  .catch((err) => { console.error(`probe ${cmd} failed: ${err.message}`); process.exit(1) })
