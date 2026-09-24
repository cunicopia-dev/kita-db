-- kita-db optional pack: newsletter
-- tables: kita_email_subscribers, kita_email_verification_log
-- extends: nothing
-- pairs with: kita-email (sending, sent-log, suppression), kita-digest (recurring sends)
-- requires: core only (apply core/ first; no other pack needed)
--
-- Pre-signup email capture: waitlist and newsletter subscribers plus a
-- double-opt-in verification log. app.email_signup(email, type, source) is the
-- validated insert. kita-email owns sending and the suppression list; the
-- bounce_time/complaint_time columns here are a convenience copy, and
-- kita-email's suppression table wins when both are present.
--
-- Idempotent: safe to re-run. Apply with ./deploy.sh newsletter

SET statement_timeout = 0;
-- ----------------------------------------------------------------------
-- Function: app.email_signup
CREATE OR REPLACE FUNCTION app.email_signup(p_email character varying, p_subscription_type character varying DEFAULT 'newsletter'::character varying, p_source character varying DEFAULT 'website'::character varying) RETURNS jsonb
    LANGUAGE plpgsql
    AS $_$
BEGIN
    -- Validate email format (basic validation)
    IF p_email !~ '^[A-Za-z0-9._%-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$' THEN
        RETURN jsonb_build_object('error', 'Invalid email format');
    END IF;
    
    -- Check if email already exists
    IF EXISTS (SELECT 1 FROM app.kita_email_subscribers WHERE email = p_email) THEN
        RETURN jsonb_build_object('error', 'Email already subscribed');
    END IF;
    
    -- Insert new subscription
    INSERT INTO app.kita_email_subscribers (
        email,
        signup_date,
        subscription_status,
        subscription_type,
        verification_status,
        source
    ) VALUES (
        p_email,
        current_timestamp,
        'ENABLED',
        p_subscription_type,
        'UNVERIFIED',
        p_source
    );
    
    -- Return success message
    RETURN jsonb_build_object(
        'message', 'Successfully subscribed',
        'email', p_email
    );
    
EXCEPTION
    WHEN OTHERS THEN
        RETURN jsonb_build_object('error', 'Error processing signup: ' || SQLERRM);
END;
$_$;

-- ----------------------------------------------------------------------
-- Table: app.kita_email_verification_log
CREATE TABLE IF NOT EXISTS app.kita_email_verification_log (
    verification_id uuid DEFAULT gen_random_uuid() NOT NULL,
    subscriber_id uuid NOT NULL,
    verified_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    ip_address character varying(45),
    user_agent text,
    verification_method character varying(50) DEFAULT 'email_link'::character varying
);

-- ----------------------------------------------------------------------
-- Table: app.kita_email_subscribers
CREATE TABLE IF NOT EXISTS app.kita_email_subscribers (
    email character varying(255) NOT NULL,
    signup_date timestamp with time zone NOT NULL,
    subscription_status character varying(50) DEFAULT 'ENABLED'::character varying NOT NULL,
    subscription_type character varying(50) DEFAULT 'newsletter'::character varying NOT NULL,
    verification_status character varying(50) DEFAULT 'UNVERIFIED'::character varying NOT NULL,
    source character varying(50) DEFAULT 'website'::character varying,
    environment character varying,
    subscriber_id uuid DEFAULT gen_random_uuid() NOT NULL,
    bounce_time timestamp with time zone,
    complaint_time timestamp with time zone
);

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_email_verification_log_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_email_verification_log
    ADD CONSTRAINT kita_email_verification_log_pkey PRIMARY KEY (verification_id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_user_email_subscription_list_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_email_subscribers
    ADD CONSTRAINT kita_user_email_subscription_list_pkey PRIMARY KEY (email);
    END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_email_subscription_bounce_time ON app.kita_email_subscribers USING btree (bounce_time);

CREATE INDEX IF NOT EXISTS idx_email_subscription_complaint_time ON app.kita_email_subscribers USING btree (complaint_time);

CREATE UNIQUE INDEX IF NOT EXISTS idx_email_subscription_subscriber_id ON app.kita_email_subscribers USING btree (subscriber_id);

CREATE INDEX IF NOT EXISTS idx_verification_log_subscriber ON app.kita_email_verification_log USING btree (subscriber_id);

CREATE INDEX IF NOT EXISTS idx_verification_log_verified_at ON app.kita_email_verification_log USING btree (verified_at);
