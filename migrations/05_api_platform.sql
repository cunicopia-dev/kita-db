-- kita-db migration: 05_api_platform.sql
-- Part of Keith's Information Technology Architecture (kita).
-- Idempotent: safe to re-run (IF NOT EXISTS / CREATE OR REPLACE / ON CONFLICT DO NOTHING).

SET statement_timeout = 0;

-- ----------------------------------------------------------------------
-- Function: app.check_api_rate_limit
CREATE OR REPLACE FUNCTION app.check_api_rate_limit(p_user_id uuid, p_tier text DEFAULT 'free'::text, OUT within_limit boolean, OUT daily_count integer, OUT daily_limit integer, OUT hourly_count integer, OUT hourly_limit integer, OUT reset_at_daily timestamp with time zone, OUT reset_at_hourly timestamp with time zone) RETURNS record
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
DECLARE
    v_rate_config JSONB;
    v_feature_enabled BOOLEAN;
BEGIN
    -- Get rate limits from feature flag metadata
    SELECT
        main_enabled,
        feature_metadata->p_tier
    INTO
        v_feature_enabled,
        v_rate_config
    FROM app.kita_feature_flags
    WHERE feature_key = 'api_rate_limiting';

    -- If feature disabled or no config found, allow unlimited
    IF v_feature_enabled IS FALSE OR v_rate_config IS NULL THEN
        within_limit := true;
        daily_limit := -1;
        hourly_limit := -1;
        daily_count := 0;
        hourly_count := 0;
        reset_at_daily := NULL;
        reset_at_hourly := NULL;
        RETURN;
    END IF;

    -- Extract limits for tier
    daily_limit := (v_rate_config->>'daily_limit')::INTEGER;
    hourly_limit := (v_rate_config->>'hourly_limit')::INTEGER;

    -- Calculate reset times (midnight UTC for daily, top of hour for hourly)
    reset_at_daily := (CURRENT_DATE + INTERVAL '1 day') AT TIME ZONE 'UTC';
    reset_at_hourly := (date_trunc('hour', CURRENT_TIMESTAMP) + INTERVAL '1 hour') AT TIME ZONE 'UTC';

    -- Count requests in last 24 hours (daily window)
    -- Uses index: idx_api_logs_user_timestamp
    SELECT COUNT(*)
    INTO daily_count
    FROM app.kita_api_logs
    WHERE user_id = p_user_id
        AND auth_method = 'api_key'
        AND timestamp > CURRENT_TIMESTAMP - INTERVAL '24 hours';

    -- Count requests in last 1 hour (hourly window)
    SELECT COUNT(*)
    INTO hourly_count
    FROM app.kita_api_logs
    WHERE user_id = p_user_id
        AND auth_method = 'api_key'
        AND timestamp > CURRENT_TIMESTAMP - INTERVAL '1 hour';

    -- Check if within limits (must pass BOTH daily and hourly)
    within_limit := (daily_count < daily_limit) AND (hourly_count < hourly_limit);

END;
$$;

COMMENT ON FUNCTION app.check_api_rate_limit(p_user_id uuid, p_tier text, OUT within_limit boolean, OUT daily_count integer, OUT daily_limit integer, OUT hourly_count integer, OUT hourly_limit integer, OUT reset_at_daily timestamp with time zone, OUT reset_at_hourly timestamp with time zone) IS 'Checks if user is within API rate limits based on tier. Returns counts and limits for rate limit headers. Feature flag driven.';

-- ----------------------------------------------------------------------
-- Function: app.cleanup_expired_api_keys
CREATE OR REPLACE FUNCTION app.cleanup_expired_api_keys() RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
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

COMMENT ON FUNCTION app.cleanup_expired_api_keys() IS 'Deactivates expired API keys. Should be run periodically via cron job.';

-- ----------------------------------------------------------------------
-- Function: app.cleanup_old_api_logs
CREATE OR REPLACE FUNCTION app.cleanup_old_api_logs(p_days_to_keep integer DEFAULT 90) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
DECLARE
    v_count INTEGER;
BEGIN
    DELETE FROM app.kita_api_logs
    WHERE timestamp < CURRENT_TIMESTAMP - (p_days_to_keep || ' days')::INTERVAL;

    GET DIAGNOSTICS v_count = ROW_COUNT;

    RETURN v_count;
END;
$$;

