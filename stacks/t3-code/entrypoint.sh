#!/bin/bash
set -euo pipefail

T3_IMAGE_RUNTIME_DIR=/opt/t3-code/runtime/versions
T3_RUNTIME_DIR=/var/lib/t3/runtime/versions
DOCKER_SOCKET=/var/run/docker.sock

# Link runtimes bundled in the image into the persistent T3 home, where the t3
# npm launcher looks for them, so the server starts without downloading.
link_t3_runtimes() {
    for link in "$T3_RUNTIME_DIR"/*; do
        if [ -L "$link" ] && [ ! -e "$link" ]; then
            rm -f "$link"
        fi
    done

    for runtime in "$T3_IMAGE_RUNTIME_DIR"/*; do
        [ -f "$runtime/.install-complete" ] || continue
        target="$T3_RUNTIME_DIR/${runtime##*/}"
        [ -f "$target/.install-complete" ] && continue
        rm -rf "$target"
        ln -s "$runtime" "$target"
    done
}

log() {
    printf 't3-code-entrypoint: %s\n' "$*" >&2
}

# Wait until a child process has exited and return its exit status. A trapped
# signal interrupts `wait`, so keep waiting while the process still exists.
wait_for_exit() {
    local pid="$1" status=0
    while kill -0 "$pid" 2>/dev/null; do
        status=0
        wait "$pid" || status=$?
    done
    return "$status"
}

# Use the same iptables backend selection as the official docker:dind image:
# keep legacy iptables when the kernel already has legacy rules, use nftables
# otherwise, and fall back to legacy when nftables is unavailable.
select_iptables() {
    local backend=nft
    if [ -n "${DOCKER_IPTABLES_LEGACY+x}" ]; then
        [ -n "$DOCKER_IPTABLES_LEGACY" ] && backend=legacy
    else
        local tables
        for tables in /proc/net/ip_tables_names /proc/net/ip6_tables_names /proc/net/arp_tables_names; do
            if [ -r "$tables" ] && [ -n "$(cat "$tables")" ]; then
                backend=legacy
                break
            fi
        done
        if [ "$backend" = nft ] && ! iptables-nft -nL >/dev/null 2>&1 \
            && iptables-legacy -nL >/dev/null 2>&1; then
            backend=legacy
        fi
    fi
    update-alternatives --quiet --set iptables "/usr/sbin/iptables-$backend"
    update-alternatives --quiet --set ip6tables "/usr/sbin/ip6tables-$backend"
    log "using $(iptables --version)"
}

stop_daemon() {
    local name="$1" pid="$2"
    local status=0
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
        kill -TERM "$pid" 2>/dev/null || :
        wait_for_exit "$pid" || status=$?
        log "$name stopped with status $status"
    fi
}

start_dockerd() {
    # A restarted container keeps /run, so remove the PID file of a daemon that
    # was stopped uncleanly; otherwise dockerd refuses to start.
    find /run /var/run -maxdepth 1 -iname 'docker*.pid' -delete 2>/dev/null || :
    select_iptables

    # The dind wrapper from the docker:dind image enables cgroup v2 nesting and
    # shared mount propagation before it executes dockerd.
    # shellcheck disable=SC2086 # DOCKERD_ARGS is a space-separated flag list.
    /usr/local/bin/dind dockerd \
        --host="unix://$DOCKER_SOCKET" \
        --group=docker \
        ${DOCKERD_ARGS:-} &
    dockerd_pid=$!

    local deadline=$((SECONDS + ${DOCKERD_START_TIMEOUT:-60}))
    until curl --fail --silent --output /dev/null \
        --unix-socket "$DOCKER_SOCKET" http://localhost/_ping; do
        if [ -n "$stop_signal" ]; then
            stop_daemon dockerd "$dockerd_pid"
            exit 143
        fi
        if ! kill -0 "$dockerd_pid" 2>/dev/null; then
            local status=0
            wait "$dockerd_pid" || status=$?
            log "dockerd exited during startup with status $status"
            exit 1
        fi
        if [ "$SECONDS" -ge "$deadline" ]; then
            log "dockerd did not become ready within ${DOCKERD_START_TIMEOUT:-60}s"
            stop_daemon dockerd "$dockerd_pid"
            exit 1
        fi
        sleep 1
    done
    log "dockerd is ready on $DOCKER_SOCKET"
}

