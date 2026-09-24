-- kita-db optional pack: ai
-- tables: kita_chat_conversations, kita_chat_limits, kita_chat_usage, kita_reports
-- extends: nothing
-- pairs with: kita-api (chat endpoints), kita-mcp-server (agent access to reports)
-- requires: core only (apply core/ first; no other pack needed)
--
-- LLM features: multi-turn chat history, per-tier daily chat limits (seeded
-- free/pro), atomic check-and-increment usage metering, and a provenance
-- ledger for generated reports (model, prompt hash, token usage, object
-- storage pointer, reproducibility key).
--
-- Idempotent: safe to re-run. Apply with ./deploy.sh ai

SET statement_timeout = 0;
-- ----------------------------------------------------------------------
-- Function: app.check_and_increment_chatbot_usage
CREATE OR REPLACE FUNCTION app.check_and_increment_chatbot_usage(p_user_id uuid, p_tier character varying DEFAULT 'free'::character varying, p_input_tokens integer DEFAULT 0, p_output_tokens integer DEFAULT 0) RETURNS TABLE(allowed boolean, remaining_messages integer, daily_limit integer, current_count integer, message text)
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_limit INTEGER;
    v_current INTEGER;
    v_remaining INTEGER;
BEGIN
    -- Get the limit for this tier
    SELECT daily_message_limit INTO v_limit
    FROM app.kita_chat_limits
    WHERE tier_name = p_tier;

    -- Default to free tier if not found
    IF v_limit IS NULL THEN
        v_limit := 5;
    END IF;

    -- Upsert usage record for today
    INSERT INTO app.kita_chat_usage (user_id, usage_date, message_count, token_count_input, token_count_output)
    VALUES (p_user_id, CURRENT_DATE, 0, 0, 0)
    ON CONFLICT (user_id, usage_date) DO NOTHING;

    -- Get current count
    SELECT message_count INTO v_current
    FROM app.kita_chat_usage
    WHERE user_id = p_user_id AND usage_date = CURRENT_DATE;

    v_current := COALESCE(v_current, 0);
    v_remaining := v_limit - v_current;

    -- Check if allowed
    IF v_current >= v_limit THEN
        RETURN QUERY SELECT
            FALSE,
            0,
            v_limit,
            v_current,
            format('Daily limit of %s messages reached. Upgrade your plan for more.', v_limit);
        RETURN;
    END IF;

    -- Increment the counter
    UPDATE app.kita_chat_usage
    SET
        message_count = message_count + 1,
        token_count_input = token_count_input + p_input_tokens,
        token_count_output = token_count_output + p_output_tokens,
        updated_at = NOW()
    WHERE user_id = p_user_id AND usage_date = CURRENT_DATE;

    RETURN QUERY SELECT
        TRUE,
        v_remaining - 1,
        v_limit,
        v_current + 1,
        NULL::TEXT;
END;
$$;

COMMENT ON FUNCTION app.check_and_increment_chatbot_usage(p_user_id uuid, p_tier character varying, p_input_tokens integer, p_output_tokens integer) IS 'Atomically checks limit and increments usage counter';

-- ----------------------------------------------------------------------
-- Function: app.get_chatbot_usage
CREATE OR REPLACE FUNCTION app.get_chatbot_usage(p_user_id uuid, p_tier character varying DEFAULT 'free'::character varying) RETURNS TABLE(remaining_messages integer, daily_limit integer, current_count integer, can_send boolean)
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_limit INTEGER;
    v_current INTEGER;
BEGIN
    -- Get the limit for this tier
    SELECT daily_message_limit INTO v_limit
    FROM app.kita_chat_limits
    WHERE tier_name = p_tier;

    IF v_limit IS NULL THEN
        v_limit := 5;
    END IF;

    -- Get current count
    SELECT COALESCE(message_count, 0) INTO v_current
    FROM app.kita_chat_usage
    WHERE user_id = p_user_id AND usage_date = CURRENT_DATE;

    v_current := COALESCE(v_current, 0);

    RETURN QUERY SELECT
        v_limit - v_current,
        v_limit,
        v_current,
        v_current < v_limit;
END;
$$;

COMMENT ON FUNCTION app.get_chatbot_usage(p_user_id uuid, p_tier character varying) IS 'Returns current usage stats without incrementing';

-- ----------------------------------------------------------------------
-- Table: app.kita_chat_conversations
CREATE TABLE IF NOT EXISTS app.kita_chat_conversations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    conversation_id uuid NOT NULL,
    role character varying(20) NOT NULL,
    content text NOT NULL,
    token_count integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);

