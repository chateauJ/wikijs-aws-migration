#!/usr/bin/env bash
# Tests for the migration SQL (Issue #9) on a real PostgreSQL 16, in Docker:
#   scripts/migrate-prepare.sql, scripts/migrate-finalize.sql, scripts/sync-sequences.sql,
#   scripts/table-counts.sql
# against the real Wiki.js 2.5.315 schema (tests/fixtures) and synthetic data. Between
# prepare and finalize it copies legacy -> target the way DMS writes: FK checks off
# (session_replication_role = replica), child tables before parents, and each row first
# without its LOB values, then an UPDATE that fills them in.
# The SQL runs as `rdsmaster`, a non-superuser member of the table owner `wikijs`, like the
# RDS master after db-bootstrap, so it also proves the SQL needs no superuser.
# Needs Docker; skips without it unless REQUIRE_DOCKER=1 (CI sets it).
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
image=postgres:16.16-alpine # same release as legacy/docker-compose.yml (that pin is arm64-only)

if ! docker info >/dev/null 2>&1; then
  [ "${REQUIRE_DOCKER:-0}" = 1 ] && { echo "FAIL: Docker is required (REQUIRE_DOCKER=1)" >&2; exit 1; }
  echo "SKIP: migrate_sql_test.sh needs Docker (none running)"; exit 0
fi

cid=$(docker run -d --rm -e POSTGRES_PASSWORD=test-only "$image")
trap 'docker rm -f -v "$cid" >/dev/null 2>&1 || true' EXIT # -v: also its anonymous data volume
# Over TCP: the image's init runs a temporary server on the socket only, then restarts it, so
# a socket check can pass before the restart (it broke CI twice).
for _ in $(seq 1 60); do docker exec "$cid" pg_isready -h 127.0.0.1 -U postgres -q 2>/dev/null && break; sleep 1; done

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }
# sql <user> <db> [psql args...]: stdin or -c; unaligned, tuples only, stop on error.
sql() { local u=$1 d=$2; shift 2; docker exec -i "$cid" psql -U "$u" -d "$d" -X -q -At -v ON_ERROR_STOP=1 "$@"; }
lob_types="'text'::regtype, 'json'::regtype, 'jsonb'::regtype, 'xml'::regtype, 'bytea'::regtype"
not_null_lobs() { # NOT NULL LOB columns outside primary keys
  sql postgres "$1" -c "select count(*) from pg_attribute a join pg_class c on c.oid = a.attrelid
    join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'public' and c.relkind = 'r'
    and a.attnum > 0 and not a.attisdropped and a.attnotnull and a.atttypid in ($lob_types)
    and not exists (select 1 from pg_constraint k where k.conrelid = c.oid and k.contype = 'p' and a.attnum = any (k.conkey))"
}

# RDS-like roles: wikijs owns both databases and every table; rdsmaster is only a member.
sql postgres postgres -c "create role wikijs login" -c "create role rdsmaster login createrole createdb" \
  -c "grant wikijs to rdsmaster" -c "create database legacy owner wikijs" -c "create database target owner wikijs"
for db in legacy target; do sql wikijs "$db" < "$repo/tests/fixtures/wikijs-2.5.315-schema.sql" >/dev/null; done
sql wikijs legacy < "$repo/tests/fixtures/wikijs-synthetic-data.sql" >/dev/null
# Target = Wiki.js's first boot in setup mode: no runtime tables yet, a few rows of its own.
sql wikijs target -c "drop table brute, sessions" \
  -c "insert into migrations (name, batch, migration_time) values ('2.0.0.js', 1, now())" \
  -c "insert into editors (key, config) values ('markdown', '{}')"

