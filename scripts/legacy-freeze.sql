-- Cutover write freeze on legacy (#10, ADR-002 mode A): every new transaction in `wiki` is
-- read-only, then the open sessions end, so Wiki.js reconnects read-only. Reads keep working.
-- Spares this session and DMS's (login `dms`, and its walsender), so CDC keeps draining.
ALTER DATABASE wiki SET default_transaction_read_only = on;
SELECT 'sessions_ended=' || count(pg_terminate_backend(pid))
FROM pg_stat_activity
WHERE datname = 'wiki' AND backend_type = 'client backend'
  AND pid <> pg_backend_pid() AND usename <> 'dms';
