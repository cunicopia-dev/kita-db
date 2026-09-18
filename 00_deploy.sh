#!/usr/bin/env bash
# kita-db deploy: applies migrations/*.sql in lexicographic order.
# Idempotent: every migration uses IF NOT EXISTS / CREATE OR REPLACE /
# ON CONFLICT DO NOTHING, so re-running is safe.
#
# Usage:
#   DATABASE_URL="postgres://user:pass@host:5432/dbname" ./00_deploy.sh
#   ./00_deploy.sh "postgres://user:pass@host:5432/dbname"
set -euo pipefail

DATABASE_URL="${1:-${DATABASE_URL:-}}"
if [[ -z "$DATABASE_URL" ]]; then
  echo "error: set DATABASE_URL or pass it as the first argument" >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MIG_DIR="$SCRIPT_DIR/migrations"

shopt -s nullglob
files=("$MIG_DIR"/[0-9]*.sql)
if [[ ${#files[@]} -eq 0 ]]; then
  echo "error: no migration files found in $MIG_DIR" >&2
  exit 1
fi

for f in "${files[@]}"; do
  echo "==> applying $(basename "$f")"
  psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -f "$f"
done

echo "kita-db: all ${#files[@]} migrations applied."
