#!/usr/bin/env bash
# Regression tests: system mutations use temporary files or stubs.
# shellcheck disable=SC2034
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export VPSMENU_SOURCE_ONLY=1 NO_COLOR=1
export VPSMENU_LOG_FILE="$TMP/log" VPSMENU_CONF_FILE="$TMP/conf" VPSMENU_BACKUP_DIR="$TMP/backups"
export VPSMENU_STATE_DIR="$TMP/state" VPSMENU_PROFILE_DIR="$TMP/profiles"
# shellcheck source=/dev/null
source ./vpsmenu.sh
fail() { echo "FAIL: $*" >&2; exit 1; }
file="$TMP/swap"; fstab="$TMP/fstab"; sysctl_file="$TMP/swappiness"
printf '%s none swap sw 0 0\n' "$file" >"$fstab"
touch "$file" "$sysctl_file"
MOCK_SWAP_ACTIVE="$file"; failoff=1
swapon() { printf '%s\n' "$MOCK_SWAP_ACTIVE"; }
swapoff() { (( failoff )) && return 1; MOCK_SWAP_ACTIVE=""; }
if swap_remove_apply "$file" "$fstab" "$sysctl_file"; then fail "swapoff failure accepted"; fi
[[ -e $file && -e $sysctl_file ]] && grep -Fq "$file" "$fstab" || fail "swap files modified after failed swapoff"
failoff=0
swap_reload_units() { return 0; }
swap_remove_apply "$file" "$fstab" "$sysctl_file" || fail "swap removal"
[[ ! -e $file && ! -e $sysctl_file && ! -s $fstab ]] || fail "swap removal incomplete"
# Persistent settings: isolated paths, no real swapon/sysctl.
(
  f="$TMP/persist.fstab"; sf="$TMP/persist.sysctl"; file="$TMP/persist.swap"
  printf '# fixture\n' >"$f"
  backup_prepare() { return 1; }
  if swap_persist_apply "$file" "$f" "$sf" 10; then fail "fstab backup failure accepted"; fi
  [[ $(cat "$f") == "# fixture" && ! -e $sf ]] || fail "fstab changed after backup failure"
  backup_prepare() { mkdir -p "$BACKUP_DIR"; }
  swap_reload_units() { return 0; }
  sysctl() { if [[ $1 == -n ]]; then echo 60; else return 1; fi; }
  if swap_persist_apply "$file" "$f" "$sf" 10; then fail "sysctl failure accepted"; fi
  grep -Fq "$file none swap sw 0 0" "$f" || fail "persistent swap entry"
  sysctl() { if [[ $1 == -n ]]; then echo 10; else return 0; fi; }
  swap_persist_apply "$file" "$f" "$sf" 10 || fail "persistent swap settings"
  [[ $(grep -Fc "$file none swap sw 0 0" "$f") == 1 ]] || fail "duplicate swap entry"
  if swap_persist_apply "$file" "$f" "$TMP/nonexistent/file" 10; then fail "sysctl write failure accepted"; fi
) || fail "swap persistence fixture"
# Existing swap, global tuning, and fast allocation rejected by kernel.
(
  f="$TMP/active.swap"; fs="$TMP/active.fstab"; sf="$TMP/active.sysctl"
  printf '%s none swap sw 0 0\n' "$f" >"$fs"
  touch "$f"
  swap_active_names() { printf '%s\n' "$f"; }
  swap_persist_apply() { [[ $* == "$f $fs $sf 10" ]]; }
  swap_create_apply 1G 10 "$f" "$fs" "$sf" || fail "repair active swap"
  swap_active_names() { echo /dev/zram0; }
  swap_persist_apply() { fail "external swap was modified"; }
  swap_create_apply 1G 10 "$f" "$fs" "$sf" || fail "external swap"
) || fail "existing swap fixtures"
(
  f="$TMP/alloc.swap"; count="$TMP/alloc.count"; active_path="$TMP/alloc.active"
  : >"$f"; : >"$count"; : >"$active_path"
  swap_active_names() { cat "$active_path"; }
  fallocate() { echo fast >>"$count"; }
  mkswap() { return 0; }
  swapon() { if grep -q slow "$count"; then echo "$f" >"$active_path"; else return 1; fi; }
  dd() { echo slow >>"$count"; }
  swap_allocate "$f" 16 || fail "dd fallback after rejected swapon"
  [[ $(cat "$count") == $'fast\nslow' ]] || fail "allocation order"
) || fail "allocation fixtures"
(
  f="$TMP/tune.conf"
  echo previous >"$f"
  sysctl() { if [[ $1 == -n ]]; then echo 60; elif [[ $1 == -w ]]; then return 0; else return 1; fi; }
  if swap_tune_apply "$f" 10; then fail "failed sysctl accepted"; fi
  [[ $(cat "$f") == previous ]] || fail "sysctl config not restored"
  swap_swappiness_valid 200 || fail "200 invalid"
  if swap_swappiness_valid 201; then fail "201 accepted"; fi
  printf '/swapfile none swap sw,noauto 0 0\n' >"$TMP/conflict.fstab"
  rc=0; swap_fstab_state /swapfile "$TMP/conflict.fstab" || rc=$?
  [[ $rc == 2 ]] || fail "noauto entry accepted"
) || fail "swap tuning fixtures"
# Existing inactive swap is reused only after verification, never formatted.
(
  existing="$TMP/inactive.swap"; existing_fstab="$TMP/inactive.fstab"; existing_sf="$TMP/inactive.sysctl"
  touch "$existing"; : >"$existing_fstab"
  state_path="$TMP/inactive.state"; : >"$state_path"
  swap_active_names() { cat "$state_path"; }
  swap_existing_valid() { [[ $1 == "$existing" ]]; }
  swapon() { printf '%s\n' "$1" >"$state_path"; }
  mkswap() { fail "existing swap formatted"; }
  swap_persist_apply() { [[ $* == "$existing $existing_fstab $existing_sf 10" ]]; }
  swap_activate_existing "$existing" "$existing_fstab" "$existing_sf" 10 || fail "reactivate existing swap"
  swap_existing_valid() { return 1; }
  if swap_activate_existing "$existing" "$existing_fstab" "$existing_sf" 10; then fail "unverified file accepted"; fi
) || fail "inactive swap fixtures"
# BBR must confirm both parameters, not only the algorithm.
(
  config="$TMP/bbr.conf"
  echo previous >"$config"
  modprobe() { return 0; }
  sysctl() {
    case "$*" in
      '-n net.ipv4.tcp_congestion_control') echo bbr ;;
      '-n net.core.default_qdisc') echo pfifo_fast ;;
      '-n net.ipv4.tcp_available_congestion_control') echo 'cubic bbr' ;;
      *) return 0 ;;
    esac
  }
  if bbr_apply "$config"; then fail "wrong qdisc accepted"; fi
  [[ $(cat "$config") == previous ]] || fail "BBR previous file lost"
  sysctl() {
    case "$*" in
      '-n net.ipv4.tcp_congestion_control') echo bbr ;;
      '-n net.core.default_qdisc') echo fq ;;
      '-n net.ipv4.tcp_available_congestion_control') echo 'cubic bbr' ;;
      *) return 0 ;;
    esac
  }
  bbr_apply "$config" || fail "BBR and fq not accepted"
  grep -q 'net.core.default_qdisc = fq' "$config" || fail "BBR not persisted"
) || fail "BBR fixtures"
(
  header() { :; }; pause() { :; }; installed=0
  cmd_exists() { [[ $1 == btop && $installed == 1 ]]; }
  apt_install() { [[ $* == btop ]] || return 1; installed=1; }
  confirm() { return 1; }
  mod_btop || fail "btop cancellation"
  [[ $installed == 0 ]] || fail "btop installed without consent"
  confirm() { [[ $1 == 'Установить btop из репозитория ОС?' ]]; }
  btop() { [[ $* == --version ]] && echo 'btop test'; }
  mod_btop || fail "btop installation"
  [[ $installed == 1 ]] || fail "btop not installed"
) || fail "btop fixtures"
calls="$TMP/docker.calls"; faildocker=0
docker() { printf '%s\n' "$*" >>"$calls"; (( ! faildocker )); }
docker_cleanup_apply safe || fail "safe Docker cleanup"
[[ $(cat "$calls") == $'image prune -f\nbuilder prune -f' ]] || fail "unexpected Docker command"
: >"$calls"; faildocker=1
if docker_cleanup_apply safe; then fail "Docker failure ignored"; fi
[[ $(cat "$calls") == "image prune -f" ]] || fail "cleanup continued after failure"
tar() { printf '%s\n' "${LISTING:-opt/remnanode/docker-compose.yml}"; return "${TAR_RC:-0}"; }
remna_archive_paths_ok dummy || fail "valid archive path"
LISTING=opt/remnanode-other/file
if remna_archive_paths_ok dummy; then fail "invalid sibling accepted"; fi
LISTING=opt/remnanode/../other
if remna_archive_paths_ok dummy; then fail "parent path accepted"; fi
LISTING=opt/remnanode/file; TAR_RC=2
if remna_archive_paths_ok dummy; then fail "tar failure accepted"; fi
backup_create() { return 1; }
if remna_restore_backup "$TMP"; then fail "backup failure accepted"; fi
header() { :; }
pause() { :; }
confirm() { return 0; }
reboot_prompt() { :; }
profile_plan() { PLAN_IDS=(user root keys bbr); PLAN_TITLES=(user root keys bbr); }
profile_step() { STEP_PAUSED=0; printf '%s\n' "$1" >>"$TMP/steps"; [[ $1 != user ]]; }
if profile_apply >"$TMP/profile.out"; then fail "partial profile reported success"; fi
[[ $(cat "$TMP/steps") == $'user\nbbr' ]] || fail "dependent SSH steps ran after user failure"
grep -Eq '^  Ошибки[[:space:]]+1[[:space:]]*$' "$TMP/profile.out" || fail "profile error count"
cmd_exists() { return 0; }
timeout() { return 124; }
service_active() { return 1; }
dash_security_refresh
[[ -z $DASH_UPD_ALL && -z $DASH_SSH_FAILED ]] || fail "unavailable data reported as zero"
# The real SSH discovery must not fall back to port 22 on errors.
install() { return 0; }
sshd() { return 1; }
if detect_ssh_ports >/dev/null; then fail "failed SSH discovery accepted"; fi
sshd() { printf 'port 2222\nport 22\n'; }
[[ $(detect_ssh_ports) == "22 2222" ]] || fail "SSH port discovery"
ufw() { fail "UFW invoked before input validation"; }
if ufw_apply "" ""; then fail "empty SSH ports accepted"; fi
if ufw_apply "22" "99999"; then fail "invalid extra port accepted"; fi
# Failed sources must not masquerade as a healthy audit.
if audit_apt_security_count >/dev/null; then fail "APT failure accepted"; fi
service_active() { return 0; }
audit_reset
audit_check_docker
[[ ${AUD_STATUS[0]} == skip ]] || fail "failed Docker port query reported healthy"
audit_reset
audit_check_docker_deep
[[ ${AUD_STATUS[0]} == skip ]] || fail "failed Docker inspect reported healthy"
conf_set WATCHDOG_INTERVAL invalid
conf_set WATCHDOG_MAX_ATTEMPTS 999
[[ $(wd_interval) == 1 && $(wd_max_attempts) == 3 ]] || fail "watchdog invalid config"
# Config values are literal, not sed replacement strings.
conf_set TEST_LITERAL 'a&b|c\d=1' || fail "literal config write"
[[ $(conf_get TEST_LITERAL) == 'a&b|c\d=1' ]] || fail "literal config value changed"
if conf_set TEST_LITERAL $'bad\nvalue'; then fail "multiline config accepted"; fi
kv_set "$TMP/kv" test first || fail "kv set"
kv_set "$TMP/kv" test second || fail "kv replace"
[[ $(kv_get "$TMP/kv" test) == second ]] || fail "kv value"
kv_del "$TMP/kv" test || fail "kv delete"
[[ -z $(kv_get "$TMP/kv" test) ]] || fail "kv delete value"
# Shared lock excludes a simultaneous manual operation, without touching real services.
( flock -x 9 || exit 1
  if flock -n "$TMP/manual.lock" true; then exit 1; fi
) 9>"$TMP/manual.lock" || fail "flock exclusivity"
# Snapshot consumers must not invoke sshd again.
sshd() { return 1; }
[[ $(sshd_effective permitrootlogin $'permitrootlogin no\nport 2222') == no ]] || fail "SSH snapshot field"
[[ $(detect_ssh_ports $'port 2222\nport 22') == "22 2222" ]] || fail "SSH snapshot ports"
# OpenSSH 10.4/10.5 emits mixed-case directive names. Preserve values.
mixed=$'Port 2222\nport 22\nPORT 2222\nPermitRootLogin no\nPasswordAuthentication no\nKbdInteractiveAuthentication no\nPubkeyAuthentication yes\nBanner /etc/SSH/Banner'
[[ $(detect_ssh_ports "$mixed") == "22 2222" ]] || fail "mixed-case SSH ports"
[[ $(sshd_effective permitrootlogin "$mixed") == no ]] || fail "mixed-case root"
[[ $(sshd_effective PasswordAuthentication "$mixed") == no ]] || fail "mixed-case password"
[[ $(sshd_effective kbdinteractiveauthentication "$mixed") == no ]] || fail "mixed-case keyboard-interactive"
[[ $(sshd_effective pubkeyauthentication "$mixed") == yes ]] || fail "mixed-case pubkey"
[[ $(sshd_effective banner "$mixed") == /etc/SSH/Banner ]] || fail "SSH value was lowercased"
if detect_ssh_ports $'Port 22\nPort 22bad' >/dev/null; then fail "invalid port hidden by numeric sort"; fi
if detect_ssh_ports "" >/dev/null; then fail "empty SSH snapshot accepted"; fi
sshd() { printf '%s\n' "$mixed"; }
[[ $(detect_ssh_ports) == "22 2222" ]] || fail "mixed-case live SSH ports"
[[ $(sshd_effective permitrootlogin) == no ]] || fail "mixed-case live root"
# Subsequent CPU samples must not sleep again.
DASH_CPU_SAMPLE='cpu 40 0 0 60 0 0 0 0'
dash_cpu_sample() { echo 'cpu 70 0 0 80 0 0 0 0'; }
sleep() { fail "warm CPU sample slept"; }
dash_cpu_refresh || fail "warm CPU sample"
[[ $DASH_CPU_PCT == 60 ]] || fail "warm CPU percentage"
echo "Reliability tests: OK"
