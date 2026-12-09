// wikijs-migrate: one-off ECS task for the DMS migration (Issue #9), started by
// scripts/run-task.sh. Same pattern as infra/target/data/db-bootstrap.js: `node -e <this file>`
// from /wiki on the mirrored Wiki.js image (so it uses the image's `pg` driver), in the
// private-app subnets with the app security group, which RDS admits. It makes no AWS calls:
// ECS injects the secrets.
//
// MODE (a container override per run):
//   prepare   make migrate-start, Wiki.js parked: create or update the DMS target login, run
//             scripts/migrate-prepare.sql, then log in as DMS and do what its AfterConnectScript does
//   finalize  make migrate-stop, DMS task stopped: scripts/migrate-finalize.sql, then
//             scripts/sync-sequences.sql, then close the DMS login
//   counts    make verify-data: scripts/table-counts.sql (legacy runs the same file)
//   watch     make cdc-lag: poll RDS until MARKER shows up in a page's content
//
// Environment: DB_HOST, DB_PORT, DB_NAME, DB_SSL_CA_PEM (the pinned RDS CA root, PEM);
//   MASTER_USER, MASTER_PASS (RDS-managed master secret); DMS_USER, DMS_PASS (DMS target
//   secret); PREPARE_SQL, FINALIZE_SQL, SYNC_SEQUENCES_SQL, COUNTS_SQL (the files above);
//   MODE; MARKER, WATCH_TIMEOUT_S, WATCH_INTERVAL_MS (watch).
// Prints one JSON line with no secret values; exits non-zero on any failure.

'use strict'

function required (env, names) {
  const missing = names.filter((n) => !env[n])
  if (missing.length) throw new Error(`missing environment: ${missing.join(', ')}`)
}

async function withClient (pg, env, user, password, fn) {
  if (!String(env.DB_SSL_CA_PEM || '').includes('BEGIN CERTIFICATE')) {
    throw new Error('DB_SSL_CA_PEM is empty: refusing to connect without verifying the server certificate')
  }
  const db = new pg.Client({
    host: env.DB_HOST,
    port: Number(env.DB_PORT || 5432),
    database: env.DB_NAME,
    user,
    password,
    ssl: { ca: env.DB_SSL_CA_PEM, rejectUnauthorized: true }, // verifies chain and hostname
    connectionTimeoutMillis: 15000
  })
  await db.connect()
  try {
    return await fn(db)
  } finally {
    await db.end()
  }
}

// A query string with several statements runs as one implicit transaction and returns one
// result per statement; the scripts end with the SELECT that reports what they did.
const lastRow = (res) => (Array.isArray(res) ? res[res.length - 1] : res).rows[0]

// Run as the master user. `esc` provides escapeIdentifier/escapeLiteral (pg.Client).
function dmsRoleStatements (esc, user, password, tablesOwner, exists) {
  const role = esc.escapeIdentifier(user)
  return [
    `${exists ? 'ALTER' : 'CREATE'} ROLE ${role} WITH LOGIN PASSWORD ${esc.escapeLiteral(password)}`,
    // The app role owns every Wiki.js table; DMS truncates, inserts, updates and deletes
    // through this membership.
    `GRANT ${esc.escapeIdentifier(tablesOwner)} TO ${role}`,
    // On RDS only rds_superuser members may SET session_replication_role, which the target
    // endpoint's AfterConnectScript does to turn foreign key checks off for DMS's sessions.
    `GRANT rds_superuser TO ${role}`
  ]
}

const WATCH_SQL =
  `SELECT to_char(clock_timestamp() AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') AS at, ` +
  '(SELECT id FROM pages WHERE strpos(content, $1) > 0 LIMIT 1) AS page_id'

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))

