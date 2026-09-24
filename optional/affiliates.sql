-- kita-db optional pack: affiliates
-- tables: kita_affiliates, kita_affiliate_admins, kita_affiliate_clicks, kita_affiliate_commissions, kita_affiliate_customers
-- extends: kita_users (+affiliate_code, +affiliate_id, +affiliate_attributed_at, +affiliate_attribution_method)
-- pairs with: kita-affiliate -- read the rule below first
-- requires: core only (apply core/ first; no other pack needed)
--
-- The full production affiliate shape: partner accounts with an application
-- -> approval lifecycle, granular admin permissions, server-side click log,
-- commissions (pending -> approved -> paid), lifetime customer attribution.
--
-- WHICH SCHEMA TO USE. Pick exactly one:
--   - Running kita-affiliate's Python service? Apply kita-affiliate's
--     schema.sql, NOT this pack. That service queries its own unprefixed
--     tables (app.affiliates, fingerprint, referrer), which this pack does
--     not match. kita-affiliate is authoritative for its own tables.
--   - Writing your own affiliate code? Apply this pack.
-- Never apply both.
--
-- Commissions are idempotent on transaction_id (the billing provider's
-- payment/invoice id): a webhook replay cannot double-pay.
--
-- Idempotent: safe to re-run. Apply with ./deploy.sh affiliates

SET statement_timeout = 0;
ALTER TABLE app.kita_users ADD COLUMN IF NOT EXISTS affiliate_code character varying(20);
ALTER TABLE app.kita_users ADD COLUMN IF NOT EXISTS affiliate_id uuid;
ALTER TABLE app.kita_users ADD COLUMN IF NOT EXISTS affiliate_attributed_at timestamp with time zone;
ALTER TABLE app.kita_users ADD COLUMN IF NOT EXISTS affiliate_attribution_method character varying(50);

COMMENT ON COLUMN app.kita_users.affiliate_code IS 'Affiliate code that referred this user (set once, never changed)';

COMMENT ON COLUMN app.kita_users.affiliate_attribution_method IS 'How was this user attributed: localstorage, ip_match, or manual';

CREATE INDEX IF NOT EXISTS idx_user_details_affiliate ON app.kita_users USING btree (affiliate_id);

CREATE INDEX IF NOT EXISTS idx_user_details_affiliate_code ON app.kita_users USING btree (affiliate_code);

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

COMMENT ON COLUMN app.kita_affiliate_admins.email IS 'Must match the JWT email from the auth provider';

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
    transaction_id character varying(255),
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

COMMENT ON TABLE app.kita_affiliate_commissions IS 'Commission record for every processed payment (initial + renewals). Unique on transaction_id.';

COMMENT ON COLUMN app.kita_affiliate_commissions.transaction_id IS 'Billing provider payment or invoice id (for example a Stripe invoice id). Unique: replays are no-ops.';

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
    tos_version character varying(20),
    privacy_policy_version character varying(20)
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
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_affiliate_admins_email_key' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_affiliate_admins
    ADD CONSTRAINT kita_affiliate_admins_email_key UNIQUE (email);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_affiliate_admins_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_affiliate_admins
    ADD CONSTRAINT kita_affiliate_admins_pkey PRIMARY KEY (admin_id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_affiliate_clicks_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_affiliate_clicks
    ADD CONSTRAINT kita_affiliate_clicks_pkey PRIMARY KEY (click_id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_affiliate_commissions_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_affiliate_commissions
    ADD CONSTRAINT kita_affiliate_commissions_pkey PRIMARY KEY (commission_id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_affiliate_customers_affiliate_id_user_id_key' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_affiliate_customers
    ADD CONSTRAINT kita_affiliate_customers_affiliate_id_user_id_key UNIQUE (affiliate_id, user_id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_affiliate_customers_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_affiliate_customers
    ADD CONSTRAINT kita_affiliate_customers_pkey PRIMARY KEY (attribution_id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_affiliates_affiliate_code_key' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_affiliates
    ADD CONSTRAINT kita_affiliates_affiliate_code_key UNIQUE (affiliate_code);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_affiliates_email_key' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_affiliates
    ADD CONSTRAINT kita_affiliates_email_key UNIQUE (email);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_affiliates_pkey' AND connamespace = 'app'::regnamespace) THEN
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

CREATE UNIQUE INDEX IF NOT EXISTS uq_affiliate_commissions_transaction ON app.kita_affiliate_commissions USING btree (transaction_id) WHERE (transaction_id IS NOT NULL);

CREATE INDEX IF NOT EXISTS idx_commissions_user ON app.kita_affiliate_commissions USING btree (user_id);

-- from 03_users.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_user_details_affiliate_id_fkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_users
    ADD CONSTRAINT kita_user_details_affiliate_id_fkey FOREIGN KEY (affiliate_id) REFERENCES app.kita_affiliates(affiliate_id);
    END IF;
END $$;

-- from 09_affiliates.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_affiliate_clicks_affiliate_id_fkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_affiliate_clicks
    ADD CONSTRAINT kita_affiliate_clicks_affiliate_id_fkey FOREIGN KEY (affiliate_id) REFERENCES app.kita_affiliates(affiliate_id);
    END IF;
END $$;

-- from 09_affiliates.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_affiliate_commissions_affiliate_id_fkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_affiliate_commissions
    ADD CONSTRAINT kita_affiliate_commissions_affiliate_id_fkey FOREIGN KEY (affiliate_id) REFERENCES app.kita_affiliates(affiliate_id);
    END IF;
END $$;

-- from 09_affiliates.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_affiliate_customers_affiliate_id_fkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_affiliate_customers
    ADD CONSTRAINT kita_affiliate_customers_affiliate_id_fkey FOREIGN KEY (affiliate_id) REFERENCES app.kita_affiliates(affiliate_id);
    END IF;
END $$;

-- from 09_affiliates.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_affiliates_user_id_fkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_affiliates
    ADD CONSTRAINT kita_affiliates_user_id_fkey FOREIGN KEY (user_id) REFERENCES app.kita_users(user_id);
    END IF;
END $$;
