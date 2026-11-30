#!/usr/bin/env bash
# Read-only timing on this host, with isolated app state. No installers or mutations.
# Usage: bash tests/benchmark.sh [path/to/vpsmenu.sh] [repetitions]
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
script=${1:-./vpsmenu.sh}
reps=${2:-5}
[[ $reps =~ ^([1-9]|[1-9][0-9])$ ]] || exit 2
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export VPSMENU_SOURCE_ONLY=1 NO_COLOR=1
export VPSMENU_LOG_FILE="$TMP/log" VPSMENU_CONF_FILE="$TMP/conf" VPSMENU_BACKUP_DIR="$TMP/backups"
export VPSMENU_STATE_DIR="$TMP/state" VPSMENU_PROFILE_DIR="$TMP/profiles"
# shellcheck source=/dev/null
source "$script"
os_pretty_init
measure() {
  local label=$1 start end elapsed i
  shift
  for (( i=1; i<=reps; i++ )); do
    start=$(date +%s%N)
    "$@" >/dev/null 2>&1 || { printf '%s,%s,failed\n' "$label" "$i"; continue; }
    end=$(date +%s%N)
    elapsed=$(( (end-start)/1000000 ))
    printf '%s,%s,%s\n' "$label" "$i" "$elapsed"
  done
}
echo "scenario,iteration,elapsed_ms"
measure source bash -c 'source "$1"' _ "$script"
measure main_status status_panel
cold_dashboard() { DASH_CPU_IDLE=""; DASH_CPU_TOTAL=""; dash_render 1; }
measure dashboard_cold cold_dashboard
measure dashboard_warm dash_render 0
measure audit_quick audit_scan quick
measure audit_full audit_scan full

# Deterministic synthetic input: no dependency on host log volume.
LA_RAW="$TMP/benchmark-raw"
awk 'BEGIN {for(i=0;i<2000;i++) printf "Docker\tapp\t2026-11-12T10:%02d:%02dZ\tError from 192.0.2.%d port %d code=503\n",int(i/60),i%60,i%250+1,2000+i}' >"$LA_RAW"
measure log_group_2000 la_build_groups
[[ -z $LA_GROUP_FILE ]] || rm -f "$LA_GROUP_FILE"

# Doctor scan timing: local-only; external probes excluded from CI benchmark.
measure doctor_quick doctor_scan quick
measure doctor_resources doctor_scan resources
