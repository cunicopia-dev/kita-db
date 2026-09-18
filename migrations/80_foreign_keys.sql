-- kita-db migration: 80_foreign_keys.sql
-- Part of Keith's Information Technology Architecture (kita).
-- All cross-table FOREIGN KEY constraints, applied after every table exists
-- (03..13). Idempotent: each constraint is added only if missing.

SET statement_timeout = 0;

-- from 03_users.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_user_details_affiliate_id_fkey') THEN
        ALTER TABLE ONLY app.kita_users
    ADD CONSTRAINT kita_user_details_affiliate_id_fkey FOREIGN KEY (affiliate_id) REFERENCES app.kita_affiliates(affiliate_id);
    END IF;
END $$;

-- from 03_users.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_user_details_signup_privacy_document_id_fkey') THEN
        ALTER TABLE ONLY app.kita_users
    ADD CONSTRAINT kita_user_details_signup_privacy_document_id_fkey FOREIGN KEY (signup_privacy_document_id) REFERENCES app.kita_legal_documents(id);
    END IF;
END $$;

-- from 03_users.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_user_details_signup_terms_document_id_fkey') THEN
        ALTER TABLE ONLY app.kita_users
    ADD CONSTRAINT kita_user_details_signup_terms_document_id_fkey FOREIGN KEY (signup_terms_document_id) REFERENCES app.kita_legal_documents(id);
    END IF;
END $$;

-- from 03_users.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_user_legal_agreements_document_fk') THEN
        ALTER TABLE ONLY app.kita_user_legal_agreements
    ADD CONSTRAINT kita_user_legal_agreements_document_fk FOREIGN KEY (legal_document_id) REFERENCES app.kita_legal_documents(id) ON DELETE CASCADE;
    END IF;
END $$;

-- from 03_users.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_user_legal_agreements_user_fk') THEN
        ALTER TABLE ONLY app.kita_user_legal_agreements
    ADD CONSTRAINT kita_user_legal_agreements_user_fk FOREIGN KEY (user_id) REFERENCES app.kita_users(user_id) ON DELETE CASCADE;
    END IF;
END $$;

-- from 03_users.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'user_login_events_current_privacy_document_id_fkey') THEN
        ALTER TABLE ONLY app.kita_user_login_events
    ADD CONSTRAINT user_login_events_current_privacy_document_id_fkey FOREIGN KEY (current_privacy_document_id) REFERENCES app.kita_legal_documents(id);
    END IF;
END $$;

-- from 03_users.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'user_login_events_current_terms_document_id_fkey') THEN
        ALTER TABLE ONLY app.kita_user_login_events
    ADD CONSTRAINT user_login_events_current_terms_document_id_fkey FOREIGN KEY (current_terms_document_id) REFERENCES app.kita_legal_documents(id);
    END IF;
END $$;

-- from 04_feature_flags.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_route_features_feature_key_fkey') THEN
        ALTER TABLE ONLY app.kita_route_features
    ADD CONSTRAINT kita_route_features_feature_key_fkey FOREIGN KEY (feature_key) REFERENCES app.kita_feature_flags(feature_key) ON DELETE CASCADE;
    END IF;
END $$;

-- from 05_api_platform.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'fk_api_keys_user') THEN
        ALTER TABLE ONLY app.kita_api_keys
    ADD CONSTRAINT fk_api_keys_user FOREIGN KEY (user_id) REFERENCES app.kita_users(user_id) ON DELETE CASCADE;
    END IF;
END $$;

-- from 06_alerts.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_alert_history_alert_subscription_id_fkey') THEN
        ALTER TABLE ONLY app.kita_alert_history
    ADD CONSTRAINT kita_alert_history_alert_subscription_id_fkey FOREIGN KEY (alert_subscription_id) REFERENCES app.kita_alert_subscriptions(alert_subscription_id) ON DELETE CASCADE;
    END IF;
END $$;

-- from 06_alerts.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_alert_history_user_id_fkey') THEN
        ALTER TABLE ONLY app.kita_alert_history
    ADD CONSTRAINT kita_alert_history_user_id_fkey FOREIGN KEY (user_id) REFERENCES app.kita_users(user_id) ON DELETE CASCADE;
    END IF;
END $$;

-- from 06_alerts.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_alert_manager_user_id_fkey') THEN
        ALTER TABLE ONLY app.kita_alert_subscriptions
    ADD CONSTRAINT kita_alert_manager_user_id_fkey FOREIGN KEY (user_id) REFERENCES app.kita_users(user_id) ON DELETE CASCADE;
    END IF;
