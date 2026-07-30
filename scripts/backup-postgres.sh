#!/usr/bin/env bash
set -euo pipefail
umask 077

project_dir="${SPLIIT_PROJECT_DIR:-/srv/docker/spliit}"
backup_dir="${SPLIIT_BACKUP_DIR:-$project_dir/backups}"
retention_days="${SPLIIT_BACKUP_RETENTION_DAYS:-14}"
compose_file="$project_dir/compose.homelab.yaml"
env_file="$project_dir/.env.homelab"
timestamp="$(date -u +%Y%m%dT%H%M%SZ)"
backup_file="$backup_dir/spliit-$timestamp.dump"
temporary_file="$backup_file.incomplete"

mkdir -p "$backup_dir"

cleanup() {
  rm -f -- "$temporary_file"
}
trap cleanup EXIT

docker compose \
  --project-directory "$project_dir" \
  --file "$compose_file" \
  --env-file "$env_file" \
  exec -T db \
  pg_dump \
  --username=spliit \
  --dbname=spliit \
  --format=custom \
  --compress=9 \
  --no-owner \
  --no-privileges >"$temporary_file"

docker compose \
  --project-directory "$project_dir" \
  --file "$compose_file" \
  --env-file "$env_file" \
  exec -T db pg_restore --list <"$temporary_file" >/dev/null

mv -- "$temporary_file" "$backup_file"
find "$backup_dir" -maxdepth 1 -type f -name 'spliit-*.dump' \
  -mtime "+$retention_days" -delete

printf 'Created PostgreSQL backup: %s\n' "$backup_file"
