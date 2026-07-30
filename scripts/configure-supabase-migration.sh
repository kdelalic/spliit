#!/usr/bin/env bash
set -euo pipefail
umask 077

project_dir="${SPLIIT_PROJECT_DIR:-/srv/docker/spliit}"
url_file="$project_dir/.supabase-migration-url"

if [[ ! -t 0 ]]; then
  printf 'Run this command from an interactive SSH session.\n' >&2
  exit 1
fi

read -r -s -p 'Supabase direct or session-pooler database URL: ' source_url
printf '\n'

if [[ "$source_url" != postgresql://* && "$source_url" != postgres://* ]]; then
  printf 'The value must be a PostgreSQL connection URL.\n' >&2
  exit 1
fi

printf '%s\n' "$source_url" >"$url_file"
chmod 0600 "$url_file"
unset source_url

printf 'Stored the migration URL in %s with mode 600.\n' "$url_file"
