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
useradd -M -G sudo -s /bin/sh vpsmenu_ci_admin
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
printf 'Real distro utility checks: OK\n'
