-- kita-db migration: 13_platform.sql
-- Part of Keith's Information Technology Architecture (kita).
-- Idempotent: safe to re-run (IF NOT EXISTS / CREATE OR REPLACE / ON CONFLICT DO NOTHING).

SET statement_timeout = 0;

-- ----------------------------------------------------------------------
-- Table: app.kita_activity_feed
CREATE TABLE IF NOT EXISTS app.kita_activity_feed (
    activity_id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid,
    activity_type character varying(50) NOT NULL,
    title character varying(200) NOT NULL,
    description text,
    metadata jsonb DEFAULT '{}'::jsonb,
    icon_type character varying(50),
    is_system_wide boolean DEFAULT false NOT NULL,
    reference_id uuid,
    reference_type character varying(50),
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL
);

-- ----------------------------------------------------------------------
-- Table: app.kita_function_log
CREATE TABLE IF NOT EXISTS app.kita_function_log (
    execution_id integer NOT NULL,
    schema_name text NOT NULL,
    function_name text NOT NULL,
    datetime_executed timestamp without time zone NOT NULL,
    user_executed text
);

CREATE SEQUENCE IF NOT EXISTS app.kita_function_log_execution_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

ALTER SEQUENCE app.kita_function_log_execution_id_seq OWNED BY app.kita_function_log.execution_id;

-- ----------------------------------------------------------------------
-- Table: app.kita_protected_tables
CREATE TABLE IF NOT EXISTS app.kita_protected_tables (
    table_name text NOT NULL,
    protection_level text DEFAULT 'full'::text NOT NULL,
    category text NOT NULL,
    reason text NOT NULL,
    added_at timestamp with time zone DEFAULT now(),
    added_by text DEFAULT CURRENT_USER,
    CONSTRAINT kita_protected_tables_protection_level_check CHECK ((protection_level = ANY (ARRAY['full'::text, 'truncate_ok'::text])))
);

COMMENT ON TABLE app.kita_protected_tables IS 'Registry of tables protected from accidental DROP/TRUNCATE';

COMMENT ON COLUMN app.kita_protected_tables.protection_level IS 'full = no drop/truncate, truncate_ok = allow truncate but not drop';

-- ----------------------------------------------------------------------
-- Table: app.kita_reports
CREATE TABLE IF NOT EXISTS app.kita_reports (
    report_id uuid DEFAULT gen_random_uuid() NOT NULL,
    report_type character varying(50) NOT NULL,
    scope jsonb NOT NULL,
    scope_hash character varying(16) NOT NULL,
    scope_id character varying(100),
    snapshot_date date NOT NULL,
    snapshot_context jsonb,
    content_preview jsonb NOT NULL,
    confidence character varying(10) DEFAULT 'medium'::character varying NOT NULL,
    object_bucket character varying(100) NOT NULL,
    object_key character varying(500) NOT NULL,
    s3_version_id character varying(100),
    data_citations jsonb,
    input_data_hash character varying(64),
    parent_report_ids uuid[],
    model_id character varying(100) NOT NULL,
    prompt_template_id character varying(50),
    prompt_hash character varying(64),
    model_params jsonb,
    computed_at timestamp with time zone DEFAULT now() NOT NULL,
    expires_at timestamp with time zone,
    processing_time_ms integer,
    token_usage jsonb,
    CONSTRAINT chk_confidence CHECK (((confidence)::text = ANY ((ARRAY['high'::character varying, 'medium'::character varying, 'low'::character varying])::text[])))
);

COMMENT ON TABLE app.kita_reports IS 'Canonical registry for LLM-generated reports. Full content stored in S3.';

-- ----------------------------------------------------------------------
-- Table: app.kita_rss_cache
CREATE TABLE IF NOT EXISTS app.kita_rss_cache (
    feed_url text NOT NULL,
    etag text,
    last_modified text,
    updated_at timestamp with time zone DEFAULT now()
);

-- ----------------------------------------------------------------------
-- Table: app.kita_search_term_df
CREATE TABLE IF NOT EXISTS app.kita_search_term_df (
    lexeme text NOT NULL,
    ndoc integer NOT NULL
);

