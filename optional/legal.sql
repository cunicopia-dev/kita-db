-- kita-db optional pack: legal
-- tables: kita_legal_documents, kita_user_legal_agreements, kita_pending_legal_agreements
-- extends: kita_users (+signup_terms_document_id, +signup_privacy_document_id, +signup_disclaimer_version)
-- pairs with: kita-web (terms/privacy pages), kita-auth (consent captured at signup)
-- requires: core only (apply core/ first; no other pack needed)
--
-- Versioned, content-hashed legal documents; a per-user agreement audit trail;
-- and the queue of users who still owe a re-agreement after a material change.
--
-- Idempotent: safe to re-run. Apply with ./deploy.sh legal

SET statement_timeout = 0;
ALTER TABLE app.kita_users ADD COLUMN IF NOT EXISTS signup_terms_document_id uuid;
ALTER TABLE app.kita_users ADD COLUMN IF NOT EXISTS signup_privacy_document_id uuid;
ALTER TABLE app.kita_users ADD COLUMN IF NOT EXISTS signup_disclaimer_version character varying(20);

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

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_user_legal_agreements_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_user_legal_agreements
    ADD CONSTRAINT kita_user_legal_agreements_pkey PRIMARY KEY (id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_user_legal_agreements_user_document_unique' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_user_legal_agreements
    ADD CONSTRAINT kita_user_legal_agreements_user_document_unique UNIQUE (user_id, legal_document_id);
    END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_kita_user_legal_agreements_agreed_at ON app.kita_user_legal_agreements USING btree (agreed_at);

CREATE INDEX IF NOT EXISTS idx_kita_user_legal_agreements_document ON app.kita_user_legal_agreements USING btree (legal_document_id);

CREATE INDEX IF NOT EXISTS idx_kita_user_legal_agreements_user ON app.kita_user_legal_agreements USING btree (user_id);

-- ----------------------------------------------------------------------
-- Table: app.kita_legal_documents
CREATE TABLE IF NOT EXISTS app.kita_legal_documents (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    document_type character varying(50) NOT NULL,
    version character varying(20) NOT NULL,
    content_hash character varying(64) NOT NULL,
    object_key character varying(255) NOT NULL,
    title character varying(255) NOT NULL,
    summary_of_changes text,
    effective_date timestamp with time zone NOT NULL,
    created_at timestamp with time zone DEFAULT now(),
    is_current boolean DEFAULT false,
    created_by_user_id uuid,
    requires_reagreement boolean DEFAULT false,
    CONSTRAINT kita_legal_documents_document_type_check CHECK (((document_type)::text = ANY (ARRAY[('terms_of_service'::character varying)::text, ('privacy_policy'::character varying)::text, ('disclaimer'::character varying)::text])))
);

COMMENT ON TABLE app.kita_legal_documents IS 'Immutable versioned legal documents (terms, privacy policy, disclaimers)';

COMMENT ON COLUMN app.kita_legal_documents.content_hash IS 'SHA-256 hash of HTML content for integrity verification';

COMMENT ON COLUMN app.kita_legal_documents.object_key IS 'Object storage key: legal/{document_type}/v{version}.html';

COMMENT ON COLUMN app.kita_legal_documents.requires_reagreement IS 'Major changes that require existing users to re-agree';

-- ----------------------------------------------------------------------
-- Table: app.kita_pending_legal_agreements
CREATE TABLE IF NOT EXISTS app.kita_pending_legal_agreements (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    legal_document_id uuid NOT NULL,
    notification_sent_at timestamp with time zone,
    reminder_count integer DEFAULT 0,
    created_at timestamp with time zone DEFAULT now()
);

COMMENT ON TABLE app.kita_pending_legal_agreements IS 'Users who need to re-agree to updated legal documents';

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_legal_documents_content_hash_unique' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_legal_documents
    ADD CONSTRAINT kita_legal_documents_content_hash_unique UNIQUE (content_hash);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_legal_documents_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_legal_documents
    ADD CONSTRAINT kita_legal_documents_pkey PRIMARY KEY (id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_legal_documents_object_key_unique' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_legal_documents
    ADD CONSTRAINT kita_legal_documents_object_key_unique UNIQUE (object_key);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_legal_documents_unique_type_version' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_legal_documents
    ADD CONSTRAINT kita_legal_documents_unique_type_version UNIQUE (document_type, version);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_pending_legal_agreements_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_pending_legal_agreements
    ADD CONSTRAINT kita_pending_legal_agreements_pkey PRIMARY KEY (id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_pending_legal_agreements_user_document_unique' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_pending_legal_agreements
    ADD CONSTRAINT kita_pending_legal_agreements_user_document_unique UNIQUE (user_id, legal_document_id);
    END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_kita_legal_documents_effective_date ON app.kita_legal_documents USING btree (effective_date);

CREATE INDEX IF NOT EXISTS idx_kita_legal_documents_type_current ON app.kita_legal_documents USING btree (document_type, is_current);

CREATE INDEX IF NOT EXISTS idx_kita_legal_documents_type_version ON app.kita_legal_documents USING btree (document_type, version);

CREATE INDEX IF NOT EXISTS idx_kita_pending_legal_agreements_notification ON app.kita_pending_legal_agreements USING btree (notification_sent_at);

CREATE INDEX IF NOT EXISTS idx_kita_pending_legal_agreements_user ON app.kita_pending_legal_agreements USING btree (user_id);

-- from 03_users.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_user_details_signup_privacy_document_id_fkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_users
    ADD CONSTRAINT kita_user_details_signup_privacy_document_id_fkey FOREIGN KEY (signup_privacy_document_id) REFERENCES app.kita_legal_documents(id);
    END IF;
END $$;

-- from 03_users.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_user_details_signup_terms_document_id_fkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_users
    ADD CONSTRAINT kita_user_details_signup_terms_document_id_fkey FOREIGN KEY (signup_terms_document_id) REFERENCES app.kita_legal_documents(id);
    END IF;
END $$;

-- from 03_users.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_user_legal_agreements_document_fk' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_user_legal_agreements
    ADD CONSTRAINT kita_user_legal_agreements_document_fk FOREIGN KEY (legal_document_id) REFERENCES app.kita_legal_documents(id) ON DELETE CASCADE;
    END IF;
END $$;

-- from 03_users.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_user_legal_agreements_user_fk' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_user_legal_agreements
    ADD CONSTRAINT kita_user_legal_agreements_user_fk FOREIGN KEY (user_id) REFERENCES app.kita_users(user_id) ON DELETE CASCADE;
    END IF;
END $$;

-- from 08_legal.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_legal_documents_created_by_fk' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_legal_documents
    ADD CONSTRAINT kita_legal_documents_created_by_fk FOREIGN KEY (created_by_user_id) REFERENCES app.kita_users(user_id) ON DELETE SET NULL;
    END IF;
END $$;

-- from 08_legal.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_pending_legal_agreements_document_fk' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_pending_legal_agreements
    ADD CONSTRAINT kita_pending_legal_agreements_document_fk FOREIGN KEY (legal_document_id) REFERENCES app.kita_legal_documents(id) ON DELETE CASCADE;
    END IF;
END $$;

-- from 08_legal.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_pending_legal_agreements_user_fk' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_pending_legal_agreements
    ADD CONSTRAINT kita_pending_legal_agreements_user_fk FOREIGN KEY (user_id) REFERENCES app.kita_users(user_id) ON DELETE CASCADE;
    END IF;
END $$;
