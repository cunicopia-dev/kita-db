-- kita-db migration: 09_affiliates.sql
-- Part of Keith's Information Technology Architecture (kita).
-- Idempotent: safe to re-run (IF NOT EXISTS / CREATE OR REPLACE / ON CONFLICT DO NOTHING).

SET statement_timeout = 0;

-- ----------------------------------------------------------------------
-- Function: app.cleanup_old_affiliate_clicks
CREATE OR REPLACE FUNCTION app.cleanup_old_affiliate_clicks() RETURNS integer
    LANGUAGE plpgsql
    AS $$
DECLARE
    deleted_count INTEGER;
BEGIN
    DELETE FROM app.kita_affiliate_clicks
    WHERE clicked_at < CURRENT_TIMESTAMP - INTERVAL '90 days';

    GET DIAGNOSTICS deleted_count = ROW_COUNT;

    RETURN deleted_count;
END;
$$;

COMMENT ON FUNCTION app.cleanup_old_affiliate_clicks() IS 'Deletes affiliate clicks older than 90 days (run as scheduled job)';

-- ----------------------------------------------------------------------
-- Table: app.kita_affiliate_admins
CREATE TABLE IF NOT EXISTS app.kita_affiliate_admins (
    admin_id uuid DEFAULT gen_random_uuid() NOT NULL,
    email character varying(255) NOT NULL,
    name character varying(255),
    can_approve_affiliates boolean DEFAULT true,
    can_approve_commissions boolean DEFAULT true,
    can_process_payouts boolean DEFAULT true,
    can_view_analytics boolean DEFAULT true,
    is_active boolean DEFAULT true,
    added_by character varying(255),
    added_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    last_access_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    updated_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL
);

COMMENT ON TABLE app.kita_affiliate_admins IS 'Users with access to affiliate admin dashboard';

COMMENT ON COLUMN app.kita_affiliate_admins.email IS 'Must match JWT email from the auth provider auth';

-- ----------------------------------------------------------------------
-- Table: app.kita_affiliate_clicks
CREATE TABLE IF NOT EXISTS app.kita_affiliate_clicks (
    click_id uuid DEFAULT gen_random_uuid() NOT NULL,
    affiliate_code character varying(20) NOT NULL,
    affiliate_id uuid,
    ip_address character varying(45),
    user_agent text,
    referrer_url text,
    landing_url text,
    clicked_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    fingerprint_hash character varying(64)
);

COMMENT ON TABLE app.kita_affiliate_clicks IS 'Server-side click tracking for IP-based attribution fallback';

COMMENT ON COLUMN app.kita_affiliate_clicks.fingerprint_hash IS 'SHA256(ip + user_agent + date) for fuzzy matching';

-- ----------------------------------------------------------------------
-- Table: app.kita_affiliate_commissions
CREATE TABLE IF NOT EXISTS app.kita_affiliate_commissions (
    commission_id uuid DEFAULT gen_random_uuid() NOT NULL,
    affiliate_id uuid NOT NULL,
    user_id uuid NOT NULL,
    transaction_id uuid,
    payment_date timestamp with time zone NOT NULL,
    payment_amount numeric(10,2) NOT NULL,
    commission_rate numeric(5,2) NOT NULL,
    commission_amount numeric(10,2) NOT NULL,
    currency character varying(10) DEFAULT 'USD'::character varying,
    billing_payment_intent_id character varying(255),
    billing_invoice_id character varying(255),
    status character varying(50) DEFAULT 'pending'::character varying,
    approved_at timestamp with time zone,
    approved_by character varying(255),
    paid_at timestamp with time zone,
    paid_via character varying(100),
    payout_transaction_id character varying(255),
    admin_notes text,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL
);

COMMENT ON TABLE app.kita_affiliate_commissions IS 'Commission record for every processed payment (initial + renewals)';

COMMENT ON COLUMN app.kita_affiliate_commissions.commission_rate IS 'Rate at time of payment (allows future flexibility)';

COMMENT ON COLUMN app.kita_affiliate_commissions.status IS 'pending -> approved -> paid (or declined)';

