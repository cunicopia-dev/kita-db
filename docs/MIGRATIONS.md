# Migration conventions

This convention comes from a production system that ran more than 100
migrations over two years without a migration-state table. It works because
the rules are simple and every file is idempotent.

## The mechanism

`deploy.sh` runs `core/*.sql` in **lexicographic order**, then each named
`optional/<pack>.sql`. It uses `psql -v ON_ERROR_STOP=1`. That is the whole
runner. Every deploy re-applies every selected file.

## Layout

| Path | Contents |
|---|---|
| `core/01_setup.sql` | Extensions and the `app` schema. Never roles. |
| `core/02_dba.sql` | DBA diagnostic views. |
| `core/03_users.sql` | `kita_users`, `kita_api_keys`, key functions. |
| `core/04_app_settings.sql` | `kita_app_settings`. |
| `optional/<pack>.sql` | One self-contained pack per file. It needs only core. |

Core stays small. A table goes into core only if nearly every product needs
it on day one. Everything else becomes a pack.

## Rules

1. **Every file must be idempotent.** Use `CREATE TABLE IF NOT EXISTS`,
   `CREATE OR REPLACE VIEW/FUNCTION`, `ADD COLUMN IF NOT EXISTS`,
   `ADD CONSTRAINT` inside a `pg_constraint` guard (scope the guard to
   `connamespace = 'app'::regnamespace`), and seeds with `ON CONFLICT DO
   NOTHING`. A file that is not idempotent breaks every later deploy.
   `scripts/verify.sh` catches this.
2. **Packs depend only on core.** A pack can extend `kita_users` with
   `ADD COLUMN IF NOT EXISTS`. A pack must never require another pack. For
   a cross-pack reference, use a soft reference: a plain column and a
   comment, with no FK.
3. **Every file declares its tables.** Line 2 of the file is
   `-- tables: a, b, c`, or `(none)`. `verify.sh` compares this line with
   the database.
4. **One concern per file.** Core files are numbered. Packs are named for
   their job.
5. **Change a deployed file only in a way that re-runs cleanly.** To add a
   column, add an `ADD COLUMN IF NOT EXISTS`. Do not edit the
   `CREATE TABLE` column list, because existing databases never see that
   change. To change a view or function signature, drop and re-create it
   in the same file, or give it a new name.
6. **Roles are not in migrations.** Role names differ per environment.
   Create them in your provisioning layer.
7. **Product tables live in the product repo.** Give them the product's own
   prefix. Apply them after `deploy.sh`, with the same idempotent style.

## Why there is no migration-state table

The filesystem is the registry, and every file is safe to re-run. For small
teams, this has fewer moving parts than Alembic or Django-style state
tracking. `deploy.sh` has about 40 lines, and you can read all of them.
