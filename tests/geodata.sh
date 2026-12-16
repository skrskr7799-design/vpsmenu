#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
source src/46a-geodata.sh
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
REMNA_DIR="$tmp/node"
REMNA_STOP_FLAG="$tmp/stopped"
REMNA_CONTAINER=remnanode
mkdir -p "$REMNA_DIR"
root=$(geo_dir)
mkdir -p "$root/release.old" "$root/release.new"
for d in "$root/release.old" "$root/release.new"; do
  printf data >"$d/geoip.dat"
  printf data >"$d/geosite.dat"
done
ok() { :; }
info() { :; }
warn() { :; }
err() { :; }
remna_container_running() { return 1; }
rcompose() {
  case "$*" in
    'ps --status running -q remnanode') return 0 ;;
    'config -q') return "${CONFIG_RC:-0}" ;;
    'config --format json') printf '%s\n' "${CONFIG_JSON:-{}}" ;;
    *) return 1 ;;
  esac
}
geo_render_override "$root/release.old" >"$(geo_override)"
geo_render_override "$root/release.new" >"$tmp/candidate"
[[ $(geo_active_dir "$(geo_override)") == "$root/release.old" ]]
printf '# not ours\n' >"$tmp/foreign"
! geo_active_dir "$tmp/foreign"
# Compose effective mapping must contain both exact read-only mounts.
CONFIG_JSON=$(python3 -c 'import json,sys;print(json.dumps({"services":{"remnanode":{"volumes":[{"type":"bind","source":sys.argv[1]+"/"+n,"target":"/usr/local/share/xray/"+n,"read_only":True} for n in ("geoip.dat","geosite.dat")]}}}))' "$root/release.new")
# Avoid ambiguous shell parameter expansion of JSON default in the stub.
rcompose() {
  case "$*" in
    'ps --status running -q remnanode') return 0 ;;
    'config -q') return 0 ;;
    'config --format json') printf '%s\n' "$CONFIG_JSON" ;;
    *) return 1 ;;
  esac
}
geo_verify_effective "$root/release.new"
! geo_verify_effective "$root/release.old"
geo_activate "$tmp/candidate"
[[ $(geo_active_dir "$(geo_override)") == "$root/release.new" ]]
[[ $(geo_active_dir "$root/previous.override") == "$root/release.old" ]]
[[ ! -e $REMNA_STOP_FLAG.restore-pending ]]
# Candidate mapping mismatch: restore last override, preserve rollback pointer.
geo_render_override "$root/release.old" >"$tmp/candidate"
if geo_activate "$tmp/candidate"; then echo 'expected activation failure' >&2; exit 1; fi
[[ $(geo_active_dir "$(geo_override)") == "$root/release.new" ]]
[[ $(geo_active_dir "$root/previous.override") == "$root/release.old" ]]
[[ ! -e $REMNA_STOP_FLAG.restore-pending ]]
# Mock HTTPS downloads; reject a corrupted asset before any activation.
mkdir -p "$tmp/download"
curl() {
  local url='' out='' arg
  while (( $# )); do
    arg=$1; shift
    case $arg in
      https://*) url=$arg ;;
      -o) out=$1; shift ;;
    esac
  done
  if [[ $url == *.sha256sum ]]; then
    printf 'data' | sha256sum >"$out"
  else
    printf '%s' "${ASSET:-data}" >"$out"
  fi
}
geo_download_file https://example.invalid asset.dat geoip.dat "$tmp/download"
ASSET=bad
if geo_download_file https://example.invalid asset.dat geoip.dat "$tmp/download"; then echo 'expected checksum failure' >&2; exit 1; fi
# Health detection: current Remnanode alias, legacy name, absent core, query error.
(
  timeout() {
    [[ "$*" == '10 docker top remnanode -eo pid,comm' ]] || return 1
    printf '%s\n' "$TOP_ROWS"
    return "$TOP_RC"
  }
  TOP_RC=0
  TOP_ROWS=$'PID COMMAND\n12 rw-node\n13 rw-core'
  [[ $(geo_xray_pid) == 13 ]]
  geo_xray_up
  TOP_ROWS=$'PID COMMAND\n12 rw-node\n14 xray'
  [[ $(geo_xray_pid) == 14 ]]
  geo_xray_up
  TOP_ROWS=$'PID COMMAND\n12 rw-node\n15 xray-helper'
  if geo_xray_up; then echo 'false positive health' >&2; exit 1; fi
  TOP_ROWS=$'PID COMMAND\n13 rw-core\n14 xray'
  if geo_xray_up; then echo 'ambiguous health' >&2; exit 1; fi
  TOP_ROWS=$'PID COMMAND\n13 rw-core'
  TOP_RC=1
  if geo_xray_up; then echo 'failed query accepted' >&2; exit 1; fi
)
# A restarting process must not count as stable; use persistent call counter
# because geo_xray_pid runs in command substitution.
(
  printf '0\n' >"$tmp/health-count"
  geo_xray_pid() {
    local n
    read -r n <"$tmp/health-count"
    n=$((n+1))
    printf '%s\n' "$n" >"$tmp/health-count"
    case $n in
      1|2) printf '101\n' ;;
      3|4|5) printf '102\n' ;;
      *) return 1 ;;
    esac
  }
  sleep() { :; }
  geo_wait_xray
  [[ $(cat "$tmp/health-count") == 5 ]]
  geo_xray_pid() { return 1; }
  if geo_wait_xray; then echo 'missing core accepted' >&2; exit 1; fi
)
echo 'GeoData tests OK'
