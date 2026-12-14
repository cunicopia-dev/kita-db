# kita-db

The Postgres data layer of **kita** (Keith's Information Technology
Architecture). A small **core** that every product applies, plus
**optional packs** that a product adds only when it needs them.

- **Core: 3 tables.** Users, API keys, runtime settings.
- **Optional: 12 packs, 38 tables.** Production-proven schema lifted from a
  real SaaS, split by job. Each pack needs only core.
- Every file is idempotent. `scripts/verify.sh` proves it on `postgres:18`.

## Quick start

Needs PostgreSQL 14+ and `psql`.

```bash
createdb myapp
export DATABASE_URL=postgres://user:pass@localhost:5432/myapp

./deploy.sh                          # core only
./deploy.sh accounts api_platform    # core + the packs you picked
./deploy.sh --list                   # every pack and the tables it adds
```

`deploy.sh` applies `core/*.sql` in order, then each named pack. Re-run it
with the **full** pack list on every deploy. The deploy is the desired
state; there is no migration-state table.

| Variable | Required | Purpose |
|---|---|---|
| `DATABASE_URL` | yes | Postgres connection string for the deploy |

The schema holds no secrets. Keep credentials in your secret store.

## Core

| Table | Why it is in core |
|---|---|
| `kita_users` | Every product has accounts; kita-auth upserts here on `auth_provider_id` and reads `subscription_tier`. |
| `kita_api_keys` | kita-auth's authorizer accepts user API keys; one hash-only table with no dependencies but users. |
| `kita_app_settings` | Runtime config (jsonb per key) that changes without a deploy; packs seed their keys here. |

Core also ships:

- `app.kita_validate_api_key(key_hash)`: the authorizer's key lookup in one
  read-only call. It returns `user_id, api_key_id, tier, scopes`, or no row
  for a bad, revoked, or expired key or a locked or deleted account.
- `app.get_user_api_keys()`, `app.cleanup_expired_api_keys()`, and the
  `kita_api_key_stats` view.
- Four DBA diagnostic views (`kita_dba_table_sizes`, `_index_usage`,
  `_cache_hit`, `_long_queries`). These are views only, with no tables.

Not in core, on purpose:

- **Billing.** kita-stripe owns webhook claims and subscription state. It
  writes `kita_users.subscription_tier`.
- **Email.** kita-email owns the sent-log and suppression list.
- **Tier catalog.** A tier is a name on the user row. Packs that need
  per-tier limits key them by that name (`kita_chat_limits`,
  `kita_app_settings.api_rate_limits`).

## Optional packs

Each pack is one file in `optional/`. It needs only core and works in any
order with other packs. Some packs add columns to `kita_users` with
`ADD COLUMN IF NOT EXISTS`.

| Pack | Tables | Adds to `kita_users` | Pairs with |
|---|---|---|---|
| `accounts` | `kita_user_login_events`, `kita_user_delete_requests`, `kita_account_deletions`, `kita_blocked_email_domains`, `kita_signup_attempts` | - | kita-auth |
| `newsletter` | `kita_email_subscribers`, `kita_email_verification_log` | - | kita-email, kita-digest |
| `legal` | `kita_legal_documents`, `kita_user_legal_agreements`, `kita_pending_legal_agreements` | `signup_terms_document_id`, `signup_privacy_document_id`, `signup_disclaimer_version` | kita-web, kita-auth |
| `feature_flags` | `kita_feature_flags`, `kita_route_features` | `feature_version`, `feature_flags` | kita-auth, kita-web |
| `api_platform` | `kita_api_logs` | - (seeds `kita_app_settings.api_rate_limits`) | kita-auth, kita-api |
| `alerts` | `kita_alert_subscriptions`, `kita_alert_history`, `kita_sms_actions`, `kita_phone_pool`, `kita_phone_pool_assignments` | `sms_opted_in`, `phone_number`, `phone_pool_assignment_id`, `sms_opt_in_date`, `sms_opt_out_date` | kita-email, kita-digest, kita-batch |
| `affiliates` | `kita_affiliates`, `kita_affiliate_admins`, `kita_affiliate_clicks`, `kita_affiliate_commissions`, `kita_affiliate_customers` | `affiliate_code`, `affiliate_id`, `affiliate_attributed_at`, `affiliate_attribution_method` | kita-affiliate (see ownership below) |
| `ai` | `kita_chat_conversations`, `kita_chat_limits`, `kita_chat_usage`, `kita_reports` | - | kita-api, kita-mcp-server |
| `data_quality` | `kita_dq_rules`, `kita_dq_results` (monthly partitions), `kita_function_log` | - | kita-batch, kita-lakehouse |
| `seo` | `kita_seo_pages`, `kita_seo_tier_assignments` | - | kita-seo-engine, kita-web |
| `social` | `kita_social_post_log`, `kita_social_engagement_metrics` | - | kita-twitter-bot, kita-brand |
| `platform` | `kita_activity_feed`, `kita_rss_cache`, `kita_growth_daily`, `kita_growth_cohort_weekly` | - | kita-batch, kita-lakehouse, kita-web |