COMMENT ON FUNCTION app.cleanup_old_api_logs(p_days_to_keep integer) IS 'Deletes API logs older than N days (default 90). Should be run periodically via cron job.';

-- ----------------------------------------------------------------------
-- Function: app.cleanup_old_webhook_claims
CREATE OR REPLACE FUNCTION app.cleanup_old_webhook_claims(retention_days integer DEFAULT 30) RETURNS integer
    LANGUAGE plpgsql
    AS $$
DECLARE
    deleted_count INTEGER;
BEGIN
    DELETE FROM app.kita_webhook_claims
    WHERE claimed_at < NOW() - (retention_days || ' days')::INTERVAL
    AND status IN ('completed', 'failed');

    GET DIAGNOSTICS deleted_count = ROW_COUNT;
    RETURN deleted_count;
END;
$$;

COMMENT ON FUNCTION app.cleanup_old_webhook_claims(retention_days integer) IS 'Removes webhook claims older than retention_days. Call periodically to prevent table bloat.';

-- ----------------------------------------------------------------------
-- Function: app.get_rate_limit_info
CREATE OR REPLACE FUNCTION app.get_rate_limit_info(p_user_id uuid, p_tier text) RETURNS TABLE(limit_type text, current_count integer, max_limit integer, remaining integer, reset_at timestamp with time zone)
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
DECLARE
    v_result RECORD;
BEGIN
    -- Check rate limits
    SELECT * INTO v_result
    FROM app.check_api_rate_limit(p_user_id, p_tier);

    -- Return daily limit info
    RETURN QUERY SELECT
        'daily'::TEXT as limit_type,
        v_result.daily_count as current_count,
        v_result.daily_limit as max_limit,
        GREATEST(v_result.daily_limit - v_result.daily_count, 0) as remaining,
        v_result.reset_at_daily as reset_at;

    -- Return hourly limit info
    RETURN QUERY SELECT
        'hourly'::TEXT as limit_type,
        v_result.hourly_count as current_count,
        v_result.hourly_limit as max_limit,
        GREATEST(v_result.hourly_limit - v_result.hourly_count, 0) as remaining,
        v_result.reset_at_hourly as reset_at;
END;
$$;

COMMENT ON FUNCTION app.get_rate_limit_info(p_user_id uuid, p_tier text) IS 'Returns rate limit status for populating response headers (X-RateLimit-Remaining, etc.). Returns both daily and hourly windows.';

-- ----------------------------------------------------------------------
-- Function: app.get_user_api_keys
CREATE OR REPLACE FUNCTION app.get_user_api_keys(p_user_id uuid, p_include_revoked boolean DEFAULT false) RETURNS TABLE(api_key_id uuid, key_prefix text, key_name text, environment text, scopes jsonb, is_active boolean, created_at timestamp with time zone, last_used_at timestamp with time zone, expires_at timestamp with time zone, revoked_at timestamp with time zone, revoked_reason text, usage_count bigint)
    LANGUAGE plpgsql SECURITY DEFINER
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

-- ----------------------------------------------------------------------
-- Function: app.log_api_request
CREATE OR REPLACE FUNCTION app.log_api_request(p_request_id text, p_user_id uuid, p_auth_method text, p_api_key_id uuid DEFAULT NULL::uuid, p_http_method text DEFAULT 'GET'::text, p_path text DEFAULT '/'::text, p_query_string text DEFAULT NULL::text, p_status_code integer DEFAULT NULL::integer, p_latency_ms integer DEFAULT NULL::integer, p_ip_address inet DEFAULT NULL::inet, p_user_agent text DEFAULT NULL::text, p_environment text DEFAULT 'prod'::text, p_error_type text DEFAULT NULL::text, p_error_message text DEFAULT NULL::text, p_api_version text DEFAULT 'v1'::text, p_edge_request_id text DEFAULT NULL::text) RETURNS bigint
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
DECLARE
    v_log_id BIGINT;
BEGIN
    INSERT INTO app.kita_api_logs (
        request_id,
        user_id,
        auth_method,
        api_key_id,
        http_method,
        path,
        query_string,
        status_code,
        latency_ms,
        ip_address,
        user_agent,
        environment,
        error_type,
        error_message,
        api_version,
        edge_request_id
    )
    VALUES (
        p_request_id,
        p_user_id,
        p_auth_method,
        p_api_key_id,
        p_http_method,
        p_path,
        p_query_string,
        p_status_code,
        p_latency_ms,
        p_ip_address,
        p_user_agent,
        p_environment,
        p_error_type,
        p_error_message,
        p_api_version,
        p_edge_request_id
    )
    RETURNING log_id INTO v_log_id;

    RETURN v_log_id;
