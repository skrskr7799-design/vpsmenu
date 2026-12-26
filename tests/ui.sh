#!/usr/bin/env bash
# Layout regression tests: no actual system operations.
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
assert_width() {
  local line len
  while IFS= read -r line; do
    len="$(ui_vlen "$line")"
    (( len <= UI_W )) || fail "width $UI_W, got $len: $line"
  done <<<"$1"
}
[[ $(ui_trunc abc -1) == "" && $(ui_trunc abc 0) == "" && $(ui_trunc abc 1) == "…" ]] || fail "trunc bounds"
[[ $(ui_rule -5) == "" ]] || fail "negative rule"
[[ $(ui_bar 08 10) == '━─────────' ]] || fail "decimal percent"
C_RED=$'\e[31m'; C_GREEN=$'\e[32m'; C_CYAN=$'\e[36m'; C_DIM=$'\e[2m'; C_BOLD=$'\e[1m'; C_RESET=$'\e[0m'
for width in 24 32 48 64 78; do
  UI_W=$width; UI_COMPACT=0; (( width >= 64 )) || UI_COMPACT=1
  assert_width "$(ui_section 'Очень длинный заголовок диагностического раздела')"
  assert_width "$(ui_kv 'Очень длинная метка' '2001:db8:1234:5678:90ab:cdef:1234:5678' 10)"
  assert_width "$(ui_kv 'Служба' "$(badge ok 'Работает, автозапуск включён, дополнительная информация')" 10)"
  assert_width "$(ui_line warn 'Длинное предупреждение для проверки переноса текста')"
  assert_width "$(ui_meter 'CPU' 98 'нагрузка 3.0 / 5.0 · длинное описание')"
  assert_width "$(ui_meter '/data with spaces' 100 'длинный путь к разделу')"
  assert_width "$(ui_meter 'test' 999999999 'large percent')"
  assert_width "$(menu_item 16 'VPS Doctor — поиск причин неисправностей сервера')"
  assert_width "$(hint 'Длинная подсказка, которая должна переноситься с одинаковым отступом.')"
  assert_width "$(ui_wrap '  ' $'первая строка\nвторая строка' '    ')"
  tput() { printf '%s\n' "$width"; }
  UI_HOST='very-long-hostname-for-layout-testing.example.invalid'
  OS_PRETTY='Ubuntu 24.04 LTS'
  assert_width "$(header 'Очень длинный заголовок экрана')"
done
UI_MENU_ITEMS=()
menu_item 16 test >/dev/null
[[ ${UI_MENU_ITEMS[0]} == 16 ]] || fail "key registration"
plain=""
[[ $(ui_visible_text "$(ui_service_badge failed)" plain; printf '%s' "$plain") == '● Ошибка' ]] || fail "failed service label"
[[ $(ui_visible_text "$(ui_enabled_badge enabled-runtime)" plain; printf '%s' "$plain") == '● Включён временно' ]] || fail "runtime enabled"
[[ $(ui_visible_text "$(ui_service_badge "")" plain; printf '%s' "$plain") == '○ Неизвестно' ]] || fail "unknown service label"
(
  systemctl() { case $1 in is-active) echo failed; return 3 ;; is-enabled) echo disabled; return 1 ;; *) fail "unexpected systemctl action" ;; esac; }
  for width in 24 32 48 78; do
    UI_W=$width
    assert_width "$(ui_service_rows docker)"
  done
) || fail "service rows"
for width in 24 32 48 64 78; do
  UI_W=$width; UI_COMPACT=0; (( width >= 64 )) || UI_COMPACT=1
  assert_width "$(la_render_group 123 99999 error Docker very-long-container-name-for-layout 'long event message with details and repeated text')"
  assert_width "$(la_render_group 1 4 error SSH sshd 'short event')"
  assert_width "$(ui_numbered 12 'Очень длинное название сохранённого профиля')"
  assert_width "$(ui_table_line 'very-long-user-name /very/long/path/to/the/home/directory')"
done
UI_MENU_ITEMS=()
ui_numbered 12 test >/dev/null
[[ ${#UI_MENU_ITEMS[@]} == 0 ]] || fail "content number became navigation key"
# Synthetic analytical findings, no actual probes or host mutations.
doctor_reset
doctor_add disk_unknown resources unknown "Не подтверждено: очень длинное название проверки дисков" "Отсутствуют данные полного списка" "Проверь df"
doctor_add memory resources bad "Очень длинное название проверки памяти" "Доступно всего несколько процентов оперативной памяти" "Проверь процессы и ограничения контейнеров"
declare -A DOC_FACT
DOC_FACT[mem_available_pct]=4
doctor_correlate
for width in 24 32 48 64 78; do
  UI_W=$width; UI_COMPACT=0; (( width >= 64 )) || UI_COMPACT=1
  assert_width "$(doctor_render)"
done
python3 tests/ui-pty.py || fail "PTY layouts"
echo "UI layout tests: OK"