END $$;

-- from 06_alerts.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_phone_pool_assignments_phone_pool_id_fkey') THEN
        ALTER TABLE ONLY app.kita_phone_pool_assignments
    ADD CONSTRAINT kita_phone_pool_assignments_phone_pool_id_fkey FOREIGN KEY (phone_pool_id) REFERENCES app.kita_phone_pool(phone_pool_id) ON DELETE CASCADE;
    END IF;
END $$;

-- from 06_alerts.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_phone_pool_assignments_user_id_fkey') THEN
        ALTER TABLE ONLY app.kita_phone_pool_assignments
    ADD CONSTRAINT kita_phone_pool_assignments_user_id_fkey FOREIGN KEY (user_id) REFERENCES app.kita_users(user_id) ON DELETE CASCADE;
    END IF;
END $$;

-- from 06_alerts.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_sms_actions_user_id_fkey') THEN
        ALTER TABLE ONLY app.kita_sms_actions
    ADD CONSTRAINT kita_sms_actions_user_id_fkey FOREIGN KEY (user_id) REFERENCES app.kita_users(user_id) ON DELETE CASCADE;
    END IF;
END $$;

-- from 08_legal.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_legal_documents_created_by_fk') THEN
        ALTER TABLE ONLY app.kita_legal_documents
    ADD CONSTRAINT kita_legal_documents_created_by_fk FOREIGN KEY (created_by_user_id) REFERENCES app.kita_users(user_id) ON DELETE SET NULL;
    END IF;
END $$;

-- from 08_legal.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_pending_legal_agreements_document_fk') THEN
        ALTER TABLE ONLY app.kita_pending_legal_agreements
    ADD CONSTRAINT kita_pending_legal_agreements_document_fk FOREIGN KEY (legal_document_id) REFERENCES app.kita_legal_documents(id) ON DELETE CASCADE;
    END IF;
END $$;

-- from 08_legal.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_pending_legal_agreements_user_fk') THEN
        ALTER TABLE ONLY app.kita_pending_legal_agreements
    ADD CONSTRAINT kita_pending_legal_agreements_user_fk FOREIGN KEY (user_id) REFERENCES app.kita_users(user_id) ON DELETE CASCADE;
    END IF;
END $$;

-- from 09_affiliates.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_affiliate_clicks_affiliate_id_fkey') THEN
        ALTER TABLE ONLY app.kita_affiliate_clicks
    ADD CONSTRAINT kita_affiliate_clicks_affiliate_id_fkey FOREIGN KEY (affiliate_id) REFERENCES app.kita_affiliates(affiliate_id);
    END IF;
END $$;

-- from 09_affiliates.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_affiliate_commissions_affiliate_id_fkey') THEN
        ALTER TABLE ONLY app.kita_affiliate_commissions
    ADD CONSTRAINT kita_affiliate_commissions_affiliate_id_fkey FOREIGN KEY (affiliate_id) REFERENCES app.kita_affiliates(affiliate_id);
    END IF;
END $$;

-- from 09_affiliates.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_affiliate_commissions_transaction_id_fkey') THEN
        ALTER TABLE ONLY app.kita_affiliate_commissions
    ADD CONSTRAINT kita_affiliate_commissions_transaction_id_fkey FOREIGN KEY (transaction_id) REFERENCES app.kita_subscription_transactions(transaction_id);
    END IF;
END $$;

-- from 09_affiliates.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_affiliate_customers_affiliate_id_fkey') THEN
        ALTER TABLE ONLY app.kita_affiliate_customers
    ADD CONSTRAINT kita_affiliate_customers_affiliate_id_fkey FOREIGN KEY (affiliate_id) REFERENCES app.kita_affiliates(affiliate_id);
    END IF;
END $$;

-- from 09_affiliates.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_affiliates_user_id_fkey') THEN
        ALTER TABLE ONLY app.kita_affiliates
    ADD CONSTRAINT kita_affiliates_user_id_fkey FOREIGN KEY (user_id) REFERENCES app.kita_users(user_id);
    END IF;
END $$;

-- from 13_platform.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_activity_feed_user_id_fkey') THEN
        ALTER TABLE ONLY app.kita_activity_feed
    ADD CONSTRAINT kita_activity_feed_user_id_fkey FOREIGN KEY (user_id) REFERENCES app.kita_users(user_id) ON DELETE CASCADE;
    END IF;
END $$;

