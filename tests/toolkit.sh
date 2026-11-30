#!/usr/bin/env bash
# No external downloads, package installs or real benchmarks in CI.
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
header() { :; }
hint() { :; }
(
  calls="$TMP/packages"
  installed=0
  cmd_exists() { case $1 in iperf3|jq|ping) (( installed ));; debconf-set-selections) return 0;; *) return 0;; esac; }
  confirm() { return 1; }
  apt_install() { fail "install without consent"; }
  if toolkit_require_iperf; then fail "cancel accepted"; fi
  confirm() { return 0; }
  debconf-set-selections() { cat >"$TMP/debconf"; }
  apt_install() { printf '%s\n' "$*" >"$calls"; installed=1; }
  toolkit_require_iperf || fail "dependency install"
  [[ $(cat "$calls") == 'iperf3 jq iputils-ping' ]] || fail "package list"
  grep -Fxq 'iperf3 iperf3/start_daemon boolean false' "$TMP/debconf" || fail "client-only preference"
  rm -f "$calls"
  toolkit_require_iperf || fail "installed packages"
  [[ ! -e $calls ]] || fail "redundant install"
) || fail "dependencies"
(
  cmd_exists() { return 0; }
  toolkit_fetch_run() { printf '%s\n' "$*"; }
  toolkit_require_iperf() { return 0; }
  [[ $(toolkit_run davoyan) == 'https://raw.githubusercontent.com/Davoyan/ipregion/main/ipregion.sh' ]] || fail "Davoyan URL"
  [[ $(toolkit_run ipregion) == 'https://ipregion.vrnt.xyz' ]] || fail "second IPRegion URL"
  [[ $(toolkit_run geoblock) == 'https://github.com/vernette/censorcheck/raw/master/censorcheck.sh --mode geoblock' ]] || fail "geoblock arguments"
  [[ $(toolkit_run iperf) == 'https://github.com/itdoginfo/russian-iperf3-servers/raw/main/speedtest.sh' ]] || fail "iperf URL"
  [[ $(toolkit_run bench) == 'https://bench.sh' ]] || fail "bench URL"
  if toolkit_run unknown; then fail "unknown tool"; fi
) || fail "dispatch"
(
  export TOOLKIT_TEST_OUTPUT="$TMP/output"
  run_interruptible() { "$@"; }
  curl() {
    local dest=""
    while (( $# )); do
      if [[ $1 == -o ]]; then dest=$2; shift; fi
      shift
    done
    printf '%s\n' "$dest" >"$TMP/download-path"
    case ${MODE:-ok} in
      ok) printf '%s\n' '#!/bin/bash' 'printf "%s\\n" "$@" >"$TOOLKIT_TEST_OUTPUT"' >"$dest" ;;
      fail) printf '%s\n' 'touch "$TOOLKIT_TEST_OUTPUT"' >"$dest"; return 22 ;;
      empty) : >"$dest" ;;
      bad) printf '%s\n' 'if then' >"$dest" ;;
      exit) printf '%s\n' 'exit 7' >"$dest" ;;
      int) return 130 ;;
    esac
  }
  toolkit_fetch_run https://example.invalid --mode geoblock >/dev/null || fail "run"
  [[ $(cat "$TOOLKIT_TEST_OUTPUT") == $'--mode\ngeoblock' ]] || fail "argument forwarding"
  [[ ! -e $(cat "$TMP/download-path") ]] || fail "temp cleanup"
  rm -f "$TOOLKIT_TEST_OUTPUT"
  for MODE in fail empty bad; do
    if toolkit_fetch_run https://example.invalid >/dev/null 2>&1; then fail "accepted $MODE"; fi
    [[ ! -e $TOOLKIT_TEST_OUTPUT && ! -e $(cat "$TMP/download-path") ]] || fail "unexpected execution or temp leak"
  done
  MODE='exit'
  toolkit_fetch_run https://example.invalid >/dev/null; [[ $? == 7 ]] || fail "child status"
  MODE=int
  toolkit_fetch_run https://example.invalid >/dev/null; [[ $? == 130 ]] || fail "interrupt status"
) || fail "runner"
echo "VPS Toolkit tests: OK"
