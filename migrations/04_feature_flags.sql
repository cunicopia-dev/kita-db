-- kita-db migration: 04_feature_flags.sql
-- Part of Keith's Information Technology Architecture (kita).
-- Idempotent: safe to re-run (IF NOT EXISTS / CREATE OR REPLACE / ON CONFLICT DO NOTHING).

SET statement_timeout = 0;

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

COMMENT ON COLUMN app.kita_feature_flags.feature_metadata IS 'Rate limiting metadata format:
{
  "tier_name": {
    "daily_limit": <max requests per 24 hours>,
    "hourly_limit": <max requests per hour>,
    "burst_limit": <reserved for future burst detection>,
    "description": "<notes about this configuration>"
  }
}';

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
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_feature_flags_pkey') THEN
        ALTER TABLE ONLY app.kita_feature_flags
    ADD CONSTRAINT kita_feature_flags_pkey PRIMARY KEY (feature_key);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_route_features_pkey') THEN
        ALTER TABLE ONLY app.kita_route_features
    ADD CONSTRAINT kita_route_features_pkey PRIMARY KEY (route_path, feature_key);
    END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_feature_flags_beta_enabled ON app.kita_feature_flags USING btree (beta_enabled);

CREATE INDEX IF NOT EXISTS idx_feature_flags_category ON app.kita_feature_flags USING btree (category);

CREATE INDEX IF NOT EXISTS idx_feature_flags_main_enabled ON app.kita_feature_flags USING btree (main_enabled);

CREATE INDEX IF NOT EXISTS idx_route_features_key ON app.kita_route_features USING btree (feature_key);

CREATE INDEX IF NOT EXISTS idx_route_features_path ON app.kita_route_features USING btree (route_path);



-- --------------------------------------------------------------------------
-- Seed: api_rate_limiting flag (consumed by check_api_rate_limit() and the
-- kita_api_rate_limit_status view). Per-tier limits live in feature_metadata.
-- --------------------------------------------------------------------------
INSERT INTO app.kita_feature_flags
    (feature_key, feature_name, description, required_tier, beta_enabled, main_enabled,
     rollout_percentage, feature_metadata, category)
VALUES
    ('api_rate_limiting', 'API rate limiting',
     'Per-tier API rate limits. Read by app.check_api_rate_limit().',
     'free', false, true, 100,
     '{"free": {"daily_limit": 1000, "hourly_limit": 100},
       "pro": {"daily_limit": 100000, "hourly_limit": 10000}}'::jsonb,
     'platform')
ON CONFLICT (feature_key) DO NOTHING;
