-- kita-db migration: 01_setup.sql
-- Part of Keith's Information Technology Architecture (kita).
-- Idempotent: safe to re-run (IF NOT EXISTS / CREATE OR REPLACE / ON CONFLICT DO NOTHING).

SET statement_timeout = 0;

-- Extensions ---------------------------------------------------------------
-- pg_trgm: fuzzy text search (backs trigram indexes on search-adjacent tables).
-- pgcrypto: gen_random_uuid() for uuid primary keys.
CREATE EXTENSION IF NOT EXISTS pg_trgm;
CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- Schemas ------------------------------------------------------------------
-- app: every kita-db table, view, and function lives here.
CREATE SCHEMA IF NOT EXISTS app;

-- NOTE on roles: the original system created dedicated app/dba roles here.
-- For a framework, roles are environment-specific — create them in your own
-- provisioning (see docs/MIGRATIONS.md). This repo never hardcodes role names.
