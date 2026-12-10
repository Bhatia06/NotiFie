#!/bin/sh
set -eu

if [ "${BACKUP_DIR:-}" = "" ] || [ "${COMPOSE_ENV_FILE:-}" = "" ]; then
    echo "Set BACKUP_DIR and COMPOSE_ENV_FILE." >&2
    exit 1
fi
umask 077
mkdir -p "$BACKUP_DIR"
timestamp=$(date -u +%Y%m%dT%H%M%SZ)
temporary="$BACKUP_DIR/.alertrelay-$timestamp.sql.tmp"
destination="$BACKUP_DIR/alertrelay-$timestamp.sql"
trap 'rm -f "$temporary"' EXIT HUP INT TERM
docker compose --env-file "$COMPOSE_ENV_FILE" exec -T db pg_dump -U alertrelay -d alertrelay > "$temporary"
mv "$temporary" "$destination"
trap - EXIT HUP INT TERM
printf '%s\n' "$destination"
