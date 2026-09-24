#!/usr/bin/env bash
# kita-db deploy: applies core/*.sql in order, then each named optional pack.
# Every file is idempotent, so re-running is always safe. Always pass the
# full list of packs the product uses: the deploy is the whole desired state.
#
# Usage:
#   DATABASE_URL=postgres://user:pass@host:5432/db ./deploy.sh              # core only
#   DATABASE_URL=... ./deploy.sh accounts api_platform                       # core + packs
#   DATABASE_URL=... ./deploy.sh all                                         # core + every pack
#   ./deploy.sh --list                                                       # list packs
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

list_packs() { for f in "$ROOT"/optional/*.sql; do basename "$f" .sql; done; }

if [[ "${1:-}" == "--list" ]]; then
  for p in $(list_packs); do
    printf '%-14s %s\n' "$p" "$(sed -n 's/^-- tables: //p' "$ROOT/optional/$p.sql")"
  done
  exit 0
fi

: "${DATABASE_URL:?set DATABASE_URL}"

packs=("$@")
if [[ "${packs[*]:-}" == "all" ]]; then
  mapfile -t packs < <(list_packs)
fi

files=("$ROOT"/core/[0-9]*.sql)
for p in "${packs[@]}"; do
  f="$ROOT/optional/$p.sql"
  [[ -f "$f" ]] || { echo "error: no pack '$p' (see ./deploy.sh --list)" >&2; exit 1; }
  files+=("$f")
done

for f in "${files[@]}"; do
  echo "==> ${f#"$ROOT"/}"
  psql "$DATABASE_URL" -X -v ON_ERROR_STOP=1 -q -f "$f"
done
echo "kita-db: core + ${#packs[@]} pack(s) applied."
