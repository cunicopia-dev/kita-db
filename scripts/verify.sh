#!/usr/bin/env bash
# verify.sh: prove kita-db applies cleanly and idempotently.
#
# In a throwaway postgres container (default image postgres:18):
#   1. core alone on an empty database
#   2. each optional pack alone on top of core
#   3. all packs together, then all packs again in reverse order
#   4. re-run everything; the schema dump must not change
# Every step also checks that the tables created match the "-- tables:"
# header of the files applied, so the README inventory cannot drift.
#
# Needs docker and psql. Usage: scripts/verify.sh [image]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMAGE="${1:-postgres:18}"
NAME="kita-db-verify-$$"
PW="verify"
export PGOPTIONS="-c client_min_messages=warning"

cleanup() { docker rm -f "$NAME" >/dev/null 2>&1 || true; }
trap cleanup EXIT

echo "==> starting $IMAGE as $NAME"
docker run -d --name "$NAME" -e POSTGRES_PASSWORD="$PW" -p 127.0.0.1::5432 "$IMAGE" >/dev/null
PORT="$(docker port "$NAME" 5432/tcp | head -1 | sed 's/.*://')"
BASE="postgres://postgres:$PW@127.0.0.1:$PORT"
for _ in $(seq 1 60); do
  # pg_isready on the published port only answers after the init restart.
  docker exec "$NAME" pg_isready -h 127.0.0.1 -U postgres >/dev/null 2>&1 \
    && psql "$BASE/postgres" -Xqtc 'select 1' >/dev/null 2>&1 && break
  sleep 1
done
psql "$BASE/postgres" -Xqtc "select version()" | head -1

pass=0
fail() { echo "FAIL: $*" >&2; exit 1; }

# Tables a list of files declares in their "-- tables:" header.
declared() {
  for f in "$@"; do sed -n 's/^-- tables: //p' "$f"; done \
    | tr ',' '\n' | sed 's/[[:space:]]//g; /^(none)$/d; /^$/d' | sort
}
# Tables actually present in the app schema (partitions excluded).
present() {
  psql "$1" -XqtA -c "select c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
                      where n.nspname = 'app' and c.relkind in ('r','p') and not c.relispartition
                      order by 1"
}
# pg_dump 18 stamps each dump with a random \restrict token: drop it.
dump() { docker exec "$NAME" pg_dump -U postgres -s -n app "$1" | grep -v '^\\\(un\)\?restrict '; }

fresh_db() {
  psql "$BASE/postgres" -Xq -c "drop database if exists $1" -c "create database $1"
  echo "$BASE/$1"
}

# check <db-url> <label> <files...>: tables present == tables declared.
check() {
  local url="$1" label="$2"; shift 2
  local want got
  want="$(declared "$@")"; got="$(present "$url")"
  if [[ "$want" != "$got" ]]; then
    diff <(echo "$want") <(echo "$got") >&2 || true
    fail "$label: tables differ from '-- tables:' headers (< declared, > present)"
  fi
  echo "   ok  $label: $(echo "$got" | grep -c .) tables"
  pass=$((pass + 1))
}

# idempotent <db-url> <label> <pack...>: re-apply, schema dump unchanged.
idempotent() {
  local url="$1" label="$2" db before after; shift 2
  db="${url##*/}"
  before="$(dump "$db")"
  DATABASE_URL="$url" "$ROOT/deploy.sh" "$@" >/dev/null || fail "$label: re-run errored"
  after="$(dump "$db")"
  if [[ "$before" != "$after" ]]; then
    diff <(echo "$before") <(echo "$after") | head -40 >&2
    fail "$label: re-run changed the schema"
  fi
  echo "   ok  $label: re-run is a no-op"
  pass=$((pass + 1))
}

core_files=("$ROOT"/core/[0-9]*.sql)
mapfile -t packs < <(cd "$ROOT/optional" && ls *.sql | sed 's/\.sql$//')

echo "==> 1. core on an empty database"
url="$(fresh_db v_core)"
DATABASE_URL="$url" "$ROOT/deploy.sh" >/dev/null || fail "core: apply errored"
check "$url" "core" "${core_files[@]}"
idempotent "$url" "core"

echo "==> 2. each pack alone on core"
for p in "${packs[@]}"; do
  url="$(fresh_db "v_$p")"
  DATABASE_URL="$url" "$ROOT/deploy.sh" "$p" >/dev/null || fail "core+$p: apply errored"
  check "$url" "core+$p" "${core_files[@]}" "$ROOT/optional/$p.sql"
  idempotent "$url" "core+$p" "$p"
done

echo "==> 3. all packs, forward then reverse order"
pack_files=("${packs[@]/#/$ROOT/optional/}"); pack_files=("${pack_files[@]/%/.sql}")
url="$(fresh_db v_all)"
DATABASE_URL="$url" "$ROOT/deploy.sh" all >/dev/null || fail "core+all: apply errored"
check "$url" "core+all" "${core_files[@]}" "${pack_files[@]}"
mapfile -t rev < <(printf '%s\n' "${packs[@]}" | tac)
url_r="$(fresh_db v_all_rev)"
DATABASE_URL="$url_r" "$ROOT/deploy.sh" "${rev[@]}" >/dev/null || fail "core+all (reverse): apply errored"
check "$url_r" "core+all (reverse order)" "${core_files[@]}" "${pack_files[@]}"

echo "==> 4. re-run everything"
idempotent "$url" "core+all" all
idempotent "$url_r" "core+all (reverse order)" "${rev[@]}"

echo "PASS: $pass checks. core + ${#packs[@]} packs apply cleanly, alone and together, and re-run as no-ops."
