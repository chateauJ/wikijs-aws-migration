// Unit tests for infra/target/dms/migrate-task.js (the wikijs-migrate ECS task, Issue #9).
// No database: `pg` is a fake that records every connection and query. The SQL files the
// task runs are tested on a real PostgreSQL by tests/migrate_sql_test.sh.
'use strict'

const test = require('node:test')
const assert = require('node:assert')
const path = require('node:path')

process.env.MIGRATE_TASK_TEST = '1'
const task = require(path.join(__dirname, '..', 'infra', 'target', 'dms', 'migrate-task.js'))

const PEM = '-----BEGIN CERTIFICATE-----\nMIIBszCCAVmgAwIBAgIUQ\n-----END CERTIFICATE-----\n'
const ENV = {
  DB_HOST: 'wikijs.abc.us-west-2.rds.amazonaws.com',
  DB_PORT: '5432',
  DB_NAME: 'wiki',
  DB_SSL_CA_PEM: PEM,
  MASTER_USER: 'wikiadmin',
  MASTER_PASS: 'master-pw',
  DMS_USER: 'dms',
  DMS_PASS: "dms-pw'1",
  PREPARE_SQL: '-- prepare.sql',
  FINALIZE_SQL: '-- finalize.sql',
  SYNC_SEQUENCES_SQL: '-- sync.sql',
  COUNTS_SQL: '-- counts.sql'
}

