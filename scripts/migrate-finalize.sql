-- Finish the migration on RDS (Issue #9). Run by `make migrate-stop` through the
-- wikijs-migrate task, as the RDS master, after the DMS task has stopped and before Wiki.js
-- starts on this database. scripts/sync-sequences.sql runs right after it. Safe to run again.

-- Put back the NOT NULL constraints migrate-prepare.sql relaxed for DMS's LOB writes. This
-- fails, naming the column, if DMS left a NULL behind: a load to investigate, not to serve.
DO $$
DECLARE
  r record;
BEGIN
  IF to_regclass('awsdms.relaxed_not_null') IS NULL THEN
    RETURN; -- migrate-prepare.sql never ran on this database
  END IF;
  FOR r IN SELECT table_name, column_name FROM awsdms.relaxed_not_null ORDER BY 1, 2 LOOP
    EXECUTE format('ALTER TABLE public.%I ALTER COLUMN %I SET NOT NULL', r.table_name, r.column_name);
  END LOOP;
  DELETE FROM awsdms.relaxed_not_null;
END
$$;

-- Wiki.js offline mode (docs/notes/wikijs-spike.md, decision accepted 2026-12-07): DMS
-- replaced the settings table with legacy's copy, and the tasks have no internet egress.
INSERT INTO settings (key, value, "updatedAt") VALUES ('offline', '{"v": true}', now())
ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, "updatedAt" = EXCLUDED."updatedAt";

SELECT
  (SELECT count(*) FROM information_schema.columns
   WHERE table_schema = 'public' AND is_nullable = 'NO'
     AND data_type IN ('text', 'json', 'jsonb', 'xml', 'bytea')) AS lob_columns_not_null,
  (SELECT value::text FROM settings WHERE key = 'offline') AS offline;