-- ----------------------------------------------------------------------
-- Table: app.kita_search_term_df_meta
CREATE TABLE IF NOT EXISTS app.kita_search_term_df_meta (
    corpus_size integer NOT NULL,
    refreshed_at timestamp with time zone DEFAULT now() NOT NULL
);

-- ----------------------------------------------------------------------
-- Table: app.kita_growth_cohort_weekly
CREATE TABLE IF NOT EXISTS app.kita_growth_cohort_weekly (
    cohort_week date NOT NULL,
    week_number integer NOT NULL,
    cohort_size integer NOT NULL,
    active_users integer NOT NULL,
    computed_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    CONSTRAINT chk_growth_cohort_active_le_size CHECK ((active_users <= cohort_size)),
    CONSTRAINT chk_growth_cohort_week_number CHECK ((week_number >= 0))
);

COMMENT ON TABLE app.kita_growth_cohort_weekly IS 'Weekly signup cohort survival grid. Rebuilt in full each night; cheap at current volume and avoids drift. See header note: this is survival, not return rate.';

COMMENT ON COLUMN app.kita_growth_cohort_weekly.cohort_week IS 'date_trunc(''week'', signup_date)::date. Monday-anchored, per Postgres ISO weeks.';

COMMENT ON COLUMN app.kita_growth_cohort_weekly.week_number IS 'Whole weeks elapsed since cohort_week. Week 0 is the signup week itself. Note that week 0 can be below cohort_size: members who signed up and never logged in have a NULL last_login_at and so count as active in no week at all.';

COMMENT ON COLUMN app.kita_growth_cohort_weekly.active_users IS 'Cohort members whose last_login_at is at or after the start of this week. Monotonically non-increasing as week_number grows.';

-- ----------------------------------------------------------------------
-- Table: app.kita_growth_daily
CREATE TABLE IF NOT EXISTS app.kita_growth_daily (
    metric_date date NOT NULL,
    signups integer DEFAULT 0 NOT NULL,
    conversions integer DEFAULT 0 NOT NULL,
    cancellations integer DEFAULT 0 NOT NULL,
    deletions integer DEFAULT 0 NOT NULL,
    affiliate_clicks integer DEFAULT 0 NOT NULL,
    signup_source_counts jsonb DEFAULT '{}'::jsonb NOT NULL,
    active_accounts integer,
    paid_accounts integer,
    returning_users integer,
    tier_counts jsonb,
    computed_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL
);

COMMENT ON TABLE app.kita_growth_daily IS 'Nightly user growth snapshot for the internal dashboard Growth tab. Flow columns are backfillable from event timestamps; stock columns are NULL unless a snapshot actually ran that day. Written by quant-station user_growth_rollup processor.';

COMMENT ON COLUMN app.kita_growth_daily.signups IS 'Accounts created on this date (kita_users.signup_date).';

COMMENT ON COLUMN app.kita_growth_daily.conversions IS 'Free to paid transitions on this date (kita_users.subscription_started).';

COMMENT ON COLUMN app.kita_growth_daily.cancellations IS 'Subscriptions cancelled on this date (kita_users.subscription_canceled_at). A cancellation is not a deletion; the account usually remains active until period end.';

COMMENT ON COLUMN app.kita_growth_daily.deletions IS 'Accounts soft-deleted on this date (kita_users.deleted_at). Once the deletion job hard-removes the row this snapshot is the only surviving record of it.';

COMMENT ON COLUMN app.kita_growth_daily.active_accounts IS 'Stock. COALESCE(account_status, ''active'') = ''active'' AND deleted_at IS NULL. account_status is nullable with a default, so pre-existing rows may hold NULL.';

COMMENT ON COLUMN app.kita_growth_daily.returning_users IS 'Stock. Users whose last_login_at fell on metric_date at snapshot time. This is a DAU proxy and is only valid for the day the snapshot ran, because last_login_at is overwritten by the next login.';

COMMENT ON COLUMN app.kita_growth_daily.tier_counts IS 'Stock. {"free": n, "pro": n, "elite": n}. Keyed by tier_name so a new tier needs no migration.';

