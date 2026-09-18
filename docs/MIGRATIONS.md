# Migration numbering convention

Copied from a production system that ran 100+ migrations across two years
without a migration-state table. It works because the rules are simple and
the files are idempotent.

## The mechanism

`00_deploy.sh` runs `migrations/*.sql` in **lexicographic order** with
`psql -v ON_ERROR_STOP=1`. That's the whole runner. Lexicographic order is
the execution order — this is load-bearing, not cosmetic.

## Number ranges

| Range | Purpose |
|-------|---------|
| `01` | DB setup: extensions, schemas (never roles — see below) |
| `02` | DBA maintenance views and diagnostics |
| `03` | User management: users, tiers, subscriptions, auth-adjacent tables |
| `04` | Feature flags |
| `05` | API platform: keys, request logs, webhook idempotency |
| `06` | Alerts & notifications |
| `07` | Social / outbound posting |
| `08` | Legal documents |
| `09` | Affiliates |
| `10` | AI chat: conversations, limits, usage metering |
| `11` | Data quality framework |
| `12` | SEO / programmatic pages |
| `13` | Platform misc: activity feed, reports, caches, growth metrics |
| `80` | Foreign keys: ALL cross-table FK constraints, applied after every table exists |
| `90–99` | Reserved: experimental / product-specific tables. Framework users put domain tables here. |

## Rules

1. **Numbers are claimed in the repo, not in the DB.** There is no
   `schema_migrations` table. Before writing a new migration, `ls
   migrations/` and take the next free number in the right range.
2. **Suffixed files attach to their parent** (`04a` sorts after `04`, before
   `05`). Use a suffix when a change logically belongs to an existing
   migration but was written later. Warning: `10a` sorts after `10` and
   before `100` — with two-digit numbers this is fine; never introduce a
   third digit without renaming the range.
3. **Every migration must be idempotent.** `CREATE TABLE IF NOT EXISTS`,
   `CREATE OR REPLACE VIEW/FUNCTION`, `ALTER TABLE ... ADD CONSTRAINT`
   guarded or written to tolerate re-runs, seeds with `ON CONFLICT DO
   NOTHING`. The deploy script re-runs everything; a non-idempotent file
   breaks every future deploy.
4. **One concern per file.** A migration that touches users and billing is
   two migrations.
5. **Never edit a deployed migration to change history.** Write a new
   numbered file. (During local development before first deploy, anything
   goes.)
6. **Roles are not in migrations.** The original system learned this the
   hard way: role names differ per environment. Create roles in your
   provisioning layer (Terraform, Ansible, cloud console), not here.

## Why no migration-state table

Two writers once claimed the same number on the same day in the source
system. The fix wasn't tooling — it was rule 1: re-check `ls migrations/`
immediately before writing, and treat the filesystem as the registry.
For a framework used by small teams, the filesystem registry plus
idempotent files has fewer moving parts than Alembic/Django-migrations
state tracking, and `00_deploy.sh` is 20 lines you can read.
