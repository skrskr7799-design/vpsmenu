#!/usr/bin/env bash
# Deterministic Dashboard source failures and confirmed zero values.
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
has() { [[ $1 == *"$2"* ]] || fail "missing '$2' in $1"; }
not_has() { [[ $1 != *"$2"* ]] || fail "unexpected '$2' in $1"; }

# Warm zero, no-progress, counter reset, failed acquisition, recovery.
(
  DASH_CPU_SAMPLE='cpu 50 0 0 100 0 0 0 0'
  dash_cpu_sample() { echo 'cpu 50 0 0 200 0 0 0 0'; }
  dash_cpu_refresh || fail "idle sample"
  [[ $DASH_CPU_PCT == 0 && $DASH_CPU_WAIT == 0 && $DASH_CPU_STEAL == 0 ]] || fail "confirmed zero"
  if dash_cpu_refresh; then fail "zero delta treated as idle"; fi
  [[ -z $DASH_CPU_PCT ]] || fail "stale zero"
  dash_cpu_sample() { echo 'cpu 1 0 0 2 0 0 0 0'; }
  if dash_cpu_refresh; then fail "counter reset"; fi
  [[ -z $DASH_CPU_PCT ]] || fail "stale percent"
  dash_cpu_sample() { return 1; }
  if dash_cpu_refresh; then fail "failed source"; fi
  [[ -z $DASH_CPU_SAMPLE && -z $DASH_CPU_PCT ]] || fail "stale baseline"
  dash_cpu_sample() { cat "$TMP/cpu"; }
  printf 'cpu 10 0 0 10 0 0 0 0\n' >"$TMP/cpu"
  sleep() { printf 'cpu 20 0 0 20 0 0 0 0\n' >"$TMP/cpu"; }
  dash_cpu_refresh || fail "recovered source"
  [[ $DASH_CPU_PCT == 50 ]] || fail "recovered percentage"
) || fail "CPU source fixtures"

# Independent validation of memory and swap, no fabrication.
cat >"$TMP/mem" <<'MEM'
MemTotal: 1000 kB
MemAvailable: 1000 kB
SwapTotal: 0 kB
SwapFree: 0 kB
MEM
[[ $(resource_memory_snapshot "$TMP/mem") == '1000 1000 0 0' ]] || fail "zero memory used"
printf 'MemTotal: 1000 kB\nSwapTotal: 0 kB\nSwapFree: 0 kB\n' >"$TMP/mem"
[[ $(resource_memory_snapshot "$TMP/mem") == '? ? 0 0' ]] || fail "missing RAM"
printf 'MemTotal: 1000 kB\nMemAvailable: 900 kB\nSwapTotal: 2000 kB\nSwapFree: 3000 kB\n' >"$TMP/mem"
[[ $(resource_memory_snapshot "$TMP/mem") == '1000 900 ? ?' ]] || fail "invalid swap"
printf 'MemTotal: 1000 kB\nMemTotal: 1000 kB\nMemAvailable: 100 kB\n' >"$TMP/mem"
[[ $(resource_memory_snapshot "$TMP/mem") == '? ? ? ?' ]] || fail "duplicate memory"
(
  UI_W=78; UI_COMPACT=0
  dash_cpu_refresh() { return 1; }
  dash_mem_sample() { echo '? ? ? ?'; }
  dash_load_sample() { return 1; }
  nproc() { return 1; }
  dash_disk_sample() { return 124; }
  output="$(dash_system)"
  has "$output" "замер не получен"
  has "$output" "данные недоступны"
  has "$output" "df не завершился успешно"
  not_has "$output" "0%"
  not_has "$output" "0 KiB"
  dash_mem_sample() { echo '1000 1000 0 0'; }
  dash_disk_sample() { cat <<'DF'
Filesystem 1024-blocks Used Available Capacity Mounted on
/dev/a 1000 100 900 10% /
/dev/b 1000 200 800 20% /b
/dev/c 1000 300 700 30% /c
/dev/d 1000 400 600 40% /d
/dev/e 1000 960 40 96% /e
broken row
DF
  }
  output="$(dash_system)"
  has "$output" "0%"
  has "$output" "нет (0 KiB)"
  has "$output" "Показано 4 из 5"
  has "$output" "Диск заполнен на 85%"
  has "$output" "Часть строк df"
  for width in 24 32 48 64 78; do
    UI_W=$width; UI_COMPACT=0; (( width >= 64 )) || UI_COMPACT=1
    output="$(dash_system)"
    while IFS= read -r line; do
      (( $(ui_vlen "$line") <= width )) || fail "Dashboard render exceeds $width: $line"
    done <<<"$output"
  done
) || fail "system rendering"