# DMS-style copy of every target table from legacy (see header).
dms_copy() {
  local t cols lobs pk on
  for t in $(sql postgres target -c "select tablename from pg_tables where schemaname = 'public' order by 1 desc"); do
    q="select string_agg(quote_ident(attname), ',' order by attnum) from pg_attribute
       where attrelid = 'public.\"$t\"'::regclass and attnum > 0 and not attisdropped and atttypid"
    cols=$(sql postgres target -c "$q not in ($lob_types)")
    lobs=$(sql postgres target -c "$q in ($lob_types)")
    pk=$(sql postgres target -c "select string_agg(quote_ident(a.attname), ',') from pg_constraint k
      join pg_attribute a on a.attrelid = k.conrelid and a.attnum = any (k.conkey)
      where k.conrelid = 'public.\"$t\"'::regclass and k.contype = 'p'")
    sql postgres legacy -c "\\copy (select $cols from public.\"$t\") to stdout" |
      sql postgres target -c "set session_replication_role = replica" -c "\\copy public.\"$t\"($cols) from stdin"
    [ -n "$lobs" ] || continue
    on=$(tr ',' '\n' <<<"$pk" | sed 's/.*/l.& = t.&/' | paste -sd '&' - | sed 's/&/ and /g')
    sql postgres legacy -c "\\copy (select $pk, $lobs from public.\"$t\") to stdout" |
      sql postgres target -c "set session_replication_role = replica" \
        -c "create temp table lob as select $pk, $lobs from public.\"$t\" limit 0" -c "\\copy lob from stdin" \
        -c "update public.\"$t\" t set ($lobs) = (select $lobs from lob l where $on)"
  done
}
counts() { sql rdsmaster "$1" < "$repo/scripts/table-counts.sql"; }
differing() { # tables whose rows or checksum differ, given two table-counts.sql outputs
  python3 -c '
import json, sys
a = {t["table"]: t for t in json.loads(sys.argv[1])}
b = {t["table"]: t for t in json.loads(sys.argv[2])}
print(" ".join(sorted(k for k in a.keys() | b.keys() if a.get(k) != b.get(k))))' "$1" "$2"
}

# 1. prepare: empties every table in one statement and relaxes the NOT NULL LOB columns.
before=$(not_null_lobs target)
[ "$before" -gt 10 ] || fail "fixture should have NOT NULL LOB columns, found $before"
out=$(sql rdsmaster target < "$repo/scripts/migrate-prepare.sql") || fail "prepare failed: $out"
[ "$out" = "30|$before" ] || fail "prepare summary: got '$out', want '30|$before'"
[ "$(not_null_lobs target)" = 0 ] || fail "LOB columns still NOT NULL after prepare"
[ "$(sql postgres target -c 'select count(*) from migrations') $(sql postgres target -c 'select count(*) from editors')" = "0 0" ] \
  || fail "first-boot rows not truncated"
out=$(sql rdsmaster target < "$repo/scripts/migrate-prepare.sql" 2>/dev/null) && [ "$out" = "30|$before" ] \
  || fail "second prepare: $out"
pass "prepare empties all 30 tables and relaxes $before NOT NULL LOB columns, as the RDS master, idempotently"

# 2. The DMS write pattern works on the prepared target; table-counts.sql agrees with legacy.
dms_copy || fail "DMS-style copy failed"
legacy_counts=$(counts legacy)
[ "$(differing "$legacy_counts" "$(counts target)")" = "" ] || fail "target differs: $(differing "$legacy_counts" "$(counts target)")"
python3 -c 'import json,sys; t=json.loads(sys.argv[1]); assert len(t)==30 and not {"brute","sessions"} & {x["table"] for x in t}, t' \
  "$legacy_counts" || fail "counts must cover the 30 Wiki.js tables and leave out brute and sessions"
pass "DMS-style load (FKs violated in order, LOBs NULL first) gives identical counts and checksums"

# The DMS stream buffers are sized for the widest table's LOB columns (infra/target/dms/task.tf).
widest=$(sql postgres legacy -c "SELECT max(n) FROM (SELECT count(*) AS n FROM information_schema.columns
  WHERE table_schema = 'public' AND table_name NOT IN ('brute', 'sessions')
    AND data_type IN ('text', 'json', 'jsonb', 'xml', 'bytea') GROUP BY table_name) t")
configured=$(sed -n 's/^ *max_lob_columns *= *\([0-9]*\).*/\1/p' "$repo/infra/target/dms/task.tf")
[ "$widest" = "$configured" ] || fail "the widest Wiki.js table has $widest LOB columns; task.tf sizes the stream buffers for ${configured:-?}"
pass "task.tf's max_lob_columns ($configured) matches the widest table in the real schema"

# DMS validates every boolean column through task.tf's integer-cast rules; a boolean it
# doesn't list shows up as RECORD_DIFF on every true value.
schema_bools=$(sql postgres legacy -c "SELECT table_name || '.' || column_name FROM information_schema.columns
  WHERE table_schema = 'public' AND table_name NOT IN ('brute', 'sessions') AND data_type = 'boolean'" | LC_ALL=C sort)
listed_bools=$(sed -n '/^ *boolean_columns = \[/,/^ *\]/p' "$repo/infra/target/dms/task.tf" | grep -o '"[^"]*"' | tr -d '"' | LC_ALL=C sort)
[ -n "$schema_bools" ] && [ "$schema_bools" = "$listed_bools" ] ||
  fail "boolean columns: schema has [$(echo $schema_bools)], task.tf lists [$(echo $listed_bools)]"
pass "task.tf's boolean_columns ($(wc -l <<<"$listed_bools" | tr -d ' ')) are exactly the real schema's boolean columns"

# 3. The checksum catches a changed LOB that the row count can't.
sql postgres target -c "update pages set content = content || 'x' where id = 2"
[ "$(differing "$legacy_counts" "$(counts target)")" = "pages" ] || fail "LOB change not detected"
sql postgres target -c "update pages set content = left(content, -1) where id = 2"
sql postgres target -c "delete from \"pageTags\" where id = 6"
[ "$(differing "$legacy_counts" "$(counts target)")" = "pageTags" ] || fail "missing row not detected"
sql postgres target -c "insert into \"pageTags\" (id, \"pageId\", \"tagId\") values (6, 9, 3)"
pass "a one-character LOB change or a missing row is reported for that table only"

# 4. finalize: NOT NULL back, offline mode on, counts still equal (settings.offline excluded).
out=$(sql rdsmaster target < "$repo/scripts/migrate-finalize.sql") || fail "finalize failed: $out"
[ "$out" = "$before|{\"v\": true}" ] || fail "finalize summary: $out"
[ "$(not_null_lobs target)" = "$before" ] || fail "NOT NULL not restored"
[ "$(sql postgres target -c 'select count(*) from awsdms.relaxed_not_null')" = 0 ] || fail "bookkeeping not cleared"
[ "$(differing "$legacy_counts" "$(counts target)")" = "" ] || fail "counts differ after finalize"
sql rdsmaster target < "$repo/scripts/migrate-finalize.sql" >/dev/null || fail "second finalize failed"
pass "finalize restores $before NOT NULL constraints and sets offline mode; counts still match"

# 5. sync-sequences: next ids continue above the copied ones (with gaps), 1 for empty tables.
sql postgres target -c "select setval('pages_id_seq', 1, false)" >/dev/null # where DMS leaves it
out=$(sql rdsmaster target < "$repo/scripts/sync-sequences.sql") || fail "sync-sequences failed: $out"
[ "$out" = 16 ] || fail "sync summary: $out"
got=$(sql postgres target -c "select nextval('pages_id_seq'), nextval('users_id_seq'), nextval('groups_id_seq'),
  nextval('\"pageTags_id_seq\"'), nextval('assets_id_seq'), nextval('migrations_id_seq'), nextval('comments_id_seq')")
[ "$got" = "10|6|8|7|4|3|1" ] || fail "next ids: got $got, want 10|6|8|7|4|3|1"
pass "sync-sequences moves all 16 sequences past the highest id"

# 6. finalize refuses a load that left a NULL in a NOT NULL LOB column, naming it.
sql rdsmaster target < "$repo/scripts/migrate-prepare.sql" >/dev/null 2>&1
sql postgres target -c "insert into editors (key, config) values ('broken', null)"
if out=$(sql rdsmaster target < "$repo/scripts/migrate-finalize.sql" 2>&1); then fail "finalize accepted a NULL: $out"; fi
grep -q 'ALTER TABLE public.editors ALTER COLUMN config SET NOT NULL' <<<"$out" || fail "error should name the column: $out"
[ "$(sql postgres target -c 'select count(*) from awsdms.relaxed_not_null')" = "$before" ] || fail "bookkeeping lost on failure"
pass "finalize fails on a leftover NULL, names the column, and keeps its bookkeeping"

# 7. prepare refuses a database where Wiki.js never ran.
sql postgres postgres -c "create database empty owner wikijs"
if out=$(sql rdsmaster empty < "$repo/scripts/migrate-prepare.sql" 2>&1); then fail "prepare accepted an empty DB"; fi
grep -q 'start Wiki.js once' <<<"$out" || fail "empty-DB error: $out"
pass "prepare refuses a database without Wiki.js's tables"
