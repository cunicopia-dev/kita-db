# Database architecture

PostgreSQL 14+. One schema (`app`), one table prefix (`kita_`). Structure
only — the repo ships DDL plus minimal hand-written seeds, no production
data.

Inventory: **46 tables, 15 views, 22 functions** (the DQ results table gains
monthly partitions at deploy time — current month plus the next two).

## Schema layout

| Schema | Purpose |
|--------|---------|
| `app` | Every kita-db table, view, and function. |
| *(none)* | No DBA schema, no deprecated schema — those were product cruft. DBA views live in `app` as `kita_dba_*` so they deploy with the same script. |

Extension in use: `pg_trgm` (fuzzy text search), `pgcrypto`
(`gen_random_uuid()` for uuid keys). Both created in `01_setup.sql`.

## Naming conventions

- `kita_` prefix on all framework tables.
- `*_history` / `*_log` for append-only event tables (`kita_alert_history`,
  `kita_function_log`).
- Views are named for what they answer: `kita_api_errors_recent`,
  `kita_dq_current_status`.
- Monthly-partitioned tables use the parent + `%Y_%m` partition pattern
  (see Data quality below).
- No `*_backup` / `*_bkp_*` tables — those were operational cruft in the
  source, deliberately not lifted.

## Table inventory

### Users & billing (`03_users.sql`)
`kita_users` (uuid PK, auth provider id, email, tier, subscription lifecycle,
billing-provider-neutral columns), `kita_user_legal_agreements`,
`kita_user_delete_requests`, `kita_account_deletions`,
`kita_subscription_transactions` (full payment ledger with dispute fields),
`kita_subscription_tiers`, `kita_email_verification_log`,
`kita_blocked_email_domains` (signup abuse control),
`kita_signup_attempts` (per-attempt forensics: ip, user-agent, outcome,
block reason), `kita_user_login_events`, `kita_email_subscribers`.
Function: `app.email_signup(email, type, source)` — validated upsert into
the subscriber list.

### Feature flags (`04_feature_flags.sql`)
`kita_feature_flags` (key, tier gating, beta/main switches,
rollout_percentage, jsonb metadata) + `kita_route_features` (route → flag
mapping). The API rate-limit view reads its config from the
`api_rate_limiting` flag's metadata — seed included.

### API platform (`05_api_platform.sql`)
`kita_api_keys` (hash + prefix + scopes jsonb + lifecycle),
`kita_api_logs` (full request log), `kita_webhook_claims` (idempotency
ledger — claim a delivery ID with `ON CONFLICT DO NOTHING` before
processing). Views: key stats, recent errors, popular endpoints,
rate-limit status, usage stats. Functions: `check_api_rate_limit`,
`get_rate_limit_info`, `cleanup_expired_api_keys`, `cleanup_old_api_logs`,
`get_user_api_keys`, `log_api_request`, `log_api_request_auth`
(provider-id → user-id resolution), `cleanup_old_webhook_claims`.

### Alerts & notifications (`06_alerts.sql`)
`kita_alert_subscriptions` (type, jsonb event criteria, delivery method),
`kita_alert_history` (delivery lifecycle incl. opened/read),
`kita_sms_actions` (consent-method tracking for compliance),
`kita_phone_pool` + `kita_phone_pool_assignments` (shared sending numbers).
Views: pool utilization, per-user alert view. Functions: subscribe/unsubscribe,
history.

### Social (`07_social.sql`)
`kita_social_post_log` + `kita_social_engagement_metrics`
(impressions/likes/shares/quotes/replies/bookmarks). Provider-neutral by
design — the source was Twitter-specific; columns were generalized.
View: creative performance by template.

### Legal (`08_legal.sql`)
`kita_legal_documents` (versioned, content-hashed, effective-dated) +
`kita_pending_legal_agreements` (who still needs to re-agree).

### Affiliates (`09_affiliates.sql`)
`kita_affiliates` (application → approval lifecycle, payout config),
`kita_affiliate_admins` (granular permissions), `kita_affiliate_clicks`,
`kita_affiliate_commissions` (approval → payout states),
`kita_affiliate_customers` (attribution incl. first/last touch).
Function: `cleanup_old_affiliate_clicks`.

### AI chat (`10_chat.sql`)
`kita_chat_conversations` (per-message rows with token counts),
`kita_chat_limits` (per-tier daily message/token caps — seeded),
`kita_chat_usage` (daily rollups). Functions:
`check_and_increment_chatbot_usage` (atomic limit check + increment),
`get_chatbot_usage`.

### Data quality (`11_data_quality.sql`)
`kita_dq_rules` (rule registry: check SQL or check function, warn/fail
thresholds, severity, owner) + `kita_dq_results` (**partitioned by month**
on `check_date`; the migration creates current + next two months'
partitions — add a cron or pg_cron job to keep creating them).
Views: current status per rule, unrun rules. Functions: `dq_run_rule`,
`dq_run_all`, `dq_run_group`, `dq_run_for_table`, plus reporting helpers.
This is a genuinely generic framework: define checks in one table, results
partition away by month.

### SEO (`12_seo.sql`)
`kita_seo_pages` (slug, url path, template version, object-storage pointer,
`entity_key`/`external_ref` for the domain identifier) +
`kita_seo_tier_assignments` (sitemap wave management).

### Platform (`13_platform.sql`)
`kita_activity_feed`, `kita_function_log` (who ran what, when),
`kita_protected_tables` (governance registry + summary view),
`kita_reports` (generated-report ledger incl. model/prompt/token metadata),
`kita_rss_cache` (etag/last-modified for pollers),
`kita_search_term_df` (+ `_meta`: search analytics),
`kita_growth_cohort_weekly`, `kita_growth_daily` (signup/conversion/churn
metrics).

## Applying this elsewhere

Lift whole migration files, not individual tables — foreign keys and
functions assume their siblings exist. If you only want one domain
(e.g. just the API platform), `05_api_platform.sql` is self-contained
except for its FK to `kita_users`; either take `03_users.sql` too or drop
that constraint. The README's exclusion table documents every
generalization decision.
