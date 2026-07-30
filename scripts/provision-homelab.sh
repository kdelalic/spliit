#!/usr/bin/env bash
set -euo pipefail
umask 077

project_dir="${SPLIIT_PROJECT_DIR:-/srv/docker/spliit}"
env_file="$project_dir/.env.homelab"
compose_file="$project_dir/compose.homelab.yaml"

if [[ ! -f "$env_file" ]]; then
  postgres_password="$(openssl rand -hex 32)"

  printf '%s\n' \
    'POSTGRES_DB=spliit' \
    'POSTGRES_USER=spliit' \
    "POSTGRES_PASSWORD=$postgres_password" \
    "POSTGRES_PRISMA_URL=postgresql://spliit:$postgres_password@db:5432/spliit?schema=public&connection_limit=10" \
    "POSTGRES_URL_NON_POOLING=postgresql://spliit:$postgres_password@db:5432/spliit?schema=public" \
    'NEXT_PUBLIC_BASE_URL=http://spliit.homelab' \
    'SPLIIT_ALLOWED_ORIGINS=spliit.homelab' \
    'NEXT_PUBLIC_ENABLE_EXPENSE_DOCUMENTS=false' \
    'NEXT_PUBLIC_ENABLE_RECEIPT_EXTRACT=false' \
    'NEXT_PUBLIC_ENABLE_CATEGORY_EXTRACT=false' >"$env_file"
fi

chmod 0600 "$env_file"
mkdir -p "$project_dir/postgres-data" "$project_dir/backups"
chmod 0700 "$project_dir/backups"

docker compose \
  --project-directory "$project_dir" \
  --file "$compose_file" \
  --env-file "$env_file" \
  config --quiet

docker compose \
  --project-directory "$project_dir" \
  --file "$compose_file" \
  --env-file "$env_file" \
  build --pull app

docker compose \
  --project-directory "$project_dir" \
  --file "$compose_file" \
  --env-file "$env_file" \
  up --detach
