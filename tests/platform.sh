#!/usr/bin/env bash
# Safe command-sequence regressions; no real services, firewall or Docker changes.
# shellcheck disable=SC2034
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export VPSMENU_SOURCE_ONLY=1 NO_COLOR=1 VPSMENU_LOG_FILE="$TMP/log"
export VPSMENU_CONF_FILE="$TMP/conf" VPSMENU_STATE_DIR="$TMP/state"
# shellcheck source=/dev/null
source ./vpsmenu.sh
fail() { echo "FAIL: $*" >&2; exit 1; }
calls="$TMP/calls"
ssh_service_name() { echo ssh; }
active_socket=""; active_service=1; fail_reload=0
systemctl() {
  case $1 in
    is-active) [[ $* == "is-active --quiet $active_socket" && -n $active_socket ]] ;;
    daemon-reload) echo "$*" >>"$calls"; (( ! fail_reload )) ;;
    *) echo "$*" >>"$calls" ;;
  esac
}
service_active() { [[ $1 == ssh && $active_service == 1 || $1 == "$active_socket" && -n $active_socket ]]; }
: >"$calls"
ssh_apply_restart || fail "service mode"
[[ $(cat "$calls") == $'daemon-reload\nrestart ssh' ]] || fail "service order"
active_socket=ssh.socket; active_service=0
: >"$calls"
ssh_apply_restart || fail "socket-only mode"
[[ $(cat "$calls") == $'daemon-reload\nrestart ssh.socket' ]] || fail "socket-only order"
active_socket=sshd.socket; active_service=1
: >"$calls"
ssh_apply_restart || fail "socket alias mode"
[[ $(cat "$calls") == $'daemon-reload\nrestart sshd.socket\nrestart ssh' ]] || fail "socket alias order"
fail_reload=1
: >"$calls"
if ssh_apply_restart; then fail "failed reload accepted"; fi
[[ $(cat "$calls") == daemon-reload ]] || fail "restart after failed reload"
# Authentication-only changes preserve socket activation without rebinding.
: >"$calls"
active_socket=ssh.socket; active_service=0
ssh_apply_auth || fail "auth socket-only"
[[ ! -s $calls ]] || fail "auth socket-only restarted a unit"
active_service=1
ssh_apply_auth || fail "auth active service"
[[ $(cat "$calls") == 'restart ssh' ]] || fail "auth restart order"
: >"$calls"
active_socket=""
ssh_apply_auth || fail "auth service-only"
[[ $(cat "$calls") == 'restart ssh' ]] || fail "auth service-only restart"
# systemd Listen property parsing: IPv4, IPv6, wildcard and malformed data.
[[ $(ssh_socket_parse_ports '0.0.0.0:2222 (Stream) [::]:22 (Stream) *:2222 (Stream)') == '22 2222' ]] || fail "socket ports"
if ssh_socket_parse_ports '/run/ssh.sock (Stream)' >/dev/null; then fail "non-TCP socket accepted"; fi
if ssh_socket_parse_ports '*:99999 (Stream)' >/dev/null; then fail "invalid socket port accepted"; fi
(
  detect_ssh_ports() { echo 22; }
  ssh_socket_ports() { echo 2222; }
  [[ $(ssh_access_ports) == '22 2222' ]] || fail "firewall socket union"
  if ssh_port_change_preflight 22; then fail "socket conflict accepted"; fi
  ssh_socket_ports() { echo 22; }
  ssh_port_change_preflight 22 || fail "matching socket"
  ssh_socket_ports() { return 2; }
  if ssh_access_ports; then fail "unknown socket accepted"; fi
  if ssh_port_change_preflight 22; then fail "unknown socket mutation accepted"; fi
  ssh_socket_ports() { return 1; }
  [[ $(ssh_access_ports) == 22 ]] || fail "service-only ports"
  ssh_port_change_preflight 22 || fail "service-only mutation"
) || fail "socket access fixtures"
# No package removal is attempted if the simulation fails or selects OpenSSH.
(
  apt_run() { echo ran >>"$TMP/apt-ran"; }
  apt-get() { printf 'Remv openssh-server-gssapi [1]\n'; }
  if apt_autoremove_safe; then fail "SSH package removal accepted"; fi
  apt-get() { printf 'Purg openssh-server:amd64 [1]\n'; }
  if apt_autoremove_safe; then fail "SSH package purge accepted"; fi
  apt-get() { return 1; }
  if apt_autoremove_safe; then fail "failed APT simulation accepted"; fi
  [[ ! -e $TMP/apt-ran ]] || fail "unsafe APT removal executed"
  apt-get() { printf 'Remv libunused [1]\n'; }
  apt_autoremove_safe || fail "safe autoremove rejected"
  [[ $(cat "$TMP/apt-ran") == ran ]] || fail "safe autoremove not invoked"
) || fail "APT removal guard"
# Declining nftables interaction must leave ordering and enable untouched.
header() { :; }; pause() { :; }; is_pkg_installed() { return 0; }
nft() { return 0; }; ufw_is_active() { return 0; }
service_active() { [[ $1 == docker ]]; }
nft_install_ordering() { fail "ordering changed on cancellation"; }
confirm() { return 1; }
if mod_nft_setup >/dev/null; then fail "cancelled nft setup accepted"; fi
# An already-installed engine without Compose must not pass a profile Docker step.
cmd_exists() { return 0; }
docker() { [[ $* != "compose version" ]]; }
if docker_install_apply >/dev/null; then fail "missing Compose accepted"; fi
docker() { return 0; }
docker_install_apply >/dev/null || fail "working Docker/Compose refused"
# Manual Remnanode start/stop use isolated files and stubbed compose.
(
  # readonly constants are sourced from the production script; redefine only
  # the operations' input in an isolated Bash process using extracted functions.
  export TEST_TMP="$TMP"
  declare -f remna_start_apply remna_stop_apply | bash -c '
    set -uo pipefail
    source /dev/stdin
    REMNA_STOP_FLAG="$TEST_TMP/stopped"
    warn() { :; }
    rcompose() { [[ ${FAIL_COMPOSE:-0} == 0 ]]; }
    FAIL_COMPOSE=1
    if remna_stop_apply; then exit 1; fi
    [[ -f $REMNA_STOP_FLAG ]] || exit 1
    if remna_start_apply; then exit 1; fi
    [[ -f $REMNA_STOP_FLAG ]] || exit 1
    FAIL_COMPOSE=0
    remna_start_apply && [[ ! -e $REMNA_STOP_FLAG ]]
  '
) || fail "manual stop flag lifecycle"
# Restore marker survives partial live copy, and clears after successful recovery.
(
  target="$TMP/live"; marker="$TMP/restore-pending"
  mkdir -p "$target"
  remna_stage_archive() { mkdir -p "$2/opt/remnanode"; echo compose >"$2/opt/remnanode/docker-compose.yml"; }
  remna_restore_backup() { BACKUP_RESULT="$TMP/pre-restore.tar.gz"; }
  docker() { return 0; }
  cp() { return 1; }
  if remna_restore_apply dummy "$target" "$marker"; then fail "partial restore accepted"; fi
  [[ -f $marker && $(cat "$marker") == "$TMP/pre-restore.tar.gz" ]] || fail "restore marker missing"
  unset -f cp
  remna_restore_apply dummy "$target" "$marker" || fail "recovery restore"
  [[ ! -e $marker && -s $target/docker-compose.yml ]] || fail "restore marker not cleared"
) || fail "restore fixtures"
(
  export TEST_TMP="$TMP"
  declare -f remna_start_apply remna_restart_apply remna_update_apply | bash -c '
    set -uo pipefail
    source /dev/stdin
    REMNA_STOP_FLAG="$TEST_TMP/blocked"
    touch "$REMNA_STOP_FLAG.restore-pending"
    warn() { :; }
    rcompose() { echo called >>"$TEST_TMP/blocked.calls"; }
    for f in remna_start_apply remna_restart_apply remna_update_apply; do
      if "$f"; then exit 1; fi
    done
    [[ ! -e $TEST_TMP/blocked.calls ]]
  '
) || fail "restore start guard"
echo "Platform integration sequence tests: OK"
