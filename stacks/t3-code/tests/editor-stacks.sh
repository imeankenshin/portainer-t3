#!/usr/bin/env bash
set -euo pipefail

export T3_CODE_IMAGE="${1:?usage: editor-stacks.sh IMAGE_REF}"
export CPU_LIMIT=1
stack=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
prefix="editor-test-$$"

# Use isolated projects and Docker-assigned subnets. Keep production mounts,
# published ports, command, health probe and the built-in Docker Engine.
cat > "$tmp/override.yml" <<'YAML'
networks:
  default:
    ipam:
      config: !reset []
services:
  t3-code:
    healthcheck:
      interval: 2s
YAML

compose() {
    local account=$1
    shift
    docker compose -p "$prefix-$account" --env-file "$stack/$account.env.example" \
        -f "$stack/compose.yml" -f "$tmp/override.yml" "$@"
}

cleanup() {
    local status=$?
    for account in work personal; do
        if [ "$status" != 0 ]; then compose "$account" ps -a || :; fi
        compose "$account" down -v >/dev/null 2>&1 || :
    done
    rm -rf "$tmp"
}
trap cleanup EXIT

export SSHD_ENABLED=0 SSH_HOST_PORT='' SSH_AUTHORIZED_KEYS=''
for account in work personal; do
    compose "$account" up -d --wait --wait-timeout 90
    listeners=$(compose "$account" exec -T t3-code ss -H -ltn "sport = :22")
    test -z "$listeners"
done

ssh-keygen -q -t ed25519 -N '' -f "$tmp/editor"
ssh-keygen -q -t ed25519 -N '' -f "$tmp/second"
SSH_AUTHORIZED_KEYS=$(cat "$tmp/editor.pub" "$tmp/second.pub")
export SSHD_ENABLED=1
unset SSH_HOST_PORT

remote() {
    ssh -F /dev/null -o BatchMode=yes -o IdentitiesOnly=yes -o IdentityAgent=none \
        -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$tmp/known" \
        -i "$tmp/$1" -p "$port" user@127.0.0.1 bash -e
}

for account in work personal; do
    if [ "$account" = work ]; then port=2223; host=business; else port=2224; host=personal; fi
    compose "$account" up -d --wait --wait-timeout 90
    test "$(compose "$account" port t3-code 22)" = "127.0.0.1:$port"
    remote editor <<'WRITE'
for dir in ~/.vscode-server ~/.zed_server /workspace; do
    test ! -e "$dir/stack-marker"
    hostname > "$dir/stack-marker"
done
WRITE
    compose "$account" up -d --force-recreate --wait --wait-timeout 90
    test "$(remote second <<'READ'
for dir in ~/.vscode-server ~/.zed_server /workspace; do
    test "$(cat "$dir/stack-marker")" = "$(hostname)"
done
hostname
READ
)" = "$host"
done
test "$(awk '{print $3}' "$tmp/known" | sort -u | wc -l)" -eq 2
echo "Editor stack isolation and recreation passed"