# No false "no failed services" on invalid/failed systemd queries.
(
  cmd_exists() { return 0; }
  timeout() { return 124; }
  output="$(dash_services)"
  has "$output" "недоступен"
  not_has "$output" "Упавших юнитов нет"
  timeout() { if [[ "$*" == *is-system-running* ]]; then echo running; else printf 'bad row\n'; fi; }
  output="$(dash_services)"
  has "$output" "Список упавших юнитов недоступен"
  timeout() { if [[ "$*" == *is-system-running* ]]; then echo running; fi; }
  output="$(dash_services)"
  has "$output" "Упавших юнитов нет"
  timeout() { if [[ "$*" == *is-system-running* ]]; then echo degraded; return 1; fi; }
  output="$(dash_services)"
  has "$output" "В выборке упавших юнитов нет"
  timeout() { if [[ "$*" == *is-system-running* ]]; then echo degraded; return 1; fi; echo 'sshd.service loaded failed failed SSH'; }
  output="$(dash_services)"
  has "$output" "sshd.service"
) || fail "systemd rendering"

# Network failure and first/reset/current sample preserve totals without fake speeds.
(
  nb_summary() { echo 'off|не установлен'; }
  timeout() { return 124; }
  output="$(dash_network)"
  has "$output" "маршрут по умолчанию недоступен"
  timeout() { if [[ "$*" == *'ip -brief'* ]]; then echo 'eth0 UP 192.0.2.1/24 2001:db8::1/64'; else echo 'default via 192.0.2.254 dev eth0'; fi; }
  dash_net_counters() { return 1; }
  output="$(dash_network)"
  has "$output" "счётчики недоступны"
  dash_net_counters() { echo '1024 2048'; }
  date() { echo 10; }
  dash_network >"$TMP/network"
  output="$(cat "$TMP/network")"
  has "$output" "нужен следующий замер"
  not_has "$output" "сейчас ↓"
  date() { echo 11; }
  dash_network >"$TMP/network"
  output="$(cat "$TMP/network")"
  has "$output" "сейчас ↓ 0K/с"
  dash_net_counters() { echo '0 0'; }
  date() { echo 12; }
  output="$(dash_network)"
  has "$output" "нужен следующий замер"
) || fail "network rendering"

# Docker query healthy independently of service activation, true zeros and unhealthy/stopped status.
(
  cmd_exists() { return 0; }
  timeout() { return 124; }
  output="$(dash_docker)"
  has "$output" "Список контейнеров недоступен"
  not_has "$output" "Docker не запущен"
  timeout() { if [[ "$*" == *'docker ps'* ]]; then echo 'web|running|Up 5 seconds (unhealthy)'; echo 'db|exited|Exited (0)'; fi; }
  service_active() { return 1; }
  output="$(dash_docker)"
  has "$output" "(unhealthy)"
  has "$output" "○ Exited"
  has "$output" "запущено 1 из 2"
) || fail "Docker rendering"

(
  cmd_exists() { return 0; }
  service_active() { return 0; }
  timeout() { if [[ "$*" == *apt-get* ]]; then echo ''; elif [[ "$*" == *journalctl* ]]; then echo '-- No entries --'; else echo 'Currently banned: no-data'; fi; }
  dash_security_refresh
  [[ -z $DASH_UPD_ALL && -z $DASH_SSH_FAILED && -z $DASH_BANNED ]] || fail "empty/malformed source reported zero"
  timeout() { if [[ "$*" == *apt-get* ]]; then echo '0 upgraded, 0 newly installed, 0 to remove and 2 not upgraded.'; elif [[ "$*" == *journalctl* ]]; then echo 'Accepted publickey'; else printf 'Currently banned: 0\nTotal banned: 0\n'; fi; }
  dash_security_refresh
  [[ $DASH_UPD_ALL == 0 && $DASH_UPD_HELD == 2 && $DASH_SSH_FAILED == 0 && $DASH_BANNED == 0 ]] || fail "confirmed zero or held packages"
) || fail "security source fixtures"

echo "Dashboard accuracy tests: OK"
