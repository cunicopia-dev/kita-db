-- kita-db optional pack: alerts
-- tables: kita_alert_subscriptions, kita_alert_history, kita_sms_actions, kita_phone_pool, kita_phone_pool_assignments
-- extends: kita_users (+sms_opted_in, +phone_number, +phone_pool_assignment_id, +sms_opt_in_date, +sms_opt_out_date)
-- pairs with: kita-email (email delivery), kita-digest (batched alert digests), kita-batch (the matcher job)
-- requires: core only (apply core/ first; no other pack needed)
--
-- User alert subscriptions (jsonb event criteria, delivery method), delivery
-- history with opened/read state, SMS consent tracking for compliance, and a
-- shared pool of sending phone numbers.
--
-- Idempotent: safe to re-run. Apply with ./deploy.sh alerts

SET statement_timeout = 0;
ALTER TABLE app.kita_users ADD COLUMN IF NOT EXISTS sms_opted_in boolean DEFAULT false NOT NULL;
ALTER TABLE app.kita_users ADD COLUMN IF NOT EXISTS phone_number character varying(20);
ALTER TABLE app.kita_users ADD COLUMN IF NOT EXISTS phone_pool_assignment_id uuid;
ALTER TABLE app.kita_users ADD COLUMN IF NOT EXISTS sms_opt_in_date timestamp with time zone;
ALTER TABLE app.kita_users ADD COLUMN IF NOT EXISTS sms_opt_out_date timestamp with time zone;

-- ----------------------------------------------------------------------
-- Function: app.delete_user_alert_subscription
CREATE OR REPLACE FUNCTION app.delete_user_alert_subscription(p_user_id uuid, p_alert_subscription_id uuid) RETURNS TABLE(success boolean, message text)
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_deleted_count INTEGER;
BEGIN
    -- Delete the alert subscription (only if it belongs to the user)
    DELETE FROM app.kita_alert_subscriptions
    WHERE alert_subscription_id = p_alert_subscription_id
    AND user_id = p_user_id;
    
    GET DIAGNOSTICS v_deleted_count = ROW_COUNT;
    
    IF v_deleted_count > 0 THEN
        RETURN QUERY SELECT 
            true as success,
            'Alert subscription deleted successfully' as message;
    ELSE
        RETURN QUERY SELECT 
            false as success,
            'Alert subscription not found or access denied' as message;
    END IF;
END;
$$;

-- ----------------------------------------------------------------------
-- Function: app.get_user_alert_history
CREATE OR REPLACE FUNCTION app.get_user_alert_history(p_user_id uuid, p_limit integer DEFAULT 50, p_offset integer DEFAULT 0) RETURNS TABLE(alert_history_id uuid, alert_type character varying, alert_content jsonb, delivery_method character varying, delivery_status character varying, sent_at timestamp with time zone, delivered_at timestamp with time zone, opened_at timestamp with time zone, created_at timestamp with time zone)
    LANGUAGE plpgsql
    AS $$
BEGIN
    RETURN QUERY
    SELECT 
        ah.alert_history_id,
        am.alert_type,
        ah.alert_content,
        ah.delivery_method,
        ah.delivery_status,
        ah.sent_at,
        ah.delivered_at,
        ah.opened_at,
        ah.created_at
    FROM app.kita_alert_history ah
    JOIN app.kita_alert_subscriptions am ON ah.alert_subscription_id = am.alert_subscription_id
    WHERE ah.user_id = p_user_id
    ORDER BY ah.created_at DESC
    LIMIT p_limit
    OFFSET p_offset;
END;
$$;

-- ----------------------------------------------------------------------
-- Function: app.get_user_alert_subscriptions
CREATE OR REPLACE FUNCTION app.get_user_alert_subscriptions(p_user_id uuid) RETURNS TABLE(alert_subscription_id uuid, alert_type character varying, event_criteria jsonb, delivery_method character varying, is_active boolean, created_at timestamp with time zone, updated_at timestamp with time zone, last_triggered_at timestamp with time zone)
    LANGUAGE plpgsql
    AS $$
