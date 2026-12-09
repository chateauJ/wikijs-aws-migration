-- Reset every sequence that backs a column in schema public (serial or identity) so its
-- next value is above the column's current maximum (Issue #9; ADR-002: freeze, drain CDC,
-- sync sequences, flip). DMS copies rows with their ids but never touches sequences, so on
-- RDS they still sit where Wiki.js's first boot left them and the next insert would collide.
-- Run by `make migrate-stop`, after the DMS task has stopped. Safe to run again.
DO $$
DECLARE
  r record;
  top bigint;
BEGIN
  FOR r IN
    SELECT s.oid::regclass AS seq, t.oid::regclass AS tbl, a.attname AS col
    FROM pg_class s
    JOIN pg_depend d ON d.objid = s.oid
                    AND d.classid = 'pg_class'::regclass
                    AND d.refclassid = 'pg_class'::regclass
                    AND d.deptype IN ('a', 'i') -- owned by a serial column, or an identity column
    JOIN pg_class t ON t.oid = d.refobjid
    JOIN pg_namespace n ON n.oid = t.relnamespace
    JOIN pg_attribute a ON a.attrelid = t.oid AND a.attnum = d.refobjsubid
    WHERE s.relkind = 'S' AND n.nspname = 'public'
  LOOP
    EXECUTE format('SELECT max(%I) FROM %s', r.col, r.tbl) INTO top;
    -- is_called = false: nextval returns exactly this value (1 for an empty table).
    PERFORM setval(r.seq, COALESCE(top, 0) + 1, false);
  END LOOP;
END
$$;

SELECT count(*) AS sequences_synced
FROM pg_sequences
WHERE schemaname = 'public';
