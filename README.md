# kita-db

Generalized database architecture for micro-SaaS — the data layer of **kita**
(Keith's Information Technology Architecture). Lifted from a production
PostgreSQL system that served a real SaaS product: user management, API
platform, feature flags, alerts, affiliates, chat metering, a data-quality
framework, SEO page registry, and platform utilities. All domain logic
stripped; what remains is the reusable machinery.

## What's inside

```
kita-db/
├── 00_deploy.sh          # applies migrations/*.sql in lexicographic order
├── migrations/
│   ├── 01_setup.sql      # extensions (pg_trgm, pgcrypto), app schema
│   ├── 02_dba.sql        # maintenance views: sizes, index usage, cache hit, long queries
│   ├── 03_users.sql      # users, tiers, subscriptions, legal agreements, login events, signup guard
│   ├── 04_feature_flags.sql
│   ├── 05_api_platform.sql  # api keys, request logs, webhook idempotency + analytics views + functions
│   ├── 06_alerts.sql    # alert subscriptions/history, SMS actions, phone pool
│   ├── 07_social.sql     # social post log + engagement metrics (provider-neutral)
│   ├── 08_legal.sql      # versioned legal documents, pending re-agreements
│   ├── 09_affiliates.sql# affiliates, clicks, commissions, customers
│   ├── 10_chat.sql       # AI chat conversations, tier limits, daily usage metering
│   ├── 11_data_quality.sql  # rule registry + monthly-partitioned results + runner functions
│   ├── 12_seo.sql       # programmatic page registry + sitemap tier assignments
│   └── 13_platform.sql  # activity feed, function log, reports, rss cache, growth metrics, ...
│   └── 80_foreign_keys.sql  # all FK constraints, applied last (every table exists by then)
├── docs/
│   ├── ARCHITECTURE.md  # schema layout, naming conventions, table inventory
│   └── MIGRATIONS.md    # the migration numbering convention
└── README.md
```

46 tables, 15 views, 22 functions (the DQ results table gains monthly
partitions at deploy time — current month plus the next two). Every object
lives in the `app` schema,
every table is prefixed `kita_`.

## Spin-up

Requirements: PostgreSQL 14+ and `psql` in your PATH.

```bash
# 1. Create an empty database
createdb myapp

# 2. Run the migrations (idempotent — safe to re-run)
DATABASE_URL="postgres://user:pass@localhost:5432/myapp" ./00_deploy.sh

# 3. Verify
psql "$DATABASE_URL" -c "\dt app.*"
```

That's it. No roles to create, no seeds required — the deploy inserts
minimal seed rows (free/pro tiers, chat limits, rate-limit flag) itself.

### Environment shape

| Variable       | Required | Purpose                                  |
|----------------|----------|------------------------------------------|
| `DATABASE_URL` | yes      | Postgres connection string for deploy    |

The schema itself holds no secrets. Connection credentials live in your
environment, never in this repo. The original system read its DB password
from a cloud parameter store at deploy time — do the same (AWS SSM,
Doppler, 1Password Connect, whatever you use).

## Conventions

- **Schema:** everything in `app`. (The source used a product schema; the
  framework uses one neutral schema.)
- **Tables:** `kita_` prefix. Junction/state tables are explicit, not clever.
- **Migrations:** numbered files in `migrations/`, applied lexicographically
  by `00_deploy.sh` with `ON_ERROR_STOP=1`. Numbers are claimed in the repo —
  check `ls migrations/` before adding one. See `docs/MIGRATIONS.md`.
- **Idempotency:** every migration re-runs cleanly (`IF NOT EXISTS`,
  `CREATE OR REPLACE`, `ON CONFLICT DO NOTHING`). There is no
  migration-state table; the deploy script is the runner.

## What was deliberately excluded

- **Finance data warehouse (~190 tables):** 13F holdings, Form 4 insider
  trading, 8-K filings, EDGAR financials, OHLC market data, trading signals,
  entity resolution, analytics. Pure domain — belongs in the product, not the
  framework.
- **Venture Studio tables (25 `prof_vs_*`):** a separate product that shared
  the source database. Not part of the SaaS framework.
- **`kita_seo_reports_pages`'s source table** (`prof_seo_reports_pages`):
  signal counts and bullish/bearish tallies are domain metrics. The generic
  page registry (`kita_seo_pages`) is kept; domain metric columns were
  generalized to `entity_key` / `external_ref` / `metadata`.
- **`prof_error_harvest_log`:** keyed on a domain identifier; not generic.
- **`prof_business_calendar`:** a single-column table; not a framework asset.
- **`check_user_alert_limits()`:** referenced a config table
  (`prof_alerts_config`) that doesn't exist in the source schema — dangling
  reference, excluded rather than invented.
- **Backup tables (`*_backup*`, `*_bkp_*`)** and **deprecated ML objects**:
  operational cruft, not design.
- **Row data:** the source was a schema-only dump. Seeds in this repo are
  hand-written minimal defaults (tiers, limits, flags), not production data.

## Column-level generalizations

A few columns were renamed from product-specific to framework-neutral.
Application code built against this schema should use the new names:

| Old | New | Notes |
|-----|-----|-------|
| `prof_` table prefix | `kita_` | |
| `user_login_events.ua` | `user_agent` | |
| `stripe_*` (`_customer_id`, `_subscription_id`, `_invoice_id`, `_payment_intent_id`) | `billing_*` | provider-neutral billing |
| `apple_*` / `google_*` IAP columns | `iap_*` | provider-neutral in-app purchases |
| `cloudfront_request_id` | `edge_request_id` | CDN-neutral |
| `s3_bucket` / `s3_key` | `object_bucket` / `object_key` | storage-neutral |
| `tweet_id` | `post_id` | provider-neutral social |
| `retweets` | `shares` | |
| `source_accession_number` | `source_ref` | |
| `symbol` (seo_pages) | `entity_key` | |
| `accession_number` (seo_pages) | `external_ref` | |
| `symbol_limit` (subscription_tiers) | `usage_limit` | |
| `firebase_jwt` (auth_method label) | `jwt` | auth-provider-neutral |
| `prof_account_deletions.watchlists_deleted` | *(dropped)* | domain-specific |