BEGIN
    RETURN QUERY
    SELECT 
        am.alert_subscription_id,
        am.alert_type,
        am.event_criteria,
        am.delivery_method,
        am.is_active,
        am.created_at,
        am.updated_at,
        am.last_triggered_at
    FROM app.kita_alert_subscriptions am
    WHERE am.user_id = p_user_id
    ORDER BY am.created_at DESC;
END;
$$;

-- ----------------------------------------------------------------------
-- Table: app.kita_alert_history
CREATE TABLE IF NOT EXISTS app.kita_alert_history (
    alert_history_id uuid DEFAULT gen_random_uuid() NOT NULL,
    alert_subscription_id uuid NOT NULL,
    user_id uuid NOT NULL,
    alert_content jsonb NOT NULL,
    delivery_method character varying(50) NOT NULL,
    delivery_status character varying(50) DEFAULT 'pending'::character varying NOT NULL,
    sent_at timestamp with time zone,
    delivered_at timestamp with time zone,
    opened_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    is_read boolean DEFAULT false NOT NULL,
    read_at timestamp with time zone
);

-- ----------------------------------------------------------------------
-- Table: app.kita_alert_subscriptions
CREATE TABLE IF NOT EXISTS app.kita_alert_subscriptions (
    alert_subscription_id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    alert_type character varying(100) NOT NULL,
    event_criteria jsonb DEFAULT '{}'::jsonb NOT NULL,
    delivery_method character varying(50) DEFAULT 'email'::character varying NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    updated_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    last_triggered_at timestamp with time zone,
    subscription_name character varying(100),
    constraint_rules jsonb DEFAULT '{"rules": [], "rule_logic": "AND"}'::jsonb
);

-- ----------------------------------------------------------------------
-- Table: app.kita_phone_pool
CREATE TABLE IF NOT EXISTS app.kita_phone_pool (
    phone_pool_id uuid DEFAULT gen_random_uuid() NOT NULL,
    phone_number character varying(20) NOT NULL,
    carrier character varying(100),
    phone_type character varying(50) DEFAULT 'SMS'::character varying,
    is_active boolean DEFAULT true NOT NULL,
    capabilities jsonb DEFAULT '{"sms": true, "voice": false}'::jsonb,
    assigned_count integer DEFAULT 0,
    max_assignments integer DEFAULT 1000,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    updated_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL
);

-- ----------------------------------------------------------------------
-- Table: app.kita_phone_pool_assignments
CREATE TABLE IF NOT EXISTS app.kita_phone_pool_assignments (
    assignment_id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    phone_pool_id uuid NOT NULL,
    assigned_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    is_active boolean DEFAULT true NOT NULL
);

-- ----------------------------------------------------------------------
-- View: app.kita_phone_pool_status
CREATE OR REPLACE VIEW app.kita_phone_pool_status AS
 SELECT p.phone_pool_id,
    p.phone_number,
    p.carrier,
    p.is_active,
    p.assigned_count,
    p.max_assignments,
    round((((p.assigned_count)::numeric / (p.max_assignments)::numeric) * (100)::numeric), 2) AS utilization_percent,
    count(pa.assignment_id) AS active_assignments
   FROM (app.kita_phone_pool p
     LEFT JOIN app.kita_phone_pool_assignments pa ON (((p.phone_pool_id = pa.phone_pool_id) AND (pa.is_active = true))))
  GROUP BY p.phone_pool_id, p.phone_number, p.carrier, p.is_active, p.assigned_count, p.max_assignments
  ORDER BY p.assigned_count;

-- ----------------------------------------------------------------------
-- Table: app.kita_sms_actions
CREATE TABLE IF NOT EXISTS app.kita_sms_actions (
    action_id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    action_type character varying(50) NOT NULL,
    phone_number character varying(20),
    ip_address inet,
    user_agent text,
    consent_method character varying(50),
    metadata jsonb DEFAULT '{}'::jsonb,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL
);

