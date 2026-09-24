-- kita-db optional pack: api_platform
-- tables: kita_api_logs
-- extends: kita_app_settings (seeds key api_rate_limits)
-- pairs with: kita-auth (authorizer logs every request here), kita-api (rate-limit headers)
-- requires: core only (apply core/ first; no other pack needed)
--
-- Per-request API log, rate limiting (daily + hourly windows per tier), and
-- monitoring views (recent errors, popular endpoints, usage, rate-limit status).
-- Rate limits are config in kita_app_settings.api_rate_limits:
--   {"enabled": true, "tiers": {"free": {"daily_limit": n, "hourly_limit": n}, ...}}
-- A tier with no entry is unlimited. API keys themselves are core.
--
-- kita-auth wiring: point the authorizer's log_request() at
--   SELECT app.kita_log_auth_request(auth_method, user_ref, key_hash, path)
-- It accepts kita-auth's auth_method values (guest, firebase, service,
-- api_key) and a Firebase uid or a user uuid as user_ref.
--
-- Idempotent: safe to re-run. Apply with ./deploy.sh api_platform

SET statement_timeout = 0;
-- ----------------------------------------------------------------------
-- Function: app.check_api_rate_limit
CREATE OR REPLACE FUNCTION app.check_api_rate_limit(p_user_id uuid, p_tier text DEFAULT 'free'::text, OUT within_limit boolean, OUT daily_count integer, OUT daily_limit integer, OUT hourly_count integer, OUT hourly_limit integer, OUT reset_at_daily timestamp with time zone, OUT reset_at_hourly timestamp with time zone) RETURNS record
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path = pg_catalog, pg_temp
    AS $$
DECLARE
    v_rate_config JSONB;
    v_feature_enabled BOOLEAN;
BEGIN
    -- Get rate limits from kita_app_settings.api_rate_limits
    SELECT
        COALESCE((value->>'enabled')::boolean, true),
        value->'tiers'->p_tier
    INTO
        v_feature_enabled,
        v_rate_config
    FROM app.kita_app_settings
    WHERE key = 'api_rate_limits';

    -- If disabled, or no config for this tier, allow unlimited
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

COMMENT ON FUNCTION app.check_api_rate_limit(p_user_id uuid, p_tier text, OUT within_limit boolean, OUT daily_count integer, OUT daily_limit integer, OUT hourly_count integer, OUT hourly_limit integer, OUT reset_at_daily timestamp with time zone, OUT reset_at_hourly timestamp with time zone) IS 'Checks if user is within API rate limits based on tier. Returns counts and limits for rate limit headers. Config: kita_app_settings key api_rate_limits.';

-- ----------------------------------------------------------------------
-- Function: app.cleanup_old_api_logs
CREATE OR REPLACE FUNCTION app.cleanup_old_api_logs(p_days_to_keep integer DEFAULT 90) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path = pg_catalog, pg_temp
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
-- Function: app.get_rate_limit_info
CREATE OR REPLACE FUNCTION app.get_rate_limit_info(p_user_id uuid, p_tier text) RETURNS TABLE(limit_type text, current_count integer, max_limit integer, remaining integer, reset_at timestamp with time zone)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path = pg_catalog, pg_temp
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
-- Function: app.log_api_request
CREATE OR REPLACE FUNCTION app.log_api_request(p_request_id text, p_user_id uuid, p_auth_method text, p_api_key_id uuid DEFAULT NULL::uuid, p_http_method text DEFAULT 'GET'::text, p_path text DEFAULT '/'::text, p_query_string text DEFAULT NULL::text, p_status_code integer DEFAULT NULL::integer, p_latency_ms integer DEFAULT NULL::integer, p_ip_address inet DEFAULT NULL::inet, p_user_agent text DEFAULT NULL::text, p_environment text DEFAULT 'prod'::text, p_error_type text DEFAULT NULL::text, p_error_message text DEFAULT NULL::text, p_api_version text DEFAULT 'v1'::text, p_edge_request_id text DEFAULT NULL::text) RETURNS bigint
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path = pg_catalog, pg_temp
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
    SET search_path = pg_catalog, pg_temp
    AS $$
DECLARE
    v_user_id    uuid := p_user_id;
    v_api_key_id uuid := NULL;
BEGIN
    -- Resolve the auth provider uid to our user_id when the caller could not.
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