END;
$$;

COMMENT ON FUNCTION app.log_api_request(p_request_id text, p_user_id uuid, p_auth_method text, p_api_key_id uuid, p_http_method text, p_path text, p_query_string text, p_status_code integer, p_latency_ms integer, p_ip_address inet, p_user_agent text, p_environment text, p_error_type text, p_error_message text, p_api_version text, p_edge_request_id text) IS 'Logs API request. Called by Lambda Authorizer after authentication. Returns log_id.';

-- ----------------------------------------------------------------------
-- Function: app.log_api_request_auth
CREATE OR REPLACE FUNCTION app.log_api_request_auth(p_request_id text, p_auth_method text, p_auth_provider_id text DEFAULT NULL::text, p_user_id uuid DEFAULT NULL::uuid, p_key_hash text DEFAULT NULL::text, p_http_method text DEFAULT 'GET'::text, p_path text DEFAULT '/'::text, p_query_string text DEFAULT NULL::text, p_status_code integer DEFAULT NULL::integer, p_latency_ms integer DEFAULT NULL::integer, p_ip_address inet DEFAULT NULL::inet, p_user_agent text DEFAULT NULL::text, p_environment text DEFAULT 'prod'::text, p_error_type text DEFAULT NULL::text, p_error_message text DEFAULT NULL::text, p_api_version text DEFAULT 'v1'::text, p_edge_request_id text DEFAULT NULL::text) RETURNS bigint
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
DECLARE
    v_user_id    uuid := p_user_id;
    v_api_key_id uuid := NULL;
BEGIN
    -- Resolve the the auth provider uid to our user_id when the caller could not.
    IF v_user_id IS NULL AND p_auth_provider_id IS NOT NULL THEN
        SELECT user_id INTO v_user_id
        FROM app.kita_users
        WHERE auth_provider_id = p_auth_provider_id;
    END IF;

    -- Resolve the key hash to an api_key_id. validate_api_key() does not
    -- return it, and the authorizer has no reason to make a second query.
    IF p_key_hash IS NOT NULL THEN
        SELECT api_key_id INTO v_api_key_id
        FROM app.kita_api_keys
        WHERE key_hash = p_key_hash;
    END IF;

    RETURN app.log_api_request(
        p_request_id            => p_request_id,
        p_user_id               => v_user_id,
        p_auth_method           => p_auth_method,
        p_api_key_id            => v_api_key_id,
        p_http_method           => p_http_method,
        p_path                  => p_path,
        p_query_string          => p_query_string,
        p_status_code           => p_status_code,
        p_latency_ms            => p_latency_ms,
        p_ip_address            => p_ip_address,
        p_user_agent            => p_user_agent,
        p_environment           => p_environment,
        p_error_type            => p_error_type,
        p_error_message         => p_error_message,
        p_api_version           => p_api_version,
        p_edge_request_id => p_edge_request_id
    );
END;
$$;

COMMENT ON FUNCTION app.log_api_request_auth(p_request_id text, p_auth_method text, p_auth_provider_id text, p_user_id uuid, p_key_hash text, p_http_method text, p_path text, p_query_string text, p_status_code integer, p_latency_ms integer, p_ip_address inet, p_user_agent text, p_environment text, p_error_type text, p_error_message text, p_api_version text, p_edge_request_id text) IS 'Authorizer-facing wrapper over log_api_request(). Resolves user_id from a the auth provider auth_provider_id and api_key_id from a key_hash, so the Lambda logs a request in one round trip. See issue #313.';

-- ----------------------------------------------------------------------
-- Table: app.kita_api_logs
CREATE TABLE IF NOT EXISTS app.kita_api_logs (
    log_id bigint NOT NULL,
    request_id text NOT NULL,
    "timestamp" timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    user_id uuid,
    auth_method text NOT NULL,
    api_key_id uuid,
    http_method text NOT NULL,
    path text NOT NULL,
    query_string text,
    status_code integer,
    latency_ms integer,
    ip_address inet,
    user_agent text,
    environment text DEFAULT 'prod'::text NOT NULL,
    error_type text,
    error_message text,
    api_version text DEFAULT 'v1'::text,
    edge_request_id text,
    CONSTRAINT kita_api_logs_auth_method_check CHECK ((auth_method = ANY (ARRAY['jwt'::text, 'api_key'::text, 'service_key'::text, 'anonymous'::text]))),
    CONSTRAINT kita_api_logs_environment_check CHECK ((environment = ANY (ARRAY['dev'::text, 'prod'::text])))
);

