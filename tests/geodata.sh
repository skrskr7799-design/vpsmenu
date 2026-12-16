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
echo 'GeoData tests OK'
