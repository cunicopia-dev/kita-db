-- kita-db core: 01_setup.sql
-- tables: (none)
-- Extensions and the app schema. Idempotent: safe to re-run.

SET statement_timeout = 0;

-- pgcrypto: gen_random_uuid() is built in since PG13; pgcrypto stays for
-- digest()/hmac() when a product hashes tokens in SQL.
CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- app: every kita-db table, view, and function lives here.
CREATE SCHEMA IF NOT EXISTS app;

-- Roles are not created here. Role names differ per environment, so create
-- them in your provisioning layer (see docs/MIGRATIONS.md).
