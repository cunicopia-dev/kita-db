-- kita-db optional pack: feature_flags
-- tables: kita_feature_flags, kita_route_features
-- extends: kita_users (+feature_version, +feature_flags)
-- pairs with: kita-auth (route gating), kita-web (beta/main switches)
-- requires: core only (apply core/ first; no other pack needed)
--
-- Feature flag registry (tier gating, beta/main switches, rollout percentage)
-- and a route -> flag map for database-driven route access. Per-user overrides
-- live on kita_users.feature_flags; they win over version and tier.
--
-- Idempotent: safe to re-run. Apply with ./deploy.sh feature_flags

SET statement_timeout = 0;
ALTER TABLE app.kita_users ADD COLUMN IF NOT EXISTS feature_version character varying(50) DEFAULT 'main'::character varying;
ALTER TABLE app.kita_users ADD COLUMN IF NOT EXISTS feature_flags jsonb DEFAULT '{}'::jsonb;

COMMENT ON COLUMN app.kita_users.feature_version IS 'main (production) or beta (testing). Controls which features are enabled.';

COMMENT ON COLUMN app.kita_users.feature_flags IS 'Per-user overrides: {"feature_key": true/false}. Highest priority in feature evaluation.';

CREATE INDEX IF NOT EXISTS idx_user_details_feature_flags ON app.kita_users USING gin (feature_flags);

CREATE INDEX IF NOT EXISTS idx_user_details_feature_version ON app.kita_users USING btree (feature_version);

-- ----------------------------------------------------------------------
-- Table: app.kita_feature_flags
CREATE TABLE IF NOT EXISTS app.kita_feature_flags (
    feature_key character varying(100) NOT NULL,
    feature_name character varying(255) NOT NULL,
    description text,
    required_tier character varying(20) DEFAULT 'free'::character varying,
    beta_enabled boolean DEFAULT false,
    main_enabled boolean DEFAULT false,
    rollout_percentage integer DEFAULT 100,
    feature_metadata jsonb DEFAULT '{}'::jsonb,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    updated_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    created_by character varying(255),
    documentation_url text,
    category character varying(100),
    CONSTRAINT kita_feature_flags_rollout_percentage_check CHECK (((rollout_percentage >= 0) AND (rollout_percentage <= 100)))
);

COMMENT ON TABLE app.kita_feature_flags IS 'Central registry of all feature flags. Controls which features are available to which users based on version (beta/main), tier (free/pro), and rollout percentage.';

COMMENT ON COLUMN app.kita_feature_flags.feature_metadata IS 'Free-form per-flag config (jsonb). API rate limits no longer live here: see kita_app_settings key api_rate_limits (api_platform pack).';

-- ----------------------------------------------------------------------
-- Table: app.kita_route_features
CREATE TABLE IF NOT EXISTS app.kita_route_features (
    route_path character varying(255) NOT NULL,
    feature_key character varying(100) NOT NULL
);

COMMENT ON TABLE app.kita_route_features IS 'Maps API routes to required feature flags. Enables database-driven route access control without code deployment. One route can require multiple features (multiple rows).';

COMMENT ON COLUMN app.kita_route_features.route_path IS 'API route path (e.g., "/v1/reports", "/v1/search"). Must match exactly what comes from API Gateway.';

COMMENT ON COLUMN app.kita_route_features.feature_key IS 'Feature flag key required to access this route. If route has multiple entries, ALL features must be enabled for access.';

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_feature_flags_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_feature_flags
    ADD CONSTRAINT kita_feature_flags_pkey PRIMARY KEY (feature_key);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_route_features_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_route_features
    ADD CONSTRAINT kita_route_features_pkey PRIMARY KEY (route_path, feature_key);
    END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_feature_flags_beta_enabled ON app.kita_feature_flags USING btree (beta_enabled);

CREATE INDEX IF NOT EXISTS idx_feature_flags_category ON app.kita_feature_flags USING btree (category);

CREATE INDEX IF NOT EXISTS idx_feature_flags_main_enabled ON app.kita_feature_flags USING btree (main_enabled);

CREATE INDEX IF NOT EXISTS idx_route_features_key ON app.kita_route_features USING btree (feature_key);

CREATE INDEX IF NOT EXISTS idx_route_features_path ON app.kita_route_features USING btree (route_path);

-- from 04_feature_flags.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_route_features_feature_key_fkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_route_features
    ADD CONSTRAINT kita_route_features_feature_key_fkey FOREIGN KEY (feature_key) REFERENCES app.kita_feature_flags(feature_key) ON DELETE CASCADE;
    END IF;
END $$;
