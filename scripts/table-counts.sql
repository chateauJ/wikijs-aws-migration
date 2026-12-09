-- Rows and a content checksum for every Wiki.js table, as ONE json value (Issue #9). The
-- same SQL runs on legacy (scripts/legacy-sql.sh) and on RDS (the wikijs-migrate task,
-- MODE=counts); scripts/verify-data.sh compares the two. The checksum hashes each row's
-- text form, so it also catches a truncated LOB, which DMS validation doesn't compare.
-- The session settings pin the text form of timestamps and bytea on both sides.
-- Left out on purpose, as in the DMS table mapping (infra/target/dms/task.tf):
--   brute, sessions   runtime state that Wiki.js's libraries create at a normal boot (not
--                     its migrations); RDS gets them when Wiki.js first runs there
--   settings.offline  set on RDS only, by migrate-finalize.sql
SET TimeZone = 'UTC';
SET DateStyle = 'ISO, MDY';
SET bytea_output = 'hex';

SELECT coalesce(json_agg(json_build_object('table', relname, 'rows', n, 'checksum', h) ORDER BY relname), '[]')
FROM (
  SELECT
    c.relname,
    (xpath('/row/n/text()', query_to_xml(
      format('SELECT count(*) AS n FROM public.%I t %s', c.relname, f.cond), false, true, '')))[1]::text::bigint AS n,
    (xpath('/row/h/text()', query_to_xml(
      format('SELECT md5(coalesce(string_agg(md5(t::text), %L ORDER BY md5(t::text)), %L)) AS h FROM public.%I t %s',
             '', '', c.relname, f.cond), false, true, '')))[1]::text AS h
  FROM pg_class c
  JOIN pg_namespace ns ON ns.oid = c.relnamespace
  CROSS JOIN LATERAL (
    SELECT CASE WHEN c.relname = 'settings' THEN $$WHERE t.key <> 'offline'$$ ELSE '' END AS cond
  ) f
  WHERE ns.nspname = 'public' AND c.relkind = 'r' AND c.relname NOT IN ('brute', 'sessions')
) per_table;
