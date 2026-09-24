-- kita-db core: 04_app_settings.sql
-- tables: kita_app_settings
-- Runtime configuration that changes without a deploy. Idempotent: safe to
-- re-run.
--
-- One jsonb value per key. Optional packs seed their own keys here with
-- ON CONFLICT DO NOTHING (for example, api_platform seeds api_rate_limits),
-- so an operator's edits survive every re-deploy.

SET statement_timeout = 0;

-- ----------------------------------------------------------------------
-- Table: app.kita_app_settings
CREATE TABLE IF NOT EXISTS app.kita_app_settings (
    key text NOT NULL,
    value jsonb NOT NULL,
    description text,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_by text,
    CONSTRAINT kita_app_settings_pkey PRIMARY KEY (key)
);

COMMENT ON TABLE app.kita_app_settings IS 'Runtime config: one jsonb value per key. Change with UPDATE, no deploy. Seeds use ON CONFLICT DO NOTHING so edits survive re-deploys.';
