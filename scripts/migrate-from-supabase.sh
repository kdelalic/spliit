#!/usr/bin/env bash
set -euo pipefail
umask 077

project_dir="${SPLIIT_PROJECT_DIR:-/srv/docker/spliit}"
url_file="$project_dir/.supabase-migration-url"
compose_file="$project_dir/compose.homelab.yaml"
env_file="$project_dir/.env.homelab"
migration_dir="$project_dir/migration"
source_dump="$migration_dir/supabase.dump"
temporary_dump="$source_dump.incomplete"
postgres_image="${SPLIIT_POSTGRES_IMAGE:-postgres:17-alpine}"
source_url=''

usage() {
  printf 'Usage: %s inspect|migrate\n' "$0" >&2
  exit 2
}

require_source_url() {
  if [[ ! -r "$url_file" ]]; then
    printf 'Missing %s; run scripts/configure-supabase-migration.sh first.\n' \
      "$url_file" >&2
    exit 1
  fi

  if [[ "$(stat -c '%a' "$url_file")" != '600' ]]; then
    printf '%s must have mode 600.\n' "$url_file" >&2
    exit 1
  fi

  IFS= read -r source_url <"$url_file"
  if [[ "$source_url" != postgresql://* && "$source_url" != postgres://* ]]; then
    printf '%s does not contain a PostgreSQL connection URL.\n' "$url_file" >&2
    exit 1
  fi

  # Normalize raw reserved characters in the password and remove Prisma-only
  # query options. The secret stays in memory and is never printed.
  export RAW_SOURCE_DATABASE_URL="$source_url"
  source_url="$(
    python3 <<'PY'
import os
from urllib.parse import parse_qsl, quote, unquote, urlencode, urlsplit, urlunsplit

raw_url = os.environ["RAW_SOURCE_DATABASE_URL"]
try:
    scheme, remainder = raw_url.split("://", 1)
    userinfo, location = remainder.rsplit("@", 1)
    username, password = userinfo.split(":", 1)
except ValueError:
    raise SystemExit("The PostgreSQL URL is missing its username, password, or host.")

normalized = (
    f"{scheme}://{quote(unquote(username), safe='.')}:{quote(unquote(password), safe='')}"
    f"@{location}"
)
parts = urlsplit(normalized)
query = urlencode(
    [
        (key, value)
    for key, value in parse_qsl(parts.query, keep_blank_values=True)
    if key != "pgbouncer"
    ]
)
print(urlunsplit((parts.scheme, parts.netloc, parts.path, query, parts.fragment)))
PY
  )"
  unset RAW_SOURCE_DATABASE_URL

  export SOURCE_DATABASE_URL="$source_url"
}

source_psql() {
  docker run --rm \
    --network media_default \
    --env SOURCE_DATABASE_URL \
    "$postgres_image" \
    psql --no-psqlrc --set ON_ERROR_STOP=1 "$SOURCE_DATABASE_URL" "$@"
}

print_source_inventory() {
  printf 'Source PostgreSQL version: '
  source_psql --tuples-only --no-align --command 'SHOW server_version'

  printf 'Source database size: '
  source_psql --tuples-only --no-align \
    --command "SELECT pg_size_pretty(pg_database_size(current_database()))"

  printf 'Source application row counts:\n'
  source_psql --tuples-only --no-align --command \
    'SELECT format(
       $counts$Group=%s Participant=%s Expense=%s ExpensePaidFor=%s Activity=%s ExpenseDocument=%s$counts$,
       (SELECT count(*) FROM "Group"),
       (SELECT count(*) FROM "Participant"),
       (SELECT count(*) FROM "Expense"),
       (SELECT count(*) FROM "ExpensePaidFor"),
       (SELECT count(*) FROM "Activity"),
       (SELECT count(*) FROM "ExpenseDocument")
     )'
}

create_source_dump() {
  mkdir -p "$migration_dir"
  rm -f -- "$temporary_dump"

  docker run --rm \
    --network media_default \
    --env SOURCE_DATABASE_URL \
    "$postgres_image" \
    pg_dump "$SOURCE_DATABASE_URL" \
    --schema=public \
    --format=custom \
    --compress=9 \
    --no-owner \
    --no-privileges >"$temporary_dump"

  docker run --rm \
    --volume "$temporary_dump:/migration.dump:ro" \
    "$postgres_image" \
    pg_restore --list /migration.dump >/dev/null

  mv -- "$temporary_dump" "$source_dump"
  printf 'Created and validated source dump: %s\n' "$source_dump"
}

restore_target() {
  /srv/docker/spliit/scripts/backup-postgres.sh

  docker compose \
    --project-directory "$project_dir" \
    --file "$compose_file" \
    --env-file "$env_file" \
    stop app

  docker compose \
    --project-directory "$project_dir" \
    --file "$compose_file" \
    --env-file "$env_file" \
    exec -T db dropdb --username=spliit --force spliit

  docker compose \
    --project-directory "$project_dir" \
    --file "$compose_file" \
    --env-file "$env_file" \
    exec -T db createdb --username=spliit --owner=spliit spliit

  if ! docker compose \
    --project-directory "$project_dir" \
    --file "$compose_file" \
    --env-file "$env_file" \
    exec -T db pg_restore \
      --username=spliit \
      --dbname=spliit \
      --no-owner \
      --no-privileges \
      --clean \
      --if-exists \
      --single-transaction \
      --exit-on-error <"$source_dump"; then
    printf 'Restore failed. The homelab app remains stopped; Supabase was not changed.\n' >&2
    exit 1
  fi

  docker compose \
    --project-directory "$project_dir" \
    --file "$compose_file" \
    --env-file "$env_file" \
    up --detach app
}

wait_for_target() {
  local container_id
  local health

  container_id="$(
    docker compose \
      --project-directory "$project_dir" \
      --file "$compose_file" \
      --env-file "$env_file" \
      ps --quiet app
  )"

  for _ in {1..30}; do
    health="$(
      docker inspect \
        --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' \
        "$container_id"
    )"
    [[ "$health" == 'healthy' ]] && return 0
    [[ "$health" == 'unhealthy' ]] && break
    sleep 2
  done

  printf 'The restored Spliit app did not become healthy.\n' >&2
  docker logs --tail 100 "$container_id" >&2
  exit 1
}

print_target_inventory() {
  printf 'Target application row counts:\n'
  docker compose \
    --project-directory "$project_dir" \
    --file "$compose_file" \
    --env-file "$env_file" \
    exec -T db psql \
      --username=spliit \
      --dbname=spliit \
      --tuples-only \
      --no-align \
      --command \
      'SELECT format(
         $counts$Group=%s Participant=%s Expense=%s ExpensePaidFor=%s Activity=%s ExpenseDocument=%s$counts$,
         (SELECT count(*) FROM "Group"),
         (SELECT count(*) FROM "Participant"),
         (SELECT count(*) FROM "Expense"),
         (SELECT count(*) FROM "ExpensePaidFor"),
         (SELECT count(*) FROM "Activity"),
         (SELECT count(*) FROM "ExpenseDocument")
       )'
}

[[ $# -eq 1 ]] || usage
require_source_url

case "$1" in
  inspect)
    print_source_inventory
    ;;
  migrate)
    print_source_inventory
    create_source_dump
    restore_target
    wait_for_target
    print_target_inventory
    printf 'Supabase data migration completed; the source database was not modified.\n'
    ;;
  *)
    usage
    ;;
esac
