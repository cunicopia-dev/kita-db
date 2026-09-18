-- kita-db migration: 12_seo.sql
-- Part of Keith's Information Technology Architecture (kita).
-- Idempotent: safe to re-run (IF NOT EXISTS / CREATE OR REPLACE / ON CONFLICT DO NOTHING).

SET statement_timeout = 0;

-- ----------------------------------------------------------------------
-- Table: app.kita_seo_pages
CREATE TABLE IF NOT EXISTS app.kita_seo_pages (
    id integer NOT NULL,
    external_ref character varying(30) NOT NULL,
    entity_key character varying(10) NOT NULL,
    slug character varying(500) NOT NULL,
    url_path character varying(600) NOT NULL,
    generated_at timestamp with time zone DEFAULT now() NOT NULL,
    template_version character varying(20) DEFAULT 'v1'::character varying,
    object_bucket character varying(100),
    object_key character varying(600)
);

COMMENT ON TABLE app.kita_seo_pages IS 'Registry of programmatically generated SEO landing pages. Used for incremental generation.';

COMMENT ON COLUMN app.kita_seo_pages.external_ref IS 'References kita_8k_summary_lookup_nextgen.id';

COMMENT ON COLUMN app.kita_seo_pages.url_path IS 'Canonical URL path on the application';

COMMENT ON COLUMN app.kita_seo_pages.template_version IS 'Version of HTML template used, for tracking when regeneration needed';

CREATE SEQUENCE IF NOT EXISTS app.kita_seo_pages_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

ALTER SEQUENCE app.kita_seo_pages_id_seq OWNED BY app.kita_seo_pages.id;

-- ----------------------------------------------------------------------
-- Table: app.kita_seo_tier_assignments
CREATE TABLE IF NOT EXISTS app.kita_seo_tier_assignments (
    url_path text NOT NULL,
    family text NOT NULL,
    wave smallint NOT NULL,
    reason text NOT NULL,
    metric numeric,
    lastmod date,
    assigned_at timestamp with time zone DEFAULT now() NOT NULL
);

COMMENT ON TABLE app.kita_seo_tier_assignments IS 'Sitemap wave membership for the search-engine indexation strategy. Source of truth for the tiered sitemap.';

ALTER TABLE ONLY app.kita_seo_pages ALTER COLUMN id SET DEFAULT nextval('app.kita_seo_pages_id_seq'::regclass);

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_seo_pages_pkey') THEN
        ALTER TABLE ONLY app.kita_seo_pages
    ADD CONSTRAINT kita_seo_pages_pkey PRIMARY KEY (id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_seo_tier_assignments_pkey') THEN
        ALTER TABLE ONLY app.kita_seo_tier_assignments
    ADD CONSTRAINT kita_seo_tier_assignments_pkey PRIMARY KEY (url_path);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'uq_seo_pages_external_ref') THEN
        ALTER TABLE ONLY app.kita_seo_pages
    ADD CONSTRAINT uq_seo_pages_external_ref UNIQUE (external_ref);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'uq_seo_pages_url') THEN
        ALTER TABLE ONLY app.kita_seo_pages
    ADD CONSTRAINT uq_seo_pages_url UNIQUE (url_path);
    END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_seo_pages_external_ref ON app.kita_seo_pages USING btree (external_ref);

CREATE INDEX IF NOT EXISTS idx_seo_pages_generated_at ON app.kita_seo_pages USING btree (generated_at);

CREATE INDEX IF NOT EXISTS idx_seo_pages_symbol ON app.kita_seo_pages USING btree (entity_key);

CREATE INDEX IF NOT EXISTS idx_seo_tier_wave_family ON app.kita_seo_tier_assignments USING btree (wave, family);