COMMENT ON COLUMN app.kita_api_logs.user_id IS 'Resolved the application user_id. NULL for anonymous/guest requests, which carry no identity. Use auth_method to tell guest traffic from authenticated.';

-- ----------------------------------------------------------------------
-- View: app.kita_api_errors_recent
CREATE OR REPLACE VIEW app.kita_api_errors_recent AS
 SELECT "timestamp",
    user_id,
    auth_method,
    http_method,
    path,
    status_code,
    error_type,
    error_message,
    ip_address,
    environment,
    request_id
   FROM app.kita_api_logs
  WHERE ((error_type IS NOT NULL) AND ("timestamp" > (CURRENT_TIMESTAMP - '24:00:00'::interval)))
  ORDER BY "timestamp" DESC
 LIMIT 1000;

COMMENT ON VIEW app.kita_api_errors_recent IS 'Recent API errors (last 24 hours). Used for monitoring and alerting.';

-- ----------------------------------------------------------------------
-- Table: app.kita_api_keys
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
    CONSTRAINT kita_api_keys_environment_check CHECK ((environment = ANY (ARRAY['dev'::text, 'prod'::text])))
);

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

CREATE SEQUENCE IF NOT EXISTS app.kita_api_logs_log_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

ALTER SEQUENCE app.kita_api_logs_log_id_seq OWNED BY app.kita_api_logs.log_id;

-- ----------------------------------------------------------------------
-- View: app.kita_api_popular_endpoints
CREATE OR REPLACE VIEW app.kita_api_popular_endpoints AS
 SELECT path,
    count(*) AS request_count,
    count(DISTINCT user_id) AS unique_users,
    avg(latency_ms) FILTER (WHERE (latency_ms IS NOT NULL)) AS avg_latency_ms,
    count(*) FILTER (WHERE (status_code >= 400)) AS error_count,
    round(((100.0 * (count(*) FILTER (WHERE (status_code < 400)))::numeric) / (NULLIF(count(*) FILTER (WHERE (status_code IS NOT NULL)), 0))::numeric), 2) AS success_rate,
    count(*) FILTER (WHERE (status_code IS NOT NULL)) AS measured_count
   FROM app.kita_api_logs
  WHERE ("timestamp" > (CURRENT_TIMESTAMP - '7 days'::interval))
  GROUP BY path
  ORDER BY (count(*)) DESC
 LIMIT 100;

COMMENT ON VIEW app.kita_api_popular_endpoints IS 'Endpoint traffic over the last 7 days. success_rate is NULL when no row for that path recorded a status_code; compare it against measured_count before reading it. See issue #313.';

