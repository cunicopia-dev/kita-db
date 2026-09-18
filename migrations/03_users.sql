-- kita-db migration: 03_users.sql
-- Part of Keith's Information Technology Architecture (kita).
-- Idempotent: safe to re-run (IF NOT EXISTS / CREATE OR REPLACE / ON CONFLICT DO NOTHING).

SET statement_timeout = 0;

-- ----------------------------------------------------------------------
-- Function: app.email_signup
CREATE OR REPLACE FUNCTION app.email_signup(p_email character varying, p_subscription_type character varying DEFAULT 'newsletter'::character varying, p_source character varying DEFAULT 'website'::character varying) RETURNS jsonb
    LANGUAGE plpgsql
    AS $_$
DECLARE
    result JSONB;
    current_time TIMESTAMP WITH TIME ZONE := NOW();
BEGIN
    -- Validate email format (basic validation)
    IF p_email !~ '^[A-Za-z0-9._%-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,4}$' THEN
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
-- Table: app.kita_users
CREATE TABLE IF NOT EXISTS app.kita_users (
    user_id uuid NOT NULL,
    auth_provider_id character varying(255) NOT NULL,
    email character varying(255),
    subscription_tier character varying(50) DEFAULT 'free'::character varying NOT NULL,
    signup_date timestamp with time zone NOT NULL,
    billing_period character varying(50),
    last_transaction_id uuid,
    payment_provider character varying(50),
    subscription_started timestamp with time zone,
    subscription_end timestamp with time zone,
    subscription_updated timestamp with time zone,
    subscription_canceled_at timestamp with time zone,
    billing_customer_id character varying(255),
    last_login_at timestamp with time zone,
    account_locked boolean DEFAULT false NOT NULL,
    account_locked_reason text,
    locked_at timestamp with time zone,
    deletion_scheduled_at timestamp with time zone,
    account_status character varying(50) DEFAULT 'active'::character varying,
    deleted_at timestamp with time zone,
    deletion_reason character varying(255),
    deletion_requested_at timestamp with time zone,
    updated_at timestamp with time zone,
    sms_opted_in boolean DEFAULT false NOT NULL,
    phone_number character varying(20),
    phone_pool_assignment_id uuid,
    sms_opt_in_date timestamp with time zone,
    sms_opt_out_date timestamp with time zone,
    signup_terms_document_id uuid,
    signup_privacy_document_id uuid,
    signup_disclaimer_version character varying(20),
    affiliate_code character varying(20),
    affiliate_id uuid,
    affiliate_attributed_at timestamp with time zone,
    affiliate_attribution_method character varying(50),
    feature_version character varying(50) DEFAULT 'main'::character varying,
    feature_flags jsonb DEFAULT '{}'::jsonb,
    iap_original_transaction_id character varying(255),
    billing_subscription_id character varying(255),
    iap_purchase_token character varying(500),
    iap_order_id character varying(255)
);

COMMENT ON COLUMN app.kita_users.affiliate_code IS 'Affiliate code that referred this user (set once, never changed)';

COMMENT ON COLUMN app.kita_users.affiliate_attribution_method IS 'How was this user attributed: localstorage, ip_match, or manual';

COMMENT ON COLUMN app.kita_users.feature_version IS 'User feature version - controls which features are enabled. Values: "main" (production) or "beta" (testing). Used for beta testing and gradual rollouts.';

COMMENT ON COLUMN app.kita_users.feature_flags IS 'User-specific feature overrides. Format: {"feature_key": true/false}. Overrides version and tier settings. Highest priority in feature evaluation.';

COMMENT ON COLUMN app.kita_users.iap_original_transaction_id IS 'IAP original_transaction_id - persistent identifier for the subscription, used for webhook lookups and API queries';

COMMENT ON COLUMN app.kita_users.billing_subscription_id IS 'Active billing-provider subscription ID for in-place modifications. Updated on checkout completion and subscription changes.';

-- ----------------------------------------------------------------------
-- Table: app.kita_blocked_email_domains
CREATE TABLE IF NOT EXISTS app.kita_blocked_email_domains (
    domain text NOT NULL,
    reason text DEFAULT 'disposable'::text NOT NULL,
    added_at timestamp with time zone DEFAULT now() NOT NULL,
    added_by text
);

COMMENT ON TABLE app.kita_blocked_email_domains IS 'Email domains refused at signup. Update with INSERT; no deploy needed (GH-403).';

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

