#!/usr/bin/env bash
# OS metadata and distro-specific read-only helpers; never modify host services.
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
fixture() {
  printf 'ID=%s\nVERSION_ID="%s"\nPRETTY_NAME="%s"\nVERSION_CODENAME=%s\n' "$1" "$2" "$3" "$4" >"$TMP/os-release"
  os_read "$TMP/os-release" || fail "read"
  [[ $OS_ID == "$1" && $OS_VERSION == "$2" && $OS_PRETTY == "$3" && $OS_CODENAME == "$4" ]] || fail "metadata"
}
for version in 22.04 24.04; do
  fixture ubuntu "$version" "Ubuntu $version LTS" test
  os_target "$OS_ID" "$OS_VERSION" || fail "Ubuntu established"
done
for version in 26.04 26.10; do
  fixture ubuntu "$version" "Ubuntu $version" test
  os_target "$OS_ID" "$OS_VERSION"; [[ $? == 1 ]] || fail "Ubuntu candidate $version"
done
for version in 12 13; do
  fixture debian "$version" "Debian GNU/Linux $version" test
  os_target "$OS_ID" "$OS_VERSION"; [[ $? == 1 ]] || fail "Debian candidate"
  [[ $(os_apt_endpoint) == 'Debian apt|https://deb.debian.org/debian/' ]] || fail "Debian mirror"
done
fixture fedora 43 "Fedora" test
os_target "$OS_ID" "$OS_VERSION"; [[ $? == 2 ]] || fail "unsupported OS"
if os_apt_endpoint; then fail "unsupported endpoint"; fi
fixture ubuntu 24.04 "Ubuntu 24.04 LTS" noble
[[ $(os_apt_endpoint) == 'Ubuntu apt|https://archive.ubuntu.com/ubuntu/' ]] || fail "Ubuntu mirror"
printf 'ID=debian\nPRETTY_NAME="$(touch %s)"\n' "$TMP/executed" >"$TMP/os-release"
os_read "$TMP/os-release"
[[ ! -e $TMP/executed ]] || fail "os-release executed"
stats="$(apt_security_stats <<'EOF'
Inst openssl [1] (2 Ubuntu:24.04/noble-security [amd64])
Inst curl [1] (2 Debian-Security:13/stable-security [amd64])
Inst bash [1] (2 Debian:13/stable [amd64])
EOF
)"
[[ $stats == '3 2' ]] || fail "APT security stats: $stats"
[[ $(apt_security_stats </dev/null) == '0 0' ]] || fail "empty simulation"
# Reboot marker is positive evidence, but its absence is not sufficient on Debian.
touch "$TMP/reboot"
reboot_state "$TMP/reboot" debian || fail "reboot marker"
rm -f "$TMP/reboot"
reboot_state "$TMP/reboot" debian; [[ $? == 2 ]] || fail "Debian reboot unknown"
reboot_state "$TMP/reboot" ubuntu; [[ $? == 1 ]] || fail "Ubuntu marker absent"
# Simulate minimal image without sudo; installation is mocked, never runs apt.
(
  installed=0
  cmd_exists() { [[ $1 != sudo || $installed == 1 ]]; }
  getent() { [[ $* == "group sudo" && $installed == 1 ]]; }
  apt_install() { [[ $* == sudo ]] || return 1; installed=1; }
  ensure_sudo || fail "sudo bootstrap"
  [[ $installed == 1 ]] || fail "sudo not installed"
) || fail "sudo fixture"
(
  cmd_exists() { [[ $1 != sudo ]]; }
  apt_install() { return 1; }
  if ensure_sudo; then fail "failed sudo install accepted"; fi
) || fail "sudo failure fixture"
(
  cmd_exists() { [[ $1 != ip && $1 != flock ]]; }
  [[ $(host_missing_commands) == $'flock\nip' ]] || fail "missing tool detection"
) || fail "preflight fixture"
os_read /etc/os-release || fail "host os-release"
echo "OS tests: OK (host $OS_ID $OS_VERSION)"
