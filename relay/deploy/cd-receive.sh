#!/bin/bash
set -Eeuo pipefail
umask 077

# Install as a root-owned forced SSH command. The input is a tar archive.
[[ "${SSH_ORIGINAL_COMMAND:-}" == "deploy-notifie" ]] || exit 1
exec 9>/run/lock/notifie-deploy.lock
flock -n 9 || { echo "Another deployment is running" >&2; exit 1; }

relay_dir=/home/Divyansh/relay
env_file=/home/Divyansh/tmp/.env
stage=$(mktemp -d /home/Divyansh/notifie-deploy.XXXXXXXX)
trap 'rm -rf -- "$stage"' EXIT
ulimit -S -f 5120
cat > "$stage/release.tar"
ulimit -S -f unlimited
[[ $(stat -c %s "$stage/release.tar") -le 5242880 ]] || { echo "Archive too large" >&2; exit 1; }

files=(Dockerfile go.mod go.sum main.go dispatch.go ratelimit.go topics.go schema.sql)
for file in "${files[@]}"; do
    [[ $(tar -tf "$stage/release.tar" | grep -Fxc "$file") -eq 1 ]] || { echo "Invalid archive" >&2; exit 1; }
    tar -xOf "$stage/release.tar" "$file" > "$stage/$file"
    [[ -s "$stage/$file" ]] || { echo "Empty release file" >&2; exit 1; }
done
[[ $(tar -tf "$stage/release.tar" | wc -l) -eq ${#files[@]} ]] || { echo "Unexpected files" >&2; exit 1; }
cmp -s "$stage/schema.sql" "$relay_dir/schema.sql" || {
    echo "Schema changed. Apply and verify the migration separately before deployment." >&2
    exit 1
}

old_image=$(docker inspect relay-relay-1 --format '{{.Image}}')
docker build -t notifie-cd-candidate "$stage"
docker tag "$old_image" notifie-cd-rollback
docker tag notifie-cd-candidate relay-relay:latest
cd "$relay_dir"
if ! docker compose --env-file "$env_file" up -d --no-deps --no-build relay; then
    docker tag notifie-cd-rollback relay-relay:latest
    docker compose --env-file "$env_file" up -d --no-deps --no-build relay
    exit 1
fi
for attempt in {1..30}; do
    if curl -fsS --max-time 3 http://127.0.0.1:18080/health > /dev/null; then
        echo "NotiFie relay healthy"
        exit 0
    fi
    sleep 2
done
echo "Health check failed. Restoring previous relay image." >&2
docker tag notifie-cd-rollback relay-relay:latest
docker compose --env-file "$env_file" up -d --no-deps --no-build relay
exit 1