COMMENT ON FUNCTION app.log_api_request_auth(p_request_id text, p_auth_method text, p_auth_provider_id text, p_user_id uuid, p_key_hash text, p_http_method text, p_path text, p_query_string text, p_status_code integer, p_latency_ms integer, p_ip_address inet, p_user_agent text, p_environment text, p_error_type text, p_error_message text, p_api_version text, p_edge_request_id text) IS 'Authorizer-facing wrapper over log_api_request(). Resolves user_id from an auth_provider_id and api_key_id from a key_hash, so the Lambda logs a request in one round trip.';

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
    CONSTRAINT kita_api_logs_auth_method_check CHECK ((auth_method = ANY (ARRAY['jwt'::text, 'firebase'::text, 'api_key'::text, 'service_key'::text, 'service'::text, 'anonymous'::text, 'guest'::text]))),
    CONSTRAINT kita_api_logs_environment_check CHECK ((environment = ANY (ARRAY['dev'::text, 'prod'::text])))
);

COMMENT ON COLUMN app.kita_api_logs.user_id IS 'Resolved application user_id. NULL for anonymous/guest requests, which carry no identity. Use auth_method to tell guest traffic from authenticated.';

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

COMMENT ON VIEW app.kita_api_popular_endpoints IS 'Endpoint traffic over the last 7 days. success_rate is NULL when no row for that path recorded a status_code; compare it against measured_count before reading it.';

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
         SELECT t.key AS tier_name,
            ((t.value ->> 'daily_limit'::text))::integer AS daily_limit,
            ((t.value ->> 'hourly_limit'::text))::integer AS hourly_limit
           FROM app.kita_app_settings s,
            LATERAL jsonb_each((s.value -> 'tiers'::text)) t(key, value)
          WHERE (s.key = 'api_rate_limits'::text)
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

ALTER TABLE ONLY app.kita_api_logs ALTER COLUMN log_id SET DEFAULT nextval('app.kita_api_logs_log_id_seq'::regclass);

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_api_logs_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_api_logs
    ADD CONSTRAINT kita_api_logs_pkey PRIMARY KEY (log_id);
    END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_api_logs_api_key ON app.kita_api_logs USING btree (api_key_id, "timestamp" DESC) WHERE (api_key_id IS NOT NULL);

CREATE INDEX IF NOT EXISTS idx_api_logs_errors ON app.kita_api_logs USING btree (error_type, "timestamp" DESC) WHERE (error_type IS NOT NULL);

CREATE INDEX IF NOT EXISTS idx_api_logs_path_timestamp ON app.kita_api_logs USING btree (path, "timestamp" DESC);

CREATE INDEX IF NOT EXISTS idx_api_logs_rate_limit ON app.kita_api_logs USING btree (user_id, "timestamp" DESC);

CREATE INDEX IF NOT EXISTS idx_api_logs_status ON app.kita_api_logs USING btree (status_code, "timestamp" DESC) WHERE (status_code >= 400);

CREATE INDEX IF NOT EXISTS idx_api_logs_user_timestamp ON app.kita_api_logs USING btree (user_id, "timestamp" DESC);

-- ----------------------------------------------------------------------
-- Function: app.kita_log_auth_request
-- Matches kita-auth's authorizer call shape: log_request(auth_method,
-- user_ref, key_hash, path). user_ref is a user uuid, a Firebase uid, or a
-- service principal; anything that is not a uuid is resolved through
-- kita_users.auth_provider_id (no match = NULL user, still logged).
CREATE OR REPLACE FUNCTION app.kita_log_auth_request(p_auth_method text, p_user_ref text DEFAULT NULL::text, p_key_hash text DEFAULT NULL::text, p_path text DEFAULT '/'::text) RETURNS bigint
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path = pg_catalog, pg_temp
    AS $$
DECLARE
    v_user_id uuid := NULL;
BEGIN
    IF p_user_ref ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
        v_user_id := p_user_ref::uuid;
    END IF;

    RETURN app.log_api_request_auth(
        p_request_id       => gen_random_uuid()::text,
        p_auth_method      => p_auth_method,
        p_auth_provider_id => CASE WHEN v_user_id IS NULL THEN p_user_ref END,
        p_user_id          => v_user_id,
        p_key_hash         => p_key_hash,
        p_path             => COALESCE(p_path, '/')
    );
END;
$$;

COMMENT ON FUNCTION app.kita_log_auth_request(p_auth_method text, p_user_ref text, p_key_hash text, p_path text) IS 'kita-auth authorizer entry point: SELECT app.kita_log_auth_request(auth_method, user_ref, key_hash, path). Best-effort by contract: the caller swallows errors.';

-- --------------------------------------------------------------------------
-- Seed: default per-tier API rate limits. Edit the row, not this file.
-- --------------------------------------------------------------------------
INSERT INTO app.kita_app_settings (key, value, description)
VALUES ('api_rate_limits',
        '{"enabled": true,
          "tiers": {"free": {"daily_limit": 1000, "hourly_limit": 100},
                    "pro": {"daily_limit": 100000, "hourly_limit": 10000}}}'::jsonb,
        'Per-tier API key rate limits. Read by app.check_api_rate_limit() and app.kita_api_rate_limit_status. A tier with no entry is unlimited.')
ON CONFLICT (key) DO NOTHING;