-- ----------------------------------------------------------------------
-- View: app.kita_api_rate_limit_status
CREATE OR REPLACE VIEW app.kita_api_rate_limit_status AS
 WITH user_counts AS (
         SELECT kita_api_logs.user_id,
            count(*) FILTER (WHERE (kita_api_logs."timestamp" > (CURRENT_TIMESTAMP - '24:00:00'::interval))) AS daily_count,
            count(*) FILTER (WHERE (kita_api_logs."timestamp" > (CURRENT_TIMESTAMP - '01:00:00'::interval))) AS hourly_count
           FROM app.kita_api_logs
          WHERE (kita_api_logs.auth_method = 'api_key'::text)
          GROUP BY kita_api_logs.user_id
        ), tier_limits AS (
         SELECT 'free'::text AS tier_name,
            (((kita_feature_flags.feature_metadata -> 'free'::text) ->> 'daily_limit'::text))::integer AS daily_limit,
            (((kita_feature_flags.feature_metadata -> 'free'::text) ->> 'hourly_limit'::text))::integer AS hourly_limit
           FROM app.kita_feature_flags
          WHERE ((kita_feature_flags.feature_key)::text = 'api_rate_limiting'::text)
        UNION ALL
         SELECT 'pro'::text AS tier_name,
            (((kita_feature_flags.feature_metadata -> 'pro'::text) ->> 'daily_limit'::text))::integer AS daily_limit,
            (((kita_feature_flags.feature_metadata -> 'pro'::text) ->> 'hourly_limit'::text))::integer AS hourly_limit
           FROM app.kita_feature_flags
          WHERE ((kita_feature_flags.feature_key)::text = 'api_rate_limiting'::text)
        UNION ALL
         SELECT 'elite'::text AS tier_name,
            (((kita_feature_flags.feature_metadata -> 'elite'::text) ->> 'daily_limit'::text))::integer AS daily_limit,
            (((kita_feature_flags.feature_metadata -> 'elite'::text) ->> 'hourly_limit'::text))::integer AS hourly_limit
           FROM app.kita_feature_flags
          WHERE ((kita_feature_flags.feature_key)::text = 'api_rate_limiting'::text)
        )
 SELECT u.user_id,
    u.email,
    u.subscription_tier,
    uc.daily_count,
    tl.daily_limit,
    round(((100.0 * (uc.daily_count)::numeric) / (NULLIF(tl.daily_limit, 0))::numeric), 1) AS daily_pct,
    (tl.daily_limit - uc.daily_count) AS daily_remaining,
    uc.hourly_count,
    tl.hourly_limit,
    round(((100.0 * (uc.hourly_count)::numeric) / (NULLIF(tl.hourly_limit, 0))::numeric), 1) AS hourly_pct,
    (tl.hourly_limit - uc.hourly_count) AS hourly_remaining,
        CASE
            WHEN (uc.daily_count >= tl.daily_limit) THEN 'daily_exceeded'::text
            WHEN (uc.hourly_count >= tl.hourly_limit) THEN 'hourly_exceeded'::text
            WHEN ((uc.daily_count)::numeric >= ((tl.daily_limit)::numeric * 0.8)) THEN 'daily_warning'::text
            WHEN ((uc.hourly_count)::numeric >= ((tl.hourly_limit)::numeric * 0.8)) THEN 'hourly_warning'::text
            ELSE 'ok'::text
        END AS status
   FROM ((app.kita_users u
     JOIN user_counts uc ON ((u.user_id = uc.user_id)))
     JOIN tier_limits tl ON (((u.subscription_tier)::text = tl.tier_name)))
  WHERE (uc.daily_count > 0)
  ORDER BY (round(((100.0 * (uc.daily_count)::numeric) / (NULLIF(tl.daily_limit, 0))::numeric), 1)) DESC, (round(((100.0 * (uc.hourly_count)::numeric) / (NULLIF(tl.hourly_limit, 0))::numeric), 1)) DESC;

COMMENT ON VIEW app.kita_api_rate_limit_status IS 'Real-time view of API rate limit status for all users. Shows users approaching or exceeding limits. Used for monitoring and proactive support.';

-- ----------------------------------------------------------------------
-- View: app.kita_api_usage_stats
CREATE OR REPLACE VIEW app.kita_api_usage_stats AS
 SELECT date_trunc('day'::text, "timestamp") AS day,
    count(*) AS total_requests,
    count(*) FILTER (WHERE (auth_method = 'jwt'::text)) AS jwt_requests,
    count(*) FILTER (WHERE (auth_method = 'api_key'::text)) AS api_key_requests,
    count(*) FILTER (WHERE (status_code < 300)) AS success_count,
    count(*) FILTER (WHERE ((status_code >= 400) AND (status_code < 500))) AS client_error_count,
    count(*) FILTER (WHERE (status_code >= 500)) AS server_error_count,
    avg(latency_ms) FILTER (WHERE (latency_ms IS NOT NULL)) AS avg_latency_ms,
    percentile_cont((0.95)::double precision) WITHIN GROUP (ORDER BY ((latency_ms)::double precision)) FILTER (WHERE (latency_ms IS NOT NULL)) AS p95_latency_ms,
    count(DISTINCT user_id) AS unique_users,
    count(DISTINCT api_key_id) FILTER (WHERE (api_key_id IS NOT NULL)) AS unique_api_keys,
    environment
   FROM app.kita_api_logs
  WHERE ("timestamp" > (CURRENT_TIMESTAMP - '30 days'::interval))
  GROUP BY (date_trunc('day'::text, "timestamp")), environment
  ORDER BY (date_trunc('day'::text, "timestamp")) DESC;

