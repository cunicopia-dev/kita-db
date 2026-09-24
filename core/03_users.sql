-- kita-db core: 03_users.sql
-- tables: kita_users, kita_api_keys
-- Identity and API keys. This is the schema kita-auth's authorizer and
-- /auth/sync endpoint run against. Idempotent: safe to re-run.
--
-- Optional packs extend kita_users with ADD COLUMN IF NOT EXISTS (legal,
-- feature_flags, alerts, affiliates). Core keeps only what every product
-- reads: who the user is, their tier, and whether the account is usable.

SET statement_timeout = 0;

-- ----------------------------------------------------------------------
-- Table: app.kita_users
CREATE TABLE IF NOT EXISTS app.kita_users (
    user_id uuid DEFAULT gen_random_uuid() NOT NULL,
    auth_provider_id character varying(255) NOT NULL,
    email character varying(255),
    email_verified boolean DEFAULT false NOT NULL,
    display_name text,
    subscription_tier character varying(50) DEFAULT 'free'::character varying NOT NULL,
    account_status character varying(50) DEFAULT 'active'::character varying NOT NULL,
    account_locked boolean DEFAULT false NOT NULL,
    account_locked_reason text,
    locked_at timestamp with time zone,
    signup_date timestamp with time zone DEFAULT now() NOT NULL,
    last_login_at timestamp with time zone,
    updated_at timestamp with time zone,
    deletion_requested_at timestamp with time zone,
    deletion_scheduled_at timestamp with time zone,
    deletion_reason character varying(255),
    deleted_at timestamp with time zone,
    CONSTRAINT kita_users_pkey PRIMARY KEY (user_id)
);

COMMENT ON TABLE app.kita_users IS 'One row per account. Keyed internally on user_id; auth_provider_id is the identity provider''s stable id (Firebase uid / JWT sub).';

COMMENT ON COLUMN app.kita_users.auth_provider_id IS 'Stable id from the identity provider (the ID token sub claim). kita-auth upserts on this.';

COMMENT ON COLUMN app.kita_users.subscription_tier IS 'Entitlement tier name (free, pro, ...). The billing module (kita-stripe) writes it; everything else reads it. Tier names are product config: no tier table.';

COMMENT ON COLUMN app.kita_users.account_status IS 'active | suspended | deleted. Soft delete sets deleted_at and account_status = deleted.';

CREATE UNIQUE INDEX IF NOT EXISTS idx_kita_users_auth_provider_id ON app.kita_users USING btree (auth_provider_id);

CREATE INDEX IF NOT EXISTS idx_kita_users_email_lower ON app.kita_users USING btree (lower((email)::text));

CREATE INDEX IF NOT EXISTS idx_kita_users_account_status ON app.kita_users USING btree (account_status);

CREATE INDEX IF NOT EXISTS idx_kita_users_signup_date ON app.kita_users USING btree (signup_date);

CREATE INDEX IF NOT EXISTS idx_kita_users_last_login_at ON app.kita_users USING btree (last_login_at) WHERE (last_login_at IS NOT NULL);

CREATE INDEX IF NOT EXISTS idx_kita_users_deleted_at ON app.kita_users USING btree (deleted_at) WHERE (deleted_at IS NOT NULL);

CREATE INDEX IF NOT EXISTS idx_kita_users_deletion_scheduled ON app.kita_users USING btree (deletion_scheduled_at) WHERE (deletion_scheduled_at IS NOT NULL);

