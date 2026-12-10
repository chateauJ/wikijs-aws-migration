-- Undo legacy-freeze.sql (#10 rollback): new transactions are read-write again, and the open
-- (read-only) sessions end, so Wiki.js reconnects read-write. This session starts read-only
-- too while the freeze is on, so it turns that off for itself first.
SET default_transaction_read_only = off;
ALTER DATABASE wiki RESET default_transaction_read_only;
SELECT 'sessions_ended=' || count(pg_terminate_backend(pid))
FROM pg_stat_activity
WHERE datname = 'wiki' AND backend_type = 'client backend'
  AND pid <> pg_backend_pid() AND usename <> 'dms';