// fakePg(answer): answer(user, sql, params) returns a pg result (or an array of them, as pg
// does for a multi-statement string) or throws. Every connection and query is logged.
function fakePg (answer) {
  const log = { clients: [], queries: [] }
  class Client {
    constructor (opts) { this.opts = opts; this.ended = false; log.clients.push(this) }
    async connect () {}
    async end () { this.ended = true }
    async query (sql, params) {
      log.queries.push({ user: this.opts.user, sql, params })
      return answer(this.opts.user, sql, params)
    }
    escapeIdentifier (s) { return '"' + s.replace(/"/g, '""') + '"' }
    escapeLiteral (s) { return "'" + s.replace(/'/g, "''") + "'" }
  }
  return { pg: { Client }, log }
}

const rows = (...r) => ({ rows: r, rowCount: r.length })

// A database where the dms role does or doesn't exist yet.
function database ({ dmsExists = false, prepareFails = false } = {}) {
  return (user, sql) => {
    if (sql.startsWith('SELECT pg_get_userbyid')) return rows({ owner: 'wikijs' })
    if (sql.startsWith('SELECT 1 FROM pg_roles')) return dmsExists ? rows({ '?column?': 1 }) : rows()
    if (sql === ENV.PREPARE_SQL) {
      if (prepareFails) throw new Error('no tables in schema public: start Wiki.js once')
      return [rows(), rows(), rows({ tables_emptied: '30', lob_columns_relaxed: '16' })]
    }
    if (sql === ENV.FINALIZE_SQL) return [rows(), rows({ lob_columns_not_null: '16', offline: '{"v": true}' })]
    if (sql === ENV.SYNC_SEQUENCES_SQL) return [rows(), rows({ sequences_synced: '16' })]
    if (sql === ENV.COUNTS_SQL) return [rows(), rows(), rows(), rows({ coalesce: [{ table: 'pages', rows: 3, checksum: 'abc' }] })]
    if (sql.includes("current_setting('session_replication_role')")) return rows({ role: 'replica', ssl: true })
    return rows()
  }
}

test('MODE must be one of the four modes', async () => {
  const { pg } = fakePg(database())
  await assert.rejects(task.main({ ...ENV }, pg), /MODE must be one of prepare, finalize, counts, watch \(got: none\)/)
  await assert.rejects(task.main({ ...ENV, MODE: 'toString' }, pg), /MODE must be one of/)
})

test('refuses to connect without a CA to verify RDS against', async () => {
  const { pg, log } = fakePg(database())
  await assert.rejects(task.main({ ...ENV, MODE: 'counts', DB_SSL_CA_PEM: '' }, pg), /missing environment: DB_SSL_CA_PEM/)
  await assert.rejects(task.main({ ...ENV, MODE: 'counts', DB_SSL_CA_PEM: 'not a cert' }, pg), /refusing to connect/)
  assert.strictEqual(log.clients.length, 0)
})

test('dmsRoleStatements creates or alters the login, grants the table owner and rds_superuser', () => {
  const esc = fakePg(database()).pg.Client.prototype
  assert.deepStrictEqual(task.dmsRoleStatements(esc, 'dms', "p'w", 'wikijs', false), [
    `CREATE ROLE "dms" WITH LOGIN PASSWORD 'p''w'`,
    'GRANT "wikijs" TO "dms"',
    'GRANT rds_superuser TO "dms"'
  ])
  assert.match(task.dmsRoleStatements(esc, 'd"ms', 'pw', 'wikijs', true)[0], /^ALTER ROLE "d""ms" WITH LOGIN/)
})

test('prepare: creates the DMS login, runs the SQL, then logs in as DMS with FK checks off', async () => {
  const { pg, log } = fakePg(database())
  const out = await task.main({ ...ENV, MODE: 'prepare' }, pg)
  assert.deepStrictEqual(out, {
    mode: 'prepare',
    dms_role_created: true,
    tables_owner: 'wikijs',
    tables_emptied: 30,
    lob_columns_relaxed: 16,
    dms_login_tls: true,
    dms_fk_checks_off: true
  })
  const master = log.queries.filter((q) => q.user === 'wikiadmin').map((q) => q.sql)
  assert.ok(master.indexOf(`CREATE ROLE "dms" WITH LOGIN PASSWORD 'dms-pw''1'`) < master.indexOf(ENV.PREPARE_SQL),
    'the login exists before the SQL runs')
  assert.ok(master.indexOf(ENV.PREPARE_SQL) < master.indexOf('GRANT USAGE, CREATE ON SCHEMA awsdms TO "dms"'),
    'the control schema is granted after prepare.sql creates it')
  assert.deepStrictEqual(log.queries.filter((q) => q.user === 'dms').map((q) => q.sql)[0], 'SET session_replication_role = replica')
  for (const c of log.clients) {
    assert.deepStrictEqual(c.opts.ssl, { ca: PEM, rejectUnauthorized: true })
    assert.strictEqual(c.opts.host, ENV.DB_HOST)
    assert.ok(c.ended, 'every connection is closed')
  }
  assert.deepStrictEqual(log.clients.map((c) => c.opts.user), ['wikiadmin', 'dms'])
})

test('prepare: an existing DMS login gets ALTER, not CREATE', async () => {
  const { pg, log } = fakePg(database({ dmsExists: true }))
  const out = await task.main({ ...ENV, MODE: 'prepare' }, pg)
  assert.strictEqual(out.dms_role_created, false)
  assert.ok(log.queries.some((q) => q.sql.startsWith('ALTER ROLE "dms" WITH LOGIN')))
})

test('prepare: a failing prepare.sql fails the task and never logs in as DMS', async () => {
  const { pg, log } = fakePg(database({ prepareFails: true }))
  await assert.rejects(task.main({ ...ENV, MODE: 'prepare' }, pg), /start Wiki.js once/)
  assert.deepStrictEqual(log.clients.map((c) => [c.opts.user, c.ended]), [['wikiadmin', true]])
})

test('finalize: finalize.sql, then sync-sequences.sql, then the DMS login is closed', async () => {
  const { pg, log } = fakePg(database({ dmsExists: true }))
  const out = await task.main({ ...ENV, MODE: 'finalize' }, pg)
  assert.deepStrictEqual(out, {
    mode: 'finalize', lob_columns_not_null: 16, offline_setting: '{"v": true}', sequences_synced: 16, dms_login: 'disabled'
  })
  const sql = log.queries.map((q) => q.sql)
  assert.ok(sql.indexOf(ENV.FINALIZE_SQL) < sql.indexOf(ENV.SYNC_SEQUENCES_SQL))
  assert.strictEqual(sql.at(-1), 'ALTER ROLE "dms" NOLOGIN')
  assert.ok(log.queries.every((q) => q.user === 'wikiadmin'))
})

test('finalize: no DMS login to close is fine', async () => {
  const { pg, log } = fakePg(database())
  assert.strictEqual((await task.main({ ...ENV, MODE: 'finalize' }, pg)).dms_login, 'absent')
  assert.ok(!log.queries.some((q) => q.sql.includes('NOLOGIN')))
})

test('counts: returns the json value of the SQL file\'s last statement', async () => {
  const { pg } = fakePg(database())
  assert.deepStrictEqual(await task.main({ ...ENV, MODE: 'counts' }, pg),
    { mode: 'counts', tables: [{ table: 'pages', rows: 3, checksum: 'abc' }] })
})

test('watch: polls until the marker shows up, with the database clock', async () => {
  let polls = 0
  const { pg, log } = fakePg((user, sql) => {
    polls++
    return rows({ at: `2026-12-09T10:00:0${polls}.000000Z`, page_id: polls < 3 ? null : 1 })
  })
  const waits = []
  const out = await task.modes.watch({ ...ENV, MARKER: 'cdc-probe-x' }, pg, async (ms) => { waits.push(ms) })
  assert.deepStrictEqual(out, {
    marker: 'cdc-probe-x', page_id: 1, first_poll_at: '2026-12-09T10:00:01.000000Z', seen_at: '2026-12-09T10:00:03.000000Z', polls: 3
  })
  assert.deepStrictEqual(waits, [100, 100])
  assert.deepStrictEqual(log.queries[0], { user: 'wikiadmin', sql: task.WATCH_SQL, params: ['cdc-probe-x'] })
})

test('watch: gives up after WATCH_TIMEOUT_S', async () => {
  const { pg, log } = fakePg(() => rows({ at: '2026-12-09T10:00:00.000000Z', page_id: null }))
  await assert.rejects(task.modes.watch({ ...ENV, MARKER: 'cdc-probe-x', WATCH_TIMEOUT_S: '0' }, pg, async () => {}),
    /cdc-probe-x not on RDS after 0 s \(1 polls\)/)
  assert.ok(log.clients[0].ended)
})
