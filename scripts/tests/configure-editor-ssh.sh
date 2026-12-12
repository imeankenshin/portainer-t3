#!/usr/bin/env bash
set -euo pipefail

setup="$(cd "$(dirname "$0")/.." && pwd)/configure-editor-ssh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home with spaces" SKIP_SSH_TESTS=1
config="$HOME/.ssh/config"
managed="$HOME/.ssh/config.d/t3-editors.conf"
key="$HOME/.ssh/t3-editor-ed25519"
mkdir -p "$HOME/.ssh"
printf 'ServerAliveInterval 30\nHost existing\n    User someone\n' > "$config"
cp "$config" "$tmp/original"

check_host() {
  ssh -T -G -F "$config" "$1" > "$tmp/resolved"
  for setting in "hostname 127.0.0.1" "port $2" "user user" "proxyjump $3" \
    "identityfile $key" "identitiesonly yes" "hostkeyalias t3-$4" "serveraliveinterval 30"; do
    grep -Fx "$setting" "$tmp/resolved"
  done
}

"$setup" > "$tmp/output"
grep -F "$(ssh-keygen -y -f "$key")" "$tmp/output"
check_host business.local 2223 umbrel@umbrel business
check_host personal.local 2224 umbrel@umbrel personal
tail -n +2 "$config" | cmp - "$tmp/original"
ssh -T -G -F "$config" existing | grep -Fx 'user someone'
cp "$config" "$managed" "$key" "$tmp/"
"$setup" >/dev/null
for file in "$config" "$managed" "$key"; do
  cmp "$file" "$tmp/${file##*/}"
done

PORTAINER_SSH_TARGET=dev@jump BUSINESS_SSH_HOST=work.local PERSONAL_SSH_HOST=home.local \
  BUSINESS_SSH_PORT=3323 PERSONAL_SSH_PORT=3324 "$setup" >/dev/null
check_host work.local 3323 dev@jump business
check_host home.local 3324 dev@jump personal

# One unreachable stack must not prevent testing the other.
mkdir "$tmp/bin"
cat > "$tmp/bin/ssh" <<'STUB'
#!/bin/bash
case " $* " in
  *" business.local "*) echo "Connection refused" >&2; exit 255 ;;
  *" personal.local "*) exit 0 ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$tmp/bin/ssh"
HOME="$tmp/fresh" PATH="$tmp/bin:$PATH" SKIP_SSH_TESTS=0 "$setup" > "$tmp/report" 2>&1
grep -F 'business.local: connection failed: Connection refused' "$tmp/report"
grep -F 'personal.local: connected' "$tmp/report"