COMMENT ON VIEW app.kita_api_usage_stats IS 'Daily API usage statistics for the last 30 days. Used for monitoring and analytics dashboards.';

-- ----------------------------------------------------------------------
-- Table: app.kita_webhook_claims
CREATE TABLE IF NOT EXISTS app.kita_webhook_claims (
    event_id character varying(255) NOT NULL,
    event_type character varying(100) NOT NULL,
    provider character varying(50) NOT NULL,
    claimed_at timestamp with time zone DEFAULT now() NOT NULL,
    completed_at timestamp with time zone,
    status character varying(50) DEFAULT 'processing'::character varying NOT NULL,
    error_message text,
    raw_event_type character varying(100),
    CONSTRAINT valid_status CHECK (((status)::text = ANY ((ARRAY['processing'::character varying, 'completed'::character varying, 'failed'::character varying])::text[])))
);

COMMENT ON TABLE app.kita_webhook_claims IS 'Tracks webhook processing to prevent duplicate handling. Claims expire after 5 minutes if not completed. Uses claim-before-process pattern for idempotency.';

COMMENT ON COLUMN app.kita_webhook_claims.event_id IS 'Unique event ID from the payment provider (e.g., evt_xxx)';

COMMENT ON COLUMN app.kita_webhook_claims.status IS 'processing = claimed but not yet done, completed = successfully processed, failed = processing error';

ALTER TABLE ONLY app.kita_api_logs ALTER COLUMN log_id SET DEFAULT nextval('app.kita_api_logs_log_id_seq'::regclass);

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_api_keys_key_hash_key') THEN
        ALTER TABLE ONLY app.kita_api_keys
    ADD CONSTRAINT kita_api_keys_key_hash_key UNIQUE (key_hash);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_api_keys_pkey') THEN
        ALTER TABLE ONLY app.kita_api_keys
    ADD CONSTRAINT kita_api_keys_pkey PRIMARY KEY (api_key_id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_api_logs_pkey') THEN
        ALTER TABLE ONLY app.kita_api_logs
    ADD CONSTRAINT kita_api_logs_pkey PRIMARY KEY (log_id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_webhook_claims_pkey') THEN
        ALTER TABLE ONLY app.kita_webhook_claims
    ADD CONSTRAINT kita_webhook_claims_pkey PRIMARY KEY (event_id);
    END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_api_keys_expired ON app.kita_api_keys USING btree (expires_at) WHERE ((is_active = true) AND (expires_at IS NOT NULL));

CREATE INDEX IF NOT EXISTS idx_api_keys_key_hash_active ON app.kita_api_keys USING btree (key_hash) WHERE ((is_active = true) AND (revoked_at IS NULL));

CREATE INDEX IF NOT EXISTS idx_api_keys_prefix ON app.kita_api_keys USING btree (key_prefix);

CREATE INDEX IF NOT EXISTS idx_api_keys_user_id ON app.kita_api_keys USING btree (user_id);

CREATE INDEX IF NOT EXISTS idx_api_logs_api_key ON app.kita_api_logs USING btree (api_key_id, "timestamp" DESC) WHERE (api_key_id IS NOT NULL);

CREATE INDEX IF NOT EXISTS idx_api_logs_errors ON app.kita_api_logs USING btree (error_type, "timestamp" DESC) WHERE (error_type IS NOT NULL);

CREATE INDEX IF NOT EXISTS idx_api_logs_path_timestamp ON app.kita_api_logs USING btree (path, "timestamp" DESC);

CREATE INDEX IF NOT EXISTS idx_api_logs_rate_limit ON app.kita_api_logs USING btree (user_id, "timestamp" DESC);

CREATE INDEX IF NOT EXISTS idx_api_logs_status ON app.kita_api_logs USING btree (status_code, "timestamp" DESC) WHERE (status_code >= 400);

CREATE INDEX IF NOT EXISTS idx_api_logs_user_timestamp ON app.kita_api_logs USING btree (user_id, "timestamp" DESC);

CREATE INDEX IF NOT EXISTS idx_webhook_claims_claimed_at ON app.kita_webhook_claims USING btree (claimed_at);

CREATE INDEX IF NOT EXISTS idx_webhook_claims_provider ON app.kita_webhook_claims USING btree (provider, claimed_at DESC);

CREATE INDEX IF NOT EXISTS idx_webhook_claims_status ON app.kita_webhook_claims USING btree (status);


