-- kita-db migration: 10_chat.sql
-- Part of Keith's Information Technology Architecture (kita).
-- Idempotent: safe to re-run (IF NOT EXISTS / CREATE OR REPLACE / ON CONFLICT DO NOTHING).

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
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_chatbot_conversations_pkey') THEN
        ALTER TABLE ONLY app.kita_chat_conversations
    ADD CONSTRAINT kita_chatbot_conversations_pkey PRIMARY KEY (id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_chatbot_limits_pkey') THEN
        ALTER TABLE ONLY app.kita_chat_limits
    ADD CONSTRAINT kita_chatbot_limits_pkey PRIMARY KEY (tier_name);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_chatbot_usage_pkey') THEN
        ALTER TABLE ONLY app.kita_chat_usage
    ADD CONSTRAINT kita_chatbot_usage_pkey PRIMARY KEY (id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'uq_chatbot_usage_user_date') THEN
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
