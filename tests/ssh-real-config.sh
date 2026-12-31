#!/usr/bin/env bash
# Real package configuration output; no SSH listener, service or firewall changes.
# shellcheck disable=SC2034
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export VPSMENU_SOURCE_ONLY=1 NO_COLOR=1 VPSMENU_LOG_FILE="$TMP/log"
export VPSMENU_CONF_FILE="$TMP/conf" VPSMENU_STATE_DIR="$TMP/state"
# shellcheck source=/dev/null
source ./vpsmenu.sh
ssh-keygen -q -t ed25519 -N "" -f "$TMP/hostkey"
cat >"$TMP/sshd_config" <<EOF
HostKey $TMP/hostkey
Port 2222
Port 2200
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
Banner none
EOF
install -d -m 0755 /run/sshd
sshd() { command sshd -f "$TMP/sshd_config" "$@"; }
sshd -t
snapshot="$(sshd_snapshot)"
[[ $(detect_ssh_ports "$snapshot") == "2200 2222" ]]
[[ $(sshd_effective permitrootlogin "$snapshot") == no ]]
[[ $(sshd_effective passwordauthentication "$snapshot") == no ]]
[[ $(sshd_effective kbdinteractiveauthentication "$snapshot") == no ]]
[[ $(sshd_effective pubkeyauthentication "$snapshot") == yes ]]
printf 'Real OpenSSH configuration parser: OK\n'