-- ----------------------------------------------------------------------
-- Table: app.kita_affiliate_customers
CREATE TABLE IF NOT EXISTS app.kita_affiliate_customers (
    attribution_id uuid DEFAULT gen_random_uuid() NOT NULL,
    affiliate_id uuid NOT NULL,
    user_id uuid NOT NULL,
    affiliate_code character varying(20) NOT NULL,
    attributed_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    attribution_source character varying(100),
    first_touch_url text,
    ip_address character varying(45),
    user_agent text,
    converted boolean DEFAULT false,
    first_conversion_date timestamp with time zone,
    first_conversion_amount numeric(10,2),
    total_payments integer DEFAULT 0,
    total_revenue numeric(10,2) DEFAULT 0.00,
    total_commissions numeric(10,2) DEFAULT 0.00,
    last_payment_date timestamp with time zone,
    is_active boolean DEFAULT true
);

COMMENT ON TABLE app.kita_affiliate_customers IS 'Lifetime customer attribution to affiliates';

COMMENT ON COLUMN app.kita_affiliate_customers.attribution_source IS 'How was this attributed: localstorage, ip_match, or manual';

COMMENT ON COLUMN app.kita_affiliate_customers.converted IS 'TRUE after first payment received';

-- ----------------------------------------------------------------------
-- Table: app.kita_affiliates
CREATE TABLE IF NOT EXISTS app.kita_affiliates (
    affiliate_id uuid DEFAULT gen_random_uuid() NOT NULL,
    affiliate_code character varying(20) NOT NULL,
    name character varying(255) NOT NULL,
    email character varying(255) NOT NULL,
    user_id uuid,
    company_name character varying(255),
    website_url character varying(500),
    promotion_channels text,
    status character varying(50) DEFAULT 'pending'::character varying,
    applied_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    approved_at timestamp with time zone,
    approved_by character varying(255),
    payout_method character varying(50) DEFAULT 'paypal'::character varying,
    payout_email character varying(255),
    payout_details jsonb,
    commission_rate numeric(5,2) DEFAULT 20.00,
    total_customers integer DEFAULT 0,
    total_revenue_generated numeric(10,2) DEFAULT 0.00,
    total_commissions_earned numeric(10,2) DEFAULT 0.00,
    total_commissions_paid numeric(10,2) DEFAULT 0.00,
    admin_notes text,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    updated_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    platform character varying(100),
    audience_size character varying(50),
    promotion_plan text,
    experience text,
    agreed_to_terms boolean DEFAULT false,
    agreed_to_terms_at timestamp with time zone,
    affiliate_terms_version character varying(20) DEFAULT '1.0'::character varying,
    tos_version character varying(20) DEFAULT '2.0.2'::character varying,
    privacy_policy_version character varying(20) DEFAULT '2.0.2'::character varying
);

COMMENT ON TABLE app.kita_affiliates IS 'Affiliate partner accounts with lifetime commission tracking';

COMMENT ON COLUMN app.kita_affiliates.affiliate_code IS 'Unique tracking code used in ?aff=CODE URLs';

COMMENT ON COLUMN app.kita_affiliates.commission_rate IS 'Commission percentage (default 20%)';

COMMENT ON COLUMN app.kita_affiliates.total_customers IS 'Cached count - updated by service layer';

COMMENT ON COLUMN app.kita_affiliates.total_revenue_generated IS 'Cached total - all customer payments';

COMMENT ON COLUMN app.kita_affiliates.total_commissions_earned IS 'Cached total - all commissions earned';

COMMENT ON COLUMN app.kita_affiliates.total_commissions_paid IS 'Cached total - commissions paid out';

COMMENT ON COLUMN app.kita_affiliates.platform IS 'Primary platform (YouTube, Podcast, etc.)';

COMMENT ON COLUMN app.kita_affiliates.audience_size IS 'Audience range (1k-5k, etc.)';

COMMENT ON COLUMN app.kita_affiliates.promotion_plan IS 'How they plan to promote';

COMMENT ON COLUMN app.kita_affiliates.experience IS 'Previous affiliate experience';

COMMENT ON COLUMN app.kita_affiliates.agreed_to_terms IS 'Affiliate agreed to partner terms and disclaimer requirements';

COMMENT ON COLUMN app.kita_affiliates.agreed_to_terms_at IS 'When affiliate agreed to terms';

COMMENT ON COLUMN app.kita_affiliates.affiliate_terms_version IS 'Version of affiliate partner terms agreed to (e.g., "1.0")';

COMMENT ON COLUMN app.kita_affiliates.tos_version IS 'Version of main Terms of Service agreed to (e.g., "2.0.2")';

