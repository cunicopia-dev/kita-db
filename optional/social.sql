-- kita-db optional pack: social
-- tables: kita_social_post_log, kita_social_engagement_metrics
-- extends: nothing
-- pairs with: kita-twitter-bot (posts and logs), kita-brand (card templates)
-- requires: core only (apply core/ first; no other pack needed)
--
-- Outbound social post log (dedupe on post_type + source_ref + environment,
-- design attribution per card template) and per-post engagement metrics.
-- Provider-neutral columns.
--
-- Idempotent: safe to re-run. Apply with ./deploy.sh social

SET statement_timeout = 0;
-- ----------------------------------------------------------------------
-- Table: app.kita_social_engagement_metrics
CREATE TABLE IF NOT EXISTS app.kita_social_engagement_metrics (
    post_id character varying(25) NOT NULL,
    post_type character varying(50) NOT NULL,
    posted_at timestamp with time zone NOT NULL,
    environment character varying(10) DEFAULT 'prod'::character varying,
    impressions integer DEFAULT 0 NOT NULL,
    likes integer DEFAULT 0 NOT NULL,
    shares integer DEFAULT 0 NOT NULL,
    quotes integer DEFAULT 0 NOT NULL,
    replies integer DEFAULT 0 NOT NULL,
    bookmarks integer DEFAULT 0 NOT NULL,
    engagement_rate real,
    first_fetched_at timestamp with time zone DEFAULT now() NOT NULL,
    last_fetched_at timestamp with time zone DEFAULT now() NOT NULL,
    fetch_count integer DEFAULT 1 NOT NULL,
    CONSTRAINT kita_social_engagement_metrics_environment_check CHECK (((environment)::text = ANY ((ARRAY['dev'::character varying, 'prod'::character varying])::text[])))
);

COMMENT ON TABLE app.kita_social_engagement_metrics IS 'Per-post engagement metrics fetched daily from the provider API. Upserted for 7 days after posting; last_fetched_at shows freshness.';

COMMENT ON COLUMN app.kita_social_engagement_metrics.engagement_rate IS 'Total engagements divided by impressions at last fetch. NULL when impressions is 0.';

-- ----------------------------------------------------------------------
-- Table: app.kita_social_post_log
CREATE TABLE IF NOT EXISTS app.kita_social_post_log (
    id integer NOT NULL,
    post_id character varying(25) NOT NULL,
    post_content text NOT NULL,
    image_url text,
    post_type character varying(50) NOT NULL,
    source_ref character varying(25),
    source_table character varying(100),
    source_id character varying(100),
    posted_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    environment character varying(10) DEFAULT 'dev'::character varying,
    character_count integer,
    hashtag_count integer DEFAULT 0,
    mention_count integer DEFAULT 0,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    updated_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    template_id text,
    variant_class text,
    CONSTRAINT kita_social_history_log_environment_check CHECK (((environment)::text = ANY (ARRAY[('dev'::character varying)::text, ('prod'::character varying)::text])))
);

COMMENT ON TABLE app.kita_social_post_log IS 'Log of all posts posted by the social bot to prevent duplicates and track engagement history';

COMMENT ON COLUMN app.kita_social_post_log.post_id IS 'social API post ID returned after successful posting';

COMMENT ON COLUMN app.kita_social_post_log.image_url IS 'URL of any attached image (card, chart, graphic).';

COMMENT ON COLUMN app.kita_social_post_log.post_type IS 'Type of post: news_summary, blog_post, general, announcement, etc.';

COMMENT ON COLUMN app.kita_social_post_log.source_ref IS 'external reference when the post is based on an external source record';

COMMENT ON COLUMN app.kita_social_post_log.environment IS 'Environment where post was posted (dev for testing, prod for live)';

COMMENT ON COLUMN app.kita_social_post_log.template_id IS 'Manifest template id that rendered the card (card_dark, card_light, ...). NULL for rows predating design tracking.';

COMMENT ON COLUMN app.kita_social_post_log.variant_class IS 'Template variant the card rendered with. Empty string = default. NULL for rows predating design tracking.';

-- ----------------------------------------------------------------------
-- View: app.kita_social_design_performance
CREATE OR REPLACE VIEW app.kita_social_design_performance AS
 SELECT h.post_type,
    h.template_id,
    COALESCE(NULLIF(h.variant_class, ''::text), 'default'::text) AS variant,
    count(*) AS posts,
    round(avg(m.likes), 2) AS avg_likes,
    round(avg(m.replies), 2) AS avg_replies,
    round(avg(m.shares), 2) AS avg_shares,
    round(avg(m.bookmarks), 2) AS avg_bookmarks,
    round(avg(m.impressions), 2) AS avg_impressions,
    round((avg(m.engagement_rate))::numeric, 4) AS avg_engagement_rate
   FROM (app.kita_social_post_log h
     LEFT JOIN app.kita_social_engagement_metrics m USING (post_id))
  WHERE (h.template_id IS NOT NULL)
  GROUP BY h.post_type, h.template_id, COALESCE(NULLIF(h.variant_class, ''::text), 'default'::text);

COMMENT ON VIEW app.kita_social_design_performance IS 'Engagement per card design. Compare on avg_engagement_rate, not the raw counts. Rows appear only once a post has been written with design attribution.';

CREATE SEQUENCE IF NOT EXISTS app.kita_social_history_log_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

ALTER SEQUENCE app.kita_social_history_log_id_seq OWNED BY app.kita_social_post_log.id;

ALTER TABLE ONLY app.kita_social_post_log ALTER COLUMN id SET DEFAULT nextval('app.kita_social_history_log_id_seq'::regclass);

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_social_engagement_metrics_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_social_engagement_metrics
    ADD CONSTRAINT kita_social_engagement_metrics_pkey PRIMARY KEY (post_id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_social_history_log_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_social_post_log
    ADD CONSTRAINT kita_social_history_log_pkey PRIMARY KEY (id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_social_history_log_post_id_key' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_social_post_log
    ADD CONSTRAINT kita_social_history_log_post_id_key UNIQUE (post_id);
    END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_kita_social_engagement_metrics_post_type ON app.kita_social_engagement_metrics USING btree (post_type);

CREATE INDEX IF NOT EXISTS idx_kita_social_engagement_metrics_posted_at ON app.kita_social_engagement_metrics USING btree (posted_at);

CREATE INDEX IF NOT EXISTS idx_kita_social_history_log_external_ref ON app.kita_social_post_log USING btree (source_ref);

CREATE INDEX IF NOT EXISTS idx_kita_social_history_log_duplicate_check ON app.kita_social_post_log USING btree (post_type, source_ref, environment);

CREATE INDEX IF NOT EXISTS idx_kita_social_history_log_environment ON app.kita_social_post_log USING btree (environment);

CREATE INDEX IF NOT EXISTS idx_kita_social_history_log_post_type ON app.kita_social_post_log USING btree (post_type);

CREATE INDEX IF NOT EXISTS idx_kita_social_history_log_posted_at ON app.kita_social_post_log USING btree (posted_at);

CREATE INDEX IF NOT EXISTS idx_kita_social_history_log_post_id ON app.kita_social_post_log USING btree (post_id);

CREATE INDEX IF NOT EXISTS idx_social_history_posttype_posted ON app.kita_social_post_log USING btree (post_type, posted_at DESC);