COMMENT ON TABLE app.kita_chat_conversations IS 'Stores conversation history for multi-turn chat context';

-- ----------------------------------------------------------------------
-- Table: app.kita_chat_limits
CREATE TABLE IF NOT EXISTS app.kita_chat_limits (
    tier_name character varying(50) NOT NULL,
    daily_message_limit integer NOT NULL,
    daily_token_limit integer,
    description text
);

COMMENT ON TABLE app.kita_chat_limits IS 'Defines daily message limits per subscription tier';

-- ----------------------------------------------------------------------
-- Table: app.kita_chat_usage
CREATE TABLE IF NOT EXISTS app.kita_chat_usage (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    usage_date date DEFAULT CURRENT_DATE NOT NULL,
    message_count integer DEFAULT 0 NOT NULL,
    token_count_input integer DEFAULT 0 NOT NULL,
    token_count_output integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);

COMMENT ON TABLE app.kita_chat_usage IS 'Tracks daily chatbot usage per user for tier-based rate limiting. Does NOT store chat content.';

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_chatbot_conversations_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_chat_conversations
    ADD CONSTRAINT kita_chatbot_conversations_pkey PRIMARY KEY (id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_chatbot_limits_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_chat_limits
    ADD CONSTRAINT kita_chatbot_limits_pkey PRIMARY KEY (tier_name);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_chatbot_usage_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_chat_usage
    ADD CONSTRAINT kita_chatbot_usage_pkey PRIMARY KEY (id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'uq_chatbot_usage_user_date' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_chat_usage
    ADD CONSTRAINT uq_chatbot_usage_user_date UNIQUE (user_id, usage_date);
    END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_chatbot_conversations_conversation_id ON app.kita_chat_conversations USING btree (conversation_id);

CREATE INDEX IF NOT EXISTS idx_chatbot_conversations_created_at ON app.kita_chat_conversations USING btree (created_at);

CREATE INDEX IF NOT EXISTS idx_chatbot_conversations_user_conv ON app.kita_chat_conversations USING btree (user_id, conversation_id, created_at);

CREATE INDEX IF NOT EXISTS idx_chatbot_conversations_user_id ON app.kita_chat_conversations USING btree (user_id);

CREATE INDEX IF NOT EXISTS idx_chatbot_usage_date ON app.kita_chat_usage USING btree (usage_date);

CREATE INDEX IF NOT EXISTS idx_chatbot_usage_user_date ON app.kita_chat_usage USING btree (user_id, usage_date);

CREATE INDEX IF NOT EXISTS idx_chatbot_usage_user_id ON app.kita_chat_usage USING btree (user_id);

-- --------------------------------------------------------------------------
-- Seed: per-tier chat limits
-- --------------------------------------------------------------------------
INSERT INTO app.kita_chat_limits (tier_name, daily_message_limit, daily_token_limit, description)
VALUES ('free', 25, 50000, 'Free tier chat limits'),
       ('pro', 500, 2000000, 'Pro tier chat limits')
ON CONFLICT (tier_name) DO NOTHING;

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
    object_version_id character varying(100),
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

COMMENT ON TABLE app.kita_reports IS 'Canonical registry for LLM-generated reports. Full content lives in object storage (object_bucket/object_key).';

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_reports_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_reports
    ADD CONSTRAINT kita_reports_pkey PRIMARY KEY (report_id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'uq_reports_reproducible' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_reports
    ADD CONSTRAINT uq_reports_reproducible UNIQUE (report_type, scope_hash, snapshot_date, input_data_hash);
    END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_reports_dedup ON app.kita_reports USING btree (report_type, scope_hash, input_data_hash, snapshot_date);

CREATE INDEX IF NOT EXISTS idx_reports_expires ON app.kita_reports USING btree (expires_at) WHERE (expires_at IS NOT NULL);

CREATE INDEX IF NOT EXISTS idx_reports_parent ON app.kita_reports USING gin (parent_report_ids);

CREATE INDEX IF NOT EXISTS idx_reports_scope_date ON app.kita_reports USING gin (scope jsonb_path_ops);

CREATE INDEX IF NOT EXISTS idx_reports_scope_id ON app.kita_reports USING btree (scope_id) WHERE (scope_id IS NOT NULL);

CREATE INDEX IF NOT EXISTS idx_reports_type_date ON app.kita_reports USING btree (report_type, snapshot_date DESC);