-- ----------------------------------------------------------------------
-- View: app.kita_user_alerts_view
-- Active subscriptions of usable accounts. Tier gating is product policy:
-- filter on subscription_tier in the caller.
CREATE OR REPLACE VIEW app.kita_user_alerts_view AS
 SELECT am.alert_subscription_id,
    am.user_id,
    am.alert_type,
    am.event_criteria,
    am.delivery_method,
    am.is_active,
    am.created_at,
    am.updated_at,
    am.last_triggered_at,
    ud.subscription_tier,
    ud.email
   FROM (app.kita_alert_subscriptions am
     JOIN app.kita_users ud ON ((am.user_id = ud.user_id)))
  WHERE ((am.is_active = true) AND (ud.account_locked IS FALSE) AND (ud.deleted_at IS NULL));

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_alert_history_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_alert_history
    ADD CONSTRAINT kita_alert_history_pkey PRIMARY KEY (alert_history_id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_alert_manager_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_alert_subscriptions
    ADD CONSTRAINT kita_alert_manager_pkey PRIMARY KEY (alert_subscription_id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_alert_manager_user_id_subscription_name_key' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_alert_subscriptions
    ADD CONSTRAINT kita_alert_manager_user_id_subscription_name_key UNIQUE (user_id, subscription_name);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_phone_pool_assignments_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_phone_pool_assignments
    ADD CONSTRAINT kita_phone_pool_assignments_pkey PRIMARY KEY (assignment_id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_phone_pool_phone_number_key' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_phone_pool
    ADD CONSTRAINT kita_phone_pool_phone_number_key UNIQUE (phone_number);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_phone_pool_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_phone_pool
    ADD CONSTRAINT kita_phone_pool_pkey PRIMARY KEY (phone_pool_id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_sms_actions_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_sms_actions
    ADD CONSTRAINT kita_sms_actions_pkey PRIMARY KEY (action_id);
    END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_kita_phone_pool_active ON app.kita_phone_pool USING btree (is_active, assigned_count);

CREATE INDEX IF NOT EXISTS idx_kita_phone_pool_assignments_active ON app.kita_phone_pool_assignments USING btree (is_active, assigned_at);

CREATE INDEX IF NOT EXISTS idx_kita_phone_pool_assignments_user_id ON app.kita_phone_pool_assignments USING btree (user_id);

CREATE INDEX IF NOT EXISTS idx_kita_sms_actions_phone ON app.kita_sms_actions USING btree (phone_number);

CREATE INDEX IF NOT EXISTS idx_kita_sms_actions_type ON app.kita_sms_actions USING btree (action_type, created_at DESC);

CREATE INDEX IF NOT EXISTS idx_kita_sms_actions_user_id ON app.kita_sms_actions USING btree (user_id, created_at DESC);

-- from 06_alerts.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_alert_history_alert_subscription_id_fkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_alert_history
    ADD CONSTRAINT kita_alert_history_alert_subscription_id_fkey FOREIGN KEY (alert_subscription_id) REFERENCES app.kita_alert_subscriptions(alert_subscription_id) ON DELETE CASCADE;
    END IF;
END $$;

-- from 06_alerts.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_alert_history_user_id_fkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_alert_history
    ADD CONSTRAINT kita_alert_history_user_id_fkey FOREIGN KEY (user_id) REFERENCES app.kita_users(user_id) ON DELETE CASCADE;
    END IF;
END $$;

-- from 06_alerts.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_alert_manager_user_id_fkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_alert_subscriptions
    ADD CONSTRAINT kita_alert_manager_user_id_fkey FOREIGN KEY (user_id) REFERENCES app.kita_users(user_id) ON DELETE CASCADE;
    END IF;
END $$;

-- from 06_alerts.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_phone_pool_assignments_phone_pool_id_fkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_phone_pool_assignments
    ADD CONSTRAINT kita_phone_pool_assignments_phone_pool_id_fkey FOREIGN KEY (phone_pool_id) REFERENCES app.kita_phone_pool(phone_pool_id) ON DELETE CASCADE;
    END IF;
END $$;

-- from 06_alerts.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_phone_pool_assignments_user_id_fkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_phone_pool_assignments
    ADD CONSTRAINT kita_phone_pool_assignments_user_id_fkey FOREIGN KEY (user_id) REFERENCES app.kita_users(user_id) ON DELETE CASCADE;
    END IF;
END $$;

-- from 06_alerts.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_sms_actions_user_id_fkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_sms_actions
    ADD CONSTRAINT kita_sms_actions_user_id_fkey FOREIGN KEY (user_id) REFERENCES app.kita_users(user_id) ON DELETE CASCADE;
    END IF;
END $$;