COMMENT ON COLUMN app.kita_affiliates.privacy_policy_version IS 'Version of Privacy Policy agreed to (e.g., "2.0.2")';

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_affiliate_admins_email_key') THEN
        ALTER TABLE ONLY app.kita_affiliate_admins
    ADD CONSTRAINT kita_affiliate_admins_email_key UNIQUE (email);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_affiliate_admins_pkey') THEN
        ALTER TABLE ONLY app.kita_affiliate_admins
    ADD CONSTRAINT kita_affiliate_admins_pkey PRIMARY KEY (admin_id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_affiliate_clicks_pkey') THEN
        ALTER TABLE ONLY app.kita_affiliate_clicks
    ADD CONSTRAINT kita_affiliate_clicks_pkey PRIMARY KEY (click_id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_affiliate_commissions_pkey') THEN
        ALTER TABLE ONLY app.kita_affiliate_commissions
    ADD CONSTRAINT kita_affiliate_commissions_pkey PRIMARY KEY (commission_id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_affiliate_customers_affiliate_id_user_id_key') THEN
        ALTER TABLE ONLY app.kita_affiliate_customers
    ADD CONSTRAINT kita_affiliate_customers_affiliate_id_user_id_key UNIQUE (affiliate_id, user_id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_affiliate_customers_pkey') THEN
        ALTER TABLE ONLY app.kita_affiliate_customers
    ADD CONSTRAINT kita_affiliate_customers_pkey PRIMARY KEY (attribution_id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_affiliates_affiliate_code_key') THEN
        ALTER TABLE ONLY app.kita_affiliates
    ADD CONSTRAINT kita_affiliates_affiliate_code_key UNIQUE (affiliate_code);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_affiliates_email_key') THEN
        ALTER TABLE ONLY app.kita_affiliates
    ADD CONSTRAINT kita_affiliates_email_key UNIQUE (email);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_affiliates_pkey') THEN
        ALTER TABLE ONLY app.kita_affiliates
    ADD CONSTRAINT kita_affiliates_pkey PRIMARY KEY (affiliate_id);
    END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_affiliate_admins_active ON app.kita_affiliate_admins USING btree (is_active);

CREATE INDEX IF NOT EXISTS idx_affiliate_admins_email ON app.kita_affiliate_admins USING btree (email);

CREATE INDEX IF NOT EXISTS idx_affiliate_customers_affiliate ON app.kita_affiliate_customers USING btree (affiliate_id);

CREATE INDEX IF NOT EXISTS idx_affiliate_customers_code ON app.kita_affiliate_customers USING btree (affiliate_code);

CREATE INDEX IF NOT EXISTS idx_affiliate_customers_converted ON app.kita_affiliate_customers USING btree (converted);

CREATE INDEX IF NOT EXISTS idx_affiliate_customers_user ON app.kita_affiliate_customers USING btree (user_id);

CREATE INDEX IF NOT EXISTS idx_affiliates_code ON app.kita_affiliates USING btree (affiliate_code);

CREATE INDEX IF NOT EXISTS idx_affiliates_email ON app.kita_affiliates USING btree (email);

CREATE INDEX IF NOT EXISTS idx_affiliates_status ON app.kita_affiliates USING btree (status);

CREATE INDEX IF NOT EXISTS idx_affiliates_user_id ON app.kita_affiliates USING btree (user_id);

CREATE INDEX IF NOT EXISTS idx_clicks_code ON app.kita_affiliate_clicks USING btree (affiliate_code);

CREATE INDEX IF NOT EXISTS idx_clicks_fingerprint ON app.kita_affiliate_clicks USING btree (fingerprint_hash, clicked_at);

CREATE INDEX IF NOT EXISTS idx_clicks_ip_time ON app.kita_affiliate_clicks USING btree (ip_address, clicked_at);

CREATE INDEX IF NOT EXISTS idx_commissions_affiliate ON app.kita_affiliate_commissions USING btree (affiliate_id);

CREATE INDEX IF NOT EXISTS idx_commissions_affiliate_status ON app.kita_affiliate_commissions USING btree (affiliate_id, status);

CREATE INDEX IF NOT EXISTS idx_commissions_payment_date ON app.kita_affiliate_commissions USING btree (payment_date);

CREATE INDEX IF NOT EXISTS idx_commissions_status ON app.kita_affiliate_commissions USING btree (status);

CREATE INDEX IF NOT EXISTS idx_commissions_transaction ON app.kita_affiliate_commissions USING btree (transaction_id);

CREATE INDEX IF NOT EXISTS idx_commissions_user ON app.kita_affiliate_commissions USING btree (user_id);










