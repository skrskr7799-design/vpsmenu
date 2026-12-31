#!/usr/bin/env bash
# Disposable distro CI only. No host service or firewall changes.
# shellcheck disable=SC2034
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
[[ -f /.dockerenv && $EUID == 0 ]] || { echo "Requires disposable root container"; exit 1; }
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export VPSMENU_SOURCE_ONLY=1 NO_COLOR=1 VPSMENU_LOG_FILE="$TMP/log"
export VPSMENU_CONF_FILE="$TMP/conf" VPSMENU_STATE_DIR="$TMP/state"
# shellcheck source=/dev/null
source ./vpsmenu.sh
# Test actual implementations without replacing uutils or sudo-rs.
sudo --version
cp --version
mv --version
rm --version
useradd -m -G sudo -s /bin/sh vpsmenu_ci_admin
useradd -M -s /bin/sh vpsmenu_ci_guest
sudo_policy_allows vpsmenu_ci_admin
if sudo_policy_allows vpsmenu_ci_guest; then echo "Unexpected sudo policy"; exit 1; fi
mkdir "$TMP/source" "$TMP/target"
printf '%s\n' payload >"$TMP/source/file"
chmod 600 "$TMP/source/file"
ln -s file "$TMP/source/link"
cp -a "$TMP/source/." "$TMP/target/"
[[ $(cat "$TMP/target/file") == payload && $(stat -c %a "$TMP/target/file") == 600 ]]
[[ -L $TMP/target/link && $(readlink "$TMP/target/link") == file ]]
printf '%s\n' next >"$TMP/new"
chmod --reference="$TMP/target/file" "$TMP/new"
mv -fT "$TMP/new" "$TMP/target/file"
[[ $(cat "$TMP/target/file") == next && $(stat -c %a "$TMP/target/file") == 600 ]]
conf_set TEST_KEY "a&b|c"
[[ $(conf_get TEST_KEY) == "a&b|c" ]]
ufw --version
nft --version
fail2ban-client --version
# Test the generated jail against the distro's installed configuration and
# actual regex engine, without activating fail2ban or modifying firewall rules.
f2b_render_jail 2222 3 10m 2d '127.0.0.1/8 ::1' >/etc/fail2ban/jail.d/99-vpsmenu-ci.local
fail2ban-client -t
for daemon in sshd sshd-session sshd-auth; do
  printf 'Dec 31 12:00:00 host %s[1234]: Failed password for invalid user testuser from 192.0.2.10 port 54321 ssh2\n' "$daemon" >"$TMP/auth.log"
  LC_ALL=C fail2ban-regex "$TMP/auth.log" 'sshd[_daemon="sshd(?:-session|-auth)?"]' >"$TMP/f2b-result"
  cat "$TMP/f2b-result"
  grep -Eq '1 matched, 0 missed' "$TMP/f2b-result"
done
printf 'Real distro utility checks: OK\n'