const modes = {
  async prepare (env, pg) {
    required(env, ['MASTER_USER', 'MASTER_PASS', 'DMS_USER', 'DMS_PASS', 'PREPARE_SQL'])
    const result = await withClient(pg, env, env.MASTER_USER, env.MASTER_PASS, async (db) => {
      const owner = (await db.query(
        'SELECT pg_get_userbyid(datdba) AS owner FROM pg_database WHERE datname = current_database()'
      )).rows[0].owner
      const exists = (await db.query('SELECT 1 FROM pg_roles WHERE rolname = $1', [env.DMS_USER])).rowCount > 0
      for (const sql of dmsRoleStatements(db, env.DMS_USER, env.DMS_PASS, owner, exists)) {
        await db.query(sql)
      }
      const summary = lastRow(await db.query(env.PREPARE_SQL))
      await db.query(`GRANT USAGE, CREATE ON SCHEMA awsdms TO ${db.escapeIdentifier(env.DMS_USER)}`)
      return {
        dms_role_created: !exists,
        tables_owner: owner,
        tables_emptied: Number(summary.tables_emptied),
        lob_columns_relaxed: Number(summary.lob_columns_relaxed)
      }
    })
    // Log in the way DMS will, over verified TLS, and run its AfterConnectScript.
    const login = await withClient(pg, env, env.DMS_USER, env.DMS_PASS, async (db) => {
      await db.query('SET session_replication_role = replica')
      return (await db.query(
        "SELECT current_setting('session_replication_role') AS role, s.ssl FROM pg_stat_ssl s WHERE s.pid = pg_backend_pid()"
      )).rows[0]
    })
    return { ...result, dms_login_tls: login.ssl, dms_fk_checks_off: login.role === 'replica' }
  },

  async finalize (env, pg) {
    required(env, ['MASTER_USER', 'MASTER_PASS', 'DMS_USER', 'FINALIZE_SQL', 'SYNC_SEQUENCES_SQL'])
    return withClient(pg, env, env.MASTER_USER, env.MASTER_PASS, async (db) => {
      const done = lastRow(await db.query(env.FINALIZE_SQL))
      const seqs = lastRow(await db.query(env.SYNC_SEQUENCES_SQL))
      const exists = (await db.query('SELECT 1 FROM pg_roles WHERE rolname = $1', [env.DMS_USER])).rowCount > 0
      if (exists) await db.query(`ALTER ROLE ${db.escapeIdentifier(env.DMS_USER)} NOLOGIN`)
      return {
        lob_columns_not_null: Number(done.lob_columns_not_null),
        offline_setting: done.offline,
        sequences_synced: Number(seqs.sequences_synced),
        dms_login: exists ? 'disabled' : 'absent'
      }
    })
  },

  async counts (env, pg) {
    required(env, ['MASTER_USER', 'MASTER_PASS', 'COUNTS_SQL'])
    return withClient(pg, env, env.MASTER_USER, env.MASTER_PASS, async (db) => {
      return { tables: Object.values(lastRow(await db.query(env.COUNTS_SQL)))[0] }
    })
  },

  async watch (env, pg, wait = sleep) {
    required(env, ['MASTER_USER', 'MASTER_PASS', 'MARKER'])
    const timeoutMs = Number(env.WATCH_TIMEOUT_S || 120) * 1000
    const intervalMs = Number(env.WATCH_INTERVAL_MS || 100)
    return withClient(pg, env, env.MASTER_USER, env.MASTER_PASS, async (db) => {
      const deadline = Date.now() + timeoutMs
      let firstPollAt = null
      for (let polls = 1; ; polls++) {
        const row = (await db.query(WATCH_SQL, [env.MARKER])).rows[0]
        firstPollAt = firstPollAt || row.at
        if (row.page_id !== null) {
          return { marker: env.MARKER, page_id: row.page_id, first_poll_at: firstPollAt, seen_at: row.at, polls }
        }
        if (Date.now() >= deadline) throw new Error(`${env.MARKER} not on RDS after ${timeoutMs / 1000} s (${polls} polls)`)
        await wait(intervalMs)
      }
    })
  }
}

async function main (env, pg) {
  if (!Object.hasOwn(modes, env.MODE || '')) {
    throw new Error(`MODE must be one of ${Object.keys(modes).join(', ')} (got: ${env.MODE || 'none'})`)
  }
  required(env, ['DB_HOST', 'DB_NAME', 'DB_SSL_CA_PEM'])
  return { mode: env.MODE, ...(await modes[env.MODE](env, pg)) }
}

if (process.env.MIGRATE_TASK_TEST === '1') {
  module.exports = { dmsRoleStatements, main, modes, WATCH_SQL } // tests/migrate_task.test.js
} else {
  main(process.env, require('pg'))
    .then((result) => { console.log(JSON.stringify(result)) })
    .catch((err) => { console.error(`migrate-task failed: ${err.message}`); process.exit(1) })
}
