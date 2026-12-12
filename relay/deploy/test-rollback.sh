#!/bin/bash
set -euo pipefail
root=$(mktemp -d)
trap 'rm -rf -- "$root"' EXIT
mkdir -p "$root/bin" "$root/relay" "$root/staging"
export TEST_ROOT="$root"
cp relay/schema.sql "$root/relay/schema.sql"
sed -e "s|/run/lock/notifie-deploy.lock|$root/lock|" \
    -e "s|/home/Divyansh/relay|$root/relay|" \
    -e "s|/home/Divyansh/tmp/.env|$root/env|" \
    -e "s|/home/Divyansh/notifie-deploy.XXXXXXXX|$root/staging/deploy.XXXXXXXX|" \
    relay/deploy/cd-receive.sh > "$root/receiver"
cat > "$root/bin/docker" <<'EOF'
#!/bin/bash
echo "$*" >> "$TEST_ROOT/docker.log"
if [[ "$1" == inspect ]]; then echo old-image; fi
EOF
cat > "$root/bin/curl" <<'EOF'
#!/bin/bash
exit 1
EOF
cat > "$root/bin/sleep" <<'EOF'
#!/bin/bash
exit 0
EOF
chmod +x "$root/bin/"*
tar -C relay -cf "$root/release.tar" Dockerfile go.mod go.sum main.go dispatch.go ratelimit.go topics.go schema.sql
set +e
PATH="$root/bin:$PATH" SSH_ORIGINAL_COMMAND=deploy-notifie bash "$root/receiver" < "$root/release.tar" > "$root/output" 2>&1
status=$?
set -e
cat "$root/output"
[[ "$status" -ne 0 ]]
grep -Fxq 'tag notifie-cd-rollback relay-relay:latest' "$root/docker.log"
[[ $(grep -Fc 'up -d --no-deps --no-build relay' "$root/docker.log") -eq 2 ]]
echo "PASS: failed health check restores prior image and exits with failure"
