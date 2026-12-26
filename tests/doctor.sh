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
# Explicit declaration allows ShellCheck to recognize keys from sourced script.
declare -A DOC_FACT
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
# Private history, JSON, comparison and action routing.
doctor_reset; DOC_MODE=quick
doctor_add disk resources bad "disk" "secret mount path /private/token" ""
DOC_FACT[disk_max_pct]=97
doctor_correlate
doctor_history_save || fail "save snapshot"
first=$DOC_SAVED_PATH
[[ -f $first && $(stat -c %a "$first") == 600 ]] || fail "snapshot permissions"
[[ $(stat -c %a "$(doctor_history_dir)") == 700 ]] || fail "history permissions"
if grep -Fq 'secret mount' "$first"; then fail "raw evidence leaked"; fi
doctor_reset; DOC_MODE=quick
doctor_add disk resources ok "disk" "" ""
DOC_FACT[disk_max_pct]=60
doctor_history_save || fail "second snapshot"
[[ $DOC_PREVIOUS_PATH == "$first" ]] || fail "previous snapshot"
doctor_compare "$first" "$DOC_SAVED_PATH" >"$TMP/compare" || fail "compare"
grep -Fq 'Проверка теперь OK: disk' "$TMP/compare" || fail "comparison improvement"
doctor_report_json "$DOC_SAVED_PATH" >"$TMP/report.json" || fail "JSON"
python3 -c 'import json,sys; x=json.load(open(sys.argv[1])); assert x["facts"]["disk_max_pct"]==60 and x["findings"][0]["status"]=="ok"' "$TMP/report.json" || fail "JSON content"
doctor_export "$DOC_SAVED_PATH" >"$TMP/export" || fail "export"
grep -Fq 'report.txt' "$TMP/export" || fail "export path"
doctor_reset; DOC_MODE=full
doctor_add disk resources unknown "disk" "" ""
doctor_history_save || fail "full snapshot"
[[ -z $DOC_PREVIOUS_PATH ]] || fail "cross-mode comparison"
if doctor_compare "$first" "$DOC_SAVED_PATH"; then fail "different mode accepted"; fi
printf 'schema\t1\nmode\tquick\ntime\t2026-11-30T00:00:00Z\nfinding\tx\t"bad"\n' >"$TMP/invalid"
if doctor_report_json "$TMP/invalid"; then fail "invalid report accepted"; fi
[[ $(doctor_action_route storage_capacity) == storage && $(doctor_action_route docker_dependency) == services ]] || fail "action mapping"
if doctor_action_route 'rm -rf /'; then fail "arbitrary action accepted"; fi
(
  menu_storage() { echo storage >"$TMP/action"; }
  doctor_action_open storage_capacity || fail "dispatch"
  [[ $(cat "$TMP/action") == storage ]] || fail "wrong module"
) || fail "safe action"
DOC_HISTORY_LIMIT=2
doctor_history_save || fail "retention"
doctor_history_list
[[ ${#DOC_HISTORY_FILES[@]} == 2 ]] || fail "retention count"
# Final integration regressions.
[[ $(doctor_ssh_missing_ports "22 443" $'LISTEN 0 128 0.0.0.0:22 0.0.0.0:*\nLISTEN 0 128 [::]:443 [::]:*') == "" ]] || fail "IPv4/IPv6 listeners"
[[ $(doctor_ssh_missing_ports "22 443" 'LISTEN 0 128 0.0.0.0:22 0.0.0.0:*') == 443 ]] || fail "missing listener"
if doctor_ssh_missing_ports "22" "malformed"; then fail "invalid ss rows"; fi
[[ $(doctor_disk_summary <<'EOF'
Filesystem 1024-blocks Used Available Capacity Mounted on
/dev/a 1000 200 800 20% /
/dev/b 1000 960 40 96% /data with spaces
EOF
) == '96 /data with spaces' ]] || fail "mount with spaces"
if doctor_snapshot_write >/dev/full 2>/dev/null; then fail "snapshot write failure swallowed"; fi
# A stale saved path must not be used across modes.
doctor_reset; DOC_MODE=network
doctor_add dns network unknown DNS
doctor_history_save || fail "new mode"
[[ -z $DOC_PREVIOUS_PATH ]] || fail "unexpected previous mode"
# Menu flow: no real host calls, explicit repeat and exit.
(
  header() { :; }; info() { :; }; hint() { :; }; pause() { :; }
  doctor_scan() { echo "$1" >>"$TMP/scans"; doctor_reset; DOC_MODE=$1; doctor_add fake resources ok Fake; }
  doctor_history_save() { DOC_PREVIOUS_PATH=""; DOC_SAVED_PATH=""; }
  doctor_render_summary() { :; }
  read_choice() { if [[ $(wc -l <"$TMP/scans") == 1 ]]; then CHOICE=2; else CHOICE=0; fi; }
  doctor_session quick || fail "session"
  [[ $(cat "$TMP/scans") == $'quick\nquick' ]] || fail "repeat scan"
) || fail "session fixture"
cat >"$TMP/malformed-memory" <<'EOF'
MemTotal: 1000 kB
MemAvailable: bogus kB
SwapTotal: 0 kB
SwapFree: 0 kB
EOF
if doctor_memory_values "$TMP/malformed-memory"; then fail "malformed memory accepted"; fi
# History validation and protection of private state.
printf 'schema\t1\nmode\tquick\ntime\t2026-11-30T00:00:00Z\nfact\tarbitrary_key\t123\n' >"$TMP/invalid-fact"
chmod 600 "$TMP/invalid-fact"
if doctor_snapshot_valid "$TMP/invalid-fact"; then fail "unknown metric accepted"; fi
printf 'schema\t1\nmode\tquick\ntime\t2026-11-30T00:00:00Z\nfact\tcpu_busy\t12345678901234\n' >"$TMP/invalid-fact"
if doctor_snapshot_valid "$TMP/invalid-fact"; then fail "oversize metric accepted"; fi
chmod 644 "$DOC_SAVED_PATH"
if doctor_snapshot_valid "$DOC_SAVED_PATH"; then fail "public snapshot accepted"; fi
chmod 600 "$DOC_SAVED_PATH"
ln "$DOC_SAVED_PATH" "$TMP/hardlink" || fail "link fixture"
if doctor_snapshot_valid "$DOC_SAVED_PATH"; then fail "hardlink accepted"; fi
rm -f "$TMP/hardlink"
chmod 777 "$STATE_DIR"
if doctor_history_prepare; then fail "writable state directory accepted"; fi
chmod 700 "$STATE_DIR"
[[ $(stat -c %a "$(doctor_history_dir)/.lock") == 600 ]] || fail "lock permissions"
doctor_reset
touch "$REMNA_STOP_FLAG.restore-pending" || fail "restore marker fixture"
doctor_remna
doctor_correlate
cause_has remna_restore_pending || fail "restore pending cause"
[[ $(doctor_action_route remna_restore_pending) == remna && ${DOC_COUNTS[bad]} -ge 1 ]] || fail "restore pending finding"
rm -f "$REMNA_STOP_FLAG.restore-pending"

# Partial sources must preserve observed facts without claiming successful coverage.
(
  doctor_reset
  doctor_memory_sample() { echo '1000 30 ? ?'; }
  doctor_memory
  [[ ${DOC_COUNTS[bad]} == 1 && ${DOC_COUNTS[unknown]} == 1 && $(doctor_fact mem_available_pct) == 3 ]] || fail "memory pressure + missing swap"
  [[ -z $(doctor_fact swap_total_kb) && -z $(doctor_fact swap_used_pct) ]] || fail "invented swap facts"
  doctor_reset
  doctor_memory_sample() { echo '? ? 0 0'; }
  doctor_memory
  [[ ${DOC_COUNTS[unknown]} == 1 && $(doctor_fact swap_total_kb) == 0 && -z $(doctor_fact mem_available_pct) && -z $(doctor_fact swap_used_pct) ]] || fail "missing RAM with no swap"
  doctor_reset
  doctor_query() { printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n/dev/a 1000 960 40 96%% /\nmalformed row\n'; }
  doctor_disks
  [[ ${DOC_COUNTS[bad]} == 2 && ${DOC_COUNTS[unknown]} == 2 && -z $(doctor_fact disk_max_pct) ]] || fail "partial disk pressure"
  doctor_reset
  doctor_query() { printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n/dev/a 1000 10 990 1%% /\nmalformed row\n'; }
  doctor_disks
  [[ ${DOC_COUNTS[unknown]} == 2 && ${DOC_COUNTS[ok]} == 0 ]] || fail "partial low disk usage"
  doctor_reset
  doctor_query() { echo malformed; }
  doctor_systemd
  [[ ${DOC_COUNTS[unknown]} == 1 ]] || fail "malformed systemd"
  doctor_query() { printf 'LoadState=loaded\nActiveState=bogus\n'; }
  if doctor_unit_state ssh.service; then fail "malformed ActiveState"; fi
) || fail "partial source fixtures"

echo "VPS Doctor core tests: OK"
