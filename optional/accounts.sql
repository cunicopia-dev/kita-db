-- kita-db optional pack: accounts
-- tables: kita_user_login_events, kita_user_delete_requests, kita_account_deletions, kita_blocked_email_domains, kita_signup_attempts
-- extends: nothing
-- pairs with: kita-auth (the /auth/sync and signup endpoints write these)
-- requires: core only (apply core/ first; no other pack needed)
--
-- Account lifecycle and signup abuse control: a login trail, the account
-- deletion request + audit pair (rows survive the user row by design, so no FK),
-- and the signup guard (blocked disposable domains, per-attempt forensics that
-- back per-IP and per-prefix rate limits).
--
-- Idempotent: safe to re-run. Apply with ./deploy.sh accounts

SET statement_timeout = 0;
-- ----------------------------------------------------------------------
-- Table: app.kita_account_deletions
CREATE TABLE IF NOT EXISTS app.kita_account_deletions (
    deletion_id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    deletion_requested_at timestamp with time zone NOT NULL,
    deletion_completed_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    initiated_by character varying(255) DEFAULT 'user_request'::character varying NOT NULL,
    data_deleted jsonb,
    auth_provider_deleted boolean DEFAULT false,
    login_events_deleted integer DEFAULT 0
);

-- ----------------------------------------------------------------------
-- Table: app.kita_blocked_email_domains
CREATE TABLE IF NOT EXISTS app.kita_blocked_email_domains (
    domain text NOT NULL,
    reason text DEFAULT 'disposable'::text NOT NULL,
    added_at timestamp with time zone DEFAULT now() NOT NULL,
    added_by text
);

COMMENT ON TABLE app.kita_blocked_email_domains IS 'Email domains refused at signup. Update with INSERT; no deploy needed.';

-- ----------------------------------------------------------------------
-- Table: app.kita_signup_attempts
CREATE TABLE IF NOT EXISTS app.kita_signup_attempts (
    attempt_id bigint NOT NULL,
    attempted_at timestamp with time zone DEFAULT now() NOT NULL,
    endpoint text NOT NULL,
    email text,
    email_domain text,
    ip_address inet,
    ip_prefix cidr,
    user_agent text,
    outcome text NOT NULL,
    block_reason text,
    environment text DEFAULT 'prod'::text NOT NULL,
    ip_prefix_wide cidr
);

COMMENT ON TABLE app.kita_signup_attempts IS 'Every signup and newsletter attempt, allowed or blocked. Backs the per-IP and per-prefix rate limits, and is the evidence trail for abuse reports.';

CREATE SEQUENCE IF NOT EXISTS app.kita_signup_attempts_attempt_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

ALTER SEQUENCE app.kita_signup_attempts_attempt_id_seq OWNED BY app.kita_signup_attempts.attempt_id;

-- ----------------------------------------------------------------------
-- Table: app.kita_user_delete_requests
CREATE TABLE IF NOT EXISTS app.kita_user_delete_requests (
    request_id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    request_date timestamp with time zone DEFAULT now() NOT NULL
);

-- ----------------------------------------------------------------------
-- Table: app.kita_user_login_events
CREATE TABLE IF NOT EXISTS app.kita_user_login_events (
    id uuid DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL,
    at timestamp with time zone DEFAULT now() NOT NULL,
    user_agent text,
    disclaimer_version text,
    current_terms_document_id uuid,
    current_privacy_document_id uuid
);

ALTER TABLE ONLY app.kita_signup_attempts ALTER COLUMN attempt_id SET DEFAULT nextval('app.kita_signup_attempts_attempt_id_seq'::regclass);

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_account_deletions_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_account_deletions
    ADD CONSTRAINT kita_account_deletions_pkey PRIMARY KEY (deletion_id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_blocked_email_domains_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_blocked_email_domains
    ADD CONSTRAINT kita_blocked_email_domains_pkey PRIMARY KEY (domain);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_signup_attempts_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_signup_attempts
    ADD CONSTRAINT kita_signup_attempts_pkey PRIMARY KEY (attempt_id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_user_delete_request_log_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_user_delete_requests
    ADD CONSTRAINT kita_user_delete_request_log_pkey PRIMARY KEY (request_id);
    END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_kita_account_deletions_completed_at ON app.kita_account_deletions USING btree (deletion_completed_at);

CREATE INDEX IF NOT EXISTS idx_signup_attempts_email_time ON app.kita_signup_attempts USING btree (email, attempted_at DESC);

CREATE INDEX IF NOT EXISTS idx_signup_attempts_ip_time ON app.kita_signup_attempts USING btree (ip_address, attempted_at DESC);

CREATE INDEX IF NOT EXISTS idx_signup_attempts_prefix_time ON app.kita_signup_attempts USING btree (ip_prefix, attempted_at DESC);

CREATE INDEX IF NOT EXISTS idx_signup_attempts_time ON app.kita_signup_attempts USING btree (attempted_at DESC);

CREATE INDEX IF NOT EXISTS idx_signup_attempts_wide_prefix_time ON app.kita_signup_attempts USING btree (ip_prefix_wide, attempted_at DESC);

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_user_login_events_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_user_login_events
    ADD CONSTRAINT kita_user_login_events_pkey PRIMARY KEY (id);
    END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_kita_user_login_events_user_at ON app.kita_user_login_events USING btree (user_id, at DESC);

COMMENT ON COLUMN app.kita_user_login_events.current_terms_document_id IS 'Soft reference to app.kita_legal_documents(id) when the legal pack is applied. No FK, so this pack stands alone.';

COMMENT ON COLUMN app.kita_user_login_events.current_privacy_document_id IS 'Soft reference to app.kita_legal_documents(id) when the legal pack is applied. No FK, so this pack stands alone.';