start_sshd() {
    local key=/var/lib/t3-ssh/ssh_host_ed25519_key
    install -d -m 0700 /var/lib/t3-ssh
    install -d -m 0755 /run/sshd
    if [ ! -f "$key" ]; then
        ssh-keygen -q -t ed25519 -N '' -f "$key"
    fi
    # sshd reads this file with the login user's privileges.
    install -m 0644 /dev/null /run/sshd/authorized_keys
    printf '%s\n' "$SSH_AUTHORIZED_KEYS" > /run/sshd/authorized_keys
    /usr/sbin/sshd -D -e &
    sshd_pid=$!
    # T3 discovers the editor target when it starts.
    local deadline=$((SECONDS + 10))
    until ss -H -ltn 'sport = :22' | grep -q .; do
        if ! kill -0 "$sshd_pid" 2>/dev/null || [ "$SECONDS" -ge "$deadline" ]; then
            log "sshd failed to start"
            stop_daemon sshd "$sshd_pid"
            stop_daemon dockerd "$dockerd_pid"
            exit 1
        fi
        sleep 0.1
    done
}

# shellcheck disable=SC2317 # Invoked by the traps in run_supervised.
forward_signal() {
    stop_signal="$1"
    if [ -n "$app_pid" ]; then
        kill -s "$1" "$app_pid" 2>/dev/null || :
    fi
}

# Stop the app before its services. Losing either daemon requires a restart.
run_supervised() {
    local -a children=()
    local sshd_pid=
    stop_signal=
    app_pid=
    dockerd_pid=
    trap 'forward_signal TERM' TERM
    trap 'forward_signal INT' INT
    trap 'forward_signal HUP' HUP

    if [ "${DOCKERD_ENABLED:-0}" = 1 ]; then
        start_dockerd
        children+=("$dockerd_pid")
    fi
    if [ "${SSHD_ENABLED:-0}" = 1 ]; then
        start_sshd
        children+=("$sshd_pid")
    fi
    if [ -n "$stop_signal" ]; then
        stop_daemon sshd "$sshd_pid"
        stop_daemon dockerd "$dockerd_pid"
        exit 143
    fi

    # A background command reads /dev/null unless stdin is redirected
    # explicitly; keep the container's stdin for interactive commands.
    gosu user "$@" <&0 &
    app_pid=$!

    local exited_pid status
    while :; do
        exited_pid=
        status=0
        wait -n -p exited_pid "$app_pid" "${children[@]}" || status=$?
        [ -n "${exited_pid:-}" ] && break
    done

    if [ "$exited_pid" != "$app_pid" ]; then
        local service=dockerd
        [ "$exited_pid" != "$sshd_pid" ] || service=sshd
        log "$service exited unexpectedly with status $status; stopping $1"
        kill -TERM "$app_pid" 2>/dev/null || :
        wait_for_exit "$app_pid" || :
        status=1
    fi
    stop_daemon sshd "$sshd_pid"
    stop_daemon dockerd "$dockerd_pid"
    exit "$status"
}

if [ "$(id -u)" -eq 0 ]; then
    install -d -m 0755 -o user -g user /home/user
    install -d -m 0700 -o user -g user \
        /var/lib/t3 \
        /home/user/.config \
        /home/user/.config/docker \
        /home/user/.config/git \
        /home/user/.npm \
        /home/user/.codex \
        /home/user/.claude \
        /home/user/.local \
        /home/user/.local/share \
        /home/user/.local/share/opencode \
        /home/user/.local/state \
        /home/user/.ssh
    install -d -m 0755 -o user -g user /workspace
    install -d -m 0700 -o user -g user \
        /var/lib/t3/runtime \
        "$T3_RUNTIME_DIR"
    link_t3_runtimes

    # Repair existing home files and mounted state before dropping privileges.
    # The T3 state volume can hold root-owned files from releases that ran T3
    # as root, such as tools/cloudflared, which then block relay client updates.
    # Do not follow symlinks, such as the runtime links into /opt/t3-code.
    find /home/user /var/lib/t3 \( ! -user user -o ! -group user \) \
        -exec chown -h user:user {} +

    if [ -n "${GIT_USER_NAME:-}" ] \
        && ! gosu user git config --global --get user.name >/dev/null 2>&1; then
        gosu user git config --global user.name "$GIT_USER_NAME"
    fi

    if [ -n "${GIT_USER_EMAIL:-}" ] \
        && ! gosu user git config --global --get user.email >/dev/null 2>&1; then
        gosu user git config --global user.email "$GIT_USER_EMAIL"
    fi

    if [ "${SSHD_ENABLED:-0}" = 1 ] && [[ ! ${SSH_AUTHORIZED_KEYS:-} =~ [^[:space:]] ]]; then
        log "SSH_AUTHORIZED_KEYS is empty; sshd is not started"
        SSHD_ENABLED=0
    fi
    if [ "${DOCKERD_ENABLED:-0}" = 1 ] || [ "${SSHD_ENABLED:-0}" = 1 ]; then
        run_supervised "$@"
    fi

    exec gosu user "$@"
fi

if [ "${DOCKERD_ENABLED:-0}" = 1 ]; then
    log "DOCKERD_ENABLED requires starting the container as root; dockerd is not started"
fi

mkdir -p "$T3_RUNTIME_DIR"
link_t3_runtimes
exec "$@"