-- ----------------------------------------------------------------------
-- View: app.kita_protected_tables_summary
CREATE OR REPLACE VIEW app.kita_protected_tables_summary AS
 SELECT category,
    protection_level,
    count(*) AS table_count,
    string_agg(table_name, ', '::text ORDER BY table_name) AS tables
   FROM app.kita_protected_tables
  GROUP BY category, protection_level
  ORDER BY category, protection_level;

COMMENT ON VIEW app.kita_protected_tables_summary IS 'Summary of protected tables by category';

ALTER TABLE ONLY app.kita_function_log ALTER COLUMN execution_id SET DEFAULT nextval('app.kita_function_log_execution_id_seq'::regclass);

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_activity_feed_pkey') THEN
        ALTER TABLE ONLY app.kita_activity_feed
    ADD CONSTRAINT kita_activity_feed_pkey PRIMARY KEY (activity_id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_function_log_pkey') THEN
        ALTER TABLE ONLY app.kita_function_log
    ADD CONSTRAINT kita_function_log_pkey PRIMARY KEY (execution_id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_protected_tables_pkey') THEN
        ALTER TABLE ONLY app.kita_protected_tables
    ADD CONSTRAINT kita_protected_tables_pkey PRIMARY KEY (table_name);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_reports_pkey') THEN
        ALTER TABLE ONLY app.kita_reports
    ADD CONSTRAINT kita_reports_pkey PRIMARY KEY (report_id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_rss_cache_pkey') THEN
        ALTER TABLE ONLY app.kita_rss_cache
    ADD CONSTRAINT kita_rss_cache_pkey PRIMARY KEY (feed_url);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_search_term_df_staging_pkey') THEN
        ALTER TABLE ONLY app.kita_search_term_df
    ADD CONSTRAINT kita_search_term_df_staging_pkey PRIMARY KEY (lexeme);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_user_growth_cohort_pkey') THEN
        ALTER TABLE ONLY app.kita_growth_cohort_weekly
    ADD CONSTRAINT kita_user_growth_cohort_pkey PRIMARY KEY (cohort_week, week_number);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_user_growth_daily_pkey') THEN
        ALTER TABLE ONLY app.kita_growth_daily
    ADD CONSTRAINT kita_user_growth_daily_pkey PRIMARY KEY (metric_date);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'uq_reports_reproducible') THEN
        ALTER TABLE ONLY app.kita_reports
    ADD CONSTRAINT uq_reports_reproducible UNIQUE (report_type, scope_hash, snapshot_date, input_data_hash);
    END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_kita_execution_id ON app.kita_function_log USING btree (execution_id);

CREATE INDEX IF NOT EXISTS idx_kita_rss_cache_updated_at ON app.kita_rss_cache USING btree (updated_at DESC);

CREATE INDEX IF NOT EXISTS idx_reports_dedup ON app.kita_reports USING btree (report_type, scope_hash, input_data_hash, snapshot_date);

CREATE INDEX IF NOT EXISTS idx_reports_expires ON app.kita_reports USING btree (expires_at) WHERE (expires_at IS NOT NULL);

CREATE INDEX IF NOT EXISTS idx_reports_parent ON app.kita_reports USING gin (parent_report_ids);

CREATE INDEX IF NOT EXISTS idx_reports_scope_date ON app.kita_reports USING gin (scope jsonb_path_ops);

CREATE INDEX IF NOT EXISTS idx_reports_scope_id ON app.kita_reports USING btree (scope_id) WHERE (scope_id IS NOT NULL);

CREATE INDEX IF NOT EXISTS idx_reports_symbols ON app.kita_reports USING gin (((scope -> 'symbols'::text)));

CREATE INDEX IF NOT EXISTS idx_reports_type_date ON app.kita_reports USING btree (report_type, snapshot_date DESC);

CREATE INDEX IF NOT EXISTS idx_user_growth_cohort_week ON app.kita_growth_cohort_weekly USING btree (cohort_week);

CREATE INDEX IF NOT EXISTS idx_user_growth_daily_computed_at ON app.kita_growth_daily USING btree (computed_at);