-- ----------------------------------------------------------------------
-- Table: app.kita_api_keys
-- Store ONLY the SHA-256 hash. Show the user the raw key once, then only
-- key_prefix.
CREATE TABLE IF NOT EXISTS app.kita_api_keys (
    api_key_id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    key_hash text NOT NULL,
    key_prefix text NOT NULL,
    key_name text NOT NULL,
    environment text DEFAULT 'prod'::text NOT NULL,
    scopes jsonb DEFAULT '{"read": true, "write": false}'::jsonb,
    is_active boolean DEFAULT true,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    last_used_at timestamp with time zone,
    expires_at timestamp with time zone,
    revoked_at timestamp with time zone,
    revoked_reason text,
    created_from_ip inet,
    last_used_from_ip inet,
    usage_count bigint DEFAULT 0,
    user_agent text,
    notes text,
    CONSTRAINT kita_api_keys_pkey PRIMARY KEY (api_key_id),
    CONSTRAINT kita_api_keys_key_hash_key UNIQUE (key_hash),
    CONSTRAINT kita_api_keys_environment_check CHECK ((environment = ANY (ARRAY['dev'::text, 'prod'::text]))),
    CONSTRAINT kita_api_keys_user_fk FOREIGN KEY (user_id) REFERENCES app.kita_users(user_id) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_api_keys_expired ON app.kita_api_keys USING btree (expires_at) WHERE ((is_active = true) AND (expires_at IS NOT NULL));

CREATE INDEX IF NOT EXISTS idx_api_keys_key_hash_active ON app.kita_api_keys USING btree (key_hash) WHERE ((is_active = true) AND (revoked_at IS NULL));

CREATE INDEX IF NOT EXISTS idx_api_keys_prefix ON app.kita_api_keys USING btree (key_prefix);

CREATE INDEX IF NOT EXISTS idx_api_keys_user_id ON app.kita_api_keys USING btree (user_id);

-- ----------------------------------------------------------------------
-- View: app.kita_api_key_stats
CREATE OR REPLACE VIEW app.kita_api_key_stats AS
 SELECT count(*) FILTER (WHERE ((is_active = true) AND (revoked_at IS NULL))) AS active_keys,
    count(*) FILTER (WHERE (revoked_at IS NOT NULL)) AS revoked_keys,
    count(*) FILTER (WHERE ((expires_at IS NOT NULL) AND (expires_at < CURRENT_TIMESTAMP))) AS expired_keys,
    count(DISTINCT user_id) FILTER (WHERE (is_active = true)) AS users_with_keys,
    sum(usage_count) AS total_usage,
    avg(usage_count) FILTER (WHERE (is_active = true)) AS avg_usage_per_key,
    max(last_used_at) AS most_recent_usage,
    count(*) FILTER (WHERE (environment = 'dev'::text)) AS dev_keys,
    count(*) FILTER (WHERE (environment = 'prod'::text)) AS prod_keys
   FROM app.kita_api_keys;

COMMENT ON VIEW app.kita_api_key_stats IS 'Aggregate statistics for API key usage monitoring.';

-- ----------------------------------------------------------------------
-- Function: app.kita_validate_api_key
-- The lookup kita-auth's validate_api_key_db() needs, in one read-only round
-- trip: hash in, owner + tier out. Returns no row for an unknown, inactive,
-- revoked, or expired key, or for a locked or deleted account.
CREATE OR REPLACE FUNCTION app.kita_validate_api_key(p_key_hash text) RETURNS TABLE(user_id uuid, api_key_id uuid, tier character varying, scopes jsonb)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path = pg_catalog, pg_temp
    AS $$
    SELECT k.user_id, k.api_key_id, u.subscription_tier, k.scopes
    FROM app.kita_api_keys k
    JOIN app.kita_users u ON u.user_id = k.user_id
    WHERE k.key_hash = p_key_hash
      AND k.is_active
      AND k.revoked_at IS NULL
      AND (k.expires_at IS NULL OR k.expires_at > CURRENT_TIMESTAMP)
      AND NOT u.account_locked
      AND u.deleted_at IS NULL;
$$;

COMMENT ON FUNCTION app.kita_validate_api_key(p_key_hash text) IS 'Authorizer lookup: SELECT * FROM app.kita_validate_api_key(sha256_hex). No row = reject.';

-- ----------------------------------------------------------------------
-- Function: app.cleanup_expired_api_keys
CREATE OR REPLACE FUNCTION app.cleanup_expired_api_keys() RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path = pg_catalog, pg_temp
    AS $$
DECLARE
    v_count INTEGER;
BEGIN
    UPDATE app.kita_api_keys
    SET
        is_active = false,
        revoked_at = CURRENT_TIMESTAMP,
        revoked_reason = 'Expired automatically'
    WHERE is_active = true
        AND expires_at IS NOT NULL
        AND expires_at < CURRENT_TIMESTAMP
        AND revoked_at IS NULL;

    GET DIAGNOSTICS v_count = ROW_COUNT;

    RETURN v_count;
END;
$$;

COMMENT ON FUNCTION app.cleanup_expired_api_keys() IS 'Deactivates expired API keys. Run periodically (kita-batch job or cron).';

-- ----------------------------------------------------------------------
-- Function: app.get_user_api_keys
CREATE OR REPLACE FUNCTION app.get_user_api_keys(p_user_id uuid, p_include_revoked boolean DEFAULT false) RETURNS TABLE(api_key_id uuid, key_prefix text, key_name text, environment text, scopes jsonb, is_active boolean, created_at timestamp with time zone, last_used_at timestamp with time zone, expires_at timestamp with time zone, revoked_at timestamp with time zone, revoked_reason text, usage_count bigint)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path = pg_catalog, pg_temp
    AS $$
BEGIN
    RETURN QUERY
    SELECT
        k.api_key_id,
        k.key_prefix,
        k.key_name,
        k.environment,
        k.scopes,
        k.is_active,
        k.created_at,
        k.last_used_at,
        k.expires_at,
        k.revoked_at,
        k.revoked_reason,
        k.usage_count
    FROM app.kita_api_keys k
    WHERE k.user_id = p_user_id
        AND (p_include_revoked = true OR k.revoked_at IS NULL)
    ORDER BY k.created_at DESC;
END;
$$;

COMMENT ON FUNCTION app.get_user_api_keys(p_user_id uuid, p_include_revoked boolean) IS 'Lists user API keys with masked data (never returns key_hash). Used for dashboard display.';
