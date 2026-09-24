-- kita-db optional pack: platform
-- tables: kita_activity_feed, kita_rss_cache, kita_growth_daily, kita_growth_cohort_weekly
-- extends: nothing
-- pairs with: kita-batch (rollup and poller jobs), kita-lakehouse (growth analytics), kita-web (activity feed UI)
-- requires: core only (apply core/ first; no other pack needed)
--
-- Product utilities: a per-user / system-wide activity feed, a conditional-GET
-- cache (etag, last-modified) for feed pollers, and nightly growth rollups
-- (daily signups/conversions/churn, weekly signup-cohort survival).
--
-- Idempotent: safe to re-run. Apply with ./deploy.sh platform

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
-- Table: app.kita_rss_cache
CREATE TABLE IF NOT EXISTS app.kita_rss_cache (
    feed_url text NOT NULL,
    etag text,
    last_modified text,
    updated_at timestamp with time zone DEFAULT now()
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

COMMENT ON TABLE app.kita_growth_daily IS 'Nightly user growth snapshot for the internal dashboard Growth tab. Flow columns are backfillable from event timestamps; stock columns are NULL unless a snapshot actually ran that day. Written by a nightly rollup job (kita-batch shape).';

COMMENT ON COLUMN app.kita_growth_daily.signups IS 'Accounts created on this date (kita_users.signup_date).';

COMMENT ON COLUMN app.kita_growth_daily.conversions IS 'Free to paid transitions on this date, from your billing module''s subscription state (kita-stripe).';

COMMENT ON COLUMN app.kita_growth_daily.cancellations IS 'Subscriptions cancelled on this date, from your billing module''s subscription state (kita-stripe). A cancellation is not a deletion; the account usually remains active until period end.';

COMMENT ON COLUMN app.kita_growth_daily.deletions IS 'Accounts soft-deleted on this date (kita_users.deleted_at). Once the deletion job hard-removes the row this snapshot is the only surviving record of it.';

COMMENT ON COLUMN app.kita_growth_daily.active_accounts IS 'Stock. COALESCE(account_status, ''active'') = ''active'' AND deleted_at IS NULL. account_status is nullable with a default, so pre-existing rows may hold NULL.';

COMMENT ON COLUMN app.kita_growth_daily.returning_users IS 'Stock. Users whose last_login_at fell on metric_date at snapshot time. This is a DAU proxy and is only valid for the day the snapshot ran, because last_login_at is overwritten by the next login.';

COMMENT ON COLUMN app.kita_growth_daily.tier_counts IS 'Stock. {"free": n, "pro": n, "elite": n}. Keyed by tier_name so a new tier needs no migration.';

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_activity_feed_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_activity_feed
    ADD CONSTRAINT kita_activity_feed_pkey PRIMARY KEY (activity_id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_rss_cache_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_rss_cache
    ADD CONSTRAINT kita_rss_cache_pkey PRIMARY KEY (feed_url);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_user_growth_cohort_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_growth_cohort_weekly
    ADD CONSTRAINT kita_user_growth_cohort_pkey PRIMARY KEY (cohort_week, week_number);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_user_growth_daily_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_growth_daily
    ADD CONSTRAINT kita_user_growth_daily_pkey PRIMARY KEY (metric_date);
    END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_kita_rss_cache_updated_at ON app.kita_rss_cache USING btree (updated_at DESC);

CREATE INDEX IF NOT EXISTS idx_user_growth_cohort_week ON app.kita_growth_cohort_weekly USING btree (cohort_week);

CREATE INDEX IF NOT EXISTS idx_user_growth_daily_computed_at ON app.kita_growth_daily USING btree (computed_at);

-- from 13_platform.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_activity_feed_user_id_fkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_activity_feed
    ADD CONSTRAINT kita_activity_feed_user_id_fkey FOREIGN KEY (user_id) REFERENCES app.kita_users(user_id) ON DELETE CASCADE;
    END IF;
END $$;
