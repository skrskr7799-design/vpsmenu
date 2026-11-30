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
# Correlation scenarios: no missing-as-zero, no double count, no diagnosis from one weak signal.
cause_has() { local item; for item in "${DOC_CAUSE_ID[@]}"; do [[ $item != "$1" ]] || return 0; done; return 1; }
doctor_reset
doctor_correlate
[[ ${#DOC_CAUSE_ID[@]} == 0 ]] || fail "missing facts produced cause"
DOC_FACT[mem_available_pct]=8; DOC_FACT[docker_oom]=1
DOC_FACT[cpu_iowait]=25; DOC_FACT[psi_io]=34
DOC_FACT[cpu_steal]=20; DOC_FACT[cpu_busy]=30
DOC_FACT[disk_max_pct]=97
doctor_correlate
for item in memory_pressure io_pressure cpu_steal storage_capacity; do cause_has "$item" || fail "missing cause $item"; done
[[ ${#DOC_CAUSE_ID[@]} == 4 && ${DOC_COUNTS[bad]} == 0 ]] || fail "hypotheses counted as findings"
doctor_correlate
[[ ${#DOC_CAUSE_ID[@]} == 4 ]] || fail "duplicate correlation"
doctor_reset
DOC_FACT[docker_oom]=2; DOC_FACT[mem_available_pct]=60
doctor_correlate
cause_has memory_oom || fail "historical OOM"
if cause_has memory_pressure; then fail "historical OOM inferred host shortage"; fi
doctor_reset
DOC_FACT[route4]=present; DOC_FACT[dns]=failed; DOC_FACT[https4]=failed; DOC_FACT[https4_rc]=6
doctor_correlate
cause_has dns_failure || fail "DNS correlation"
doctor_reset
DOC_FACT[https4]=failed; DOC_FACT[https4_rc]=60; DOC_FACT[ntp]=no
doctor_correlate
cause_has tls_time || fail "TLS correlation"
doctor_reset
DOC_FACT[https4]=failed; DOC_FACT[https4_rc]=7; DOC_FACT[ntp]=no
doctor_correlate
if cause_has tls_time; then fail "connection error misclassified as TLS"; fi
doctor_reset
DOC_FACT[remna_configured]=yes; DOC_FACT[remna_stop_flag]=0; DOC_FACT[docker]=unknown; DOC_FACT[docker_unit]=inactive
doctor_correlate
cause_has docker_dependency || fail "Docker dependency"
DOC_FACT[remna_stop_flag]=1
doctor_correlate
if cause_has docker_dependency; then fail "manual stop treated as incident"; fi
doctor_reset
DOC_FACT[route6]=absent; DOC_FACT[tcp_sent]=3; DOC_FACT[tcp_retrans]=2
doctor_correlate
[[ ${#DOC_CAUSE_ID[@]} == 0 ]] || fail "optional IPv6 or tiny TCP sample"
doctor_system_collect() { doctor_add simulated resources ok Test; }
doctor_network_collect() { :; }
doctor_services_collect() { :; }
doctor_scan quick || fail "scan"
[[ ${DOC_COUNTS[ok]} == 1 && $DOC_MODE == quick ]] || fail "scan result"
doctor_render >/dev/null || fail "render"
if doctor_scan nonsense; then fail "invalid mode"; fi
echo "VPS Doctor core tests: OK"