COMMENT ON TABLE app.kita_signup_attempts IS 'Every signup and newsletter attempt, allowed or blocked. Backs the per-IP and per-prefix rate limits, and is the evidence trail for abuse reports (GH-403).';

CREATE SEQUENCE IF NOT EXISTS app.kita_signup_attempts_attempt_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

ALTER SEQUENCE app.kita_signup_attempts_attempt_id_seq OWNED BY app.kita_signup_attempts.attempt_id;

-- ----------------------------------------------------------------------
-- Table: app.kita_subscription_tiers
CREATE TABLE IF NOT EXISTS app.kita_subscription_tiers (
    tier_name character varying(20) NOT NULL,
    tier_level integer NOT NULL,
    description text,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    usage_limit integer DEFAULT 500
);

COMMENT ON TABLE app.kita_subscription_tiers IS 'Defines available subscription tiers and their hierarchy. Higher tier_level = more access. Add new tiers by inserting rows.';

COMMENT ON COLUMN app.kita_subscription_tiers.usage_limit IS 'Number of symbols accessible to this tier. 500 = top 500, 6000 = top 6000, -1 = unlimited';

-- ----------------------------------------------------------------------
-- Table: app.kita_user_delete_requests
CREATE TABLE IF NOT EXISTS app.kita_user_delete_requests (
    request_id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    request_date timestamp with time zone DEFAULT now() NOT NULL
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

-- ----------------------------------------------------------------------
-- Table: app.kita_user_legal_agreements
CREATE TABLE IF NOT EXISTS app.kita_user_legal_agreements (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    legal_document_id uuid NOT NULL,
    agreed_at timestamp with time zone DEFAULT now(),
    ip_address inet,
    user_agent text,
    agreement_context character varying(50) NOT NULL,
    CONSTRAINT kita_user_legal_agreements_agreement_context_check CHECK (((agreement_context)::text = ANY (ARRAY[('signup'::character varying)::text, ('forced_update'::character varying)::text, ('voluntary'::character varying)::text, ('login'::character varying)::text])))
);

COMMENT ON TABLE app.kita_user_legal_agreements IS 'Audit trail of user agreements to specific legal document versions';

COMMENT ON COLUMN app.kita_user_legal_agreements.agreement_context IS 'Context when agreement was made: signup, forced_update, voluntary, login';

-- ----------------------------------------------------------------------
-- Table: app.kita_subscription_transactions
CREATE TABLE IF NOT EXISTS app.kita_subscription_transactions (
    transaction_id uuid NOT NULL,
    user_id uuid NOT NULL,
    transaction_date timestamp with time zone NOT NULL,
    transaction_type character varying(50) NOT NULL,
    subscription_tier character varying(50) NOT NULL,
    billing_period character varying(20),
    subscription_started timestamp with time zone,
    subscription_end timestamp with time zone,
    payment_provider character varying(50) NOT NULL,
    provider_transaction_id character varying(255),
    amount numeric(10,2),
    currency character varying(10),
    payment_method character varying(50),
    previous_tier character varying(50),
    previous_billing_period character varying(20),
    email character varying(255),
    auth_provider_id character varying(255),
    note text,
    dispute_id character varying(255),
    dispute_reason character varying(100),
    dispute_count integer,
    account_action character varying(50),
    billing_invoice_id character varying(255),
    iap_original_transaction_id character varying(255),
    iap_transaction_id character varying(255),
    iap_purchase_token character varying(500),
    iap_order_id character varying(255)
);

COMMENT ON COLUMN app.kita_subscription_transactions.iap_original_transaction_id IS 'IAP original_transaction_id - the first transaction ID for this subscription';

COMMENT ON COLUMN app.kita_subscription_transactions.iap_transaction_id IS 'IAP transaction_id - unique ID for this specific transaction/renewal';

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
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_account_deletions_pkey') THEN
        ALTER TABLE ONLY app.kita_account_deletions
    ADD CONSTRAINT kita_account_deletions_pkey PRIMARY KEY (deletion_id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_blocked_email_domains_pkey') THEN
        ALTER TABLE ONLY app.kita_blocked_email_domains
    ADD CONSTRAINT kita_blocked_email_domains_pkey PRIMARY KEY (domain);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_email_verification_log_pkey') THEN
        ALTER TABLE ONLY app.kita_email_verification_log
    ADD CONSTRAINT kita_email_verification_log_pkey PRIMARY KEY (verification_id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_signup_attempts_pkey') THEN
        ALTER TABLE ONLY app.kita_signup_attempts
    ADD CONSTRAINT kita_signup_attempts_pkey PRIMARY KEY (attempt_id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_subscription_tiers_pkey') THEN
        ALTER TABLE ONLY app.kita_subscription_tiers
    ADD CONSTRAINT kita_subscription_tiers_pkey PRIMARY KEY (tier_name);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_subscription_tiers_tier_level_key') THEN
        ALTER TABLE ONLY app.kita_subscription_tiers
    ADD CONSTRAINT kita_subscription_tiers_tier_level_key UNIQUE (tier_level);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_user_delete_request_log_pkey') THEN
        ALTER TABLE ONLY app.kita_user_delete_requests
    ADD CONSTRAINT kita_user_delete_request_log_pkey PRIMARY KEY (request_id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_user_details_pkey') THEN
        ALTER TABLE ONLY app.kita_users
    ADD CONSTRAINT kita_user_details_pkey PRIMARY KEY (user_id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_user_email_subscription_list_pkey') THEN
        ALTER TABLE ONLY app.kita_email_subscribers
    ADD CONSTRAINT kita_user_email_subscription_list_pkey PRIMARY KEY (email);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_user_legal_agreements_pkey') THEN
        ALTER TABLE ONLY app.kita_user_legal_agreements
    ADD CONSTRAINT kita_user_legal_agreements_pkey PRIMARY KEY (id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_user_legal_agreements_user_document_unique') THEN
        ALTER TABLE ONLY app.kita_user_legal_agreements
    ADD CONSTRAINT kita_user_legal_agreements_user_document_unique UNIQUE (user_id, legal_document_id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_user_subscription_transactions_pkey') THEN
        ALTER TABLE ONLY app.kita_subscription_transactions
    ADD CONSTRAINT kita_user_subscription_transactions_pkey PRIMARY KEY (transaction_id);
    END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_email_subscription_bounce_time ON app.kita_email_subscribers USING btree (bounce_time);

CREATE INDEX IF NOT EXISTS idx_email_subscription_complaint_time ON app.kita_email_subscribers USING btree (complaint_time);

CREATE UNIQUE INDEX IF NOT EXISTS idx_email_subscription_subscriber_id ON app.kita_email_subscribers USING btree (subscriber_id);

CREATE INDEX IF NOT EXISTS idx_kita_account_deletions_completed_at ON app.kita_account_deletions USING btree (deletion_completed_at);

CREATE INDEX IF NOT EXISTS idx_kita_subscription_transactions_payment_provider ON app.kita_subscription_transactions USING btree (payment_provider);

CREATE INDEX IF NOT EXISTS idx_kita_subscription_transactions_provider_date ON app.kita_subscription_transactions USING btree (payment_provider, transaction_date);

CREATE INDEX IF NOT EXISTS idx_kita_subscription_transactions_provider_id ON app.kita_subscription_transactions USING btree (provider_transaction_id);

CREATE INDEX IF NOT EXISTS idx_kita_subscription_transactions_billing_invoice ON app.kita_subscription_transactions USING btree (billing_invoice_id);

CREATE INDEX IF NOT EXISTS idx_kita_subscription_transactions_transaction_date ON app.kita_subscription_transactions USING btree (transaction_date);

CREATE INDEX IF NOT EXISTS idx_kita_subscription_transactions_user_date ON app.kita_subscription_transactions USING btree (user_id, transaction_date);

CREATE INDEX IF NOT EXISTS idx_kita_subscription_transactions_user_id ON app.kita_subscription_transactions USING btree (user_id);

CREATE INDEX IF NOT EXISTS idx_kita_subscription_txn_iap_original ON app.kita_subscription_transactions USING btree (iap_original_transaction_id) WHERE (iap_original_transaction_id IS NOT NULL);

CREATE INDEX IF NOT EXISTS idx_kita_subscription_txn_iap_token ON app.kita_subscription_transactions USING btree (iap_purchase_token) WHERE (iap_purchase_token IS NOT NULL);

CREATE INDEX IF NOT EXISTS idx_kita_user_details_account_status ON app.kita_users USING btree (account_status);

CREATE INDEX IF NOT EXISTS idx_kita_user_details_iap_original_txn ON app.kita_users USING btree (iap_original_transaction_id) WHERE (iap_original_transaction_id IS NOT NULL);

CREATE UNIQUE INDEX IF NOT EXISTS idx_kita_user_details_auth_provider_id ON app.kita_users USING btree (auth_provider_id);

CREATE INDEX IF NOT EXISTS idx_kita_user_details_deleted_at ON app.kita_users USING btree (deleted_at) WHERE (deleted_at IS NOT NULL);

CREATE INDEX IF NOT EXISTS idx_kita_user_details_deletion_scheduled ON app.kita_users USING btree (deletion_scheduled_at) WHERE (deletion_scheduled_at IS NOT NULL);

CREATE INDEX IF NOT EXISTS idx_kita_user_details_iap_purchase_token ON app.kita_users USING btree (iap_purchase_token) WHERE (iap_purchase_token IS NOT NULL);

CREATE INDEX IF NOT EXISTS idx_kita_user_details_last_login_at ON app.kita_users USING btree (last_login_at) WHERE (last_login_at IS NOT NULL);

CREATE INDEX IF NOT EXISTS idx_kita_user_details_signup_date ON app.kita_users USING btree (signup_date);

CREATE INDEX IF NOT EXISTS idx_kita_user_details_billing_subscription_id ON app.kita_users USING btree (billing_subscription_id);

CREATE INDEX IF NOT EXISTS idx_kita_user_details_subscription_canceled_at ON app.kita_users USING btree (subscription_canceled_at) WHERE (subscription_canceled_at IS NOT NULL);

CREATE INDEX IF NOT EXISTS idx_kita_user_details_subscription_started ON app.kita_users USING btree (subscription_started) WHERE (subscription_started IS NOT NULL);

CREATE INDEX IF NOT EXISTS idx_kita_user_legal_agreements_agreed_at ON app.kita_user_legal_agreements USING btree (agreed_at);

CREATE INDEX IF NOT EXISTS idx_kita_user_legal_agreements_document ON app.kita_user_legal_agreements USING btree (legal_document_id);

CREATE INDEX IF NOT EXISTS idx_kita_user_legal_agreements_user ON app.kita_user_legal_agreements USING btree (user_id);

CREATE INDEX IF NOT EXISTS idx_signup_attempts_email_time ON app.kita_signup_attempts USING btree (email, attempted_at DESC);

CREATE INDEX IF NOT EXISTS idx_signup_attempts_ip_time ON app.kita_signup_attempts USING btree (ip_address, attempted_at DESC);

CREATE INDEX IF NOT EXISTS idx_signup_attempts_prefix_time ON app.kita_signup_attempts USING btree (ip_prefix, attempted_at DESC);

CREATE INDEX IF NOT EXISTS idx_signup_attempts_time ON app.kita_signup_attempts USING btree (attempted_at DESC);

CREATE INDEX IF NOT EXISTS idx_signup_attempts_wide_prefix_time ON app.kita_signup_attempts USING btree (ip_prefix_wide, attempted_at DESC);

CREATE INDEX IF NOT EXISTS idx_subscription_tiers_level ON app.kita_subscription_tiers USING btree (tier_level);

CREATE INDEX IF NOT EXISTS idx_user_details_affiliate ON app.kita_users USING btree (affiliate_id);

CREATE INDEX IF NOT EXISTS idx_user_details_affiliate_code ON app.kita_users USING btree (affiliate_code);

CREATE INDEX IF NOT EXISTS idx_user_details_feature_flags ON app.kita_users USING gin (feature_flags);

CREATE INDEX IF NOT EXISTS idx_user_details_feature_version ON app.kita_users USING btree (feature_version);

CREATE INDEX IF NOT EXISTS idx_verification_log_subscriber ON app.kita_email_verification_log USING btree (subscriber_id);

CREATE INDEX IF NOT EXISTS idx_verification_log_verified_at ON app.kita_email_verification_log USING btree (verified_at);

CREATE UNIQUE INDEX IF NOT EXISTS uq_billing_invoice_id_not_null ON app.kita_subscription_transactions USING btree (billing_invoice_id) WHERE (billing_invoice_id IS NOT NULL);















-- --------------------------------------------------------------------------
-- Seed: subscription tiers
-- --------------------------------------------------------------------------
INSERT INTO app.kita_subscription_tiers (tier_name, tier_level, description, usage_limit)
VALUES ('free', 0, 'Free tier', 10),
       ('pro', 1, 'Pro tier', 1000)
ON CONFLICT (tier_name) DO NOTHING;
