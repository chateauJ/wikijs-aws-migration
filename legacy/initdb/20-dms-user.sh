#!/bin/sh
# Runs once, when the Postgres data dir is first created (docker-entrypoint-initdb.d).
# The DMS source user (Issue #9): may log in, open replication connections (CDC through a
# logical slot with test_decoding) and read every table (full load), and nothing else.
# DMS DDL capture installs an event trigger, which needs a superuser, so #9 turns it off
# (CaptureDDLs=false): Wiki.js only changes its schema on upgrades, and both sides run
# the same pinned release.
set -eu
psql -v ON_ERROR_STOP=1 -v dms_password="$DMS_PASSWORD" \
  --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" <<'SQL'
CREATE ROLE dms WITH LOGIN REPLICATION PASSWORD :'dms_password';
GRANT pg_read_all_data TO dms;
SQL