The header of each pack file says what the pack is for, which tables it adds,
and what it pairs with. `data_quality` creates partitions for the current
month and the next two. Re-run it every month (as a kita-batch job) so the
partitions stay ahead.

### Add a pack to a product

1. Run `./deploy.sh --list` and pick the packs.
2. Add the pack names to the product's deploy command.
3. Run the deploy. Only the new objects are created; nothing else changes.

### Add a new pack to kita-db

1. Create `optional/<name>.sql`. Copy the header block from an existing
   pack. The `-- tables:` line must list every table that the file creates.
   `verify.sh` fails if the line and the database do not agree.
2. Depend only on core. For an FK into another pack, use a soft reference
   (a plain uuid column and a comment), as `accounts` does for legal
   documents.
3. Make every statement re-runnable: `IF NOT EXISTS`, `CREATE OR REPLACE`,
   guarded `ADD CONSTRAINT`, and seeds with `ON CONFLICT DO NOTHING`.
4. Run `scripts/verify.sh`, then add a row to the table above.

Product-only tables (the product's own domain) go in the product repo, not
here. See `docs/MIGRATIONS.md`.

## Schema ownership

There is one owner for each table. When two modules both ship a schema for
the same thing, this table decides.

| Concept | Authoritative | Do not apply |
|---|---|---|
| Users, API keys | **kita-db core** | kita-auth `sql/user-schema.sql` |
| Subscription state, webhook claims | **kita-stripe** | nothing here (removed from kita-db) |
| Sent-log, suppression | **kita-email** | nothing here (`newsletter` holds only the subscriber list) |
| Affiliate tables, when you run kita-affiliate's service | **kita-affiliate** `schema.sql` | the kita-db `affiliates` pack |
| Affiliate tables, when you write your own affiliate code | **kita-db** `affiliates` pack | kita-affiliate `schema.sql` |

**kita-auth wiring.** kita-auth's authorizer ships two stubs: `your_schema.api_keys` and
`your_schema.log_api_request(...)`. Wire them to kita-db like this:

- `validate_api_key_db()`: `SELECT user_id, tier FROM app.kita_validate_api_key(%s)`
- `log_request()`: `SELECT app.kita_log_auth_request(%s, %s, %s, %s)` from
  the `api_platform` pack. It takes kita-auth's exact argument order
  (`auth_method, user_ref, key_hash, path`), accepts its `auth_method` values
  (`guest`, `firebase`, `service`, `api_key`), and resolves a Firebase uid to
  `user_id`.

**Why affiliates split.** kita-affiliate's Python service queries unprefixed
tables (`app.affiliates`) with its own columns (`fingerprint`, `referrer`,
text `transaction_id`). The kita-db pack does not match that shape. The rule
is simple: the module that ships the code owns the schema that the code runs
against.

## Table inventory

41 tables in all: 3 in core and 38 across the packs.

| Table | Where |
|---|---|
| `kita_users`, `kita_api_keys`, `kita_app_settings` | core |
| `kita_user_login_events`, `kita_user_delete_requests`, `kita_account_deletions`, `kita_blocked_email_domains`, `kita_signup_attempts` | accounts |
| `kita_email_subscribers`, `kita_email_verification_log` | newsletter |
| `kita_legal_documents`, `kita_user_legal_agreements`, `kita_pending_legal_agreements` | legal |
| `kita_feature_flags`, `kita_route_features` | feature_flags |
| `kita_api_logs` | api_platform |
| `kita_alert_subscriptions`, `kita_alert_history`, `kita_sms_actions`, `kita_phone_pool`, `kita_phone_pool_assignments` | alerts |
| `kita_affiliates`, `kita_affiliate_admins`, `kita_affiliate_clicks`, `kita_affiliate_commissions`, `kita_affiliate_customers` | affiliates |
| `kita_chat_conversations`, `kita_chat_limits`, `kita_chat_usage`, `kita_reports` | ai |
| `kita_dq_rules`, `kita_dq_results`, `kita_function_log` | data_quality |
| `kita_seo_pages`, `kita_seo_tier_assignments` | seo |
| `kita_social_post_log`, `kita_social_engagement_metrics` | social |
| `kita_activity_feed`, `kita_rss_cache`, `kita_growth_daily`, `kita_growth_cohort_weekly` | platform |

## Verify

```bash
scripts/verify.sh            # needs docker + psql; default image postgres:18
```

It starts a throwaway container and runs these steps:

1. It applies core to an empty database.
2. It applies each pack alone on top of core.
3. It applies all packs in forward order, then in reverse order.
4. It re-runs everything.

After each step, the tables in the database must equal the `-- tables:`
headers. After each re-run, `pg_dump --schema-only` must not change. The
container is removed on exit. Run the script before you merge any schema
change.

## Removed in the core/optional split

These objects were in the first lift (`70f1a74`). Git history keeps them.

| Removed | Why |
|---|---|
| `kita_webhook_claims`, `cleanup_old_webhook_claims()` | Superseded by kita-stripe's webhook-claims table. |
| `kita_subscription_transactions`, billing and IAP columns on `kita_users` (`billing_*`, `iap_*`, `payment_provider`, `subscription_started/end/updated/canceled_at`, `billing_period`, `last_transaction_id`) | Superseded by kita-stripe's subscription state. |
| `kita_subscription_tiers` | Tier catalog whose `usage_limit` meant "ticker symbols visible". Tiers are now a name on the user row. |
| `kita_protected_tables` and its summary view | A registry with no enforcement. The event trigger that used it was never lifted, so it protected nothing. |
| `kita_search_term_df`, `kita_search_term_df_meta` | Document-frequency tables for the source product's search ranking. No function in kita-db filled or read them. |
| `pg_trgm` extension | No object used it. |
| `80_foreign_keys.sql` | Each FK now lives in the pack that owns both of its tables. |

Also changed during the split:

- Rate-limit config moved from the `api_rate_limiting` feature flag to
  `kita_app_settings.api_rate_limits`. `api_platform` no longer needs
  `feature_flags`.
- The `kita_api_logs.auth_method` CHECK now accepts kita-auth's values.
- `kita_affiliate_commissions.transaction_id` is now the billing provider's
  id (text) and is unique. The FK to the deleted ledger is gone.
- `kita_user_alerts_view` no longer filters to the `pro` tier. Tier gating
  is product policy.
- `kita_seo_pages.entity_key` (was `symbol`, `varchar(10)`) and
  `external_ref` are now `text`.
- Removed product leftovers: `s3_image_url` → `image_url`,
  `s3_version_id` → `object_version_id`, the index on `scope->'symbols'`,
  the `tos_version` defaults set to `'2.0.2'`, a TLD limit of 2 to 4
  letters in `email_signup`, and issue refs to the source repo.
- `SECURITY DEFINER` functions now pin `search_path`.

## Conventions

- **Schema:** everything is in `app`.
- **Tables:** every table has the `kita_` prefix. Product tables use the
  product's own prefix, so the owner of each table is clear.
- **Idempotency:** every file re-runs cleanly. `verify.sh` enforces this.
- **Roles:** roles are never created in SQL here. Create them in your
  provisioning layer.

### Column names generalized from the source system

| Source | kita-db |
|---|---|
| `prof_` prefix | `kita_` |
| `user_login_events.ua` | `user_agent` |
| `stripe_*` ids on affiliate commissions | `billing_*` |
| `cloudfront_request_id` | `edge_request_id` |
| `s3_bucket` / `s3_key` | `object_bucket` / `object_key` |
| `tweet_id` / `retweets` | `post_id` / `shares` |
| `source_accession_number` | `source_ref` |
| `symbol` / `accession_number` (seo_pages) | `entity_key` / `external_ref` |
| `firebase_jwt` (auth_method) | `jwt` |

## License

Apache-2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
If you build on kita-db, keep the NOTICE with your copy.

kita-db is part of [kita](https://github.com/cunicopia-dev/kita), a kit of small parts for building micro-SaaS.
