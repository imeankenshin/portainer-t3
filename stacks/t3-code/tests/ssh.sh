#!/usr/bin/env bash
set -euo pipefail

image="${1:?usage: ssh.sh IMAGE_REF}"
tmp=$(mktemp -d)
name="t3-ssh-$$"
volume="$name-host"
cleanup() {
    if [ "$?" -ne 0 ]; then docker logs "$name" || :; fi
    docker rm -fv "$name" >/dev/null 2>&1 || :
    docker volume rm "$volume" >/dev/null 2>&1 || :
    rm -rf "$tmp"
}
trap cleanup EXIT

for key in first second other; do
    ssh-keygen -q -t ed25519 -N '' -f "$tmp/$key"
done

# Test from the app process so a slow startup cannot look like disabled SSH.
# shellcheck disable=SC2016 # Run ss inside the container.
no_listener='test -z "$(ss -H -ltn "sport = :22")"'
docker run --rm "$image" bash -ec "$no_listener"
docker run --rm -e SSHD_ENABLED=1 "$image" bash -ec "$no_listener" 2>"$tmp/log"
grep -q SSH_AUTHORIZED_KEYS "$tmp/log"

start() {
    local keys=$1
    shift
    docker run -d --name "$name" -p 127.0.0.1::22 \
        -e GIT_USER_NAME="SSH Test" -e GIT_USER_EMAIL=ssh@example.invalid \
        -e SSHD_ENABLED=1 -e SSH_AUTHORIZED_KEYS="$keys" "$@" \
        "$image" bash -c 'trap "exit 0" TERM; touch /tmp/ready; while :; do sleep 1; done' >/dev/null
    for _ in {1..60}; do
        if docker exec "$name" test -f /tmp/ready; then
            port=$(docker port "$name" 22/tcp)
            port=${port##*:}
            return
        fi
        sleep 1
    done
    exit 1
}

ssh_command() {
    local key=$1 account=$2 command=$3
    shift 3
    ssh -F /dev/null -p "$port" -i "$tmp/$key" -o BatchMode=yes -o IdentitiesOnly=yes \
        -o IdentityAgent=none -o ConnectTimeout=5 -o HostKeyAlias="$name" \
        -o UserKnownHostsFile="$tmp/known" -o StrictHostKeyChecking=accept-new \
        "$@" "$account@127.0.0.1" "$command"
}

login() {
    ssh_command "$1" "$2" 'id -u' "${@:3}"
}

refused() {
    if login "$@" 2>"$tmp/error"; then
        echo "Unexpected successful login: $*" >&2
        exit 1
    fi
    grep -F 'Permission denied (publickey)' "$tmp/error"
}

start "$(cat "$tmp/first.pub" "$tmp/second.pub")" -v "$volume:/var/lib/t3-ssh"
[ "$(login first user)" = 1000 ]
[ "$(login second user)" = 1000 ]
ssh_command first user 'bash -le' <<'CHECK'
test "$(id -un)" = user
test "$PWD" = /home/user
test "$HOME" = /home/user
test -w /workspace
test "$XDG_CONFIG_HOME" = "$HOME/.config"
test "$XDG_STATE_HOME" = "$HOME/.local/state"
test "$CLAUDE_CONFIG_DIR" = "$HOME/.claude"
test "$DOCKER_CONFIG" = "$XDG_CONFIG_HOME/docker"
test "$GIT_CONFIG_GLOBAL" = "$XDG_CONFIG_HOME/git/config"
test "$(git config --global user.name)" = "SSH Test"
test "$(git config --global user.email)" = ssh@example.invalid
test "$(command -v codex)" = "$HOME/.local/bin/codex"
test "$(command -v claude)" = "$HOME/.local/bin/claude"
docker --version
gh --version
CHECK
refused first root
refused other user
refused first user -o PreferredAuthentications=password
docker stop -t 10 "$name" >/dev/null
[ "$(docker wait "$name")" = 0 ]
docker rm -v "$name" >/dev/null

# Same alias and known_hosts prove the original key still works on a new port.
start "$(cat "$tmp/second.pub")" -v "$volume:/var/lib/t3-ssh" --privileged -e DOCKERD_ENABLED=1
[ "$(login second user)" = 1000 ]
ssh_command second user 'docker info --format "{{.ServerVersion}}"'
refused first user
docker exec "$name" pkill -TERM -x sshd
for _ in {1..30}; do
    [ "$(docker inspect -f '{{.State.Running}}' "$name")" = false ] && break
    sleep 1
done
[ "$(docker inspect -f '{{.State.Running}}' "$name")" = false ]
[ "$(docker wait "$name")" = 1 ]
docker logs "$name" 2>&1 | grep 'sshd exited unexpectedly'
docker rm -v "$name" >/dev/null

start "$(cat "$tmp/first.pub")"
if login first user 2>"$tmp/error"; then exit 1; fi
grep 'REMOTE HOST IDENTIFICATION HAS CHANGED' "$tmp/error"
