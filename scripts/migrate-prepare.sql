-- Prepare RDS for a DMS full load (Issue #9). Run by `make migrate-start` through the
-- wikijs-migrate task, as the RDS master, after Wiki.js is scaled to 0 and before the DMS
-- task starts. Safe to run again: every start is a fresh full load into empty tables.

-- DMS keeps its control tables (apply exceptions, validation failures) in this schema,
-- out of Wiki.js's way; the task setting ControlSchema points here.
CREATE SCHEMA IF NOT EXISTS awsdms;

-- DMS writes each row without its LOB values, then fills them in with an UPDATE, so every
-- LOB column must accept NULL while it runs (DMS docs, "Best practices: LOBs"). For a
-- PostgreSQL source that is text, json, jsonb, xml and bytea. Record the NOT NULL ones,
-- then relax them; migrate-finalize.sql puts the constraints back. Key columns are left alone.
CREATE TABLE IF NOT EXISTS awsdms.relaxed_not_null (
  table_name  text NOT NULL,
  column_name text NOT NULL,
  PRIMARY KEY (table_name, column_name)
);

INSERT INTO awsdms.relaxed_not_null (table_name, column_name)
SELECT c.relname, a.attname
FROM pg_attribute a
JOIN pg_class c ON c.oid = a.attrelid
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public'
  AND c.relkind = 'r'
  AND a.attnum > 0
  AND NOT a.attisdropped
  AND a.attnotnull
  AND a.atttypid IN ('text'::regtype, 'json'::regtype, 'jsonb'::regtype, 'xml'::regtype, 'bytea'::regtype)
  AND NOT EXISTS (
    SELECT 1 FROM pg_constraint k
    WHERE k.conrelid = c.oid AND k.contype = 'p' AND a.attnum = ANY (k.conkey)
  )
ON CONFLICT DO NOTHING;

DO $$
DECLARE
  r record;
BEGIN
  FOR r IN SELECT table_name, column_name FROM awsdms.relaxed_not_null ORDER BY 1, 2 LOOP
    EXECUTE format('ALTER TABLE public.%I ALTER COLUMN %I DROP NOT NULL', r.table_name, r.column_name);
  END LOOP;
END
$$;

-- Empty every Wiki.js table in ONE statement. TRUNCATE refuses a table that another table
-- references unless both are in the same command, and Wiki.js has foreign keys between most
-- of its tables (two of them self-referencing), so DMS's per-table TRUNCATE_BEFORE_LOAD
-- would fail; the task uses DO_NOTHING and relies on this instead.
DO $$
DECLARE
  tables text;
BEGIN
  SELECT string_agg(format('public.%I', tablename), ', ' ORDER BY tablename) INTO tables
  FROM pg_tables WHERE schemaname = 'public';
  IF tables IS NULL THEN
    RAISE EXCEPTION 'no tables in schema public: start Wiki.js once on this database so it creates them';
  END IF;
  EXECUTE 'TRUNCATE TABLE ' || tables || ' RESTART IDENTITY';
END
$$;

SELECT
  (SELECT count(*) FROM pg_tables WHERE schemaname = 'public') AS tables_emptied,
  (SELECT count(*) FROM awsdms.relaxed_not_null) AS lob_columns_relaxed;
