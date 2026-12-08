// db-bootstrap: create or update the Wiki.js DB role from inside the VPC (Issue #7).
//
// Runs as a one-off ECS task on the mirrored Wiki.js image (`node -e <this file>` from
// /wiki), so it uses the image's own `pg` driver and needs nothing else. It replaces the
// #6 Lambda, whose Hyperplane ENIs held up `make down` for ~18 minutes.
//
// Runs with the app security group in the private-app subnets, so a successful run also
// proves that the app SG reaches RDS on 5432. Idempotent: safe to run on every target-up.
//
// Environment (ECS injects the secrets; nothing here calls AWS):
//   DB_HOST, DB_PORT, DB_NAME  RDS endpoint and the wiki database
//   DB_SSL_CA                  RDS CA certificate body, the same value Wiki.js takes
//   MASTER_USER, MASTER_PASS   RDS-managed master secret (username, password keys)
//   DB_USER, DB_PASS           app secret (username, password keys)
// Prints one JSON line with no secret values; exits non-zero on any failure.

'use strict'

// Same format Wiki.js accepts in DB_SSL_CA (server/core/db.js): the base64 body of one
// PEM certificate, with or without the BEGIN/END lines and line breaks.
function caPem (body) {
  const b64 = String(body || '')
    .replace(/-----(BEGIN|END) CERTIFICATE-----/g, '')
    .replace(/\s+/g, '')
  if (!b64) throw new Error('DB_SSL_CA is empty: refusing to connect without verifying the server certificate')
  return '-----BEGIN CERTIFICATE-----\n' + b64.match(/.{1,64}/g).join('\n') + '\n-----END CERTIFICATE-----\n'
}

// SQL run as the master user. `esc` provides escapeIdentifier/escapeLiteral (pg.Client).
function roleStatements (esc, appUser, password, dbName, exists) {
  const role = esc.escapeIdentifier(appUser)
  return [
    `${exists ? 'ALTER' : 'CREATE'} ROLE ${role} WITH LOGIN PASSWORD ${esc.escapeLiteral(password)}`,
    // Membership lets the master user (and DMS in #9, which connects as master) work on
    // the tables Wiki.js creates. RDS masters aren't superusers, so they need this.
    `GRANT ${role} TO CURRENT_USER`,
    // Owning the database gives the app the public schema too (owned by
    // pg_database_owner since PostgreSQL 15), where Wiki.js creates its tables.
    `ALTER DATABASE ${esc.escapeIdentifier(dbName)} OWNER TO ${role}`
  ]
}

function required (env, names) {
  const missing = names.filter((n) => !env[n])
  if (missing.length) throw new Error(`missing environment: ${missing.join(', ')}`)
}

async function main (env, pg) {
  required(env, ['DB_HOST', 'DB_NAME', 'DB_SSL_CA', 'MASTER_USER', 'MASTER_PASS', 'DB_USER', 'DB_PASS'])
  const ssl = { ca: caPem(env.DB_SSL_CA), rejectUnauthorized: true } // verifies chain and hostname
  const base = {
    host: env.DB_HOST,
    port: Number(env.DB_PORT || 5432),
    database: env.DB_NAME,
    ssl,
    connectionTimeoutMillis: 15000
  }

  const master = new pg.Client({ ...base, user: env.MASTER_USER, password: env.MASTER_PASS })
  await master.connect()
  let exists, serverVersion
  try {
    exists = (await master.query('SELECT 1 FROM pg_roles WHERE rolname = $1', [env.DB_USER])).rowCount > 0
    for (const sql of roleStatements(master, env.DB_USER, env.DB_PASS, env.DB_NAME, exists)) {
      await master.query(sql)
    }
    serverVersion = (await master.query('SHOW server_version')).rows[0].server_version
  } finally {
    await master.end()
  }

  // Prove the app login itself works, over TLS, through the app security group.
  const app = new pg.Client({ ...base, user: env.DB_USER, password: env.DB_PASS })
  await app.connect()
  let row
  try {
    row = (await app.query(
      'SELECT current_user AS role, pg_get_userbyid(d.datdba) AS owner, s.ssl ' +
      'FROM pg_database d, pg_stat_ssl s ' +
      'WHERE d.datname = current_database() AND s.pid = pg_backend_pid()'
    )).rows[0]
  } finally {
    await app.end()
  }

  return {
    role: row.role,
    role_created: !exists,
    database_owner: row.owner,
    app_login_tls: row.ssl,
    server_version: serverVersion
  }
}

if (process.env.DB_BOOTSTRAP_TEST === '1') {
  module.exports = { caPem, roleStatements, required, main } // tests/db_bootstrap.test.js
} else {
  // `node -e` (the ECS command, run from /wiki so `pg` resolves to the image's driver).
  main(process.env, require('pg'))
    .then((result) => { console.log(JSON.stringify(result)) })
    .catch((err) => { console.error(`db-bootstrap failed: ${err.message}`); process.exit(1) })
}
