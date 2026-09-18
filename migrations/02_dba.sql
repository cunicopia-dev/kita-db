-- kita-db migration: 02_dba.sql
-- Part of Keith's Information Technology Architecture (kita).
-- Idempotent: safe to re-run (IF NOT EXISTS / CREATE OR REPLACE / ON CONFLICT DO NOTHING).

SET statement_timeout = 0;

-- --------------------------------------------------------------------------
-- DBA maintenance views (app schema). Standard Postgres diagnostics, no
-- application logic. Query these when something feels slow or fat.
-- --------------------------------------------------------------------------

-- Table + index sizes, row estimates, bloat-adjacent signals.
CREATE OR REPLACE VIEW app.kita_dba_table_sizes AS
SELECT
    schemaname,
    relname AS tablename,
    pg_size_pretty(pg_total_relation_size(schemaname || '.' || relname)) AS total_size,
    pg_size_pretty(pg_relation_size(schemaname || '.' || relname)) AS table_size,
    pg_size_pretty(pg_indexes_size(schemaname || '.' || relname)) AS indexes_size,
    n_live_tup AS live_rows,
    n_dead_tup AS dead_rows,
    last_vacuum,
    last_autovacuum,
    last_analyze
FROM pg_stat_user_tables
WHERE schemaname = 'app'
ORDER BY pg_total_relation_size(schemaname || '.' || relname) DESC;

-- Index usage: finds unused indexes (candidates for dropping) and
-- low-selectivity ones.
CREATE OR REPLACE VIEW app.kita_dba_index_usage AS
SELECT
    schemaname,
    relname AS tablename,
    indexrelname AS indexname,
    idx_scan AS scans,
    idx_tup_read AS tuples_read,
    idx_tup_fetch AS tuples_fetched,
    pg_size_pretty(pg_relation_size(indexrelid)) AS index_size
FROM pg_stat_user_indexes
WHERE schemaname = 'app'
ORDER BY idx_scan ASC, pg_relation_size(indexrelid) DESC;

-- Cache hit ratios per table: below ~0.99 on hot tables means the working
-- set doesn't fit in shared_buffers / OS cache.
CREATE OR REPLACE VIEW app.kita_dba_cache_hit AS
SELECT
    schemaname,
    relname AS tablename,
    heap_blks_read,
    heap_blks_hit,
    CASE WHEN (heap_blks_hit + heap_blks_read) = 0 THEN NULL
         ELSE round(heap_blks_hit::numeric / (heap_blks_hit + heap_blks_read), 4)
    END AS cache_hit_ratio
FROM pg_statio_user_tables
WHERE schemaname = 'app'
ORDER BY cache_hit_ratio ASC NULLS LAST;

-- Currently running queries longer than 1 minute (excludes this view itself).
CREATE OR REPLACE VIEW app.kita_dba_long_queries AS
SELECT
    pid,
    usename,
    now() - query_start AS duration,
    state,
    left(query, 200) AS query_preview
FROM pg_stat_activity
WHERE state <> 'idle'
  AND (now() - query_start) > interval '1 minute'
  AND pid <> pg_backend_pid()
ORDER BY duration DESC;
