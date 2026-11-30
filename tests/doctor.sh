#!/usr/bin/env bash
# Deterministic read-only diagnostic fixtures, no external network or mutation.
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
doctor_reset
doctor_add a resources ok A || fail "add"
doctor_add b resources unknown B || fail "unknown"
if doctor_add a resources ok Duplicate; then fail "duplicate"; fi
doctor_exit_status; [[ $? == 3 ]] || fail "unknown exit"
doctor_add c resources warn C || fail "warn"
doctor_exit_status; [[ $? == 1 ]] || fail "warn exit"
doctor_add d resources bad D || fail "bad"
doctor_exit_status; [[ $? == 2 ]] || fail "bad exit"
doctor_reset
[[ ${#DOC_IDS[@]} == 0 && ${DOC_COUNTS[bad]} == 0 ]] || fail "reset"
[[ $(doctor_cpu_delta 'cpu 100 0 50 100 0 0 0 0 0 0' 'cpu 130 0 60 150 5 0 0 5 20 0') == '40 5 5' ]] || fail "CPU delta"
if doctor_cpu_delta 'cpu 100 0 0 0 0 0 0 0' 'cpu 99 0 0 10 0 0 0 0'; then fail "counter reset"; fi
cat >"$TMP/mem" <<'EOF'
MemTotal: 1000 kB
MemAvailable: 100 kB
SwapTotal: 1000 kB
SwapFree: 750 kB
EOF
[[ $(doctor_memory_values "$TMP/mem") == '10 1000 25' ]] || fail "memory"
printf 'MemTotal: 1000 kB\n' >"$TMP/mem"
if doctor_memory_values "$TMP/mem"; then fail "missing memory fields"; fi
[[ $(doctor_disk_summary <<'EOF'
Filesystem 1024-blocks Used Available Capacity Mounted on
/dev/a 1000 200 800 20% /
/dev/b 1000 960 40 96% /data
EOF
) == '96 /data' ]] || fail "disk worst"
if doctor_disk_summary <<<"header"; then fail "missing root"; fi
DOC_DEADLINE=$SECONDS
if doctor_query touch "$TMP/ran"; then fail "expired budget"; fi
[[ ! -e $TMP/ran ]] || fail "executed after deadline"
# Parser regressions, optional IPv6 and unavailable sources.
cat >"$TMP/snmp" <<'EOF'
Tcp: CurrEstab RetransSegs OutSegs
Tcp: 3 20 1000
EOF
[[ $(doctor_tcp_values "$TMP/snmp") == '1000 20 3' ]] || fail "TCP fields"
[[ $(doctor_tcp_delta '1000 20 3' '1200 32 2') == '200 12 2' ]] || fail "TCP delta"
if doctor_tcp_delta '1000 20 3' '10 1 2'; then fail "TCP counter reset"; fi
[[ $(doctor_docker_counts <<'EOF'
web|running|Up 5 minutes (unhealthy)
remnanode|restarting|Restarting (1) 2 seconds ago
db|exited|Exited (0) 1 hour ago
EOF
) == '3 1 1 0 1' ]] || fail "Docker status parser"
if doctor_docker_counts <<<"bad output"; then fail "malformed Docker rows"; fi
(
  doctor_reset
  doctor_query() { echo "RTNETLINK answers: Network is unreachable"; return 2; }
  doctor_route 6 2606:4700:4700::1111
  [[ $(doctor_fact route6) == absent && ${DOC_COUNTS[info]} == 1 ]] || fail "optional IPv6"
  doctor_query() { return 124; }
  doctor_route 4 1.1.1.1
  [[ ${DOC_COUNTS[unknown]} == 1 ]] || fail "route timeout"
  doctor_systemd
  [[ ${DOC_COUNTS[unknown]} == 2 ]] || fail "systemd timeout"
  cmd_exists() { return 0; }
  doctor_docker
  [[ $(doctor_fact docker) == unknown && ${DOC_COUNTS[unknown]} == 3 ]] || fail "Docker timeout"
) || fail "unavailable sources"
(
  doctor_reset; DOC_MODE=quick
  doctor_query() { printf 'web|exited|Exited (0)\n'; }
  cmd_exists() { return 0; }
  doctor_docker
  [[ $(doctor_fact docker) == ok && ${DOC_COUNTS[ok]} == 1 ]] || fail "intentional stopped container"
) || fail "Docker fixture"
(
  doctor_reset; DOC_MODE=quick
  doctor_unit_state() { if [[ $1 == ssh.socket ]]; then echo active; else echo missing; fi; }
  doctor_ssh
  [[ $(doctor_fact ssh_active) == yes && ${DOC_COUNTS[ok]} == 1 ]] || fail "SSH socket"
) || fail "SSH fixture"
doctor_system_collect() { doctor_add simulated resources ok Test; }
doctor_network_collect() { :; }
doctor_services_collect() { :; }
doctor_scan quick || fail "scan"
[[ ${DOC_COUNTS[ok]} == 1 && $DOC_MODE == quick ]] || fail "scan result"
doctor_render >/dev/null || fail "render"
if doctor_scan nonsense; then fail "invalid mode"; fi
echo "VPS Doctor core tests: OK"
