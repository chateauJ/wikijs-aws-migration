// Unit tests for infra/target/data/db-bootstrap.js (the one-off ECS task, Issue #7).
// No database: `pg` is a fake. The real driver path is covered by scripts/wikijs-spike/run.sh.
'use strict'

const test = require('node:test')
const assert = require('node:assert')
const path = require('node:path')

process.env.DB_BOOTSTRAP_TEST = '1'
const bootstrap = require(path.join(__dirname, '..', 'infra', 'target', 'data', 'db-bootstrap.js'))

// Same escaping rules as pg.Client (identifiers in "", literals in '' with '' doubling).
const esc = {
  escapeIdentifier: (s) => '"' + s.replace(/"/g, '""') + '"',
  escapeLiteral: (s) => "'" + s.replace(/'/g, "''") + "'"
}

const BODY = 'MIIBszCCAVmgAwIBAgIUQ' + 'A'.repeat(100)

test('caPem wraps a bare body in 64-character lines', () => {
  const pem = bootstrap.caPem(BODY)
  const lines = pem.trim().split('\n')
  assert.strictEqual(lines[0], '-----BEGIN CERTIFICATE-----')
  assert.strictEqual(lines.at(-1), '-----END CERTIFICATE-----')
  assert.ok(lines.slice(1, -1).every((l) => l.length <= 64))
  assert.strictEqual(lines.slice(1, -1).join(''), BODY)
})

test('caPem accepts a full PEM with line breaks too', () => {
  const full = '-----BEGIN CERTIFICATE-----\n' + BODY.slice(0, 64) + '\n' + BODY.slice(64) + '\n-----END CERTIFICATE-----\n'
  assert.strictEqual(bootstrap.caPem(full), bootstrap.caPem(BODY))
})

test('caPem refuses an empty CA rather than skipping verification', () => {
  assert.throws(() => bootstrap.caPem(''), /DB_SSL_CA is empty/)
  assert.throws(() => bootstrap.caPem('-----BEGIN CERTIFICATE-----\n-----END CERTIFICATE-----'), /empty/)
})

test('roleStatements creates, then alters, the role', () => {
  const created = bootstrap.roleStatements(esc, 'wikijs', 'pw', 'wiki', false)
  assert.deepStrictEqual(created, [
    `CREATE ROLE "wikijs" WITH LOGIN PASSWORD 'pw'`,
    'GRANT "wikijs" TO CURRENT_USER',
    'ALTER DATABASE "wiki" OWNER TO "wikijs"'
  ])
  assert.match(bootstrap.roleStatements(esc, 'wikijs', 'pw', 'wiki', true)[0], /^ALTER ROLE "wikijs"/)
})

test('roleStatements escapes identifiers and the password', () => {
  const [role, grant] = bootstrap.roleStatements(esc, 'a"b', "it's", 'wiki', false)
  assert.strictEqual(role, `CREATE ROLE "a""b" WITH LOGIN PASSWORD 'it''s'`)
  assert.strictEqual(grant, 'GRANT "a""b" TO CURRENT_USER')
})

const ENV = {
  DB_HOST: 'db.example.internal',
  DB_NAME: 'wiki',
  DB_SSL_CA: BODY,
  MASTER_USER: 'master',
  MASTER_PASS: 'master-pw',
  DB_USER: 'wikijs',
  DB_PASS: 'app-pw'
}

function fakePg (roleExists, hasSettings = false) {
  const clients = []
  class Client {
    constructor (config) { this.config = config; this.sql = []; this.ended = false; clients.push(this) }
    async connect () {}
    async end () { this.ended = true }
    escapeIdentifier (s) { return esc.escapeIdentifier(s) }
    escapeLiteral (s) { return esc.escapeLiteral(s) }
    async query (sql, params) {
      this.sql.push(sql)
      if (sql.startsWith('SELECT 1 FROM pg_roles')) {
        assert.deepStrictEqual(params, ['wikijs'])
        return { rowCount: roleExists ? 1 : 0, rows: [] }
      }
      if (sql === 'SHOW server_version') return { rows: [{ server_version: '16.13' }] }
      if (sql.startsWith('SELECT current_user')) return { rows: [{ role: 'wikijs', owner: 'wikijs', ssl: true, has_settings: hasSettings }] }
      return { rowCount: 0, rows: [] }
    }
  }
  return { Client, clients }
}

test('main runs the role SQL as master, then logs in as the app over verified TLS', async () => {
  const pg = fakePg(false)
  const result = await bootstrap.main(ENV, pg)
  assert.deepStrictEqual(result, {
    role: 'wikijs',
    role_created: true,
    database_owner: 'wikijs',
    app_login_tls: true,
    server_version: '16.13',
    offline_mode: 'skipped: no settings table yet (Wiki.js has not booted on this DB)'
  })
  const [master, app] = pg.clients
  assert.strictEqual(master.config.user, 'master')
  assert.strictEqual(app.config.user, 'wikijs')
  assert.strictEqual(app.config.password, 'app-pw')
  for (const c of pg.clients) {
    assert.strictEqual(c.config.ssl.rejectUnauthorized, true)
    assert.match(c.config.ssl.ca, /^-----BEGIN CERTIFICATE-----/)
    assert.strictEqual(c.config.port, 5432)
    assert.ok(c.ended, 'connection closed')
  }
  assert.ok(master.sql.some((s) => s.startsWith('CREATE ROLE "wikijs"')))
  assert.ok(!JSON.stringify(result).includes('pw'), 'no secret in the result')
})

test('main alters an existing role and reports role_created false', async () => {
  const pg = fakePg(true)
  const result = await bootstrap.main({ ...ENV, DB_PORT: '6543' }, pg)
  assert.strictEqual(result.role_created, false)
  assert.ok(pg.clients[0].sql.some((s) => s.startsWith('ALTER ROLE "wikijs"')))
  assert.strictEqual(pg.clients[0].config.port, 6543)
})

test('main turns on offline mode as the app login once the settings table exists', async () => {
  const pg = fakePg(true, true)
  const result = await bootstrap.main(ENV, pg)
  assert.strictEqual(result.offline_mode, 'set')
  const [master, app] = pg.clients
  assert.ok(app.sql.includes(bootstrap.OFFLINE_SQL), 'upsert runs on the app connection')
  assert.ok(!master.sql.includes(bootstrap.OFFLINE_SQL), 'not as master')
  assert.match(bootstrap.OFFLINE_SQL, /'offline', '\{"v": true\}'/)
  assert.match(bootstrap.OFFLINE_SQL, /ON CONFLICT \(key\) DO UPDATE/)
})

test('main closes the master connection when a statement fails', async () => {
  const pg = fakePg(false)
  const failing = class extends pg.Client {
    async query (sql, params) {
      if (sql.startsWith('GRANT')) throw new Error('permission denied')
      return super.query(sql, params)
    }
  }
  await assert.rejects(bootstrap.main(ENV, { Client: failing }), /permission denied/)
  assert.ok(pg.clients[0].ended)
  assert.strictEqual(pg.clients.length, 1, 'no app login after a failure')
})

test('main refuses to start with missing environment', async () => {
  const { DB_SSL_CA, MASTER_PASS, ...partial } = ENV
  await assert.rejects(bootstrap.main(partial, fakePg(false)), /missing environment: DB_SSL_CA, MASTER_PASS/)
})
