#!/usr/bin/env bash
#
#  vpsmenu — интерактивное меню первичной настройки и обслуживания VPS
#  Целевые системы: Ubuntu 22.04/24.04/26.04/26.10, Debian 12/13 (новые ОС — проверка совместимости).
#
#  Первый запуск:  sudo bash vpsmenu.sh   (предложит установить скрипт как команду)
#  Дальше:         vpsmenu                (сам запросит sudo)
#
#  Модули: sudo-пользователь · SSH (root, ключи, порт) · UFW · nftables · Fail2ban · Docker ·
#          Remnanode (xlogs, бэкапы) · WARP Native · оптимизация (BBR, swap, NTP, автообновления) ·
#          мастер быстрой настройки · профили серверов · watchdog для Remnanode ·
#          диагностика сети и Speedtest · Dashboard · самообновление из GitHub
#  Лог действий:   /var/log/vpsmenu.log
#
#  ВНИМАНИЕ: этот файл собран из src/*.sh командой ./build.sh — правь исходники в src/, а не его.
#
#  Намеренно без `set -e`: в интерактивном меню каждая ошибка проверяется явно,
#  чтобы одна неудачная команда не выкидывала из скрипта целиком.

set -uo pipefail

# ══════════════════════════ Константы и глобальные переменные ══════════════════════════

readonly APP_NAME="vpsmenu"
readonly APP_VERSION="3.7.2"
readonly INSTALL_PATH="/usr/local/bin/${APP_NAME}"
readonly LOG_FILE="${VPSMENU_LOG_FILE:-/var/log/${APP_NAME}.log}"

readonly REMNA_DIR="/opt/remnanode"
readonly REMNA_COMPOSE="${REMNA_DIR}/docker-compose.yml"

readonly DOCKER_URL="https://get.docker.com"
readonly WARP_URL="https://raw.githubusercontent.com/distillium/warp-native/main/install.sh"

readonly SSHD_CONFIG="/etc/ssh/sshd_config"
readonly SSH_DROPIN="/etc/ssh/sshd_config.d/00-disable-root-login.conf"
readonly F2B_JAIL="/etc/fail2ban/jail.d/sshd.local"
readonly USERNAME_RE='^[a-z_][a-z0-9_-]{0,31}$'

readonly CONF_FILE="${VPSMENU_CONF_FILE:-/etc/${APP_NAME}.conf}"
readonly BACKUP_DIR="${VPSMENU_BACKUP_DIR:-/var/backups/${APP_NAME}}"
readonly STATE_DIR="${VPSMENU_STATE_DIR:-/var/lib/${APP_NAME}}"
readonly SSH_DROPIN_PORT="/etc/ssh/sshd_config.d/10-${APP_NAME}-port.conf"
readonly SSH_DROPIN_AUTH="/etc/ssh/sshd_config.d/00-${APP_NAME}-auth.conf"
readonly DOCKER_DAEMON_JSON="/etc/docker/daemon.json"
readonly REMNA_CONTAINER="remnanode"
readonly SWAPFILE="/swapfile"
readonly SWAP_SYSCTL="/etc/sysctl.d/99-${APP_NAME}-swap.conf"
readonly BBR_SYSCTL="/etc/sysctl.d/99-${APP_NAME}-bbr.conf"
readonly REMNA_STATE="${STATE_DIR}/remnanode.state"
readonly REMNA_STOP_FLAG="${STATE_DIR}/remnanode.stopped"
readonly WD_SERVICE="/etc/systemd/system/${APP_NAME}-watchdog.service"
readonly WD_TIMER="/etc/systemd/system/${APP_NAME}-watchdog.timer"
readonly PROFILE_DIR="${VPSMENU_PROFILE_DIR:-/etc/${APP_NAME}/profiles}"

# ── Самообновление ──────────────────────────────────────────────────────────
# Впиши сюда свой репозиторий (ник/имя). Если оставить CHANGE_ME — скрипт спросит его при первом обновлении
# и сохранит в /etc/vpsmenu.conf. Публичный репозиторий, файл vpsmenu.sh в корне.
readonly DEFAULT_REPO="skrskr7799-design/vpsmenu"
readonly DEFAULT_BRANCH="main"
RAW_BASE="${VPSMENU_RAW_BASE:-https://raw.githubusercontent.com}"

SELF="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || true)"
OS_PRETTY="Linux"
OS_ID=""
OS_VERSION=""
OS_CODENAME=""
ASK_RESULT=""
CHOICE=""
APT_UPDATED=0
BACKUP_RESULT=""
BACKUP_PICKED=""
UPDATE_AVAILABLE=""

# ══════════════════════════ Запуск: справка, root/sudo, терминал, локаль ══════════════════════════

usage() {
  cat <<EOF
${APP_NAME} ${APP_VERSION} — меню настройки VPS (Ubuntu / Debian)

Использование:
  ${APP_NAME}              запустить меню
  ${APP_NAME} --install    установить скрипт в ${INSTALL_PATH}
  ${APP_NAME} --update     обновить скрипт из GitHub
  ${APP_NAME} --watchdog   разовая проверка Remnanode (вызывается таймером systemd)
  ${APP_NAME} --geodata-update  обновить управляемые Geodata (таймер systemd)
  ${APP_NAME} --dashboard  показать Dashboard один раз и выйти (работает и без терминала)
  ${APP_NAME} --audit [quick|full]  проверка безопасности; код выхода 0 — порядок, 1 — есть высокие, 2 — критичные
  ${APP_NAME} --doctor [quick|full|resources|network|services]  диагностика; 0 — без находок, 1 — предупреждения, 2 — проблемы, 3 — неполные данные
  ${APP_NAME} --version    показать версию
  ${APP_NAME} --help       эта справка
EOF
}

case "${1:-}" in
  -h|--help)    usage; exit 0 ;;
  -v|--version) echo "${APP_NAME} ${APP_VERSION}"; exit 0 ;;
esac

# VPSMENU_SOURCE_ONLY=1 — подключить функции без запуска (для автотестов): проверки root и терминала пропускаются
if [[ -z ${VPSMENU_SOURCE_ONLY:-} && $EUID -ne 0 ]]; then
  if command -v sudo >/dev/null 2>&1 && [[ -f $SELF ]]; then
    exec sudo -- bash "$SELF" "$@"
  fi
  echo "Нужны права root. Используй sudo bash vpsmenu.sh или войди под root (su -)." >&2
  exit 1
fi

if [[ -z ${VPSMENU_SOURCE_ONLY:-} && ${1:-} != --install && ${1:-} != --watchdog && ${1:-} != --geodata-update && ${1:-} != --dashboard && ${1:-} != --audit && ${1:-} != --doctor && ( ! -t 0 || ! -t 1 ) ]]; then
  echo "Скрипту нужен интерактивный терминал." >&2
  exit 1
fi

# Русский текст и рамки требуют UTF-8
if [[ "$(locale charmap 2>/dev/null)" != "UTF-8" ]]; then
  export LC_ALL=C.UTF-8
fi

# ══════════════════════════ Оформление: цвета, сообщения, заголовок, пункты меню ══════════════════════════

# MZT CONTROL semantic palette; leave the user's terminal background alone.
# Basic ANSI fallback for older SSH clients and no colors for redirected output.
C_RESET=''; C_BOLD=''; C_DIM=''; C_RED=''; C_GREEN=''; C_YELLOW=''; C_CYAN=''; C_ACCENT=''
if [[ -t 1 && -z ${NO_COLOR+x} && ${TERM:-} != dumb ]]; then
  C_RESET=$'\e[0m'; C_BOLD=$'\e[1m'
  if [[ ${TERM:-} == *256color* || ${COLORTERM:-} == truecolor || ${COLORTERM:-} == 24bit ]]; then
    C_ACCENT=$'\e[38;5;183m'; C_DIM=$'\e[38;5;246m'
    C_GREEN=$'\e[38;5;114m'; C_YELLOW=$'\e[38;5;179m'
    C_RED=$'\e[38;5;203m'; C_CYAN=$'\e[38;5;109m'
  else
    C_ACCENT=$'\e[35m'; C_DIM=$'\e[2m'
    C_RED=$'\e[31m'; C_GREEN=$'\e[32m'; C_YELLOW=$'\e[33m'; C_CYAN=$'\e[36m'
  fi
fi

touch "$LOG_FILE" 2>/dev/null && chmod 600 "$LOG_FILE" 2>/dev/null

UI_W=78
UI_COMPACT=0
UI_HOST="$(hostname 2>/dev/null || echo host)"
declare -a UI_MENU_ITEMS=()

# Названия вложенных меню для «хлебных крошек» (путь определяется по стеку вызовов)
declare -A MENU_TITLES=(
  [menu_ssh]="SSH" [menu_ufw]="UFW" [menu_nft]="nftables" [menu_f2b]="Fail2ban" [menu_docker]="Docker"
  [menu_remna]="Remnanode" [menu_watchdog]="Watchdog" [menu_maint]="Обслуживание" [menu_self]="Скрипт"
  [menu_storage]="Хранилище" [mod_user]="Пользователи" [menu_doctor]="VPS Doctor" [menu_toolkit]="VPS Toolkit" [menu_profiles]="Профили" [menu_net]="Сеть" [menu_services]="Управление службами" [menu_logs]="Журналы" [menu_audit]="Аудит безопасности" [menu_netbird]="NetBird"
)

log()  { printf '%(%F %T)T [%s] %s\n' -1 "$1" "$2" >>"$LOG_FILE" 2>/dev/null || true; }

info() { printf '%s[i]%s %s\n' "$C_CYAN" "$C_RESET" "$*"; log INFO "$*"; }

ok()   { printf '%s[✔]%s %s\n' "$C_GREEN" "$C_RESET" "$*"; log OK "$*"; }

warn() { printf '%s[!]%s %s\n' "$C_YELLOW" "$C_RESET" "$*"; log WARN "$*"; }

err()  { printf '%s[✘]%s %s\n' "$C_RED" "$C_RESET" "$*" >&2; log ERROR "$*"; }

step() { printf '\n'; ui_wrap "${C_ACCENT}▶${C_RESET} " "$*" "  " "${C_BOLD}${C_ACCENT}"; log STEP "$*"; }

hint() { ui_wrap "    " "$*" "    " "$C_DIM"; }

# ── Размеры терминала ───────────────────────────────────────────────────────
ui_refresh_size() {
  local cols="" size
  # fd 3 captures stdout before command substitution changes fd 1.
  if [[ -t 3 ]] && size="$(stty size <&3 2>/dev/null)"; then
    cols="${size##* }"
  fi
  if [[ ! $cols =~ ^[1-9][0-9]{0,3}$ ]]; then
    cols="$(tput cols 2>/dev/null || echo 80)"
  fi
  [[ $cols =~ ^[1-9][0-9]{0,3}$ ]] || cols=80
  UI_W=$(( cols > 78 ? 78 : cols ))
  if (( UI_W < 24 )); then UI_W=24; fi
  if (( cols < 64 )); then UI_COMPACT=1; else UI_COMPACT=0; fi
} 3>&1

trap ui_refresh_size WINCH

# ── Строки: видимая длина, отступы, обрезка ─────────────────────────────────
ui_visible_text() { # return stripped text via caller-local output variable
  local raw=$1 esc=$'\e'
  while [[ $raw == *"${esc}["*m* ]]; do
    raw="${raw%%"${esc}["*}${raw#*"${esc}["*m}"
  done
  printf -v "$2" '%s' "$raw"
}

ui_vlen() {
  local plain
  ui_visible_text "$1" plain
  printf '%s' "${#plain}"
}

ui_pad() { # ui_pad "текст" ширина — дополняет пробелами справа (кириллица считается по символам)
  local s=$1 w=$2 n plain
  ui_visible_text "$s" plain
  n=${#plain}
  printf '%s' "$s"
  if (( n < w )); then printf '%*s' $(( w - n )) ''; fi
}

ui_trunc() { # ui_trunc "обычный текст" ширина — обрезает с «…» (только текст без цветов)
  local s=$1 w=$2
  if (( w <= 0 )); then return 0; fi
  if (( ${#s} > w )); then s="${s:0:$(( w - 1 ))}…"; fi
  printf '%s' "$s"
}

ui_rule() { # ui_rule N [символ]
  local n=$1 ch=${2:-─} s
  if (( n <= 0 )); then return 0; fi
  printf -v s '%*s' "$n" ''
  printf '%s' "${s// /$ch}"
}

hr() { printf '  %s%s%s\n' "$C_DIM" "$(ui_rule $(( UI_W - 2 )))" "$C_RESET"; }

# Wrap internal UI text within the logical terminal width. Preserve SGR on short
# lines; on wrapped values strip SGR rather than split an escape sequence.
# Width uses Bash UTF-8 characters (Russian/Latin/box drawing), not full wcwidth.
ui_wrap() { # first prefix, text, continuation prefix
  local prefix=$1 value=$2 next=$3 style=${4:-} plain chunk tail room cut i line reset=""
  [[ -z $style ]] || reset=$C_RESET
  ui_visible_text "$value" plain
  if [[ $plain != *$'\n'* ]] && (( $(ui_vlen "$prefix") + ${#plain} <= UI_W )); then
    printf '%s%s%s%s\n' "$prefix" "$style" "$value" "$reset"
    return 0
  fi
  while IFS= read -r line; do
    if [[ -z $line ]]; then printf '%s\n' "$prefix"; prefix=$next; continue; fi
    while [[ -n $line ]]; do
      room=$((UI_W-$(ui_vlen "$prefix")))
      if (( room < 1 )); then prefix=""; room=$UI_W; fi
      if (( ${#line} <= room )); then
        printf '%s%s%s%s\n' "$prefix" "$style" "$line" "$reset"
        prefix=$next
        break
      fi
      chunk="${line:0:room}"; cut=$room
      # Prefer a word boundary when it does not waste most of the line.
      if [[ ${line:room:1} != " " ]]; then
        for ((i=room-1;i>=room/2 && i>0;i--)); do
          if [[ ${chunk:i:1} == " " ]]; then cut=$i; break; fi
        done
      fi
      printf '%s%s%s%s\n' "$prefix" "$style" "${line:0:cut}" "$reset"
      tail="${line:cut}"
      while [[ $tail == " "* ]]; do tail="${tail:1}"; done
      line=$tail; prefix=$next
    done
  done <<<"$plain"
  return 0
}
# ── Блоки интерфейса ────────────────────────────────────────────────────────
ui_section() { # ui_section "Название" — заголовок без рамки, переносим целиком
  printf '\n'
  ui_wrap "  " "$1" "  " "${C_BOLD}${C_ACCENT}"
}

# Non-interactive audit reports keep the established text format.
ui_section_legacy() {
  local t=$1 n
  t="$(ui_trunc "$t" $(( UI_W - 9 )))"
  n=$(( UI_W - ${#t} - 6 ))
  printf '\n  %s──%s %s%s%s %s%s%s\n' "$C_DIM" "$C_RESET" "$C_BOLD" "$t" "$C_RESET" "$C_DIM" "$(ui_rule "$n")" "$C_RESET"
}

ui_kv() { # ui_kv "Метка" "значение" [ширина метки]
  local label=$1 value=$2 w=${3:-9} prefix
  [[ $w =~ ^[1-9][0-9]?$ ]] || w=9
  # Long labels and narrow terminals use an indented second line.
  if (( UI_W < 40 || ${#label} > w || UI_W-w-3 < 16 )); then
    ui_wrap "  " "$label" "  " "$C_DIM"
    ui_wrap "    " "$value" "    "
  else
    prefix="  $(ui_pad "$C_DIM$label$C_RESET" "$w") "
    ui_wrap "$prefix" "$value" "$(ui_rule "$((w+3))" ' ')"
  fi
}

ui_line() { # ui_line ok|warn|bad|off "текст" — строка со значком состояния
  local ic col
  case $1 in
    ok)   ic="✔"; col=$C_GREEN ;;
    warn) ic="!"; col=$C_YELLOW ;;
    bad)  ic="✘"; col=$C_RED ;;
    unknown) ic="?"; col=$C_CYAN ;;
    *)    ic="·"; col=$C_DIM ;;
  esac
  ui_wrap "  $col$ic$C_RESET " "$2" "    "
}

# Content numbers are not menu keys.
ui_numbered() {
  ui_wrap "$(printf '  %s%2s%s  ' "$C_ACCENT" "$1" "$C_RESET")" "$2" "      "
}
ui_table_line() {
  ui_wrap "  " "$1" "    "
}
ui_service_badge() {
  case ${1:-} in
    active) badge ok "Работает" ;;
    inactive) badge off "Не запущена" ;;
    failed) badge bad "Ошибка" ;;
    activating) badge warn "Запускается" ;;
    deactivating) badge warn "Останавливается" ;;
    reloading) badge warn "Перезагружается" ;;
    "") badge off "Неизвестно" ;;
    *) badge off "$1" ;;
  esac
}
ui_enabled_badge() {
  case ${1:-} in
    enabled) badge ok "Включён" ;;
    enabled-runtime) badge ok "Включён временно" ;;
    disabled) badge off "Выключен" ;;
    masked|masked-runtime) badge warn "Заблокирован ($1)" ;;
    "") badge off "Неизвестно" ;;
    *) badge off "$1" ;;
  esac
}
ui_service_rows() {
  local unit=$1 active enabled
  active="$(systemctl is-active "$unit" 2>/dev/null)" || true
  enabled="$(systemctl is-enabled "$unit" 2>/dev/null)" || true
  ui_kv "Служба" "$(ui_service_badge "$active")" 12
  ui_kv "Автозапуск" "$(ui_enabled_badge "$enabled")" 12
}

ui_bar() { # ui_bar ПРОЦЕНТ [ширина] [good] — шкала: <70% зелёная, <90% жёлтая, иначе красная (good — наоборот: чем больше, тем лучше)
  local pct=${1:-0} w=${2:-20} mode=${3:-} filled i col out="" level full="━" empty="─"
  if [[ ${4:-} == legacy ]]; then full="█"; empty="░"; fi
  [[ $pct =~ ^[0-9]{1,9}$ ]] || pct=0
  pct=$((10#$pct))
  [[ $w =~ ^[1-9][0-9]?$ ]] || w=1
  if (( pct > 100 )); then pct=100; fi
  filled=$(( (pct * w + 50) / 100 ))
  level=$pct
  if [[ $mode == good ]]; then level=$(( 100 - pct )); fi
  if (( level >= 90 )); then col=$C_RED; elif (( level >= 70 )); then col=$C_YELLOW; else col=$C_GREEN; fi
  out+="$col"
  for (( i = 0; i < filled; i++ )); do out+="$full"; done
  out+="$C_DIM"
  for (( i = filled; i < w; i++ )); do out+="$empty"; done
  out+="$C_RESET"
  printf '%s' "$out"
}

ui_meter() { # ui_meter "Метка" ПРОЦЕНТ "текст" — строка со шкалой
  local label=$1 pct=${2:-0} text=${3:-} bw room prefix
  [[ $pct =~ ^[0-9]{1,9}$ ]] || pct=0
  pct=$((10#$pct))
  bw=$(( UI_COMPACT ? 10 : 20 ))
  if (( UI_W < 40 || ${#label} > 7 || pct > 999 )); then
    ui_wrap "  " "$label" "    "
    bw=$((UI_W-15)); (( bw <= 20 )) || bw=20
    printf '    %s %s%d%%%s\n' "$(ui_bar "$pct" "$bw")" "$C_BOLD" "$pct" "$C_RESET"
    [[ -z $text ]] || ui_wrap "    " "$text" "    "
    return 0
  fi
  prefix="  $(ui_pad "$label" 7) $(ui_bar "$pct" "$bw") $(printf '%s%3d%%%s' "$C_BOLD" "$pct" "$C_RESET")  "
  room=$(( UI_W - $(ui_vlen "$prefix") ))
  if (( room < 8 )); then
    printf '%s\n' "$prefix"
    [[ -z $text ]] || ui_wrap "    " "$text" "    "
  else
    ui_wrap "$prefix" "$text" "    "
  fi
}

ui_human_kb() { # килобайты → 340K / 512M / 1.2G
  local kb=${1:-0} t
  if (( kb >= 1048576 )); then
    t=$(( kb * 10 / 1048576 )); printf '%d.%dG' $(( t / 10 )) $(( t % 10 ))
  elif (( kb >= 1024 )); then
    printf '%dM' $(( kb / 1024 ))
  else
    printf '%dK' "$kb"
  fi
}

ui_spin() { # ui_spin "Сообщение" команда… — команда выполняется под спиннером; вывод показывается только при ошибке
  local msg=$1 out rc pid i=0 frames='⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏'
  shift
  if [[ ! -t 1 ]]; then
    "$@"
    return $?
  fi
  out="$(mktemp)"
  "$@" >"$out" 2>&1 &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    printf '\r  %s%s%s %s' "$C_ACCENT" "${frames:$(( i % 10 )):1}" "$C_RESET" "$msg"
    i=$(( i + 1 ))
    sleep 0.1
  done
  wait "$pid"
  rc=$?
  printf '\r\e[K'
  if (( rc == 0 )); then
    printf '  %s✔%s %s\n' "$C_GREEN" "$C_RESET" "$msg"
  else
    printf '  %s✘%s %s\n' "$C_RED" "$C_RESET" "$msg"
    sed 's/^/    /' "$out"
  fi
  rm -f "$out"
  return $rc
}

# ── Заголовок экрана с «хлебными крошками» ──────────────────────────────────
header() { # header "Название экрана"
  local title=${1:-} caller=${FUNCNAME[1]:-} path="" i fn t leaf lastmenu=""
  if [[ -t 1 ]] && command -v clear >/dev/null 2>&1; then clear; fi
  UI_MENU_ITEMS=()
  ui_refresh_size

  printf '\n'
  ui_wrap "  ${C_BOLD}${C_ACCENT}" "VPS MENU${C_RESET}  ${C_DIM}v${APP_VERSION}${C_RESET}" "  "
  ui_wrap "  " "${OS_PRETTY} · ${UI_HOST}" "  " "$C_DIM"

  # путь по вложенным меню берём из стека вызовов
  for (( i = ${#FUNCNAME[@]} - 1; i >= 1; i-- )); do
    fn=${FUNCNAME[$i]:-}
    [[ -n $fn ]] || continue
    t=${MENU_TITLES[$fn]:-}
    if [[ -n $t ]]; then path+=" ${C_DIM}›${C_RESET} $t"; lastmenu=$t; fi
  done
  leaf="${title#[0-9]*. }"
  if [[ -n $lastmenu ]]; then leaf="${leaf#"$lastmenu: "}"; fi   # «SSH › SSH: параметры» → «SSH › параметры»
  if [[ -n $caller && -n ${MENU_TITLES[$caller]:-} ]] || [[ $caller == main_menu || $caller == main_menu_render || -z $leaf ]]; then leaf=""; fi
  if [[ -n $leaf ]]; then leaf=" ${C_DIM}›${C_RESET} ${C_BOLD}${leaf}${C_RESET}"; fi
  ui_wrap "  " "${C_DIM}vpsmenu${C_RESET}$path$leaf" "  "
  printf '\n'
}

menu_item() { # menu_item КЛЮЧ "Текст" — КЛЮЧ: цифра или буква; 0 («назад/выход») приглушён
  UI_MENU_ITEMS+=("$1")
  if [[ $1 == 0 ]]; then
    ui_wrap "$(printf '  %s%2s%s  ' "$C_DIM" "$1" "$C_RESET")" "$C_DIM$2$C_RESET" "      "
  else
    ui_wrap "$(printf '  %s%2s%s  ' "${C_BOLD}${C_ACCENT}" "$1" "$C_RESET")" "$2" "      "
  fi
}

badge() { # badge ok|warn|bad|off "текст"
  case $1 in
    ok)   printf '%s●%s %s' "$C_GREEN" "$C_RESET" "$2" ;;
    warn) printf '%s●%s %s' "$C_YELLOW" "$C_RESET" "$2" ;;
    bad)  printf '%s●%s %s' "$C_RED" "$C_RESET" "$2" ;;
    unknown) printf '%s?%s %s' "$C_CYAN" "$C_RESET" "$2" ;;
    *)    printf '%s○ %s%s' "$C_DIM" "$2" "$C_RESET" ;;
  esac
}

show_paged() { if [[ -t 1 ]] && command -v less >/dev/null 2>&1; then less -R -F -X; else cat; fi; }

# ══════════════════════════ Ввод: вопросы, подтверждения, выбор пункта меню ══════════════════════════

on_interrupt() { echo; warn "Прервано (Ctrl+C)."; exit 130; }

trap on_interrupt INT

trim() {
  local s=$1
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

ui_flush_input() { # выбрасывает «залежавшиеся» нажатия (например, Enter после выбора клавишей)
  [[ -t 0 ]] || return 0
  while IFS= read -rsn1 -t 0.002 _; do :; done
}

ui_swallow_enter() { IFS= read -rsn1 -t 0.01 _ || true; }

pause() {
  ui_flush_input
  if [[ -t 0 ]]; then
    hint "Нажми любую клавишу для продолжения…"
    IFS= read -rsn1 _ || true
    ui_swallow_enter
    echo
  else
    read -r -p "  Нажми Enter для продолжения… " _ || true
  fi
}

# Выбор пункта меню одной клавишей (без Enter). Цифры 10+ — вводом двух цифр подряд;
# буквы — горячие клавиши. Esc или q во вложенных меню = «назад». Для конвейера (не терминал) читает строку.
read_choice() {
  local k k2 it multi ctx=${FUNCNAME[1]:-}
  CHOICE=""
  if [[ ! -t 0 ]]; then
    read -r -p "  ❯ " CHOICE || { echo; exit 0; }
    CHOICE="$(trim "$CHOICE")"
    return 0
  fi
  ui_flush_input
  if [[ $ctx == main_menu ]]; then
    hint "Клавиша — выбрать · 0 или q — выход"
  else
    hint "Клавиша — выбрать · 0 или Esc — назад"
  fi
  while [[ -z $CHOICE ]]; do
    printf '  %s❯%s ' "$C_ACCENT" "$C_RESET"
    IFS= read -rsn1 k || { echo; exit 0; }
    case $k in
      "") ;;                                   # Enter без ввода — спросить снова
      $'\e')
        k2=""
        IFS= read -rsn2 -t 0.05 k2 || true
        while IFS= read -rsn1 -t 0.005 _; do :; done   # хвост escape-последовательности (стрелки и т.п.)
        if [[ -z $k2 ]]; then CHOICE=0; printf '0\n'; else printf '\r\e[K'; fi
        ;;
      [0-9])
        CHOICE=$k
        multi=0
        for it in "${UI_MENU_ITEMS[@]}"; do
          if [[ $it == "$k"?* ]]; then multi=1; fi
        done
        if (( multi )); then
          k2=""
          IFS= read -rsn1 -t 0.8 k2 || true
          if [[ $k2 =~ ^[0-9]$ ]]; then CHOICE+=$k2; fi
        fi
        printf '%s\n' "$CHOICE"
        ;;
      *)
        CHOICE=$k
        printf '%s\n' "$k"
        ;;
    esac
  done
  ui_swallow_enter
  if [[ $ctx != main_menu && $CHOICE == [qQ] ]]; then CHOICE=0; fi
}

ask() { # ask "Вопрос" ["по умолчанию"] → $ASK_RESULT
  local prompt=$1 default=${2:-} answer
  ui_flush_input
  if [[ -n $default ]]; then
    read -r -p "  $prompt [$default]: " answer || { echo; exit 0; }
  else
    read -r -p "  $prompt: " answer || { echo; exit 0; }
  fi
  ASK_RESULT="$(trim "${answer:-$default}")"
}

ask_re() { # ask_re "Вопрос" "по умолчанию" "regex" "текст ошибки"
  local prompt=$1 default=$2 re=$3 msg=$4
  while true; do
    ask "$prompt" "$default"
    if [[ $ASK_RESULT =~ $re ]]; then return 0; fi
    err "$msg"
  done
}

confirm() { # confirm "Вопрос" [Y|N] — одна клавиша (y/n или д/н), Enter = значение по умолчанию
  local prompt=$1 def=${2:-Y} hintstr ans
  if [[ $def == Y ]]; then hintstr='Y/n'; else hintstr='y/N'; fi
  if [[ ! -t 0 ]]; then
    while true; do
      read -r -p "  $prompt [$hintstr]: " ans || { echo; exit 0; }
      ans="${ans,,}"
      case "$ans" in
        "")          [[ $def == Y ]] && return 0 || return 1 ;;
        y|yes|д|да)  return 0 ;;
        n|no|н|нет)  return 1 ;;
        *)           warn "Ответь y/n (д/н)." ;;
      esac
    done
  fi
  ui_flush_input
  while true; do
    printf '  %s [%s]: ' "$prompt" "$hintstr"
    IFS= read -rsn1 ans || { echo; exit 0; }
    ans="${ans,,}"
    case "$ans" in
      "")      echo; [[ $def == Y ]] && return 0 || return 1 ;;
      y|д)     printf '%sда%s\n' "$C_GREEN" "$C_RESET"; ui_swallow_enter; return 0 ;;
      n|н|т)   printf '%sнет%s\n' "$C_YELLOW" "$C_RESET"; ui_swallow_enter; return 1 ;;
      *)       echo; warn "Нажми y/n (д/н) или Enter." ;;
    esac
  done
}

confirm_word() { # confirm_word "Вопрос" "слово" — для опасных действий
  local prompt=$1 word=$2 ans
  ui_flush_input
  read -r -p "  $prompt (введи «$word»): " ans || { echo; exit 0; }
  [[ "$(trim "${ans,,}")" == "$word" ]]
}

# Выполняет команду так, чтобы Ctrl+C прерывал только её, а не весь скрипт
run_interruptible() {
  local rc
  trap ':' INT
  "$@"; rc=$?
  trap on_interrupt INT
  echo
  return $rc
}

# ══════════════════════════ Системные утилиты: пакеты, службы, SSH-порты ══════════════════════════

cmd_exists()       { command -v "$1" >/dev/null 2>&1; }

is_pkg_installed() { dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q '^install ok installed$'; }

service_active()   { systemctl is-active --quiet "$1" >/dev/null 2>&1; }

service_enabled()  { systemctl is-enabled --quiet "$1" >/dev/null 2>&1; }

ufw_c()            { LC_ALL=C ufw "$@"; }   # вывод ufw переводится — для разбора берём английский

ufw_is_active()    { local s; cmd_exists ufw || return 1; s="$(ufw_c status 2>/dev/null)"; grep -q '^Status: active' <<<"$s"; }   # без конвейера: grep -q при pipefail мог давать ложный отказ (SIGPIPE)

valid_port() { [[ $1 =~ ^[0-9]{1,5}$ ]] && (( 10#$1 >= 1 && 10#$1 <= 65535 )); }

apt_update_once() {
  (( APT_UPDATED )) && return 0
  info "Обновляю списки пакетов (apt update)…"
  if apt_run update -q; then
    APT_UPDATED=1
  else
    err "apt update завершился с ошибкой. Проверь интернет и DNS."
    return 1
  fi
}

apt_install() {
  apt_update_once || return 1
  info "Устанавливаю: $*"
  if ! apt_run install -y -q "$@"; then
    err "Не удалось установить: $*"
    return 1
  fi
}

ensure_curl() {
  cmd_exists curl && return 0
  apt_install curl ca-certificates
}

download() { # download URL DEST
  curl -fsSL --retry 3 --connect-timeout 10 -o "$2" "$1"
}

ssh_service_name() { if systemctl cat ssh.service >/dev/null 2>&1; then echo ssh; else echo sshd; fi; }

sshd_snapshot() {
  [[ -d /run/sshd ]] || install -d -m 0755 /run/sshd 2>/dev/null || return 1
  sshd -T 2>/dev/null
}

sshd_effective() { # optional per-render snapshot; mutations always read live
  local data
  if [[ ${2+x} ]]; then data=$2; else data="$(sshd_snapshot)" || return 1; fi
  LC_ALL=C awk -v k="$1" 'tolower($1)==tolower(k) {print $2; exit}' <<<"$data"
}

detect_ssh_ports() {
  local output ports p
  if [[ ${1+x} ]]; then output=$1; else output="$(sshd_snapshot)" || return 1; fi
  ports="$(LC_ALL=C awk 'tolower($1)=="port" {print $2}' <<<"$output")" || return 1
  [[ -n $ports ]] || return 1
  # Validate before sorting: numeric sort can otherwise hide malformed duplicates.
  while IFS= read -r p; do valid_port "$p" || return 1; done <<<"$ports"
  ports="$(printf '%s\n' "$ports" | sort -un | tr '\n' ' ')" || return 1
  ports="$(trim "$ports")"
  [[ -n $ports ]] || return 1
  for p in $ports; do valid_port "$p" || return 1; done
  printf '%s\n' "$ports"
}

# The active socket can bind ports different from sshd_config.
ssh_socket_parse_ports() {
  local rows ports p
  rows="$(LC_ALL=C awk '
    {for(i=1;i<=NF;i++) if($i=="(Stream)") {
      if(i<2 || $(i-1)!~ /:[0-9]+$/) {bad=1;continue}
      v=$(i-1);sub(/^.*:/,"",v);print v
    }}
    END {if(bad)exit 1}' <<<"$1")" || return 1
  [[ -n $rows ]] || return 1
  while IFS= read -r p; do valid_port "$p" || return 1; done <<<"$rows"
  ports="$(printf '%s\n' "$rows" | sort -un | paste -sd' ')" || return 1
  [[ -n $ports ]] || return 1
  printf '%s\n' "$ports"
}

ssh_socket_ports() { # 0 active and parsed; 1 no active socket; 2 unreadable
  local socket raw
  for socket in ssh.socket sshd.socket; do
    if systemctl is-active --quiet "$socket" 2>/dev/null; then
      raw="$(systemctl show -p Listen --value "$socket" 2>/dev/null)" || return 2
      ssh_socket_parse_ports "$raw" || return 2
      return 0
    fi
  done
  return 1
}

ssh_access_ports() { # protect configured AND socket-activated ports
  local configured listening rc=0
  local -a ports=()
  configured="$(detect_ssh_ports)" || return 1
  listening="$(ssh_socket_ports)" || rc=$?
  (( rc < 2 )) || return 1
  read -r -a ports <<<"$configured $listening"
  sorted_ports "${ports[@]}"
}

ssh_port_change_preflight() {
  local listening rc=0
  listening="$(ssh_socket_ports)" || rc=$?
  (( rc == 1 )) && return 0
  (( rc == 0 )) && [[ $listening == "$1" ]]
}

# Ask the sudo policy about a specific harmless command; never execute it.
sudo_policy_allows() {
  LC_ALL=C sudo -n -l -U "$1" -u root -- /usr/bin/true >/dev/null 2>&1
}

user_in_sudo() { local g; g="$(id -nG "$1" 2>/dev/null | tr ' ' '\n')"; grep -qx sudo <<<"$g"; }

os_read() { # parse trusted OS release without executing shell code
  local file=${1:-/etc/os-release} key value
  OS_ID=""; OS_VERSION=""; OS_CODENAME=""; OS_PRETTY="Linux"
  [[ -r $file ]] || return 1
  while IFS='=' read -r key value; do
    if [[ $value == \"*\" || $value == \'*\' ]]; then value=${value:1:-1}; fi
    case $key in
      ID) OS_ID=$value ;;
      VERSION_ID) OS_VERSION=$value ;;
      VERSION_CODENAME) OS_CODENAME=$value ;;
      PRETTY_NAME) OS_PRETTY=$value ;;
    esac
  done <"$file"
}

os_target() { # 0 established, 1 compatibility candidate, 2 other
  case "$1:$2" in
    ubuntu:22.04|ubuntu:24.04) return 0 ;;
    ubuntu:26.04|ubuntu:26.10|debian:12|debian:13) return 1 ;;
    *) return 2 ;;
  esac
}

os_apt_endpoint() {
  case ${1:-$OS_ID} in
    debian) printf '%s\n' 'Debian apt|https://deb.debian.org/debian/' ;;
    ubuntu) printf '%s\n' 'Ubuntu apt|https://archive.ubuntu.com/ubuntu/' ;;
    *) return 1 ;;
  esac
}

os_pretty_init() { os_read /etc/os-release || true; }

host_missing_commands() {
  local tool
  for tool in apt-get dpkg-query systemctl flock timeout ip ss awk sed grep find sort tar gzip df du; do
    if ! cmd_exists "$tool"; then printf '%s\n' "$tool"; fi
  done
  return 0
}

ensure_sudo() {
  if ! cmd_exists sudo; then
    info "sudo отсутствует — устанавливаю пакет sudo."
    apt_install sudo || return 1
  fi
  cmd_exists sudo && getent group sudo >/dev/null 2>&1 || {
    err "sudo или группа sudo недоступны."; return 1
  }
}

reboot_state() { # 0 required, 1 no marker on Ubuntu, 2 unknown
  local marker=${1:-/var/run/reboot-required} distro=${2:-$OS_ID}
  [[ ! -f $marker ]] || return 0
  [[ $distro == ubuntu ]] && return 1
  return 2
}

check_os() {
  local support=0 missing
  os_read /etc/os-release || true
  os_target "$OS_ID" "$OS_VERSION" || support=$?
  if [[ ! -d /run/systemd/system ]]; then
    err "Не найден systemd — скрипт без него не работает."
    exit 1
  fi
  missing="$(host_missing_commands)"
  if [[ -n $missing ]]; then
    err "Отсутствуют обязательные системные команды: ${missing//$'\n'/, }"
    hint "На минимальном образе установи недостающие базовые пакеты (iproute2, util-linux, coreutils и др.)."
    exit 1
  fi
  case $support in
    1) hint "$OS_PRETTY (${OS_CODENAME:-?}) — новая целевая ОС; интеграционные проверки ещё не завершены." ;;
    2) warn "Совместимость с $OS_PRETTY не подтверждена."
       confirm "Продолжить на свой риск?" N || exit 1 ;;
  esac
}

apt_security_stats() { # APT simulation from LC_ALL=C: all and security candidates
  awk '/^Inst / {all++; if ($0 ~ /-security([\/:,[:space:]]|$)/ || $0 ~ /Debian-Security:/) sec++}
       END {print all+0,sec+0}'
}

apt_run() { DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get -o DPkg::Lock::Timeout=120 "$@"; }

# Simulate before removing anything; protect the SSH package family.
# Ubuntu 26.10's split GSSAPI/non-GSSAPI packages share configuration files.
apt_autoremove_safe() {
  local out
  out="$(LC_ALL=C apt-get -s autoremove "$@" 2>/dev/null)" || { err "Не удалось проверить список apt autoremove."; return 1; }
  if awk '$1=="Remv" || $1=="Purg" {if($2 ~ /^openssh($|[-:])/) bad=1} END{exit !bad}' <<<"$out"; then
    err "APT предлагает удалить пакет OpenSSH. Автоматическое удаление отменено."
    return 1
  fi
  apt_run autoremove "$@" -y -q
}

port_in_use() { [[ -n "$(ss -H -tln "sport = :$1" 2>/dev/null)" ]]; }

ports_listening() { # ждёт до 6 секунд, пока ВСЕ перечисленные порты начнут слушаться
  local p ok_all
  for _ in 1 2 3 4 5 6; do
    ok_all=1
    for p in "$@"; do port_in_use "$p" || ok_all=0; done
    (( ok_all )) && return 0
    sleep 1
  done
  return 1
}

# ══════════════════════════ Помощники: конфиг, бэкапы, версии ══════════════════════════

conf_get() { # conf_get КЛЮЧ — значение из /etc/vpsmenu.conf
  [[ -f $CONF_FILE ]] || return 0
  awk -F= -v k="$1" '$1 == k {sub(/^[^=]*=/, ""); print; exit}' "$CONF_FILE"
}

conf_set() { kv_write "$CONF_FILE" "$1" "$2" set 644; }

backup_prepare() { install -d -m 0700 "$BACKUP_DIR"; }

backup_files() { # backup_files ШАБЛОН → файлы из каталога бэкапов, свежие первыми
  find "$BACKUP_DIR" -maxdepth 1 -type f -name "$1" -printf '%T@ %p\n' 2>/dev/null | sort -rn | cut -d' ' -f2-
}

backup_create() { # backup_create ПРЕФИКС путь… → $BACKUP_RESULT
  local prefix=$1 p out
  BACKUP_RESULT=""
  shift
  local -a rel=()
  for p in "$@"; do
    if [[ -e $p ]]; then rel+=("${p#/}"); fi
  done
  if (( ${#rel[@]} == 0 )); then
    err "Нечего сохранять — ни один из файлов не найден."
    return 1
  fi
  backup_prepare || return 1
  out="$BACKUP_DIR/${prefix}-$(date +%Y%m%d-%H%M%S).tar.gz"
  [[ -e $out ]] && out="${out%.tar.gz}-$RANDOM.tar.gz"   # две копии в одну секунду не должны затирать друг друга
  if (umask 077; tar -czf "$out" -C / "${rel[@]}") && chmod 600 "$out"; then
    BACKUP_RESULT=$out
    while IFS= read -r p; do rm -f -- "$p" || warn "Не удалось удалить старую копию: $p"; done < <(backup_files "${prefix}-*.tar.gz" | tail -n +11)
    return 0
  fi
  rm -f "$out"
  err "Не удалось создать архив."
  return 1
}

backup_pick() { # backup_pick ШАБЛОН → $BACKUP_PICKED (интерактивный выбор из списка)
  local i=0 f
  local -a files=()
  mapfile -t files < <(backup_files "$1")
  if (( ${#files[@]} == 0 )); then
    warn "Подходящих файлов в $BACKUP_DIR нет."
    return 1
  fi
  for f in "${files[@]}"; do
    i=$((i + 1))
    printf '  %2d  %s  (%s)\n' "$i" "$(basename "$f")" "$(du -h "$f" | cut -f1)"
  done
  ask_re "Номер (Enter — отмена)" "" '^[0-9]*$' "Нужен номер из списка."
  [[ -z $ASK_RESULT ]] && return 1
  if (( 10#$ASK_RESULT < 1 || 10#$ASK_RESULT > ${#files[@]} )); then
    err "Нет такого номера."
    return 1
  fi
  BACKUP_PICKED="${files[$((10#$ASK_RESULT - 1))]}"
}

sorted_ports() { printf '%s\n' "$@" | sort -un | tr '\n' ' ' | sed 's/ $//'; }

version_gt() { [[ $1 != "$2" && "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n 1)" == "$1" ]]; }

script_version_of() { sed -n 's/^readonly APP_VERSION="\([0-9][0-9.]*\)".*/\1/p' "$1" | head -n 1; }

kv_get() { # kv_get ФАЙЛ КЛЮЧ
  [[ -f $1 ]] || return 0
  awk -F= -v k="$2" '$1 == k {sub(/^[^=]*=/, ""); print; exit}' "$1"
}

kv_write() ( # lock and replace a complete file; no sed interpolation
  local file=$1 key=$2 value=$3 action=$4 mode=$5 dir tmp=""
  [[ $key =~ ^[A-Za-z_][A-Za-z0-9_]*$ && $value != *$'\n'* && $value != *$'\r'* ]] || return 1
  dir="$(dirname -- "$file")" || return 1
  [[ -d $dir ]] || install -d -m 0755 "$dir" || return 1
  exec 8>"$file.lock" || return 1
  flock -x -w 5 8 || return 1
  if [[ $action == del && ! -e $file ]]; then return 0; fi
  tmp="$(mktemp "$dir/.vpsmenu-kv.XXXXXX")" || return 1
  trap 'rm -f -- "$tmp"' EXIT
  local input=/dev/null
  [[ ! -e $file ]] || input=$file
  if ! VPSMENU_KV_KEY="$key" VPSMENU_KV_VALUE="$value" VPSMENU_KV_ACTION="$action" awk '
    BEGIN {k=ENVIRON["VPSMENU_KV_KEY"]; v=ENVIRON["VPSMENU_KV_VALUE"]; a=ENVIRON["VPSMENU_KV_ACTION"]}
    index($0,k "=")==1 {if (!seen++ && a=="set") print k "=" v; next}
    {print}
    END {if (!seen && a=="set") print k "=" v}
  ' "$input" >"$tmp"; then return 1; fi
  if [[ -e $file ]]; then chmod --reference="$file" "$tmp" || return 1; else chmod "$mode" "$tmp" || return 1; fi
  mv -fT -- "$tmp" "$file"
)

kv_set() { kv_write "$1" "$2" "$3" set 600; }
kv_del() { kv_write "$1" "$2" "" del 600; }

reboot_prompt() {
  [[ -f /var/run/reboot-required ]] || return 0
  echo
  warn "Требуется перезагрузка (обновилось ядро или системные библиотеки)."
  if [[ -f /var/run/reboot-required.pkgs ]]; then sed 's/^/    /' /var/run/reboot-required.pkgs; fi
  hint "Перезагрузка прервёт SSH-сессию; контейнеры с restart: always поднимутся сами."
  if confirm "Перезагрузить сервер сейчас?" N; then
    info "Перезагружаю…"
    systemctl reboot
    sleep 5
  fi
}

# ══════════════════════════ Пользователь с sudo ══════════════════════════

mod_user_create() {
  header "1. Пользователь с правами sudo"
  ask_re "Имя нового пользователя" "" "$USERNAME_RE" \
    "Допустимо: a-z, 0-9, _ и -, начинать с буквы, до 32 символов."
  if ! user_setup "$ASK_RESULT" ask; then pause; return 1; fi
  echo
  warn "Дальше НЕ закрывай эту сессию. Открой второе окно терминала и проверь:"
  hint "ssh $ASK_RESULT@<IP-сервера>   — вход проходит"
  hint "sudo -v                  — sudo работает"
  hint "Только после этого переходи к пункту 2 (запрет входа root)."
  pause
}

user_setup() { # user_setup ИМЯ [copy_keys: ask|1|0]
  local user=$1 copy=${2:-ask}
  if [[ $user == root ]]; then err "root — не новый пользователь."; return 1; fi
  if [[ ! $user =~ $USERNAME_RE ]]; then err "Недопустимое имя пользователя: $user"; return 1; fi

  ensure_sudo || return 1
  if ! cmd_exists adduser; then apt_install adduser || return 1; fi
  step "Создание пользователя"
  if id "$user" >/dev/null 2>&1; then
    warn "Пользователь '$user' уже существует — создание пропущено."
  else
    info "Сейчас adduser попросит задать пароль и данные (данные можно пропускать Enter)."
    if ! adduser "$user"; then err "adduser завершился с ошибкой."; return 1; fi
    if ! id "$user" >/dev/null 2>&1; then err "Пользователь не появился в системе."; return 1; fi
    ok "Пользователь '$user' создан."
  fi

  local pst
  pst="$(LC_ALL=C passwd -S "$user" 2>/dev/null | awk '{print $2}')"
  if [[ $pst != P ]]; then
    warn "У '$user' не задан пароль (статус: ${pst:-?}); для sudo он обычно нужен."
    if confirm "Задать пароль сейчас?" Y; then passwd "$user"; fi
  fi

  step "Права sudo"
  local sudo_group
  sudo_group="$(user_sudo_group)"
  if user_in_sudo "$user"; then
    ok "'$user' уже имеет права sudo."
  elif usermod -aG "$sudo_group" "$user"; then
    ok "'$user' добавлен в группу $sudo_group."
  else
    err "Не удалось добавить в группу $sudo_group."; return 1
  fi

  step "Проверка"
  id "$user"
  echo "  groups: $(groups "$user")"
  if user_in_sudo "$user"; then ok "'$user' состоит в группе sudo."; else err "'$user' НЕ в группе sudo."; return 1; fi
  if sudo_policy_allows "$user"; then
    ok "Политика sudo разрешает тестовую команду от root. Проверь sudo -v после входа."
  else
    err "Политика sudo не подтвердила тестовую команду для '$user' — проверь sudoers."; return 1
  fi

  local home grp do_copy=0
  home="$(getent passwd "$user" | cut -d: -f6)"
  grp="$(id -gn "$user")"
  if [[ -s /root/.ssh/authorized_keys && ! -s "$home/.ssh/authorized_keys" ]]; then
    case $copy in
      1) do_copy=1 ;;
      0) ;;
      *)
        echo
        info "У root есть SSH-ключи, а у '$user' их нет."
        hint "Если на сервере вход только по ключам, без копирования ты не сможешь зайти новым пользователем."
        if confirm "Скопировать ключи root пользователю '$user'?" Y; then do_copy=1; fi
        ;;
    esac
    if (( do_copy )); then
      if install -d -m 700 -o "$user" -g "$grp" "$home/.ssh" &&
         install -m 600 -o "$user" -g "$grp" /root/.ssh/authorized_keys "$home/.ssh/authorized_keys"; then
        ok "SSH-ключи root скопированы пользователю '$user'."
      else
        err "Не удалось скопировать ключи."
      fi
    fi
  fi
  return 0
}

# ── Управление локальными пользователями ────────────────────────────────────
user_login_name() {
  local name="${SUDO_USER:-}"
  [[ -n $name ]] || name="$(who am i 2>/dev/null | awk 'NR==1 {print $1}')"
  [[ -n $name ]] || name="$(logname 2>/dev/null || true)"
  [[ -n $name ]] || name="$(id -un 2>/dev/null || echo root)"
  printf '%s' "$name"
}

user_is_managed_account() {
  local uid=$1 shell=$2
  [[ $uid =~ ^[0-9]+$ ]] || return 1
  (( uid >= 1000 && uid < 60000 )) || return 1
  case $shell in */nologin|*/false|/bin/sync|/usr/bin/sync|'') return 1 ;; esac
  return 0
}

user_sudo_status() {
  local name=$1 groups out rc
  groups="$(id -nG "$name" 2>/dev/null || true)"
  case " $groups " in
    *" sudo "*|*" wheel "*) echo yes; return 0 ;;
  esac
  command -v sudo >/dev/null 2>&1 || { echo unknown; return 0; }
  out="$(LC_ALL=C sudo -n -l -U "$name" 2>/dev/null)"; rc=$?
  if grep -E '^User .+ may run the following commands' <<<"$out" >/dev/null; then echo yes
  elif grep -iE 'not allowed to run sudo|is not allowed to run' <<<"$out" >/dev/null; then echo no
  elif (( rc == 0 )) && grep -E '^\s*\([^)]*\)' <<<"$out" >/dev/null; then echo yes
  else echo unknown
  fi
}
user_is_sudo_admin() { [[ $(user_sudo_status "$1") == yes ]]; }

user_list_accounts() {
  local name uid home shell sudo_state marker current
  current="$(user_login_name)"
  ui_section "Учётные записи"
  if (( ! UI_COMPACT )); then
    ui_table_line "$(printf '%-18s %-7s %-10s %s' "Пользователь" "UID" "sudo" "Домашний каталог")"
    hr
  fi
  while IFS=: read -r name _ uid _ _ home shell; do
    user_is_managed_account "$uid" "$shell" || continue
    sudo_state="$(user_sudo_status "$name")"; marker=""
    [[ $name == "$current" ]] && marker=" ← текущий"
    case $sudo_state in yes) sudo_state="да" ;; no) sudo_state="нет" ;; *) sudo_state="неизвестно" ;; esac
    local row
    row="$(printf '%-18s %-7s %-10s %s%s' "$name" "$uid" "$sudo_state" "$home" "$marker")"
    if (( UI_COMPACT || ${#row}+2 > UI_W || ${#name}>18 || ${#uid}>7 )); then
      ui_wrap "  " "$C_BOLD$name$C_RESET$marker" "    "
      ui_wrap "    " "UID: $uid · sudo: $sudo_state" "    "
      ui_wrap "    " "Дом: $home" "    "
    else
      ui_table_line "$row"
    fi
  done < <(getent passwd)
}

user_has_active_session() {
  local name=$1
  who 2>/dev/null | awk -v u="$name" '$1 == u {found=1} END {exit !found}' && return 0
  if command -v loginctl >/dev/null 2>&1; then
    loginctl list-sessions --no-legend 2>/dev/null | awk -v u="$name" '$3 == u {found=1} END {exit !found}' && return 0
  fi
  return 1
}

user_delete_account() {
  local name=$1 entry uid home shell current admin_count=0 candidate
  local remove_home=0
  entry="$(getent passwd "$name" 2>/dev/null)"
  [[ -n $entry ]] || { err "Пользователь '$name' не найден."; return 1; }
  IFS=: read -r name _ uid _ _ home shell <<<"$entry"
  if [[ $name == root || $uid == 0 ]]; then
    err "Удаление root и любых аккаунтов с UID 0 запрещено."; return 1
  fi
  if ! user_is_managed_account "$uid" "$shell"; then
    err "Это системная или неинтерактивная учётная запись. Удаление запрещено."; return 1
  fi
  current="$(user_login_name)"
  if [[ $name == "$current" || $name == "${SUDO_USER:-}" || $name == "$(id -un 2>/dev/null)" ]]; then
    err "Нельзя удалить пользователя текущей сессии или пользователя, от имени которого запущен sudo."; return 1
  fi
  if user_has_active_session "$name"; then
    err "У '$name' есть активная сессия. Заверши её вручную и повтори попытку."; return 1
  fi
  if ps -u "$uid" -o pid= 2>/dev/null | grep -E '[0-9]' >/dev/null; then
    err "У '$name' ещё работают процессы. Останови их вручную и повтори попытку."; return 1
  fi
  while IFS=: read -r candidate _ uid _ _ _ shell; do
    user_is_managed_account "$uid" "$shell" || continue
    if user_is_sudo_admin "$candidate"; then admin_count=$((admin_count + 1)); fi
  done < <(getent passwd)
  if user_is_sudo_admin "$name" && (( admin_count <= 1 )); then
    err "Это последний обычный пользователь с правами sudo. Сначала создай и проверь другого администратора."; return 1
  fi
  echo
  warn "Будет удалена учётная запись '$name' (UID $uid)."
  hint "Файлы вне домашнего каталога автоматически удаляться не будут."
  if confirm "Также удалить домашний каталог $home?" N; then remove_home=1; fi
  if ! confirm_word "Для подтверждения удаления" "УДАЛИТЬ"; then info "Удаление отменено."; return 1; fi
  if (( remove_home )); then
    if command -v deluser >/dev/null 2>&1; then deluser --remove-home "$name"; else userdel -r "$name"; fi
  else
    if command -v deluser >/dev/null 2>&1; then deluser "$name"; else userdel "$name"; fi
  fi
  if [[ $? -ne 0 ]]; then err "Не удалось удалить '$name'. Проверь процессы пользователя и системные ограничения."; return 1; fi
  ok "Пользователь '$name' удалён."
}

mod_user_list() {
  header "Пользователи сервера"
  ui_kv "Вход" "$(user_login_name)" 10
  ui_kv "Выполняется" "$(id -un 2>/dev/null || echo unknown)" 10
  echo
  user_list_accounts
  echo
  hint "Права sudo определяются по группам и доступным правилам sudoers."
  pause
}

mod_user_manager() {
  while true; do
    header "Пользователи"
    ui_kv "Текущий вход" "$(user_login_name)" 14
    ui_kv "Эффективный" "$(id -un 2>/dev/null || echo unknown)" 14
    echo
    menu_item 1 "Создать пользователя с sudo"
    menu_item 2 "Список пользователей и права sudo"
    menu_item 3 "Удалить пользователя"
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      1) mod_user_create ;;
      2) mod_user_list ;;
      3)
        header "Удаление пользователя"
        user_list_accounts
        echo
        ask_re "Имя пользователя для удаления (Enter — отмена)" "" '^$|^[a-z_][a-z0-9_-]{0,31}$' "Недопустимое имя пользователя."
        if [[ -n $ASK_RESULT ]]; then user_delete_account "$ASK_RESULT"; pause; fi
        ;;
      0) return 0 ;;
      *) warn "Нет такого пункта."; sleep 1 ;;
    esac
  done
}
mod_user() { mod_user_manager; }

# ══════════════════════════ Расширенное управление пользователями ══════════════════════════
# Этот модуль загружается после 40-user.sh и расширяет его менеджер.

user_sudo_group() {
  if getent group sudo >/dev/null 2>&1; then printf '%s' sudo
  elif getent group wheel >/dev/null 2>&1; then printf '%s' wheel
  else printf '%s' sudo
  fi
}

user_password_code() {
  LC_ALL=C passwd -S "$1" 2>/dev/null | awk 'NR == 1 {print $2}'
}
user_password_status() {
  local status
  status="$(user_password_code "$1")"
  case $status in
    P) printf 'Установлен' ;;
    L|LK) printf 'Заблокирован' ;;
    NP) printf 'Без пароля' ;;
    *) printf 'Неизвестно' ;;
  esac
}

user_is_current_account() {
  local name=$1 current effective sudo_user
  current="$(user_login_name)"
  effective="$(id -un 2>/dev/null || true)"
  sudo_user="$(printenv SUDO_USER 2>/dev/null || true)"
  [[ $name == "$current" || $name == "$effective" || ( -n $sudo_user && $name == "$sudo_user" ) ]]
}

user_admin_count() {
  local candidate candidate_uid candidate_shell count=0
  while IFS=: read -r candidate _ candidate_uid _ _ _ candidate_shell; do
    user_is_managed_account "$candidate_uid" "$candidate_shell" || continue
    if user_is_sudo_admin "$candidate"; then count=$((count + 1)); fi
  done < <(getent passwd)
  printf '%s' "$count"
}

user_set_sudo() {
  local name=$1 status group groups found=0 admin_count
  status="$(user_sudo_status "$name")"
  groups="$(id -nG "$name" 2>/dev/null || true)"
  if [[ $status != yes ]]; then
    ensure_sudo || return 1
    group="$(user_sudo_group)"
    if ! getent group "$group" >/dev/null 2>&1; then err "Группа $group не найдена."; return 1; fi
    if usermod -aG "$group" "$name"; then
      ok "'$name' добавлен в группу $group. Новые права вступят в силу при следующем входе."
      return 0
    fi
    err "Не удалось добавить '$name' в группу $group."
    return 1
  fi
  admin_count="$(user_admin_count)"
  if (( admin_count <= 1 )); then err "Нельзя забрать sudo у последнего обычного администратора."; return 1; fi
  for group in sudo wheel; do
    case " $groups " in
      *" $group "*)
        found=1
        if ! gpasswd -d "$name" "$group"; then err "Не удалось удалить '$name' из группы $group."; return 1; fi
        ;;
    esac
  done
  if (( ! found )); then
    warn "'$name' получает sudo не через группы. Проверь отдельные правила /etc/sudoers."
    return 1
  fi
  if user_is_sudo_admin "$name"; then
    warn "Группы sudo/wheel очищены, но у '$name' остались права через sudoers или другое правило."
  else
    ok "Права через группы sudo/wheel у '$name' отозваны."
  fi
}

user_reset_password() {
  local name=$1
  info "Пароль вводится интерактивно командой passwd и не сохраняется скриптом."
  if passwd "$name"; then ok "Пароль пользователя '$name' обновлён."
  else err "Не удалось изменить пароль '$name'."; return 1
  fi
}

user_toggle_password_lock() {
  local name=$1 status
  status="$(user_password_code "$name")"
  case $status in
    L|LK)
      if passwd -u "$name"; then
        status="$(user_password_code "$name")"
        if [[ $status == NP ]]; then
          passwd -l "$name" >/dev/null 2>&1 || true
          err "У аккаунта нет установленного пароля. Блокировка восстановлена; сначала задай пароль."
          return 1
        fi
        if [[ $status == P ]]; then ok "Парольная блокировка '$name' снята."
        else err "Не удалось подтвердить снятие блокировки (статус: $status)."; return 1
        fi
      else
        err "Не удалось разблокировать пароль. Возможно, у аккаунта нет действующего пароля."
        return 1
      fi
      ;;
    P|NP)
      if user_is_current_account "$name"; then err "Нельзя блокировать пароль текущего пользователя."; return 1; fi
      if passwd -l "$name"; then
        ok "Пароль '$name' заблокирован. Вход по SSH-ключу этим действием не отключается."
      else
        err "Не удалось заблокировать пароль '$name'."; return 1
      fi
      ;;
    *) err "Не удалось определить состояние пароля '$name' (статус: $status)."; return 1 ;;
  esac
}

user_add_ssh_key() {
  local name=$1 key
  if ! declare -F ssh_addkey_apply >/dev/null 2>&1; then err "Модуль добавления SSH-ключей недоступен."; return 1; fi
  hint "Вставь именно публичный ключ из файла .pub. Приватный ключ никогда не отправляй."
  ask "Публичный SSH-ключ одной строкой (Enter — отмена)"
  key=$ASK_RESULT
  if [[ -z $key ]]; then info "Отменено."; return 0; fi
  ssh_addkey_apply "$name" "$key"
}

user_list_accounts() {
  local name uid home shell sudo_state password_state marker current index=0
  current="$(user_login_name)"
  if (( UI_COMPACT )); then
    ui_section "Пользователи"
  else
    ui_table_line "$(printf '%-3s %-16s %-6s %-7s %-15s %s' "#" "Пользователь" "UID" "sudo" "Пароль" "Домашний каталог")"
    hr
  fi
  while IFS=: read -r name _ uid _ _ home shell; do
    user_is_managed_account "$uid" "$shell" || continue
    index=$((index + 1))
    sudo_state="$(user_sudo_status "$name")"
    password_state="$(user_password_status "$name")"
    marker=""
    [[ $name == "$current" ]] && marker=" ← текущий"
    case $sudo_state in yes) sudo_state="да" ;; no) sudo_state="нет" ;; *) sudo_state="?" ;; esac
    local row
    row="$(printf '%-3s %-16s %-6s %-7s %-15s %s%s' "$index" "$name" "$uid" "$sudo_state" "$password_state" "$home" "$marker")"
    if (( UI_COMPACT || ${#row}+2>UI_W || ${#name}>16 || ${#uid}>6 || ${#password_state}>15 )); then
      ui_numbered "$index" "$name$marker"
      ui_wrap "    " "UID: $uid · sudo: $sudo_state · пароль: $password_state" "    "
      ui_wrap "    " "Дом: $home" "    "
    else
      ui_table_line "$row"
    fi
  done < <(getent passwd)
  (( index > 0 ))
}

user_pick_account() {
  local title name uid home shell choice index=0 count=0
  local -a names=()
  USER_PICKED=""
  title=$1
  [[ -n $title ]] || title="Выбор пользователя"
  header "$title"
  while IFS=: read -r name _ uid _ _ home shell; do
    user_is_managed_account "$uid" "$shell" || continue
    names+=("$name")
    count=$((count + 1))
  done < <(getent passwd)
  if (( count == 0 )); then warn "Обычных интерактивных пользователей не найдено."; pause; return 1; fi
  if (( UI_COMPACT )); then
    ui_section "Пользователи"
  else
    ui_table_line "$(printf '%-3s %-18s %-8s %-15s %s' "#" "Пользователь" "sudo" "Пароль" "Домашний каталог")"
    hr
  fi
  while (( index < count )); do
    name=${names[$index]}
    case $(user_sudo_status "$name") in yes) choice="да" ;; no) choice="нет" ;; *) choice="?" ;; esac
    local password home row
    password="$(user_password_status "$name")"
    home="$(getent passwd "$name" | cut -d: -f6)"
    row="$(printf '%-3s %-18s %-8s %-15s %s' "$((index + 1))" "$name" "$choice" "$password" "$home")"
    if (( UI_COMPACT || ${#row}+2>UI_W || ${#name}>18 || ${#password}>15 )); then
      ui_numbered "$((index + 1))" "$name"
      ui_wrap "    " "sudo: $choice · пароль: $password" "    "
      ui_wrap "    " "Дом: $home" "    "
    else
      ui_table_line "$row"
    fi
    index=$((index + 1))
  done
  echo
  ask "Номер пользователя (Enter — отмена)"
  choice=$ASK_RESULT
  if [[ -z $choice ]]; then info "Отменено."; return 1; fi
  if [[ ! $choice =~ ^[0-9]+$ ]] || (( choice < 1 || choice > count )); then err "Нет пользователя с таким номером."; return 1; fi
  USER_PICKED=${names[$((choice - 1))]}
}

user_delete_account() {
  local name=$1 entry uid home shell admin_count
  local remove_home=0
  entry="$(getent passwd "$name" 2>/dev/null)"
  [[ -n $entry ]] || { err "Пользователь '$name' не найден."; return 1; }
  IFS=: read -r name _ uid _ _ home shell <<<"$entry"
  if [[ $name == root || $uid == 0 ]]; then err "Удаление root и любых аккаунтов с UID 0 запрещено."; return 1; fi
  if ! user_is_managed_account "$uid" "$shell"; then err "Это системная или неинтерактивная учётная запись. Удаление запрещено."; return 1; fi
  if user_is_current_account "$name"; then err "Нельзя удалить пользователя текущей сессии или пользователя, от имени которого запущен sudo."; return 1; fi
  if user_has_active_session "$name"; then err "У '$name' есть активная сессия. Заверши её вручную и повтори попытку."; return 1; fi
  if ps -u "$uid" -o pid= 2>/dev/null | grep -E '[0-9]' >/dev/null; then
    err "У '$name' ещё работают процессы. Останови их вручную и повтори попытку."
    return 1
  fi
  admin_count="$(user_admin_count)"
  if user_is_sudo_admin "$name" && (( admin_count <= 1 )); then
    err "Это последний обычный пользователь с правами sudo. Сначала создай и проверь другого администратора."
    return 1
  fi
  echo
  warn "Будет удалена учётная запись '$name' (UID $uid)."
  hint "Файлы вне домашнего каталога автоматически удаляться не будут."
  if confirm "Также удалить домашний каталог $home?" N; then remove_home=1; fi
  if ! confirm_word "Для подтверждения удаления" "delete"; then info "Удаление отменено."; return 1; fi
  if (( remove_home )); then
    if command -v deluser >/dev/null 2>&1; then
      if deluser --remove-home "$name"; then ok "Пользователь '$name' удалён."; else err "Не удалось удалить '$name'."; return 1; fi
    else
      if userdel -r "$name"; then ok "Пользователь '$name' удалён."; else err "Не удалось удалить '$name'."; return 1; fi
    fi
  else
    if command -v deluser >/dev/null 2>&1; then
      if deluser "$name"; then ok "Пользователь '$name' удалён."; else err "Не удалось удалить '$name'."; return 1; fi
    else
      if userdel "$name"; then ok "Пользователь '$name' удалён."; else err "Не удалось удалить '$name'."; return 1; fi
    fi
  fi
}

user_show_details() {
  local name=$1 entry uid home shell sudo_state
  entry="$(getent passwd "$name" 2>/dev/null)" || return 1
  [[ -n $entry ]] || return 1
  IFS=: read -r name _ uid _ _ home shell <<<"$entry"
  sudo_state="$(user_sudo_status "$name")"
  case $sudo_state in yes) sudo_state="Да" ;; no) sudo_state="Нет" ;; *) sudo_state="Неизвестно" ;; esac
  ui_kv "Пользователь" "$name" 14
  ui_kv "UID" "$uid" 14
  ui_kv "Вход" "$(user_login_name)" 14
  ui_kv "Выполняется" "$(id -un 2>/dev/null || echo unknown)" 14
  ui_kv "sudo" "$sudo_state" 14
  ui_kv "Пароль" "$(user_password_status "$name")" 14
  ui_kv "Домашний каталог" "$home" 14
  ui_kv "Shell" "$shell" 14
}

mod_user_list() {
  header "Пользователи сервера"
  ui_kv "Вход" "$(user_login_name)" 10
  ui_kv "Выполняется" "$(id -un 2>/dev/null || echo unknown)" 10
  echo
  user_list_accounts || warn "Список пользователей пуст."
  echo
  hint "passwd -S: P — пароль установлен, L — заблокирован, NP — пароль отсутствует."
  hint "Блокировка пароля не отключает вход по SSH-ключу."
  pause
}

mod_user_account_menu() {
  local name=$1 status
  while true; do
    header "Управление пользователем"
    user_show_details "$name" || { err "Пользователь '$name' больше не существует."; pause; return 1; }
    echo
    menu_item 1 "Сбросить пароль"
    menu_item 2 "Выдать / забрать sudo"
    status="$(user_password_code "$name")"
    case $status in L|LK) menu_item 3 "Разблокировать пароль" ;; *) menu_item 3 "Заблокировать пароль" ;; esac
    menu_item 4 "Добавить SSH-ключ"
    menu_item 5 "Удалить пользователя"
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      1) user_reset_password "$name"; pause ;;
      2) user_set_sudo "$name"; pause ;;
      3) user_toggle_password_lock "$name"; pause ;;
      4) user_add_ssh_key "$name"; pause ;;
      5) user_delete_account "$name"; pause; return 0 ;;
      0) return 0 ;;
      *) warn "Нет такого пункта."; sleep 1 ;;
    esac
  done
}

mod_user_manager() {
  while true; do
    header "Менеджер пользователей"
    ui_kv "Текущий вход" "$(user_login_name)" 14
    ui_kv "Эффективный" "$(id -un 2>/dev/null || echo unknown)" 14
    echo
    menu_item 1 "Создать пользователя с sudo"
    menu_item 2 "Список пользователей"
    menu_item 3 "Управление пользователем"
    menu_item 4 "Удалить пользователя"
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      1) mod_user_create ;;
      2) mod_user_list ;;
      3) if user_pick_account "Выбор пользователя"; then mod_user_account_menu "$USER_PICKED"; fi ;;
      4) if user_pick_account "Выбор пользователя для удаления"; then user_delete_account "$USER_PICKED"; pause; fi ;;
      0) return 0 ;;
      *) warn "Нет такого пункта."; sleep 1 ;;
    esac
  done
}
mod_user() { mod_user_manager; }

# ══════════════════════════ SSH: root, ключи, пароль, порт ══════════════════════════

ssh_rollback() { # restore only the file this operation actually changes
  cp -a "$1" "$SSHD_CONFIG" || return 1
  ok "sshd_config восстановлен из $1"
}

mod_ssh_disable_root() {
  header "2. SSH: запрет входа под root"
  if ! cmd_exists sshd; then
    err "OpenSSH-сервер не найден."; pause; return 1
  fi

  local cur
  cur="$(sshd_effective permitrootlogin)" || { err "Не удалось прочитать конфигурацию SSH."; pause; return 1; }
  [[ -n $cur ]] || { err "PermitRootLogin не определён — изменений нет."; pause; return 1; }
  info "Сейчас PermitRootLogin = ${cur:-неизвестно}"
  if [[ $cur == no ]]; then
    ok "Вход под root уже запрещён — менять нечего."
    pause; return 0
  fi

  step "Предварительные проверки"
  local -a admins=()
  mapfile -t admins < <(getent group sudo | cut -d: -f4 | tr ',' '\n' | sed '/^$/d')
  if (( ${#admins[@]} == 0 )); then
    err "Нет ни одного пользователя в группе sudo. Сначала выполни пункт 1."
    pause; return 1
  fi
  ok "Пользователи с sudo: ${admins[*]}"

  local pass_auth
  pass_auth="$(sshd_effective passwordauthentication)" || { err "Не удалось прочитать параметры входа SSH."; pause; return 1; }
  [[ $pass_auth == yes || $pass_auth == no ]] || { err "PasswordAuthentication не определён — изменений нет."; pause; return 1; }
  info "Вход по паролю (PasswordAuthentication): ${pass_auth:-?}"
  if [[ $pass_auth == no ]]; then
    local any_key=0 u h
    for u in "${admins[@]}"; do
      h="$(getent passwd "$u" | cut -d: -f6)"
      if [[ -s "$h/.ssh/authorized_keys" ]]; then any_key=1; fi
    done
    if (( ! any_key )); then
      err "Вход по паролю выключен, и ни у одного sudo-пользователя нет SSH-ключа."
      err "После запрета root ты потеряешь доступ к серверу. Операция остановлена."
      hint "Сначала скопируй ключи пользователю (пункт 1) или добавь свой ключ в ~/.ssh/authorized_keys."
      pause; return 1
    fi
    ok "У sudo-пользователя есть SSH-ключ."
  fi

  echo
  warn "НЕ закрывай текущую SSH-сессию до конца проверки!"
  hint "В ОТДЕЛЬНОМ окне терминала убедись, что:"
  hint "  1) ssh <пользователь>@<IP> — вход проходит"
  hint "  2) sudo -v — команда sudo работает"
  if ! confirm_word "Проверил(а) вход нового пользователя и sudo?" "да"; then
    info "Отменено. Изменений не вносилось."; pause; return 0
  fi

  step "Внесение изменений"
  local bak
  bak="${SSHD_CONFIG}.bak.$(date +%Y%m%d-%H%M%S)"
  if ! cp -a "$SSHD_CONFIG" "$bak"; then
    err "Не удалось сделать резервную копию."; pause; return 1
  fi
  ok "Резервная копия: $bak"

  # Set the global directive before Include. Do not rewrite Match blocks
  # or overwrite an administrator's existing drop-in.
  if ! sed -i '1i PermitRootLogin no' "$SSHD_CONFIG"; then
    err "Не удалось записать конфигурацию SSH."
    ssh_rollback "$bak" || err "Не удалось восстановить $bak."
    pause; return 1
  fi
  local out
  if ! out="$(sshd -t 2>&1)"; then
    err "Конфиг не прошёл проверку (sshd -t):"; echo "$out"
    ssh_rollback "$bak" || err "Не удалось восстановить $bak."
    pause; return 1
  fi

  if [[ "$(sshd_effective permitrootlogin)" != no ]]; then
    err "Не удалось добиться PermitRootLogin no. Откатываю."
    ssh_rollback "$bak"; pause; return 1
  fi
  ok "Глобальная конфигурация: PermitRootLogin no"
  hint "Правила Match могут задавать отдельные условия; проверяй вход в новом сеансе."

  local svc
  svc="$(ssh_service_name)"
  if ssh_apply_auth; then
    ok "Настройки SSH применены."
  else
    err "Не удалось применить настройки SSH — откатываю изменения."
    ssh_rollback "$bak"; ssh_apply_auth || err "Откат SSH не подтверждён."
    pause; return 1
  fi
  if service_active "$svc" || service_active ssh.socket || service_active sshd.socket; then
    ok "SSH работает."
  else
    err "Ни служба, ни сокет SSH не активны!"; pause; return 1
  fi

  echo
  warn "Текущую сессию пока не закрывай: открой НОВОЕ окно и проверь вход пользователем."
  hint "Если что-то пошло не так — меню SSH → «Откатить изменения»."
  pause
}

mod_ssh_show() {
  header "SSH: текущие параметры"
  if ! cmd_exists sshd; then err "OpenSSH-сервер не найден."; pause; return 1; fi
  install -d -m 0755 /run/sshd 2>/dev/null
  local k label value snapshot
  snapshot="$(sshd_snapshot)" || { err "Не удалось прочитать конфигурацию SSH (sshd -T)."; pause; return 1; }
  ui_section "Параметры OpenSSH"
  for k in port permitrootlogin passwordauthentication pubkeyauthentication; do
    case $k in
      port) label="Порты" ;;
      permitrootlogin) label="Вход root" ;;
      passwordauthentication) label="Пароль" ;;
      pubkeyauthentication) label="SSH-ключи" ;;
    esac
    if [[ $k == port ]]; then
      value="$(detect_ssh_ports "$snapshot")" || value=""
    else
      value="$(sshd_effective "$k" "$snapshot")"
    fi
    ui_kv "$label" "${value:-Неизвестно}" 12
  done
  ui_section "Состояние службы"
  local svc; svc="$(ssh_service_name)"
  ui_kv "Юнит" "$svc" 12
  ui_kv "Служба" "$(ui_service_badge "$(systemctl is-active "$svc" 2>/dev/null)")" 12
  [[ -f $SSH_DROPIN ]] && ui_kv "Drop-in" "$SSH_DROPIN" 12
  pause
}

mod_ssh_restore() {
  header "SSH: откат изменений"
  local latest
  latest="$(ls -1t "${SSHD_CONFIG}".bak.* 2>/dev/null | head -n 1)"
  if [[ -z $latest ]]; then
    warn "Резервных копий не найдено."; pause; return 0
  fi
  info "Последняя копия: $latest"
  confirm "Восстановить sshd_config из неё?" N || { info "Отменено."; pause; return 0; }
  ssh_rollback "$latest" || { err "Не удалось восстановить файл."; pause; return 1; }
  [[ ! -f $SSH_DROPIN ]] || warn "Существующий drop-in $SSH_DROPIN не изменён; проверь его отдельно."
  install -d -m 0755 /run/sshd 2>/dev/null
  local out
  if ! out="$(sshd -t 2>&1)"; then
    err "Восстановленный конфиг не проходит проверку:"; echo "$out"; pause; return 1
  fi
  if ssh_apply_auth; then ok "Настройки SSH применены."; else err "Не удалось применить настройки SSH."; pause; return 1; fi
  pause
}

menu_ssh() {
  while true; do
    header "2. SSH"
    menu_item 1 "Запретить вход под root"
    menu_item 2 "Добавить публичный SSH-ключ пользователю"
    menu_item 3 "Вход только по ключам (отключить пароль)"
    menu_item 4 "Вернуть вход по паролю"
    menu_item 5 "Добавить новый порт SSH (старый пока остаётся)"
    menu_item 6 "Закрыть старый порт SSH"
    menu_item 7 "Показать текущие параметры SSH"
    menu_item 8 "Восстановить sshd_config (из резервной копии)"
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      1) mod_ssh_disable_root ;;
      2) mod_ssh_addkey ;;
      3) mod_ssh_keys_only ;;
      4) mod_ssh_password_on ;;
      5) mod_ssh_port_add ;;
      6) mod_ssh_port_close_old ;;
      7) mod_ssh_show ;;
      8) mod_ssh_restore ;;
      0) return 0 ;;
      *) warn "Нет такого пункта."; sleep 1 ;;
    esac
  done
}

pubkey_fingerprint() { # печатает отпечаток, если строка — валидный публичный ключ
  local tmp out rc
  tmp="$(mktemp)"
  printf '%s\n' "$1" >"$tmp"
  out="$(ssh-keygen -l -f "$tmp" 2>/dev/null)"
  rc=$?
  rm -f "$tmp"
  [[ $rc -eq 0 && -n $out ]] || return 1
  printf '%s' "$out"
}

ssh_drop_in_ok() {
  [[ -d /etc/ssh/sshd_config.d ]] && grep -qiE '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/' "$SSHD_CONFIG"
}

# Authentication changes do not require rebinding the listening socket.
# A socket-activated server may legitimately have no running daemon yet.
ssh_apply_auth() {
  local svc socket
  svc="$(ssh_service_name)"
  for socket in ssh.socket sshd.socket; do
    if service_active "$socket"; then
      if service_active "$svc"; then
        systemctl restart "$svc"
        return $?
      fi
      return 0
    fi
  done
  systemctl restart "$svc"
}

ssh_apply_restart() {
  local svc socket="" candidate
  svc="$(ssh_service_name)"
  # Capture activation mode before reload; do not enable a different unit.
  for candidate in ssh.socket sshd.socket; do
    if systemctl is-active --quiet "$candidate" 2>/dev/null; then socket=$candidate; break; fi
  done
  systemctl daemon-reload || return 1
  if [[ -n $socket ]]; then
    systemctl restart "$socket" || return 1
    # A socket-only server can legitimately have no running ssh service.
    if ! service_active "$svc"; then
      service_active "$socket"
      return $?
    fi
  fi
  systemctl restart "$svc"
}

ssh_state_ok() { # слушаются все порты из $1 и не слушается ни один из $2
  local p
  local -a want=() gone=()
  read -r -a want <<<"$1"
  read -r -a gone <<<"${2:-}"
  ports_listening "${want[@]}" || return 1
  sleep 1
  for p in "${gone[@]}"; do
    port_in_use "$p" && return 1
  done
  return 0
}

ssh_restart_verify() { # preserve existing service/socket activation mode
  ssh_apply_restart || return 1
  ssh_state_ok "$1" "${2:-}" && return 0
  warn "Не удалось подтвердить новые порты в текущем режиме SSH. Выполняется откат."
  return 1
}

ssh_write_port_dropin() { # ssh_write_port_dropin порт…
  local p
  {
    printf '# Создано %s\n' "$APP_NAME"
    for p in "$@"; do printf 'Port %s\n' "$p"; done
  } >"$SSH_DROPIN_PORT" || return 1
  chmod 644 "$SSH_DROPIN_PORT"
}

ssh_port_rollback() { # backup, newly added UFW rule, port
  if [[ -n $1 ]]; then cp -a "$1" "$SSH_DROPIN_PORT" || { err "Не удалось восстановить SSH drop-in."; return 1; }; else rm -f "$SSH_DROPIN_PORT" || return 1; fi
  if ! ssh_apply_restart; then err "Откат SSH не подтверждён. Правила UFW сохранены; проверь консоль хостера."; return 1; fi
  if [[ ${2:-0} == 1 ]]; then
    ufw --force delete allow "${3}/tcp" >/dev/null 2>&1 || { warn "SSH восстановлен, но новое правило UFW не удалено."; return 1; }
  fi
  warn "Конфигурация SSH восстановлена."
}

ssh_close_rollback() {
  if [[ -n $1 ]]; then cp -a "$1" "$SSH_DROPIN_PORT" || return 1; else rm -f "$SSH_DROPIN_PORT" || return 1; fi
  if [[ -n ${2:-} ]]; then cp -a "$2" "$SSHD_CONFIG" || return 1; fi
  if ! ssh_apply_restart; then err "Откат SSH не подтверждён — проверь консоль хостера."; return 1; fi
  warn "Конфигурация SSH восстановлена."
}

ssh_auth_rollback() { # ssh_auth_rollback БЭКАП_DROPIN
  if [[ -n $1 ]]; then cp -a "$1" "$SSH_DROPIN_AUTH" || return 1; else rm -f "$SSH_DROPIN_AUTH" || return 1; fi
  warn "Изменения откатены."
}

mod_ssh_addkey() {
  header "SSH: добавить публичный ключ"
  info "Ключ добавляется в ~/.ssh/authorized_keys выбранного пользователя."
  hint "Публичный ключ — одна строка вида «ssh-ed25519 AAAA… комментарий» (файл .pub на твоём компьютере)."
  ask_re "Пользователь" "" "$USERNAME_RE" "Нужно имя существующего пользователя."
  local user=$ASK_RESULT
  if ! id "$user" >/dev/null 2>&1; then
    err "Пользователя '$user' нет (создай его в пункте 1)."; pause; return 1
  fi
  ask "Вставь публичный ключ одной строкой (Enter — отмена)"
  if [[ -z $ASK_RESULT ]]; then info "Отменено."; pause; return 0; fi
  if ssh_addkey_apply "$user" "$ASK_RESULT"; then
    hint "Проверь вход по ключу в отдельном окне, прежде чем отключать пароль."
  fi
  pause
}

mod_ssh_keys_only() {
  header "SSH: вход только по ключам"
  if ! cmd_exists sshd; then err "OpenSSH-сервер не найден."; pause; return 1; fi
  if ! ssh_drop_in_ok; then
    err "Нужен sshd_config с Include /etc/ssh/sshd_config.d."; pause; return 1
  fi
  install -d -m 0755 /run/sshd 2>/dev/null
  local cur snapshot
  snapshot="$(sshd_snapshot)" || { err "Не удалось прочитать конфигурацию SSH."; pause; return 1; }
  cur="$(sshd_effective passwordauthentication "$snapshot")"
  [[ $cur == yes || $cur == no ]] || { err "PasswordAuthentication не определён — изменений нет."; pause; return 1; }
  info "Сейчас PasswordAuthentication = ${cur:-?}"
  if [[ $cur == no && "$(sshd_effective kbdinteractiveauthentication "$snapshot")" == no && "$(sshd_effective pubkeyauthentication "$snapshot")" == yes ]]; then
    ok "Вход по паролю уже отключён, ключи разрешены."; pause; return 0
  fi

  local -a admins=() withkeys=()
  local u h
  mapfile -t admins < <(getent group sudo | cut -d: -f4 | tr ',' '\n' | sed '/^$/d')
  for u in "${admins[@]}"; do
    h="$(getent passwd "$u" | cut -d: -f6)"
    if [[ -s "$h/.ssh/authorized_keys" ]]; then withkeys+=("$u"); fi
  done
  if (( ${#withkeys[@]} == 0 )); then
    err "Ни у одного пользователя с sudo нет SSH-ключа — после отключения пароля ты потеряешь доступ."
    hint "Сначала: SSH → «Добавить публичный ключ»."
    pause; return 1
  fi
  ok "Ключи есть у: ${withkeys[*]}"

  echo
  warn "НЕ закрывай текущую SSH-сессию!"
  hint "В ОТДЕЛЬНОМ окне проверь вход по ключу: ssh -i <ключ> <пользователь>@<IP>"
  if ! confirm_word "Вход по ключу проверен?" "да"; then
    info "Отменено. Изменений не вносилось."; pause; return 0
  fi

  local bak=""
  if [[ -f $SSH_DROPIN_AUTH ]]; then
    bak="$(mktemp)" || { pause; return 1; }
    cp -a "$SSH_DROPIN_AUTH" "$bak" || { rm -f "$bak"; err "Не удалось сохранить SSH drop-in."; pause; return 1; }
  fi
  if ! printf '# Создано %s\nPasswordAuthentication no\nKbdInteractiveAuthentication no\nPubkeyAuthentication yes\n' "$APP_NAME" >"$SSH_DROPIN_AUTH" || ! chmod 644 "$SSH_DROPIN_AUTH"; then
    err "Не удалось записать SSH drop-in."
    if ssh_auth_rollback "$bak"; then [[ -z $bak ]] || rm -f "$bak"; else err "Откат не выполнен. Резервная копия: ${bak:-отсутствует}"; fi
    pause; return 1
  fi

  local out
  if ! out="$(sshd -t 2>&1)"; then
    err "Конфиг не прошёл проверку (sshd -t):"; echo "$out"
    ssh_auth_rollback "$bak"; pause; return 1
  fi
  if ! snapshot="$(sshd_snapshot)" || [[ "$(sshd_effective passwordauthentication "$snapshot")" != no || "$(sshd_effective kbdinteractiveauthentication "$snapshot")" != no || "$(sshd_effective pubkeyauthentication "$snapshot")" != yes ]]; then
    err "Не удалось подтвердить все параметры входа по ключам; возможен конфликт конфигурации."
    ssh_auth_rollback "$bak"; pause; return 1
  fi
  if ssh_apply_auth; then
    ok "Настройки SSH применены: вход по паролю отключён."
  else
    err "Не удалось применить настройки SSH — откатываю."
    ssh_auth_rollback "$bak"; ssh_apply_auth || err "Откат SSH не подтверждён."
    pause; return 1
  fi
  warn "Текущую сессию не закрывай, пока не убедишься, что новое подключение по ключу работает."
  hint "Вернуть пароль: SSH → «Вернуть вход по паролю»."
  pause
}

mod_ssh_password_on() {
  header "SSH: вернуть вход по паролю"
  if [[ ! -f $SSH_DROPIN_AUTH ]]; then
    info "Файла $SSH_DROPIN_AUTH нет — скрипт пароль не отключал."
    info "Текущее значение PasswordAuthentication: $(sshd_effective passwordauthentication)"
    pause; return 0
  fi
  confirm "Включить вход по паролю обратно?" Y || { info "Отменено."; pause; return 0; }
  local out bak
  bak="$(mktemp)" || { pause; return 1; }
  cp -a "$SSH_DROPIN_AUTH" "$bak" || { rm -f "$bak"; err "Не удалось сохранить SSH drop-in."; pause; return 1; }
  if ! rm -f "$SSH_DROPIN_AUTH"; then rm -f "$bak"; err "Не удалось удалить SSH drop-in."; pause; return 1; fi
  install -d -m 0755 /run/sshd 2>/dev/null
  if ! out="$(sshd -t 2>&1)"; then
    err "Конфиг не проходит проверку:"; echo "$out"
    if ssh_auth_rollback "$bak"; then rm -f "$bak"; else err "Не удалось восстановить конфигурацию. Резервная копия: $bak"; fi
    pause; return 1
  fi
  if ! ssh_apply_auth; then
    err "Не удалось применить настройки SSH — откатываю."
    if ssh_auth_rollback "$bak"; then rm -f "$bak"; ssh_apply_auth || err "Откат SSH не подтверждён."; else err "Резервная копия: $bak"; fi
    pause; return 1
  fi
  rm -f "$bak"
  if [[ "$(sshd_effective passwordauthentication)" != yes ]]; then
    warn "Drop-in VPSMenu удалён, но другая конфигурация не разрешает PasswordAuthentication."
  else
    ok "Вход по паролю разрешён в глобальной конфигурации SSH."
  fi
  info "PasswordAuthentication = $(sshd_effective passwordauthentication)"
  pause
}

mod_ssh_port_add() {
  header "SSH: добавить новый порт"
  if ! cmd_exists sshd; then err "OpenSSH-сервер не найден."; pause; return 1; fi
  if ! ssh_drop_in_ok; then
    err "Нужен sshd_config с Include /etc/ssh/sshd_config.d."; pause; return 1
  fi
  local cur new
  cur="$(detect_ssh_ports)" || { err "Не удалось определить порты SSH — изменений нет."; pause; return 1; }
  if ! ssh_port_change_preflight "$cur"; then
    err "Порты systemd-сокета не совпадают с sshd_config или недоступны. Изменения отменены."
    hint "Проверь systemctl cat ssh.socket и systemctl show ssh.socket -p Listen."
    pause; return 1
  fi
  info "Сейчас SSH слушает порт(ы): $cur"
  hint "Безопасная схема: сначала добавляем новый порт (старый остаётся), проверяешь вход, затем закрываешь старый."
  while true; do
    ask "Новый порт SSH, 1024–65535 (Enter — отмена)" ""
    new=$ASK_RESULT
    if [[ -z $new ]]; then info "Отменено."; pause; return 0; fi
    if ! valid_port "$new" || (( 10#$new < 1024 )); then err "Нужен номер порта 1024–65535."; continue; fi
    new=$((10#$new))
    if [[ " $cur " == *" $new "* ]]; then err "Этот порт уже используется SSH."; continue; fi
    if port_in_use "$new"; then err "Порт $new занят другой службой."; continue; fi
    break
  done

  local -a all=()
  read -r -a all <<<"$cur"
  all+=("$new")
  local want
  want="$(sorted_ports "${all[@]}")"
  warn "Если у хостера есть внешний файрвол (в панели VPS) — открой порт $new и там."
  confirm "Открыть порт $new и перезапустить SSH?" Y || { info "Отменено."; pause; return 0; }

  local ufw_added=0 dbak="" out status
  if [[ -f $SSH_DROPIN_PORT ]]; then
    dbak="$(mktemp)" || { pause; return 1; }
    cp -a "$SSH_DROPIN_PORT" "$dbak" || { rm -f "$dbak"; err "Не удалось сохранить SSH drop-in."; pause; return 1; }
  fi
  if cmd_exists ufw; then
    status="$(ufw_c status 2>/dev/null)" || { err "Не удалось проверить UFW."; pause; return 1; }
    if grep -q '^Status: active' <<<"$status"; then
      if grep -qE "^$new/tcp( \\(v6\\))?[[:space:]]+ALLOW[[:space:]]+Anywhere" <<<"$status"; then
        info "Правило UFW уже существует — сохраняю."
      elif ufw allow "${new}/tcp" >/dev/null; then
        # A pre-existing IPv4/IPv6 rule must never be removed by rollback.
        ufw_added=1
        ok "UFW: открыт порт ${new}/tcp"
      else
        err "Не удалось открыть порт в UFW."; pause; return 1
      fi
    elif ! grep -q '^Status: inactive' <<<"$status"; then
      err "Статус UFW неизвестен."; pause; return 1
    fi
  fi
  if ! ssh_write_port_dropin "${all[@]}"; then
    ssh_port_rollback "$dbak" "$ufw_added" "$new"; pause; return 1
  fi

  if ! out="$(sshd -t 2>&1)"; then
    err "Конфиг не прошёл проверку (sshd -t):"; echo "$out"
    ssh_port_rollback "$dbak" "$ufw_added" "$new"; pause; return 1
  fi
  if [[ "$(detect_ssh_ports)" != "$want" ]]; then
    err "Итоговые порты не совпали с ожидаемыми ($(detect_ssh_ports) ≠ $want)."
    ssh_port_rollback "$dbak" "$ufw_added" "$new"; pause; return 1
  fi
  if ssh_restart_verify "$want" ""; then
    ok "SSH слушает порты: $want"
  else
    err "SSH не начал слушать новый порт."
    ssh_port_rollback "$dbak" "$ufw_added" "$new"; pause; return 1
  fi
  f2b_sync_ports "$want" || warn "Порты Fail2ban не синхронизированы — проверь jail sshd."

  echo
  warn "Старый порт пока открыт. Текущую сессию не закрывай."
  hint "В новом окне проверь: ssh -p $new <пользователь>@<IP>"
  hint "Когда убедишься, что вход работает — SSH → «Закрыть старый порт»."
  pause
}

mod_ssh_port_close_old() {
  header "SSH: закрыть старый порт"
  if ! cmd_exists sshd; then err "OpenSSH-сервер не найден."; pause; return 1; fi
  if ! ssh_drop_in_ok; then
    err "Нужен sshd_config с Include /etc/ssh/sshd_config.d."; pause; return 1
  fi
  local cur
  cur="$(detect_ssh_ports)" || { err "Не удалось определить порты SSH — изменений нет."; pause; return 1; }
  if ! ssh_port_change_preflight "$cur"; then
    err "Порты systemd-сокета не совпадают с sshd_config или недоступны. Изменения отменены."
    hint "Проверь systemctl cat ssh.socket и systemctl show ssh.socket -p Listen."
    pause; return 1
  fi
  local -a ports=() gone=()
  read -r -a ports <<<"$cur"
  if (( ${#ports[@]} < 2 )); then
    info "Сейчас открыт один порт SSH ($cur) — закрывать нечего."; pause; return 0
  fi
  info "Сейчас SSH слушает: $cur"
  local keep="${ports[-1]}" p
  ask_re "Какой порт оставить" "$keep" '^[0-9]+$' "Нужен номер порта."
  keep=$ASK_RESULT
  if [[ " $cur " != *" $keep "* ]]; then err "Порта $keep нет среди открытых."; pause; return 1; fi
  for p in "${ports[@]}"; do
    if [[ $p != "$keep" ]]; then gone+=("$p"); fi
  done

  echo
  warn "Будут закрыты порты: ${gone[*]}. Останется: $keep."
  hint "В ОТДЕЛЬНОМ окне проверь: ssh -p $keep <пользователь>@<IP> — вход проходит."
  if ! confirm_word "Вход по порту $keep проверен?" "да"; then
    info "Отменено. Изменений не вносилось."; pause; return 0
  fi

  local dbak="" mbak out
  if [[ -f $SSH_DROPIN_PORT ]]; then
    dbak="$(mktemp)" || { pause; return 1; }
    cp -a "$SSH_DROPIN_PORT" "$dbak" || { rm -f "$dbak"; err "Не удалось сохранить SSH drop-in."; pause; return 1; }
  fi
  mbak="${SSHD_CONFIG}.portbak.$(date +%Y%m%d-%H%M%S)"
  cp -a "$SSHD_CONFIG" "$mbak" || { err "Не удалось сохранить sshd_config."; pause; return 1; }
  ok "Резервная копия: $mbak"

  ssh_write_port_dropin "$keep" || { ssh_close_rollback "$dbak" "$mbak"; pause; return 1; }
  # строки Port в основном файле добавили бы старый порт обратно — отключаем их
  sed -i -E 's/^([[:space:]]*Port[[:space:]].*)$/# \1  # отключено vpsmenu/' "$SSHD_CONFIG" || { ssh_close_rollback "$dbak" "$mbak"; pause; return 1; }

  if ! out="$(sshd -t 2>&1)"; then
    err "Конфиг не прошёл проверку (sshd -t):"; echo "$out"
    ssh_close_rollback "$dbak" "$mbak"; pause; return 1
  fi
  if [[ "$(detect_ssh_ports)" != "$keep" ]]; then
    err "Старые порты всё ещё заданы в другом файле:"
    grep -rniE '^[[:space:]]*Port[[:space:]]' /etc/ssh/sshd_config.d/ 2>/dev/null | sed 's/^/    /'
    ssh_close_rollback "$dbak" "$mbak"; pause; return 1
  fi
  if ! ssh_restart_verify "$keep" "${gone[*]}"; then
    err "После перезапуска порты не соответствуют ожидаемым."
    ssh_close_rollback "$dbak" "$mbak"; pause; return 1
  fi
  ok "SSH слушает только порт $keep."

  if cmd_exists ufw; then
    for p in "${gone[@]}"; do
      ufw --force delete allow "${p}/tcp" >/dev/null 2>&1 && ok "UFW: правило ${p}/tcp удалено (если было)."
    done
  fi
  f2b_sync_ports "$keep" || warn "Порты Fail2ban не синхронизированы — проверь jail sshd."
  warn "Если у хостера есть внешний файрвол — закрой старый порт и там."
  pause
}

ssh_addkey_apply() { # ssh_addkey_apply ПОЛЬЗОВАТЕЛЬ КЛЮЧ
  local user=$1 key=$2 fp home grp file
  if ! id "$user" >/dev/null 2>&1; then err "Пользователя '$user' нет."; return 1; fi
  if [[ $key == -----* ]]; then
    err "Это ПРИВАТНЫЙ ключ. Его нельзя никуда вставлять — нужен публичный (файл .pub)."; return 1
  fi
  if ! fp="$(pubkey_fingerprint "$key")"; then
    err "Это не похоже на публичный SSH-ключ (проверка ssh-keygen не прошла)."; return 1
  fi
  home="$(getent passwd "$user" | cut -d: -f6)"
  grp="$(id -gn "$user")"
  file="$home/.ssh/authorized_keys"
  if ! install -d -m 700 -o "$user" -g "$grp" "$home/.ssh"; then err "Не удалось создать $home/.ssh"; return 1; fi
  touch "$file" && chown "$user:$grp" "$file" && chmod 600 "$file"
  if grep -qxF "$key" "$file"; then
    warn "Такой ключ у '$user' уже есть."
  elif printf '%s\n' "$key" >>"$file"; then
    ok "Ключ добавлен пользователю '$user'."
  else
    err "Не удалось записать ключ."; return 1
  fi
  info "Отпечаток: $fp"
}

# ══════════════════════════ UFW ══════════════════════════

mod_ufw_setup() {
  header "3. UFW: установка и настройка"
  if cmd_exists ufw; then
    ok "UFW уже установлен: $(ufw --version | head -n 1)"
  else
    apt_install ufw || { pause; return 1; }
    ok "UFW установлен: $(ufw --version | head -n 1)"
  fi

  if ufw_is_active; then
    ok "UFW уже включён — настройки не меняю, показываю состояние."
    echo; ufw status verbose
    echo; info "Уровень логирования: $(ufw_c status verbose | awk -F': ' '/^Logging/ {print $2}')"
    if service_active docker; then
      echo; warn "Docker публикует порты в обход UFW: порты контейнеров (-p) закрываются не ufw, а настройками контейнера."
    fi
    pause; return 0
  fi

  step "Первичная настройка"
  local detected ports p bad
  detected="$(ssh_access_ports)" || { err "Не удалось определить SSH-порты. Включение UFW отменено."; pause; return 1; }
  info "Порт(ы) SSH на этом сервере: $detected"
  warn "Порт SSH обязательно должен быть открыт, иначе после включения UFW ты потеряешь доступ."
  while true; do
    ask "Какие порты SSH открыть (через пробел)" "$detected"
    ports="$ASK_RESULT"
    bad=0
    local -a selected=()
    read -r -a selected <<<"$ports"
    for p in "${selected[@]}"; do valid_port "$p" || bad=1; done
    if (( ! bad && ${#selected[@]} )); then
      ports="$(sorted_ports "${selected[@]}")"
      for p in $detected; do [[ " $ports " == *" $p "* ]] || bad=1; done
      (( bad )) || break
      err "Нельзя исключить обнаруженный SSH-порт ($detected)."
    else
      err "Укажи номера портов от 1 до 65535 через пробел."
    fi
  done

  echo
  info "Будет выполнено: default deny incoming / allow outgoing; allow ${ports// //tcp, }/tcp; enable; logging low"
  confirm "Включить UFW?" Y || { info "Отменено."; pause; return 0; }
  ufw_apply "$ports" "" || { pause; return 1; }
  echo
  hint "Нужные порты открывай через меню: UFW → «Открыть порт» (например, порт ноды Remnawave для IP панели)."
  pause
}

mod_ufw_status() {
  header "UFW: статус"
  if ! cmd_exists ufw; then err "UFW не установлен."; pause; return 1; fi
  ufw --version | head -n 1
  echo; ufw status verbose
  pause
}

mod_ufw_allow() {
  header "UFW: открыть порт"
  if ! cmd_exists ufw; then err "UFW не установлен (пункт 1)."; pause; return 1; fi
  ask_re "Порт или диапазон (например 443 или 10000:10100)" "" '^[0-9]{1,5}(:[0-9]{1,5})?$' \
    "Формат: 443 или 10000:10100."
  local port=$ASK_RESULT p
  for p in ${port//:/ }; do
    if ! valid_port "$p"; then err "Порт $p вне диапазона 1–65535."; pause; return 1; fi
  done
  ask_re "Протокол tcp / udp / any" "tcp" '^(tcp|udp|any)$' "Допустимо: tcp, udp, any."
  local proto=$ASK_RESULT
  if [[ $port == *:* && $proto == any ]]; then
    err "Для диапазона портов нужно указать tcp или udp."; pause; return 1
  fi
  ask_re "Только с IP/подсети (Enter — отовсюду)" "" '^$|^[0-9a-fA-F:.]+(/[0-9]{1,3})?$' \
    "Ожидается IP или подсеть, например 203.0.113.5 или 10.0.0.0/24."
  local src=$ASK_RESULT

  local -a cmd=(ufw allow)
  if [[ -n $src ]]; then
    cmd+=(from "$src" to any port "$port")
    [[ $proto != any ]] && cmd+=(proto "$proto")
  else
    if [[ $proto == any ]]; then cmd+=("$port"); else cmd+=("${port}/${proto}"); fi
  fi
  info "Выполняю: ${cmd[*]}"
  if "${cmd[@]}"; then ok "Правило добавлено."; else err "Не удалось добавить правило."; fi
  pause
}

mod_ufw_delete() {
  header "UFW: удалить правило"
  if ! cmd_exists ufw; then err "UFW не установлен."; pause; return 1; fi
  ufw status numbered
  echo
  ask_re "Номер правила для удаления (Enter — отмена)" "" '^[0-9]*$' "Нужен номер из списка."
  [[ -z $ASK_RESULT ]] && { info "Отменено."; pause; return 0; }
  local n=$ASK_RESULT
  warn "Если удалишь правило SSH-порта — потеряешь доступ при следующем подключении."
  if confirm "Удалить правило №$n?" N; then
    if ufw --force delete "$n"; then ok "Правило удалено."; else err "Не удалось удалить."; fi
  fi
  pause
}

mod_ufw_logging() {
  header "UFW: логирование"
  if ! cmd_exists ufw; then err "UFW не установлен."; pause; return 1; fi
  ui_section "Текущие настройки"
  ui_kv "Логирование" "$(ufw_c status verbose | awk -F': ' '/^Logging/ {print $2}')" 12
  hint "По умолчанию low — для большинства случаев этого достаточно."
  ask_re "Уровень (off / low / medium / high / full)" "low" '^(off|low|medium|high|full)$' \
    "Допустимо: off, low, medium, high, full."
  if ufw logging "$ASK_RESULT" >/dev/null; then ok "Логирование: $ASK_RESULT"; else err "Не удалось изменить."; fi
  pause
}

menu_ufw() {
  while true; do
    header "3. UFW"
    menu_item 1 "Установка / настройка / статус"
    menu_item 2 "Подробный статус"
    menu_item 3 "Открыть порт"
    menu_item 4 "Удалить правило"
    menu_item 5 "Уровень логирования"
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      1) mod_ufw_setup ;;
      2) mod_ufw_status ;;
      3) mod_ufw_allow ;;
      4) mod_ufw_delete ;;
      5) mod_ufw_logging ;;
      0) return 0 ;;
      *) warn "Нет такого пункта."; sleep 1 ;;
    esac
  done
}

ufw_apply() { # ufw_apply "порты SSH через пробел" ["доп. порты через пробел: 443 или 443/tcp"]
  local -a sshp=() extra=()
  local p
  read -r -a sshp <<<"$1"
  read -r -a extra <<<"${2:-}"
  if (( ${#sshp[@]} == 0 )); then err "SSH-порты не определены."; return 1; fi
  for p in "${sshp[@]}"; do valid_port "$p" || { err "Некорректный SSH-порт: $p"; return 1; }; done
  for p in "${extra[@]}"; do
    [[ $p =~ ^[0-9]+(/(tcp|udp))?$ ]] && valid_port "${p%%/*}" || { err "Некорректный дополнительный порт: $p"; return 1; }
  done
  local status
  status="$(ufw_c status 2>/dev/null)" || { err "Не удалось проверить UFW."; return 1; }

  if grep -q '^Status: active' <<<"$status"; then
    info "UFW уже включён — только добавляю правила."
  elif grep -q '^Status: inactive' <<<"$status" && ufw default deny incoming >/dev/null && ufw default allow outgoing >/dev/null; then
    ok "Политики по умолчанию: входящие закрыты, исходящие открыты."
  else
    err "Не удалось задать политики."; return 1
  fi
  for p in "${sshp[@]}"; do
    if ufw allow "${p}/tcp" >/dev/null; then ok "Открыт порт ${p}/tcp (SSH)"; else err "Не удалось открыть ${p}/tcp"; return 1; fi
  done
  for p in "${extra[@]}"; do
    if ufw allow "$p" >/dev/null; then ok "Открыт порт $p"; else err "Не удалось открыть $p"; fi
  done
  if ! ufw_is_active; then
    if ufw --force enable >/dev/null; then ok "UFW включён."; else err "Не удалось включить UFW."; return 1; fi
    ufw logging low >/dev/null && ok "Логирование: low"
  fi
  if ufw_is_active; then ok "Проверка: UFW активен."; else err "UFW не активен!"; return 1; fi
  for p in "${sshp[@]}"; do
    if grep -qE "^${p}/tcp[[:space:]]+ALLOW" <<<"$(ufw_c status)"; then ok "Правило для ${p}/tcp на месте."; else warn "Правило для ${p}/tcp не найдено в статусе."; fi
  done
  echo; ufw status verbose
}

# ══════════════════════════ nftables ══════════════════════════

nft_install_ordering() {
  # Штатный /etc/nftables.conf начинается с «flush ruleset» — при загрузке он сносит правила ufw/docker,
  # если отработает после них. Заставляем nftables стартовать раньше.
  local d=/etc/systemd/system/nftables.service.d f
  f="$d/10-before-ufw-docker.conf"
  [[ -f $f ]] && return 0
  install -d "$d" || return 1
  cat >"$f" <<'EOF' || return 1
[Unit]
# Создано vpsmenu: nftables.conf делает "flush ruleset", поэтому запускаем его ДО ufw и docker.
Before=ufw.service docker.service
EOF
  systemctl daemon-reload && ok "Добавлен порядок запуска: nftables → ufw → docker."
}

mod_nft_setup() {
  header "4. nftables: установка и запуск"
  if is_pkg_installed nftables; then
    ok "nftables уже установлен: $(nft --version 2>/dev/null)"
  else
    apt_install nftables || { pause; return 1; }
    ok "nftables установлен: $(nft --version 2>/dev/null)"
  fi

  nft -c -f /etc/nftables.conf || { err "Конфиг nftables не прошёл проверку."; pause; return 1; }
  local ufw_on=0 docker_on=0 failed=0 nft_on=0
  if service_active nftables; then nft_on=1; fi
  ufw_is_active && ufw_on=1
  service_active docker && docker_on=1
  if (( ! nft_on && (ufw_on || docker_on) )); then
    warn "При запуске nftables могут быть сброшены правила UFW/Docker."
    if (( docker_on )); then hint "Для восстановления правил Docker потребуется его перезапуск."; fi
    confirm "Запустить nftables и восстановить правила UFW/Docker сейчас?" N || { info "Запуск отложен; порядок загрузки и автозапуск не изменены."; pause; return 1; }
  fi
  nft_install_ordering || { err "Не удалось настроить порядок запуска."; pause; return 1; }

  if service_enabled nftables; then
    ok "Автозапуск уже включён."
  elif systemctl enable nftables >/dev/null 2>&1; then
    ok "Автозапуск включён."
  else
    err "Не удалось включить автозапуск."; pause; return 1
  fi

  if (( nft_on )); then
    ok "Служба nftables уже запущена."
  else
    if systemctl start nftables; then
      ok "nftables запущен."
      if (( ufw_on )); then
        if ufw reload >/dev/null; then ok "Правила UFW перезагружены."; else err "Не удалось перезагрузить UFW!"; failed=1; fi
      fi
      if (( docker_on )); then
        hint "Docker нужно перезапустить, чтобы он заново создал свои правила (контейнеры с restart: always поднимутся сами)."
        if systemctl restart docker; then ok "Docker перезапущен."; else err "Не удалось перезапустить Docker."; failed=1; fi
      fi
    else
      err "Не удалось запустить nftables. Смотри: journalctl -u nftables"
      (( ! ufw_on )) || ufw reload >/dev/null || warn "Не удалось восстановить UFW."
      (( ! docker_on )) || systemctl restart docker || warn "Не удалось восстановить Docker."
      pause; return 1
    fi
    if (( failed )); then warn "Правила восстановлены не полностью. Проверь доступ к серверу."; pause; return 1; fi
  fi

  ui_section "Состояние"
  ui_service_rows nftables
  echo
  nft list ruleset | show_paged
  pause
}

mod_nft_ruleset() {
  header "nftables: список правил"
  if ! cmd_exists nft; then err "nftables не установлен."; pause; return 1; fi
  nft list ruleset | show_paged
  pause
}

mod_nft_check() {
  header "nftables: проверка /etc/nftables.conf"
  if ! cmd_exists nft; then err "nftables не установлен."; pause; return 1; fi
  if [[ ! -f /etc/nftables.conf ]]; then err "Файла /etc/nftables.conf нет."; pause; return 1; fi
  local out
  if out="$(nft -c -f /etc/nftables.conf 2>&1)"; then ok "Синтаксис корректен."; else err "Ошибка в конфиге:"; echo "$out"; fi
  pause
}

menu_nft() {
  while true; do
    header "4. nftables"
    menu_item 1 "Установка / включение / запуск"
    menu_item 2 "Список правил nftables"
    menu_item 3 "Проверить синтаксис /etc/nftables.conf"
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      1) mod_nft_setup ;;
      2) mod_nft_ruleset ;;
      3) mod_nft_check ;;
      0) return 0 ;;
      *) warn "Нет такого пункта."; sleep 1 ;;
    esac
  done
}

# ══════════════════════════ Fail2ban ══════════════════════════

f2b_get() { # текущее значение параметра из sshd.local
  [[ -f $F2B_JAIL ]] || return 0
  awk -F= -v k="$1" '$1 ~ "^[[:space:]]*" k "[[:space:]]*$" {gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2); print $2; exit}' "$F2B_JAIL"
}

f2b_configure() {
  local time_re='^[0-9]+(s|m|h|d|w|mo|y)?$' bantime_re='^(-1|[0-9]+(s|m|h|d|w|mo|y)?)$'
  local port maxretry findtime bantime ignoreip cur

  step "Параметры защиты SSH (jail sshd)"
  hint "Enter — оставить значение в скобках."

  echo; hint "port: порт(ы) SSH через запятую."
  cur="$(f2b_get port)"
  ask_re "port" "${cur:-$(ssh_access_ports | tr ' ' ',')}" '^[0-9]{1,5}(,[0-9]{1,5})*$' "Формат: 22 или 22,2222."
  port=$ASK_RESULT

  echo; hint "maxretry: сколько неудачных попыток входа до бана."
  cur="$(f2b_get maxretry)"
  ask_re "maxretry" "${cur:-3}" '^[1-9][0-9]*$' "Нужно целое число больше нуля."
  maxretry=$ASK_RESULT

  echo; hint "findtime: за какой период считаются попытки. Формат: число + s/m/h/d/w (10m, 1h)."
  cur="$(f2b_get findtime)"
  ask_re "findtime" "${cur:-10m}" "$time_re" "Формат: 600, 10m, 1h, 1d."
  findtime=$ASK_RESULT

  echo; hint "bantime: на сколько банить. Примеры: 1h, 2d, 1w; -1 — навсегда."
  cur="$(f2b_get bantime)"
  ask_re "bantime" "${cur:-2d}" "$bantime_re" "Формат: 3600, 12h, 2d, 1w или -1."
  bantime=$ASK_RESULT

  echo; hint "ignoreip: адреса, которые никогда не банятся (через пробел). Добавь свой IP, чтобы не забанить себя."
  cur="$(f2b_get ignoreip)"
  ask "ignoreip" "${cur:-127.0.0.1/8 ::1}"
  ignoreip=$ASK_RESULT

  f2b_write_jail "$port" "$maxretry" "$findtime" "$bantime" "$ignoreip"
}

mod_f2b_setup() {
  header "5. Fail2ban: установка и настройка"
  f2b_install_apply || { pause; return 1; }

  if [[ -f $F2B_JAIL ]]; then
    ok "Найден твой конфиг: $F2B_JAIL"
    echo; sed 's/^/    /' "$F2B_JAIL"; echo
    fail2ban-client status sshd 2>/dev/null
    echo
    confirm "Изменить настройки?" N && f2b_configure
  else
    f2b_configure
  fi
  pause
}

mod_f2b_reconfigure() {
  header "Fail2ban: параметры sshd-jail"
  if ! is_pkg_installed fail2ban; then err "fail2ban не установлен."; pause; return 1; fi
  f2b_configure
  pause
}

mod_f2b_status() {
  header "Fail2ban: статус sshd"
  if ! cmd_exists fail2ban-client; then err "fail2ban не установлен."; pause; return 1; fi
  ui_section "Состояние"
  ui_service_rows fail2ban
  ui_section "Jail sshd"
  if ! fail2ban-client status sshd; then warn "jail sshd недоступен — настрой его (пункт 1)."; fi
  pause
}

mod_f2b_unban() {
  header "Fail2ban: разбанить IP"
  if ! cmd_exists fail2ban-client; then err "fail2ban не установлен."; pause; return 1; fi
  fail2ban-client status sshd 2>/dev/null | grep -E 'Banned IP list|Currently banned' | sed 's/^[[:space:]]*/  /'
  echo
  ask_re "IP для разбана (Enter — отмена)" "" '^$|^[0-9a-fA-F:.]+$' "Ожидается IP-адрес."
  [[ -z $ASK_RESULT ]] && { info "Отменено."; pause; return 0; }
  if fail2ban-client set sshd unbanip "$ASK_RESULT"; then ok "Готово."; else err "Не удалось разбанить."; fi
  pause
}

mod_f2b_logs_live() {
  header "Fail2ban: лог в реальном времени (Ctrl+C — выход)"
  if [[ -f /var/log/fail2ban.log ]]; then
    run_interruptible tail -n 50 -f /var/log/fail2ban.log
  else
    run_interruptible journalctl -u fail2ban -n 50 -f
  fi
  pause
}

mod_f2b_journal() {
  header "Fail2ban: журнал systemd"
  journalctl -u fail2ban -n 200 --no-pager | show_paged
  pause
}

mod_f2b_authlog() {
  header "Лог авторизации SSH (последние записи)"
  if [[ -f /var/log/auth.log ]]; then
    tail -n 80 /var/log/auth.log | show_paged
  else
    info "Файла /var/log/auth.log нет — беру журнал systemd."
    journalctl -u ssh.service -u sshd.service -t sshd -t sshd-session -t sshd-auth -n 80 --no-pager | show_paged
  fi
  pause
}

mod_f2b_showconf() {
  header "Fail2ban: конфиг"
  if [[ -f $F2B_JAIL ]]; then sed 's/^/  /' "$F2B_JAIL"; else warn "$F2B_JAIL не найден."; fi
  echo
  hint "Основной jail.conf лучше не править — для своих настроек используй jail.d/*.local."
  pause
}

mod_f2b_restart() {
  header "Fail2ban: перезапуск"
  if ! cmd_exists fail2ban-client; then err "fail2ban не установлен."; pause; return 1; fi
  if systemctl restart fail2ban; then ok "Перезапущен."; else err "Не удалось перезапустить."; fi
  pause
}

menu_f2b() {
  while true; do
    header "5. Fail2ban"
    menu_item 1 "Установить и настроить (или показать состояние)"
    menu_item 2 "Изменить параметры sshd-jail"
    menu_item 3 "Статус sshd"
    menu_item 4 "Разбанить IP"
    menu_item 5 "Лог fail2ban в реальном времени"
    menu_item 6 "Журнал systemd (journalctl)"
    menu_item 7 "Лог авторизации SSH"
    menu_item 8 "Показать конфиг sshd.local"
    menu_item 9 "Перезапустить fail2ban"
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      1) mod_f2b_setup ;;
      2) mod_f2b_reconfigure ;;
      3) mod_f2b_status ;;
      4) mod_f2b_unban ;;
      5) mod_f2b_logs_live ;;
      6) mod_f2b_journal ;;
      7) mod_f2b_authlog ;;
      8) mod_f2b_showconf ;;
      9) mod_f2b_restart ;;
      0) return 0 ;;
      *) warn "Нет такого пункта."; sleep 1 ;;
    esac
  done
}

f2b_restore_jail() {
  local file=$1 bak=$2
  if [[ -n $bak ]]; then cp -a "$bak" "$file" || return 1; else rm -f "$file" || return 1; fi
  if ! fail2ban-client -t >/dev/null 2>&1 || ! systemctl restart fail2ban; then
    err "Конфиг восстановлен, но запуск Fail2ban не подтверждён."; return 1
  fi
  warn "Предыдущая конфигурация Fail2ban восстановлена."
}

f2b_sync_ports() {
  [[ -f $F2B_JAIL ]] || return 0
  local list="${1// /,}" bak
  bak="$(mktemp)" || return 1
  cp -a "$F2B_JAIL" "$bak" || { rm -f "$bak"; return 1; }
  if ! sed -i -E "s/^(port[[:space:]]*=).*/\1 $list/" "$F2B_JAIL"; then
    cp -a "$bak" "$F2B_JAIL" && rm -f "$bak"
    return 1
  fi
  if ! fail2ban-client -t >/dev/null 2>&1; then
    cp -a "$bak" "$F2B_JAIL" && rm -f "$bak"
    warn "Новые порты Fail2ban не применены."; return 1
  fi
  if service_active fail2ban && ! systemctl restart fail2ban; then
    f2b_restore_jail "$F2B_JAIL" "$bak" && rm -f "$bak"
    return 1
  fi
  rm -f "$bak"
  ok "Fail2ban: порты в $F2B_JAIL → $list"
}

f2b_install_apply() {
  if is_pkg_installed fail2ban; then
    ok "fail2ban уже установлен: $(fail2ban-client --version 2>/dev/null | head -n 1)"
  else
    apt_install fail2ban python3-systemd || return 1
    ok "fail2ban установлен."
  fi
  if ! is_pkg_installed python3-systemd; then apt_install python3-systemd || return 1; fi
  if ! service_enabled fail2ban; then
    systemctl enable fail2ban >/dev/null 2>&1 || { err "Не удалось включить автозапуск Fail2ban."; return 1; }
    ok "Автозапуск включён."
  fi
  # A minimal Debian image may have no auth.log: configure the journal backend before starting.
  if ! service_active fail2ban; then
    if [[ -f $F2B_JAIL ]] && fail2ban-client -t >/dev/null 2>&1; then
      if systemctl start fail2ban; then ok "fail2ban запущен."; else warn "Fail2ban не запущен — проверь конфигурацию jail."; fi
    else
      info "Запуск Fail2ban после настройки sshd jail (backend=systemd)."
    fi
  fi
  return 0
}

# Keep the distro's actual failure patterns; extend only the daemon identifier
# and journal selection for the split OpenSSH processes.
f2b_render_jail() {
  cat <<EOF
# Создано ${APP_NAME} $(date '+%F %T')
# Основной файл jail.conf не трогаем — свои настройки держим в jail.d.
[sshd]
enabled  = true
port     = $1
backend  = systemd
filter   = sshd[_daemon="sshd(?:-session|-auth)?"]
journalmatch = _SYSTEMD_UNIT=ssh.service + _SYSTEMD_UNIT=sshd.service + _COMM=sshd + _COMM=sshd-session + _COMM=sshd-auth
maxretry = $2
findtime = $3
bantime  = $4
ignoreip = $5
EOF
}

f2b_write_jail() { # f2b_write_jail port maxretry findtime bantime ignoreip
  local port=$1 maxretry=$2 findtime=$3 bantime=$4 ignoreip=$5 bak="" out p
  local -a jail_ports=()
  read -r -a jail_ports <<<"${port//,/ }"
  (( ${#jail_ports[@]} > 0 )) || return 1
  for p in "${jail_ports[@]}"; do valid_port "$p" || { err "Недопустимый SSH-порт: $p"; return 1; }; done
  install -d -m 0755 "$(dirname "$F2B_JAIL")" || return 1
  if [[ -f $F2B_JAIL ]]; then
    bak="${F2B_JAIL}.bak.$(date +%Y%m%d-%H%M%S)"
    cp -a "$F2B_JAIL" "$bak" || { err "Не удалось создать бэкап Fail2ban."; return 1; }
    ok "Резервная копия: $bak"
  fi
  if ! f2b_render_jail "$port" "$maxretry" "$findtime" "$bantime" "$ignoreip" >"$F2B_JAIL"; then
    if [[ -n $bak ]]; then cp -a "$bak" "$F2B_JAIL" || err "Не удалось восстановить конфиг."; else rm -f "$F2B_JAIL"; fi
    return 1
  fi
  ok "Записан $F2B_JAIL"

  if ! out="$(fail2ban-client -t 2>&1)"; then
    err "Конфигурация не прошла проверку:"; echo "$out"
    if [[ -n $bak ]]; then cp -a "$bak" "$F2B_JAIL" && warn "Восстановлена предыдущая версия."; else rm -f "$F2B_JAIL"; warn "Новый файл удалён."; fi
    return 1
  fi
  ok "Проверка конфигурации (fail2ban-client -t) пройдена."

  if ! systemctl restart fail2ban; then
    err "Не удалось перезапустить fail2ban. Смотри: journalctl -u fail2ban"
    f2b_restore_jail "$F2B_JAIL" "$bak" || warn "Откат Fail2ban не подтверждён."
    return 1
  fi
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    fail2ban-client ping >/dev/null 2>&1 && break
    sleep 1
  done
  if fail2ban-client ping >/dev/null 2>&1; then ok "fail2ban перезапущен и отвечает."; else
    err "fail2ban не отвечает после перезапуска."
    f2b_restore_jail "$F2B_JAIL" "$bak" || warn "Откат Fail2ban не подтверждён."
    return 1
  fi
  echo; fail2ban-client status sshd
}

# ══════════════════════════ Docker ══════════════════════════

mod_docker() {
  header "6. Docker"
  if cmd_exists docker; then
    ok "Docker уже установлен: $(docker --version 2>/dev/null)"
    if docker compose version >/dev/null 2>&1; then
      ok "Compose: $(docker compose version 2>/dev/null)"
    else
      warn "Плагин docker compose не найден."
    fi
    ui_section "Состояние"
    ui_service_rows docker
    if ! service_active docker; then
      warn "Служба docker не запущена."
      if confirm "Запустить и включить автозапуск?" Y; then
        systemctl enable --now docker && ok "Docker запущен." || err "Не удалось запустить Docker."
      fi
    fi
    pause; return 0
  fi

  info "Docker не найден. Установка — официальным скриптом $DOCKER_URL."
  confirm "Установить Docker?" Y || { info "Отменено."; pause; return 0; }
  if ! docker_install_apply; then pause; return 1; fi
  if confirm "Проверить работу тестовым контейнером hello-world?" Y; then
    if docker run --rm hello-world >/dev/null 2>&1; then ok "Тестовый контейнер отработал."; else err "Тестовый контейнер не запустился."; fi
  fi
  pause
}

mod_docker_logrotate() {
  header "Docker: ротация логов"
  if ! cmd_exists docker; then err "Docker не установлен."; pause; return 1; fi
  if ! cmd_exists python3; then err "Нужен python3 для безопасного изменения daemon.json."; pause; return 1; fi
  hint "Без ротации логи контейнеров растут бесконечно и могут забить диск."
  if [[ -s $DOCKER_DAEMON_JSON ]]; then
    info "Текущий $DOCKER_DAEMON_JSON:"; sed 's/^/    /' "$DOCKER_DAEMON_JSON"; echo
  fi
  ask_re "max-size — размер одного файла лога" "10m" '^[1-9][0-9]*[kmg]$' "Формат: 10m, 100m, 1g."
  local size=$ASK_RESULT
  ask_re "max-file — сколько файлов хранить" "3" '^[1-9][0-9]*$' "Нужно целое число больше нуля."
  local nfiles=$ASK_RESULT
  echo
  warn "Для применения нужен перезапуск Docker (контейнеры с restart: always/unless-stopped поднимутся сами)."
  hint "Настройка действует только на НОВЫЕ контейнеры — после неё пересоздай их (Remnanode → «Перезапустить»)."
  confirm "Применить?" Y || { info "Отменено."; pause; return 0; }
  docker_logrotate_apply "$size" "$nfiles"
  pause
}

docker_cleanup_apply() {
  case $1 in
    safe) docker image prune -f && docker builder prune -f ;;
    deep) docker system prune -a -f ;;
    *) return 1 ;;
  esac
}

mod_docker_cleanup() {
  header "Docker: очистка места"
  if ! cmd_exists docker || ! service_active docker; then err "Docker не установлен или не запущен."; pause; return 1; fi
  docker system df
  echo
  menu_item 1 "Безопасная: «висячие» образы и кэш сборки"
  menu_item 2 "Глубокая: остановленные контейнеры, сети и неиспользуемые образы"
  menu_item 0 "Назад"
  echo; read_choice
  case $CHOICE in
    1)
      warn "Контейнеры, сети и тома не удаляются."
      confirm "Выполнить безопасную очистку?" N || return 0
      if docker_cleanup_apply safe; then ok "Готово."; else err "Очистка завершилась ошибкой; часть данных могла быть удалена."; pause; return 1; fi
      ;;
    2)
      warn "Удалятся остановленные контейнеры (включая их записываемые слои), неиспользуемые сети, образы и кэш. Тома не затрагиваются."
      confirm_word "Выполнить глубокую очистку?" "да" || return 0
      if docker_cleanup_apply deep; then ok "Готово."; else err "Очистка завершилась ошибкой; часть данных могла быть удалена."; pause; return 1; fi
      ;;
    *) return 0 ;;
  esac
  echo; docker system df
  pause
}

mod_docker_info() {
  header "Docker: контейнеры и ресурсы"
  if ! cmd_exists docker || ! service_active docker; then err "Docker не установлен или не запущен."; pause; return 1; fi
  docker ps -a --format 'table {{.Names}}\t{{.Status}}\t{{.Image}}'
  echo
  docker stats --no-stream --format 'table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}' 2>/dev/null
  echo
  docker system df
  pause
}

menu_docker() {
  while true; do
    header "6. Docker"
    menu_item 1 "Установить / показать статус"
    menu_item 2 "Ротация логов контейнеров"
    menu_item 3 "Очистка места"
    menu_item 4 "Контейнеры и ресурсы"
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      1) mod_docker ;;
      2) mod_docker_logrotate ;;
      3) mod_docker_cleanup ;;
      4) mod_docker_info ;;
      0) return 0 ;;
      *) warn "Нет такого пункта."; sleep 1 ;;
    esac
  done
}

docker_install_apply() {
  if cmd_exists docker; then
    ok "Docker уже установлен: $(docker --version 2>/dev/null)"
    if ! service_active docker; then
      if systemctl enable --now docker >/dev/null 2>&1; then ok "Docker запущен."; else err "Не удалось запустить Docker."; return 1; fi
    fi
    if ! docker compose version >/dev/null 2>&1; then
      err "Docker установлен, но отсутствует Compose v2. Установи совместимый плагин из репозитория Docker или дистрибутива."; return 1
    fi
    return 0
  fi
  ensure_curl || return 1
  local tmp rc
  tmp="$(mktemp)"
  step "Скачиваю установочный скрипт"
  if ! download "$DOCKER_URL" "$tmp"; then
    err "Не удалось скачать $DOCKER_URL (проверь интернет, DNS, доступность сайта)."
    rm -f "$tmp"; return 1
  fi
  ok "Скачано."
  step "Устанавливаю Docker (это займёт пару минут)"
  sh "$tmp"; rc=$?
  rm -f "$tmp"
  if (( rc != 0 )); then err "Установка завершилась с ошибкой (код $rc). Смотри вывод выше."; return 1; fi
  systemctl enable --now docker >/dev/null 2>&1
  if cmd_exists docker && service_active docker; then
    ok "Docker установлен: $(docker --version)"
    if docker compose version >/dev/null 2>&1; then ok "Compose: $(docker compose version)"
    else err "Docker установлен, но Compose v2 недоступен."; return 1; fi
  else
    err "Docker установлен, но служба не запущена. Смотри: journalctl -u docker"; return 1
  fi
}

docker_logrotate_apply() { # docker_logrotate_apply РАЗМЕР КОЛ-ВО_ФАЙЛОВ
  local size=$1 nfiles=$2 bak=""
  if ! cmd_exists docker; then err "Docker не установлен."; return 1; fi
  if ! cmd_exists python3; then err "Нужен python3 для безопасного изменения daemon.json."; return 1; fi
  install -d -m 0755 "$(dirname "$DOCKER_DAEMON_JSON")"
  if [[ -f $DOCKER_DAEMON_JSON ]]; then
    backup_prepare
    bak="$BACKUP_DIR/daemon.json.$(date +%Y%m%d-%H%M%S)"
    cp -a "$DOCKER_DAEMON_JSON" "$bak" && ok "Резервная копия: $bak"
  fi
  if ! python3 - "$DOCKER_DAEMON_JSON" "$size" "$nfiles" <<'PY'
import json, os, sys
path, size, nfiles = sys.argv[1], sys.argv[2], sys.argv[3]
data = {}
if os.path.exists(path) and os.path.getsize(path) > 0:
    with open(path) as f:
        data = json.load(f)
data["log-driver"] = "json-file"
opts = data.get("log-opts", {})
opts.update({"max-size": size, "max-file": nfiles})
data["log-opts"] = opts
tmp = path + ".tmp"
with open(tmp, "w") as f:
    json.dump(data, f, indent=2)
    f.write("\n")
os.replace(tmp, path)
PY
  then
    err "Не удалось обновить daemon.json (возможно, в нём некорректный JSON). Файл не изменён."
    return 1
  fi
  ok "daemon.json обновлён."
  if systemctl restart docker; then
    ok "Docker перезапущен."
    info "Драйвер логов: $(docker info --format '{{.LoggingDriver}}' 2>/dev/null)"
  else
    err "Docker не запустился с новой конфигурацией — возвращаю прежнюю."
    if [[ -n $bak ]]; then cp -a "$bak" "$DOCKER_DAEMON_JSON"; else rm -f "$DOCKER_DAEMON_JSON"; fi
    systemctl restart docker
    return 1
  fi
}

# ══════════════════════════ Remnanode ══════════════════════════

remna_require_docker() {
  if ! cmd_exists docker || ! docker compose version >/dev/null 2>&1; then
    err "Нужен Docker с плагином compose — сначала пункт 6."
    return 1
  fi
  if ! service_active docker; then
    err "Служба docker не запущена (systemctl start docker)."
    return 1
  fi
}

remna_require_compose() {
  remna_require_docker || return 1
  if [[ ! -s $REMNA_COMPOSE ]]; then
    err "Нет файла $REMNA_COMPOSE — сначала «Первичная настройка»."
    return 1
  fi
}

rcompose() { (cd "$REMNA_DIR" && docker compose "$@"); }

remna_locked() ( # same lock as watchdog, released automatically
  install -d -m 0755 "$STATE_DIR" || return 1
  exec 9>"$STATE_DIR/watchdog.lock" || return 1
  flock -x -w 10 9 || { err "Другая операция Remnanode уже выполняется."; return 1; }
  "$@"
)

remna_start_apply() {
  if [[ -e $REMNA_STOP_FLAG.restore-pending ]]; then
    warn "Восстановление не завершено — сначала восстанови проверенную копию."; return 1
  fi
  rcompose up -d || return 1
  rm -f -- "$REMNA_STOP_FLAG"
}

remna_stop_apply() {
  touch "$REMNA_STOP_FLAG" || return 1
  if ! rcompose down; then
    warn "Остановка не подтверждена; автоперезапуск оставлен отключённым до ручного запуска."
    return 1
  fi
}

remna_restart_apply() {
  if [[ -e $REMNA_STOP_FLAG.restore-pending ]]; then
    warn "Восстановление не завершено — перезапуск отменён."; return 1
  fi
  rcompose down && remna_start_apply
}

remna_update_apply() {
  if [[ -e $REMNA_STOP_FLAG.restore-pending ]]; then
    warn "Восстановление не завершено — обновление отменено."; return 1
  fi
  rcompose pull || { err "pull не удался — нода не остановлена."; return 1; }
  remna_restart_apply
}

remna_edit_compose() {
  cmd_exists nano || apt_install nano || return 1
  touch "$REMNA_COMPOSE"
  nano "$REMNA_COMPOSE"
  if [[ ! -s $REMNA_COMPOSE ]]; then
    warn "Файл пуст — конфиг не вставлен."
    return 1
  fi
}

remna_validate() {
  local out
  if out="$(cd "$REMNA_DIR" && docker compose config -q 2>&1)"; then
    ok "docker-compose.yml корректен."
  else
    err "В docker-compose.yml есть ошибка:"; echo "$out"
    return 1
  fi
}

remna_offer_logs() {
  if confirm "Показать логи? (Ctrl+C — вернуться в меню)" Y; then
    run_interruptible rcompose logs -f -t --tail 100
  fi
}

mod_remna_setup() {
  header "7. Remnanode: первичная настройка"
  remna_require_docker || { pause; return 1; }

  step "Каталог $REMNA_DIR"
  if [[ -d $REMNA_DIR ]]; then
    ok "Каталог уже существует."
  elif mkdir -p "$REMNA_DIR"; then
    ok "Каталог создан."
  else
    err "Не удалось создать каталог."; pause; return 1
  fi

  step "Файл docker-compose.yml"
  if [[ -s $REMNA_COMPOSE ]]; then
    ok "Файл уже существует."
    if confirm "Открыть в nano для правки?" N; then remna_edit_compose; fi
  else
    info "Сейчас откроется nano. Вставь в него конфиг docker-compose из панели управления нодами."
    hint "Сохранить: Ctrl+O, затем Enter.  Выйти: Ctrl+X."
    pause
    remna_edit_compose || { pause; return 1; }
  fi

  remna_validate || { pause; return 1; }

  if confirm "Подключить GeoIP Full + GeoSite Expanded перед запуском?" N; then
    remna_locked geo_install_apply || { err "Geodata не применены."; pause; return 1; }
  fi

  if confirm "Запустить контейнер сейчас?" Y; then
    step "Запуск"
    if remna_locked remna_start_apply; then
      ok "Контейнер запущен."
      rcompose ps
      echo; remna_offer_logs
    else
      err "Не удалось запустить. Проверь конфиг и логи."; pause; return 1
    fi
  fi
  pause
}

mod_remna_start() {
  header "Remnanode: запуск"
  remna_require_compose || { pause; return 1; }
  if remna_locked remna_start_apply; then ok "Запущено."; rcompose ps; echo; remna_offer_logs; else err "Не удалось запустить."; pause; return 1; fi
  pause
}

mod_remna_stop() {
  header "Remnanode: остановка"
  remna_require_compose || { pause; return 1; }
  warn "Контейнер будет остановлен и удалён (docker compose down). Конфиг и тома сохранятся."
  confirm "Остановить Remnanode?" N || { info "Отменено."; pause; return 0; }
  if remna_locked remna_stop_apply; then
    ok "Остановлено."
    hint "Watchdog не будет перезапускать ноду, пока ты сам её не запустишь."
  else
    err "Не удалось остановить."; pause; return 1
  fi
  pause
}

mod_remna_restart() {
  header "Remnanode: перезапуск"
  remna_require_compose || { pause; return 1; }
  remna_validate || { pause; return 1; }
  if remna_locked remna_restart_apply; then
    ok "Перезапущено."; rcompose ps; echo; remna_offer_logs
  else
    err "Перезапуск не удался."; pause; return 1
  fi
  pause
}

mod_remna_update() {
  header "Remnanode: обновление и перезапуск"
  remna_require_compose || { pause; return 1; }
  remna_validate || { pause; return 1; }
  step "Загружаю образы и пересоздаю контейнер"
  if remna_locked remna_update_apply; then
    ok "Обновлено и запущено."
    rcompose ps
    if confirm "Удалить старые неиспользуемые образы (docker image prune)?" Y; then
      docker image prune -f >/dev/null && ok "Старые образы удалены."
    fi
    echo; remna_offer_logs
  else
    err "Обновление или запуск завершились ошибкой."; pause; return 1
  fi
  pause
}

mod_remna_logs() {
  header "Remnanode: логи (Ctrl+C — выход)"
  remna_require_compose || { pause; return 1; }
  run_interruptible rcompose logs -f -t --tail 100
  pause
}

mod_remna_status() {
  header "Remnanode: статус"
  remna_require_compose || { pause; return 1; }
  ui_section "Конфигурация"
  ui_kv "Compose" "$REMNA_COMPOSE" 12
  if [[ -e $REMNA_STOP_FLAG.restore-pending ]]; then ui_line bad "Восстановление не завершено; запуск и Watchdog заблокированы."; fi
  ui_section "Контейнеры"
  rcompose ps -a
  pause
}

mod_remna_edit() {
  header "Remnanode: правка docker-compose.yml"
  remna_require_docker || { pause; return 1; }
  [[ -d $REMNA_DIR ]] || mkdir -p "$REMNA_DIR"
  remna_edit_compose || { pause; return 1; }
  remna_validate || { pause; return 1; }
  hint "Чтобы изменения применились — «Перезапустить»."
  pause
}

menu_remna() {
  while true; do
    header "7. Remnanode"
    menu_item 1 "Первичная настройка (папка, compose-файл, запуск)"
    menu_item 2 "Запустить"
    menu_item 3 "Остановить"
    menu_item 4 "Перезапустить"
    menu_item 5 "Обновить (pull + перезапуск)"
    menu_item 6 "Логи контейнера (docker compose logs)"
    menu_item 7 "Логи xray (xlogs)"
    menu_item 8 "Ошибки xray (xerrors)"
    menu_item 9 "Статус"
    menu_item 10 "Править docker-compose.yml"
    menu_item 11 "Зайти в контейнер (shell)"
    menu_item 12 "Бэкап конфигов"
    menu_item 13 "Восстановить из бэкапа"
    menu_item 14 "Watchdog (контроль и автоперезапуск)"
    menu_item 15 "GeoData Manager (GeoIP / GeoSite)"
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      1)  mod_remna_setup ;;
      2)  mod_remna_start ;;
      3)  mod_remna_stop ;;
      4)  mod_remna_restart ;;
      5)  mod_remna_update ;;
      6)  mod_remna_logs ;;
      7)  mod_remna_xlogs ;;
      8)  mod_remna_xerrors ;;
      9)  mod_remna_status ;;
      10) mod_remna_edit ;;
      11) mod_remna_shell ;;
      12) mod_remna_backup ;;
      13) mod_remna_restore ;;
      14) menu_watchdog ;;
      15) menu_geodata ;;
      0)  return 0 ;;
      *)  warn "Нет такого пункта."; sleep 1 ;;
    esac
  done
}

remna_container_running() {
  local names
  names="$(docker ps --format '{{.Names}}' 2>/dev/null)"
  grep -qx "$REMNA_CONTAINER" <<<"$names"
}

remna_exec() { # remna_exec команда… — интерактивно внутри контейнера
  remna_require_docker || return 1
  if ! remna_container_running; then
    err "Контейнер $REMNA_CONTAINER не запущен."
    return 1
  fi
  local rc
  run_interruptible docker exec -it "$REMNA_CONTAINER" "$@"
  rc=$?
  if (( rc == 126 || rc == 127 )); then
    err "Команда «$1» не найдена в контейнере (возможно, другая версия образа)."
  fi
  return "$rc"
}

mod_remna_xlogs() {
  header "Remnanode: логи xray (xlogs)"
  info "Команда: docker exec -it $REMNA_CONTAINER xlogs   (выход — Ctrl+C)"
  remna_exec xlogs
  pause
}

mod_remna_xerrors() {
  header "Remnanode: ошибки xray (xerrors)"
  info "Команда: docker exec -it $REMNA_CONTAINER xerrors   (выход — Ctrl+C)"
  remna_exec xerrors
  pause
}

mod_remna_shell() {
  header "Remnanode: консоль контейнера"
  info "Выход из консоли — exit"
  remna_exec sh -c 'command -v bash >/dev/null 2>&1 && exec bash || exec sh'
  pause
}

mod_remna_backup() {
  header "Remnanode: бэкап конфигов"
  if [[ ! -d $REMNA_DIR ]]; then err "Каталога $REMNA_DIR нет — нечего сохранять."; pause; return 1; fi
  if backup_create remnanode "$REMNA_DIR"; then
    ok "Бэкап создан: $BACKUP_RESULT"
    warn "В архиве лежат секреты ноды (ключи из docker-compose.yml). Доступ только у root — не выкладывай файл никуда."
    hint "Хранятся последние 10 копий."
  fi
  pause
}

remna_archive_paths_ok() {
  local listing
  listing="$(tar -tzf "$1" 2>/dev/null)" || return 1
  [[ -n $listing ]] || return 1
  awk '
    $0 !~ /^opt\/remnanode(\/|$)/ || $0 ~ /(^|\/)\.\.(\/|$)/ {bad=1}
    END {exit bad ? 1 : 0}
  ' <<<"$listing"
}

remna_restore_backup() {
  local dir=$1
  [[ -d $dir ]] || return 0
  if ! backup_create prerestore-remnanode "$dir"; then
    err "Не удалось сохранить текущее состояние — восстановление отменено."; return 1
  fi
  ok "Текущее состояние сохранено: $BACKUP_RESULT"
}

remna_stage_archive() { # local trusted backup; regular files/directories only
  local archive=$1 stage=$2 types
  remna_archive_paths_ok "$archive" || return 1
  types="$(LC_ALL=C tar -tvzf "$archive" 2>/dev/null)" || return 1
  awk 'substr($0,1,1)!="-" && substr($0,1,1)!="d" {bad=1} END {exit bad ? 1 : 0}' <<<"$types" || return 1
  tar -xzf "$archive" -C "$stage" --no-same-owner --no-same-permissions || return 1
  [[ -s $stage/opt/remnanode/docker-compose.yml ]]
}

remna_restore_apply() ( # stage and validate before touching live files
  local archive=$1 target=$2 stage marker=${3:-$REMNA_STOP_FLAG.restore-pending} recovery="нет (новая установка)"
  stage="$(mktemp -d)" || return 1
  trap 'rm -rf -- "$stage"' EXIT
  if ! remna_stage_archive "$archive" "$stage"; then err "Архив не прошёл проверку."; return 1; fi
  if ! (cd "$stage/opt/remnanode" && docker compose config -q); then err "Конфигурация из архива не прошла проверку Compose."; return 1; fi
  if [[ -d $target ]]; then
    remna_restore_backup "$target" || return 1
    recovery=$BACKUP_RESULT
  fi
  # Persist before live writes, including interruption. Keep independent of manual stop.
  if ! (umask 077; printf '%s\n' "$recovery" >"$marker"); then
    err "Не удалось установить защиту восстановления — копирование отменено."; return 1
  fi
  if ! mkdir -p "$target" || ! cp -a "$stage/opt/remnanode/." "$target/"; then
    err "Копирование не завершено; возможны частичные изменения. Копия: $recovery"
    warn "Запуск, перезапуск и Watchdog заблокированы до успешного восстановления."; return 1
  fi
  if ! (cd "$target" && docker compose config -q); then
    err "Конфигурация после копирования не прошла проверку. Копия: $recovery"
    warn "Запуск, перезапуск и Watchdog заблокированы до успешного восстановления."; return 1
  fi
  rm -f -- "$marker" || { err "Не удалось снять защиту восстановления."; return 1; }
)

mod_remna_restore() {
  header "Remnanode: восстановление из бэкапа"
  backup_pick "*remnanode-*.tar.gz" || { pause; return 0; }
  local f=$BACKUP_PICKED
  if ! remna_archive_paths_ok "$f"; then
    err "Архив повреждён или содержит посторонние пути — восстановление отменено."
    pause; return 1
  fi
  warn "Файлы в $REMNA_DIR будут перезаписаны содержимым архива."
  confirm "Восстановить из $(basename "$f")?" N || { info "Отменено."; pause; return 0; }
  if ! remna_locked remna_restore_apply "$f" "$REMNA_DIR"; then pause; return 1; fi
  ok "Файлы восстановлены. Существующие файлы вне архива сохранены."
  if confirm "Перезапустить Remnanode с восстановленным конфигом?" N; then
    if remna_locked remna_restart_apply; then ok "Перезапущено."; rcompose ps; else err "Перезапуск не удался."; pause; return 1; fi
  fi
  pause
}

remna_running_status() { # 0 running, 1 stopped, 2 query failed
  [[ -s $REMNA_COMPOSE ]] || return 1
  service_active docker || return 1
  local ids
  ids="$(cd "$REMNA_DIR" && timeout 10 docker compose ps --status running -q 2>/dev/null)" || return 2
  [[ -n $ids ]]
}

remna_is_running() { remna_running_status; }

remna_panel_state() { # печатает «уровень|текст» для панели статусов
  if [[ -e $REMNA_STOP_FLAG.restore-pending ]]; then echo "bad|восстановление не завершено"; return 0; fi
  if [[ ! -s $REMNA_COMPOSE ]]; then echo "off|не настроен"; return 0; fi
  if ! cmd_exists docker; then echo "unknown|команда Docker недоступна"; return 0; fi
  local n since st txt rows
  if ! rows="$(cd "$REMNA_DIR" && timeout 5 docker compose ps --status running -q remnanode 2>/dev/null)"; then
    echo "unknown|состояние Remnanode не подтверждено"; return 0
  fi
  if ! n="$(awk 'NF {if(NF!=1 || $1!~/^[0-9a-f]+$/ || length($1)<12 || length($1)>64)bad=1; n++} END{if(bad)exit 1;print n+0}' <<<"$rows")"; then
    echo "unknown|ответ Compose не распознан"; return 0
  fi
  if (( n > 0 )); then echo "ok|запущен (контейнеров: $n)"; return 0; fi
  if [[ -f $REMNA_STOP_FLAG ]]; then echo "warn|остановлен вручную"; return 0; fi
  since="$(wd_state_get down_since)"
  st="$(wd_state_get status)"
  txt="упал или не запущен"
  if [[ -n $since ]]; then txt="упал: не работает с $(date -d "@$since" '+%d.%m %H:%M')"; fi
  if [[ $st == failed ]]; then
    txt+=" · авто-перезапуск не помог"
  elif [[ $st == down ]] && wd_autorestart_on; then
    txt+=" · идёт авто-перезапуск"
  fi
  echo "bad|$txt"
}

# ══════════════════════════ Remnanode: GeoData Manager ══════════════════════════
# Separate Compose override; never modify the user's primary Compose.
geo_dir() { printf '%s/geodata-vpsmenu\n' "$REMNA_DIR"; }
geo_override() { printf '%s/docker-compose.override.yml\n' "$REMNA_DIR"; }
geo_owned() { [[ -f $1 && ! -L $1 ]] && [[ $(head -n 1 -- "$1") == '# vpsmenu-geodata-v1' ]]; }
geo_active_dir() {
  local file=$1 dir root
  geo_owned "$file" || return 1
  dir=$(sed -n '2s/^# generation: //p' "$file")
  root=$(geo_dir)
  [[ $dir == "$root"/release.* && ${dir#"$root"/} =~ ^release\.[A-Za-z0-9]+$ && -d $dir && ! -L $dir ]] || return 1
  printf '%s\n' "$dir"
}
geo_preflight() {
  remna_require_compose || return 1
  local override f services
  override=$(geo_override)
  if [[ -e $REMNA_STOP_FLAG.restore-pending ]]; then err "Незавершённое восстановление Remnanode."; return 1; fi
  if [[ -e $override || -L $override ]]; then
    geo_active_dir "$override" >/dev/null || { err "Существующий Compose override не принадлежит GeoData Manager."; return 1; }
  fi
  for f in compose.yaml compose.yml compose.override.yaml compose.override.yml docker-compose.override.yaml; do
    if [[ -e $REMNA_DIR/$f || -L $REMNA_DIR/$f ]]; then err "Нестандартный Compose: $f. Автоматическое изменение отменено."; return 1; fi
  done
  [[ -z ${COMPOSE_FILE:-} ]] || { err "COMPOSE_FILE задан; автоматическое изменение отменено."; return 1; }
  if [[ -f $REMNA_DIR/.env ]] && grep -Eq '^[[:space:]]*(export[[:space:]]+)?COMPOSE_FILE[[:space:]]*=' "$REMNA_DIR/.env"; then
    err "COMPOSE_FILE в .env: автоматическое изменение отменено."; return 1
  fi
  services=$(rcompose config --services 2>/dev/null) || return 1
  [[ $services == remnanode ]] || { err "Поддерживается только Compose с одним сервисом remnanode."; return 1; }
  cmd_exists python3 || { err "Нужен python3."; return 1; }
}
geo_download_file() {
  local base=$1 asset=$2 target=$3 dir=$4 expected
  curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 300 --retry 2 "$base/$asset.sha256sum" -o "$dir/$asset.sha256sum" || return 1
  read -r expected _ <"$dir/$asset.sha256sum" || [[ -n ${expected:-} ]] || return 1
  [[ $expected =~ ^[0-9a-fA-F]{64}$ ]] || return 1
  curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 600 --retry 2 "$base/$asset" -o "$dir/$target" || return 1
  [[ -s $dir/$target ]] || return 1
  (cd "$dir" && printf '%s  %s\n' "$expected" "$target" | sha256sum -c -) || return 1
  chmod 0644 "$dir/$target"
}
geo_download() {
  local dir=$1 tag base
  step "Поиск актуального релиза GeoData"
  tag=$(curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 60 --retry 2 \
    https://api.github.com/repos/XTLS/Xray-rules-dat/releases/latest | python3 -c 'import json,sys; print(json.load(sys.stdin)["tag_name"])') || return 1
  [[ $tag =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$ ]] || return 1
  base="https://github.com/XTLS/Xray-rules-dat/releases/download/$tag"
  step "GeoIP Full: загрузка и SHA-256"
  geo_download_file "$base" geoip-full.dat geoip.dat "$dir" || return 1
  step "GeoSite Expanded: загрузка и SHA-256"
  geo_download_file "$base" geosite-expand.dat geosite.dat "$dir" || return 1
  printf '%s\n' "$tag" >"$dir/release"
}
geo_render_override() {
  local dir=$1
  cat <<EOF
# vpsmenu-geodata-v1
# generation: $dir
services:
  remnanode:
    volumes:
      - "$dir/geoip.dat:/usr/local/share/xray/geoip.dat:ro"
      - "$dir/geosite.dat:/usr/local/share/xray/geosite.dat:ro"
EOF
}
geo_verify_effective() {
  local dir=$1
  rcompose config --format json 2>/dev/null | python3 -c '
import json, sys
vols=json.load(sys.stdin)["services"]["remnanode"].get("volumes", [])
for name in ("geoip.dat", "geosite.dat"):
    matches=[v for v in vols if v.get("target")=="/usr/local/share/xray/"+name]
    if len(matches)!=1 or matches[0].get("type")!="bind" or matches[0].get("source")!=sys.argv[1]+"/"+name or not matches[0].get("read_only"):
        sys.exit(1)
' "$dir"
}
geo_set_override() { # empty candidate means restore original primary Compose
  local candidate=$1 override tmp
  override=$(geo_override)
  if [[ ! -s $candidate ]]; then rm -f -- "$override"; return; fi
  tmp=$(mktemp "$REMNA_DIR/.geodata-override.XXXXXX") || return 1
  if ! install -m 0644 "$candidate" "$tmp" || ! mv -fT -- "$tmp" "$override"; then rm -f -- "$tmp"; return 1; fi
}
geo_xray_pid() {
  local rows
  rows=$(timeout 10 docker top "$REMNA_CONTAINER" -eo pid,comm 2>/dev/null) || return 1
  # Remnanode uses rw-core (symlink to Xray); older images may use xray.
  awk 'NF==2 && $1 ~ /^[0-9]+$/ && ($2=="xray" || $2=="rw-core") { pid=$1; n++ } END { if(n==1) print pid; else exit 1 }' <<<"$rows"
}
geo_xray_up() {
  geo_xray_pid >/dev/null
}
geo_wait_xray() {
  local i stable=0 pid last=''
  info "Ожидание Xray после пересоздания (до 30 проверок). Не прерывай Ctrl+C: операция ещё не завершена."
  for ((i=0;i<30;i++)); do
    if pid=$(geo_xray_pid); then
      if [[ $pid == "$last" ]]; then stable=$((stable+1)); else stable=1; last=$pid; fi
      info "Проверка $((i+1))/30: Xray обнаружен (PID $pid), стабильность $stable/3."
      if (( stable >= 3 )); then return 0; fi
    else
      stable=0; last=''
      info "Проверка $((i+1))/30: ожидаем запуска Xray."
    fi
    if (( i < 29 )); then sleep 4; fi
  done
  err "Запуск Xray не подтверждён за 30 проверок."
  return 1
}
geo_recreate() {
  info "Пересоздание Remnanode с текущим локальным образом."
  rcompose up -d --no-deps --force-recreate --pull never remnanode && geo_wait_xray
}
geo_current_image_ok() {
  local configured running local_id id compose_id
  configured=$(rcompose config --images 2>/dev/null) || return 1
  [[ -n $configured && $configured != *$'\n'* ]] || return 1
  running=$(docker inspect --format '{{.Image}}' "$REMNA_CONTAINER") || return 1
  local_id=$(docker image inspect --format '{{.Id}}' "$configured") || return 1
  id=$(docker inspect --format '{{.Id}}' "$REMNA_CONTAINER") || return 1
  compose_id=$(rcompose ps -q remnanode) || return 1
  [[ $running == "$local_id" && $id == "$compose_id" ]]
}
geo_prune() { # only our generation directories; keep current and rollback
  local root active previous d
  root=$(geo_dir)
  active=$(geo_active_dir "$(geo_override)" || true)
  previous=$(geo_active_dir "$root/previous.override" || true)
  for d in "$root"/release.*; do
    [[ -d $d && ! -L $d && ${d##*/} =~ ^release\.[A-Za-z0-9]+$ ]] || continue
    [[ $d == "$active" || $d == "$previous" ]] || rm -rf -- "$d"
  done
}
geo_activate() { # caller holds remna_locked; candidate file must be outside active override
  local candidate=$1 root old override dir='' running=0 marker
  root=$(geo_dir); override=$(geo_override); marker="$REMNA_STOP_FLAG.restore-pending"
  old=$(mktemp "$root/.old.XXXXXX") || return 1
  if [[ -e $override ]] && ! cp -- "$override" "$old"; then rm -f -- "$old"; return 1; fi
  if [[ -s $candidate ]]; then dir=$(geo_active_dir "$candidate") || { rm -f -- "$old"; return 1; }; fi
  if remna_container_running; then
    running=1
    geo_current_image_ok || { err "Образ/Compose отличается от запущенного: обновление Geodata отменено."; rm -f -- "$old"; return 1; }
    [[ ! -e $REMNA_STOP_FLAG ]] || { err "Установлен флаг ручной остановки."; rm -f -- "$old"; return 1; }
  else
    # Refuse unknown Docker state rather than assuming a stopped node.
    local state
    state=$(rcompose ps --status running -q remnanode) || { rm -f -- "$old"; return 1; }
    [[ -z $state ]] || { rm -f -- "$old"; return 1; }
  fi
  if ! (umask 077; printf 'GeoData recovery override: %s\n' "$old" >"$marker"); then rm -f -- "$old"; return 1; fi
  if geo_set_override "$candidate" && rcompose config -q &&
     { [[ -z $dir ]] || geo_verify_effective "$dir"; } &&
     { (( ! running )) || geo_recreate; }; then
    if ! mv -fT -- "$old" "$root/previous.override"; then err "Не удалось сохранить rollback; требуется ручная проверка: $marker"; return 1; fi
    rm -f -- "$marker" || return 1
    geo_prune
    if (( running )); then ok "Geodata применены; процесс Xray работает."; else info "Geodata подготовлены; Xray будет проверен после запуска ноды."; fi
    return 0
  fi
  warn "Применение не удалось; восстанавливаю предыдущий Compose override."
  if geo_set_override "$old" && rcompose config -q && { (( ! running )) || geo_recreate; }; then
    rm -f -- "$marker" "$old" || return 1
    warn "Предыдущая конфигурация восстановлена."
  else
    err "Откат не подтверждён. Watchdog заблокирован. Копия: $old; маркер: $marker"
  fi
  return 1
}
geo_install_apply() {
  geo_preflight || return 1
  cmd_exists curl || { err "Нужен curl."; return 1; }
  local root dir current candidate rc
  root=$(geo_dir)
  [[ ! -L $root ]] && install -d -m 0755 "$root" || return 1
  dir=$(mktemp -d "$root/release.XXXXXXXX") || return 1
  chmod 0755 "$dir" || return 1
  if ! geo_download "$dir"; then err "Загрузка или SHA-256 не прошли проверку; нода не изменена."; rm -rf -- "$dir"; return 1; fi
  current=$(geo_active_dir "$(geo_override)" || true)
  if [[ -n $current ]] && cmp -s "$dir/geoip.dat" "$current/geoip.dat" && cmp -s "$dir/geosite.dat" "$current/geosite.dat" && geo_verify_effective "$current"; then
    rm -rf -- "$dir"; ok "Базы уже актуальны."; return 0
  fi
  candidate=$(mktemp "$root/.candidate.XXXXXX") || return 1
  if ! geo_render_override "$dir" >"$candidate"; then rm -f -- "$candidate"; return 1; fi
  step "Применение конфигурации GeoData"
  geo_activate "$candidate"; rc=$?
  rm -f -- "$candidate"
  if (( rc != 0 )) && [[ ! -e $REMNA_STOP_FLAG.restore-pending ]]; then rm -rf -- "$dir"; fi
  return "$rc"
}
geo_rollback_apply() {
  geo_preflight || return 1
  local previous candidate rc
  previous="$(geo_dir)/previous.override"
  [[ -f $previous && ! -L $previous ]] || { err "Нет предыдущей конфигурации."; return 1; }
  candidate=$(mktemp "$(geo_dir)/.rollback.XXXXXX") || return 1
  if ! cp -- "$previous" "$candidate"; then rm -f -- "$candidate"; return 1; fi
  geo_activate "$candidate"; rc=$?
  rm -f -- "$candidate"
  return "$rc"
}
geo_default_apply() {
  geo_preflight || return 1
  local candidate rc
  geo_owned "$(geo_override)" || { info "Управляемый override отсутствует."; return 0; }
  candidate=$(mktemp "$(geo_dir)/.default.XXXXXX") || return 1
  geo_activate "$candidate"; rc=$?
  rm -f -- "$candidate"
  return "$rc"
}
geo_status() {
  local dir
  if dir=$(geo_active_dir "$(geo_override)"); then
    ui_kv "Режим" "GeoIP Full + GeoSite Expanded" 12
    ui_kv "Релиз" "$(cat "$dir/release" 2>/dev/null || echo '?')" 12
    ls -lh -- "$dir/geoip.dat" "$dir/geosite.dat"
    sha256sum -- "$dir/geoip.dat" "$dir/geosite.dat"
    if geo_verify_effective "$dir"; then ok "Compose использует управляемые базы."; else warn "Compose не подтверждён."; fi
  else
    info "Нет активного управляемого override; базы определяются исходным Compose/образом."
  fi
  if systemctl is-enabled --quiet vpsmenu-geodata.timer 2>/dev/null; then ok "Автообновление включено."; else info "Автообновление выключено."; fi
  if geo_xray_up; then ok "Процесс Xray работает."; else warn "Работа Xray не подтверждена."; fi
}
geo_auto_apply() {
  geo_preflight || return 1
  if [[ -e $REMNA_STOP_FLAG ]] || ! geo_owned "$(geo_override)" || ! remna_container_running; then info "GeoData: пропуск (нода остановлена или управляемые базы отключены)."; return 0; fi
  geo_xray_up || { err "GeoData: текущий Xray не работает; автообновление отменено."; return 1; }
  geo_install_apply
}
geo_timer_enable() {
  [[ -x $INSTALL_PATH ]] || { err "Сначала установи VPS Menu как команду."; return 1; }
  geo_preflight && geo_owned "$(geo_override)" && geo_xray_up || { err "Сначала установи и проверь базы на работающей ноде."; return 1; }
  cat >/etc/systemd/system/vpsmenu-geodata.service <<EOF
[Unit]
Description=VPS Menu GeoData update
After=docker.service
[Service]
Type=oneshot
ExecStart=$INSTALL_PATH --geodata-update
TimeoutStartSec=45min
EOF
  [[ $? == 0 ]] || return 1
  cat >/etc/systemd/system/vpsmenu-geodata.timer <<'EOF'
[Unit]
Description=Weekly VPS Menu GeoData update
[Timer]
OnCalendar=Mon *-*-* 04:00:00
RandomizedDelaySec=45min
Persistent=false
[Install]
WantedBy=timers.target
EOF
  [[ $? == 0 ]] || return 1
  systemctl daemon-reload && systemctl enable --now vpsmenu-geodata.timer
}
menu_geodata() {
  while true; do
    header "Remnanode: GeoData Manager"
    menu_item 1 "Установить / обновить GeoIP Full + GeoSite Expanded"
    menu_item 2 "Статус и контрольные суммы"
    menu_item 3 "Включить еженедельное автообновление"
    menu_item 4 "Отключить автообновление"
    menu_item 5 "Восстановить предыдущую конфигурацию"
    menu_item 6 "Вернуть базы исходного Compose / образа"
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      1) warn "При изменении баз работающая нода будет пересоздана."; if confirm "Продолжить?" N; then remna_locked geo_install_apply || err "Операция не завершена."; fi; pause ;;
      2) geo_status; pause ;;
      3) warn "По понедельникам в 04:00 (+ до 45 мин), местное время VPS. При изменении баз возможен разрыв соединений."; if confirm "Включить?" N; then remna_locked geo_timer_enable && ok "Таймер включён." || err "Не удалось включить таймер."; fi; pause ;;
      4) systemctl disable --now vpsmenu-geodata.timer && ok "Таймер выключен." || err "Не удалось выключить таймер."; pause ;;
      5) if confirm "Откатить базы? Возможен перерыв соединений." N; then remna_locked geo_rollback_apply || err "Откат не подтверждён."; fi; pause ;;
      6) warn "Встроенные базы могут не содержать используемые категории."; if confirm "Отключить управляемые базы?" N; then remna_locked geo_default_apply || err "Операция не завершена."; fi; pause ;;
      0) return 0 ;;
      *) warn "Нет такого пункта."; sleep 1 ;;
    esac
  done
}

# ══════════════════════════ Watchdog для Remnanode ══════════════════════════

wd_state_get() { kv_get "$REMNA_STATE" "$1"; }

wd_state_set() { kv_set "$REMNA_STATE" "$1" "$2"; }

wd_state_del() { kv_del "$REMNA_STATE" "$1"; }

wd_autorestart_on() { [[ "$(conf_get WATCHDOG_AUTORESTART)" == 1 ]]; }

wd_interval() {
  local v
  v="$(conf_get WATCHDOG_INTERVAL)"
  [[ $v =~ ^([1-9]|[1-5][0-9]|60)$ ]] || v=1
  printf '%s' "$v"
}

wd_max_attempts() {
  local v
  v="$(conf_get WATCHDOG_MAX_ATTEMPTS)"
  [[ $v =~ ^([1-9]|10)$ ]] || v=3
  printf '%s' "$v"
}

wd_enabled() { systemctl is-enabled --quiet "${APP_NAME}-watchdog.timer" 2>/dev/null; }

watchdog_run() ( # lock is held only while this check executes
  [[ -s $REMNA_COMPOSE ]] || return 0
  install -d -m 0755 "$STATE_DIR" 2>/dev/null || return 1
  exec 9>"$STATE_DIR/watchdog.lock" || return 1
  flock -n 9 || return 0

  local now prev att max probe restarts
  now="$(date +%s)"
  wd_state_set last_check "$now"

  if [[ -e $REMNA_STOP_FLAG.restore-pending ]]; then
    wd_state_set status restore_pending
    log WARN "Watchdog: восстановление не завершено, автозапуск заблокирован."
    return 0
  fi
  if [[ -f $REMNA_STOP_FLAG ]]; then
    wd_state_set status stopped
    wd_state_del down_since
    return 0
  fi

  prev="$(wd_state_get status)"
  probe=0
  remna_running_status || probe=$?
  if (( probe == 2 )); then
    log WARN "Watchdog: состояние Docker не подтверждено, автоперезапуск пропущен."
    return 1
  fi
  if (( probe == 0 )); then
    if [[ $prev == down || $prev == failed ]]; then log INFO "Remnanode снова работает."; fi
    wd_state_set status up
    wd_state_del down_since
    wd_state_set attempts 0
    return 0
  fi

  if [[ $prev != down && $prev != failed ]]; then
    wd_state_set status down
    wd_state_set down_since "$now"
    wd_state_set attempts 0
    log WARN "Remnanode не работает (обнаружено watchdog)."
  fi
  wd_autorestart_on || return 0

  att="$(wd_state_get attempts)"
  [[ $att =~ ^[0-9]{1,2}$ ]] || att=0
  att=$((10#$att))
  max="$(wd_max_attempts)"
  if (( att >= max )); then
    wd_state_set status failed
    return 0
  fi
  att=$((att + 1))
  wd_state_set attempts "$att"
  log WARN "Авто-перезапуск Remnanode: попытка $att из $max."
  [[ ! -f $REMNA_STOP_FLAG ]] || return 0
  if ! service_active docker && ! systemctl start docker; then log ERROR "Watchdog: не удалось запустить Docker."; return 1; fi
  [[ ! -f $REMNA_STOP_FLAG ]] || return 0
  if ! (cd "$REMNA_DIR" && timeout 60 docker compose up -d >/dev/null 2>&1); then
    log ERROR "Watchdog: compose up завершился ошибкой."; return 1
  fi
  sleep 5
  if remna_is_running; then
    wd_state_set status up
    wd_state_del down_since
    wd_state_set attempts 0
    wd_state_set last_restart "$now"
    restarts="$(wd_state_get restarts_total)"
    [[ $restarts =~ ^[0-9]{1,9}$ ]] || restarts=0
    wd_state_set restarts_total "$((10#$restarts + 1))"
    log OK "Remnanode перезапущен watchdog."
  else
    log ERROR "Авто-перезапуск Remnanode не помог (попытка $att из $max)."
    return 1
  fi
)

wd_write_units() {
  if [[ ! -x $INSTALL_PATH ]]; then
    err "Скрипт не установлен в систему ($INSTALL_PATH) — watchdog запускает его по расписанию."
    hint "Сначала: Сам скрипт → «Установить эту копию в систему»."
    return 1
  fi
  cat >"$WD_SERVICE" <<EOF || return 1
[Unit]
Description=${APP_NAME}: проверка Remnanode
After=docker.service

[Service]
Type=oneshot
ExecStart=${INSTALL_PATH} --watchdog
EOF
  cat >"$WD_TIMER" <<EOF || return 1
[Unit]
Description=${APP_NAME}: периодическая проверка Remnanode

[Timer]
OnBootSec=2min
OnUnitActiveSec=$(wd_interval)min
AccuracySec=10s

[Install]
WantedBy=timers.target
EOF
  systemctl daemon-reload
}

watchdog_enable() { # watchdog_enable [АВТОПЕРЕЗАПУСК 0|1 | keep]
  wd_write_units || return 1
  if [[ ${1:-keep} != keep ]]; then conf_set WATCHDOG_AUTORESTART "$1" || return 1; fi
  if [[ -z "$(conf_get WATCHDOG_AUTORESTART)" ]]; then conf_set WATCHDOG_AUTORESTART 0 || return 1; fi
  if systemctl enable --now "${APP_NAME}-watchdog.timer" >/dev/null 2>&1; then
    ok "Watchdog включён: проверка каждые $(wd_interval) мин."
    if wd_autorestart_on; then info "Автоперезапуск: включён."; else info "Автоперезапуск: выключен (нода только помечается в меню как упавшая)."; fi
  else
    err "Не удалось включить таймер ${APP_NAME}-watchdog.timer."; return 1
  fi
}

watchdog_disable() {
  systemctl disable --now "${APP_NAME}-watchdog.timer" >/dev/null 2>&1 || { err "Не удалось выключить таймер."; return 1; }
  rm -f "$WD_SERVICE" "$WD_TIMER" || return 1
  systemctl daemon-reload || return 1
  ok "Watchdog выключен."
}

mod_wd_status() {
  header "Контроль Remnanode"
  ui_section "Настройки контроля"
  if wd_enabled; then ui_kv "Контроль" "$(badge ok 'Включён')" 14; else ui_kv "Контроль" "$(badge off 'Выключен')" 14; fi
  ui_kv "Интервал" "$(wd_interval) мин" 14
  if wd_autorestart_on; then
    ui_kv "Автоперезапуск" "$(badge ok 'Включён')" 14
  else
    ui_kv "Автоперезапуск" "$(badge off 'Выключен')" 14
  fi
  ui_section "Последнее наблюдение"
  local st since
  st="$(wd_state_get status)"
  since="$(wd_state_get down_since)"
  ui_kv "Состояние" "${st:-нет данных}" 14
  if [[ -n $since ]]; then ui_kv "Не работает с" "$(date -d "@$since" '+%d.%m.%Y %H:%M')" 14; fi
  ui_kv "Попытки" "$(wd_state_get attempts)/$(wd_max_attempts)" 14
  ui_kv "Всего рестартов" "$(wd_state_get restarts_total)" 14
  if [[ -n "$(wd_state_get last_check)" ]]; then ui_kv "Последняя проверка" "$(date -d "@$(wd_state_get last_check)" '+%d.%m %H:%M:%S')" 14; fi
  if [[ -e $REMNA_STOP_FLAG.restore-pending ]]; then warn "Восстановление не завершено — Watchdog не запускает ноду."; fi
  if [[ -f $REMNA_STOP_FLAG ]]; then warn "Нода остановлена вручную — watchdog её не трогает."; fi
  echo
  ui_section "Последние события"
  grep -E 'Remnanode' "$LOG_FILE" 2>/dev/null | tail -n 6 | sed 's/^/    /'
  pause
}

mod_wd_toggle() {
  header "Watchdog: включить / выключить"
  if wd_enabled; then
    info "Сейчас watchdog включён."
    confirm "Выключить?" N && watchdog_disable
  else
    info "Watchdog следит, работает ли нода, и записывает время падения."
    hint "Автоперезапуск настраивается отдельно и по умолчанию выключен."
    if confirm "Включить watchdog?" Y; then
      local ar=keep
      if [[ -z "$(conf_get WATCHDOG_AUTORESTART)" ]]; then
        if confirm "Включить автоперезапуск при падении?" N; then ar=1; else ar=0; fi
      fi
      watchdog_enable "$ar"
    fi
  fi
  pause
}

mod_wd_autorestart() {
  header "Watchdog: автоперезапуск"
  if wd_autorestart_on; then
    info "Сейчас автоперезапуск ВКЛЮЧЁН."
    if confirm "Выключить (нода будет только помечаться упавшей)?" N; then conf_set WATCHDOG_AUTORESTART 0; ok "Автоперезапуск выключен."; fi
  else
    info "Сейчас автоперезапуск ВЫКЛЮЧЕН (по умолчанию)."
    hint "При падении watchdog попробует поднять ноду, не более $(wd_max_attempts) попыток подряд."
    if confirm "Включить автоперезапуск?" N; then conf_set WATCHDOG_AUTORESTART 1; ok "Автоперезапуск включён."; fi
  fi
  if ! wd_enabled; then warn "Сам watchdog выключен — настройка заработает после его включения."; fi
  pause
}

mod_wd_interval() {
  header "Watchdog: интервал проверки"
  ask_re "Как часто проверять, минут (1–60)" "$(wd_interval)" '^([1-9]|[1-5][0-9]|60)$' "Число от 1 до 60."
  conf_set WATCHDOG_INTERVAL "$ASK_RESULT"
  ok "Интервал: $ASK_RESULT мин."
  if wd_enabled; then wd_write_units && systemctl restart "${APP_NAME}-watchdog.timer" && ok "Таймер обновлён."; fi
  pause
}

mod_wd_attempts() {
  header "Watchdog: максимум попыток"
  hint "Сколько раз подряд пытаться поднять упавшую ноду, прежде чем сдаться и пометить «авто-перезапуск не помог»."
  ask_re "Попыток подряд (1–10)" "$(wd_max_attempts)" '^([1-9]|10)$' "Число от 1 до 10."
  conf_set WATCHDOG_MAX_ATTEMPTS "$ASK_RESULT"
  ok "Максимум попыток: $ASK_RESULT"
  pause
}

mod_wd_log() {
  header "Watchdog: журнал событий"
  grep -E 'Remnanode' "$LOG_FILE" 2>/dev/null | tail -n 100 | show_paged
  pause
}

menu_watchdog() {
  while true; do
    header "Remnanode: контроль"
    if wd_enabled; then info "Контроль включён · автоперезапуск: $(wd_autorestart_on && echo включён || echo выключен)"; else info "Контроль выключен"; fi
    echo
    menu_item 1 "Статус и события"
    menu_item 2 "Включить / выключить watchdog"
    menu_item 3 "Автоперезапуск: включить / выключить"
    menu_item 4 "Интервал проверки"
    menu_item 5 "Максимум попыток подряд"
    menu_item 6 "Журнал событий"
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      1) mod_wd_status ;;
      2) mod_wd_toggle ;;
      3) mod_wd_autorestart ;;
      4) mod_wd_interval ;;
      5) mod_wd_attempts ;;
      6) mod_wd_log ;;
      0) return 0 ;;
      *) warn "Нет такого пункта."; sleep 1 ;;
    esac
  done
}

# ══════════════════════════ WARP Native ══════════════════════════

warp_detected() {
  [[ -f /etc/wireguard/warp.conf ]] ||
    ip link show warp >/dev/null 2>&1 ||
    systemctl is-enabled --quiet wg-quick@warp 2>/dev/null
}

mod_warp() {
  header "8. WARP Native"
  ui_section "Состояние"
  if warp_detected; then
    ok "Похоже, WARP Native уже установлен (найден интерфейс или конфиг warp)."
    hint "Повторный запуск установщика может изменить текущие настройки. Если нужно управление/удаление — у установщика есть своё меню."
    confirm "Всё равно запустить установщик?" N || { info "Отменено."; pause; return 0; }
  else
    info "WARP Native не обнаружен. Установщик: $WARP_URL"
    confirm "Установить?" Y || { info "Отменено."; pause; return 0; }
  fi

  ensure_curl || { pause; return 1; }

  local tmp rc
  tmp="$(mktemp)"
  step "Скачиваю установщик"
  if ! download "$WARP_URL" "$tmp"; then
    err "Не удалось скачать установщик (проверь интернет, DNS, доступность GitHub)."
    rm -f "$tmp"; pause; return 1
  fi
  ok "Скачано."

  warn "Это сторонний скрипт, он будет выполнен от root."
  if confirm "Просмотреть его перед запуском?" N; then
    show_paged <"$tmp"
    confirm "Запускать?" Y || { info "Отменено."; rm -f "$tmp"; pause; return 0; }
  fi

  step "Запускаю установщик (дальше работает его собственное меню)"
  bash "$tmp"; rc=$?
  rm -f "$tmp"
  if (( rc == 0 )); then ok "Установщик завершился без ошибок."; else err "Установщик завершился с кодом $rc."; fi
  pause
}

# ══════════════════════════ Оптимизация и обслуживание ══════════════════════════

mod_sys_update() {
  header "Обновление системы"
  info "Будет выполнено: apt update → apt upgrade → apt autoremove."
  hint "Твои изменённые конфиги (например sshd_config) при обновлении сохраняются."
  confirm "Продолжить?" Y || { info "Отменено."; pause; return 0; }
  if ! sys_update_run; then pause; return 1; fi
  reboot_prompt
  pause
}

mod_timezone_ntp() {
  header "Часовой пояс и NTP"
  timedatectl 2>/dev/null | sed 's/^/  /'
  echo
  local cur
  cur="$(timedatectl show -p Timezone --value 2>/dev/null)"
  ask "Часовой пояс (например Europe/Moscow или UTC)" "${cur:-UTC}"
  tz_ntp_apply "$ASK_RESULT"
  pause
}

mod_bbr() {
  header "Ускорение сети: BBR"
  local cc qd
  cc="$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)"
  qd="$(sysctl -n net.core.default_qdisc 2>/dev/null)"
  info "Сейчас: congestion_control=${cc:-?}, qdisc=${qd:-?} · ядро $(uname -r)"
  if [[ $cc == bbr && $qd == fq && -f $BBR_SYSCTL ]]; then
    ok "BBR + fq уже активны; файл настройки VPSMenu найден."
    pause; return 0
  fi
  confirm "Включить BBR (+ fq) и сохранить после перезагрузки?" Y || { info "Отменено."; pause; return 0; }
  bbr_apply "$BBR_SYSCTL"
  pause
}

# Exact active names from util-linux; errors are not an empty swap list.
swap_active_names() { LC_ALL=C swapon --show=NAME --noheadings --raw 2>/dev/null; }

swap_fstab_state() { # 0 one automatic swap entry; 1 absent; 2 conflict/unreadable
  [[ -f $2 && -r $2 && ! -L $2 ]] || return 2
  LC_ALL=C awk -v p="$1" '
    $1==p {n++; if($3!="swap" || $4 ~ /(^|,)noauto(,|$)/) bad=1}
    END {if(n==0) exit 1; if(n!=1 || bad) exit 2; exit 0}' "$2"
}

swap_reload_units() {
  if [[ -d /run/systemd/system ]]; then systemctl daemon-reload; fi
}

swap_fstab_backup() {
  local backup
  backup_prepare || return 1
  backup="$(mktemp "$BACKUP_DIR/fstab.XXXXXXXX")" || return 1
  cp -a -- "$1" "$backup" || { rm -f -- "$backup"; return 1; }
  printf '%s\n' "$backup"
}

swap_remove_apply() { # explicit paths for isolated tests
  local file=$1 fstab=$2 sysctl_file=$3 active rc=0 backup tmp
  [[ ! -L $file && ( ! -e $file || -f $file ) && ! -L $sysctl_file ]] || { err "Необычный тип файла swap — удаление отменено."; return 1; }
  swap_fstab_state "$file" "$fstab" || rc=$?
  (( rc < 2 )) || { err "Конфликт записей fstab — удаление отменено."; return 1; }
  if ! active="$(swap_active_names)"; then
    err "Не удалось проверить активную подкачку — удаление отменено."; return 1
  fi
  backup="$(swap_fstab_backup "$fstab")" || { err "Не удалось сохранить fstab."; return 1; }
  if grep -Fxq -- "$file" <<<"$active"; then
    if ! swapoff "$file"; then err "Не удалось отключить swap. Файлы не изменены."; return 1; fi
    if ! active="$(swap_active_names)" || grep -Fxq -- "$file" <<<"$active"; then
      err "Отключение swap не подтверждено. Файлы не изменены."; return 1
    fi
  fi
  tmp="$(mktemp "${fstab}.vpsmenu.XXXXXX")" || return 1
  if ! cp -a -- "$fstab" "$tmp" || ! awk -v p="$file" '!($1==p && $3=="swap")' "$backup" >"$tmp" || ! mv -fT -- "$tmp" "$fstab"; then
    rm -f -- "$tmp"; err "Не удалось изменить fstab. Swap-файл сохранён. Копия: $backup"; return 1
  fi
  if ! swap_reload_units; then err "Не удалось обновить systemd. Swap-файл сохранён. Копия fstab: $backup"; return 1; fi
  if ! rm -f -- "$file" "$sysctl_file"; then err "Не удалось удалить все файлы swap."; return 1; fi
  hint "Текущее vm.swappiness не сбрасывается автоматически; после перезагрузки действуют остальные sysctl-настройки."
}

swap_remove() { swap_remove_apply "$SWAPFILE" /etc/fstab "$SWAP_SYSCTL"; }

swap_swappiness_valid() { [[ $1 =~ ^([0-9]|[1-9][0-9]|1[0-9][0-9]|200)$ ]]; }

swap_tune_apply() { # sysctl_file value; no swapoff, no reallocation
  local file=$1 value=$2 old tmp backup="" actual
  swap_swappiness_valid "$value" || return 1
  [[ ! -L $file && ( ! -e $file || -f $file ) ]] || return 1
  old="$(sysctl -n vm.swappiness 2>/dev/null)" && swap_swappiness_valid "$old" || { err "vm.swappiness недоступен."; return 1; }
  tmp="$(mktemp "${file}.vpsmenu.XXXXXX")" || return 1
  if [[ -e $file ]]; then
    backup="$(mktemp "${file}.backup.XXXXXX")" || { rm -f -- "$tmp"; return 1; }
    cp -a -- "$file" "$backup" || { rm -f -- "$tmp" "$backup"; return 1; }
  fi
  if ! printf '# Создано %s\nvm.swappiness = %s\n' "$APP_NAME" "$value" >"$tmp" || ! chmod 644 "$tmp" || ! mv -fT -- "$tmp" "$file"; then
    rm -f -- "$tmp"; [[ -z $backup ]] || rm -f -- "$backup"; return 1
  fi
  if sysctl -p "$file" >/dev/null 2>&1 && actual="$(sysctl -n vm.swappiness 2>/dev/null)" && [[ $actual == "$value" ]]; then
    [[ -z $backup ]] || rm -f -- "$backup"
    ok "vm.swappiness = $actual"
    return 0
  fi
  if [[ -n $backup ]]; then mv -fT -- "$backup" "$file" || err "Не удалось восстановить $file. Копия: $backup"; else rm -f -- "$file" || err "Не удалось удалить $file."; fi
  sysctl -w "vm.swappiness=$old" >/dev/null 2>&1 || warn "Не удалось восстановить текущее vm.swappiness=$old."
  err "Применение vm.swappiness=$value не подтверждено."; return 1
}

# A previously created file can be recovered without formatting it.
swap_existing_valid() {
  [[ -f $1 && ! -L $1 ]] || return 1
  [[ $(stat -c '%u:%a:%h' -- "$1" 2>/dev/null) == '0:600:1' ]] || return 1
  [[ $(blkid -p -s TYPE -o value "$1" 2>/dev/null) == swap ]]
}

swap_activate_existing() { # file fstab sysctl value
  local file=$1 fstab=$2 sf=$3 value=$4 active rc=0
  swap_swappiness_valid "$value" || return 1
  swap_existing_valid "$file" || { err "Не подтверждён безопасный существующий swap-файл."; return 1; }
  swap_fstab_state "$file" "$fstab" || rc=$?
  (( rc < 2 )) || { err "Конфликт fstab — активация отменена."; return 1; }
  active="$(swap_active_names)" || return 1
  if ! grep -Fxq -- "$file" <<<"$active"; then
    swapon "$file" || { err "Не удалось активировать существующий файл; он сохранён."; return 1; }
  fi
  active="$(swap_active_names)" && grep -Fxq -- "$file" <<<"$active" || { err "Активация не подтверждена."; return 1; }
  swap_persist_apply "$file" "$fstab" "$sf" "$value"
}

swap_ask_swappiness() {
  local current
  current="$(sysctl -n vm.swappiness 2>/dev/null)" || current=""
  hint "Для дисковой подкачки VPS часто выбирают 10–30; для zram могут подходить более высокие значения."
  hint "vm.swappiness — глобальная настройка ядра, не отдельного swap-файла."
  ask_re "vm.swappiness (0–200)" "${1:-${current:-10}}" '^([0-9]|[1-9][0-9]|1[0-9][0-9]|200)$' "Число от 0 до 200."
}

mod_swap() {
  header "Swap (подкачка)"
  local virt active current rc=0
  virt="$(systemd-detect-virt 2>/dev/null || true)"
  if [[ $virt == openvz || $virt == lxc* ]]; then warn "Виртуализация: $virt — активация swap может быть запрещена."; fi
  info "Память: $(free -h | awk '/^Mem:/ {print $2}'), swap: $(free -h | awk '/^Swap:/ {print $2}')"
  current="$(sysctl -n vm.swappiness 2>/dev/null)" || current="неизвестно"
  info "vm.swappiness: $current"
  if ! active="$(swap_active_names)"; then err "Состояние swap недоступно — изменений нет."; pause; return 1; fi
  if [[ -n $active ]]; then
    swapon --show=NAME,TYPE,SIZE,USED,PRIO 2>/dev/null || printf '%s\n' "$active"
    if grep -Fxq -- "$SWAPFILE" <<<"$active"; then
      swap_fstab_state "$SWAPFILE" /etc/fstab || rc=$?
      case $rc in
        0) ok "Запись $SWAPFILE в fstab найдена." ;;
        1) warn "Нет записи $SWAPFILE в fstab: после перезагрузки swap может исчезнуть." ;;
        *) warn "Записи fstab конфликтуют или недоступны." ;;
      esac
      if confirm "Проверить постоянную настройку и изменить swappiness без отключения swap?" N; then
        swap_ask_swappiness
        swap_persist_apply "$SWAPFILE" /etc/fstab "$SWAP_SYSCTL" "$ASK_RESULT" || { pause; return 1; }
      elif [[ -f $SWAP_SYSCTL ]] && confirm "Удалить $SWAPFILE (другие устройства не затрагиваются)?" N; then
        swap_remove || { pause; return 1; }; ok "Swap удалён."
      fi
    else
      info "Найдена существующая подкачка (/swap.img, раздел, zram или другой файл). Не удаляю и не пересоздаю."
      if confirm "Изменить глобальный vm.swappiness, не меняя устройства подкачки?" N; then
        swap_ask_swappiness
        swap_tune_apply "$SWAP_SYSCTL" "$ASK_RESULT" || { pause; return 1; }
      fi
    fi
    pause; return 0
  fi

  if [[ -e $SWAPFILE || -L $SWAPFILE ]]; then
    warn "Файл $SWAPFILE уже существует, но не подключён."
    if swap_existing_valid "$SWAPFILE"; then
      if confirm "Активировать существующий swap без форматирования?" N; then
        swap_ask_swappiness 10
        swap_activate_existing "$SWAPFILE" /etc/fstab "$SWAP_SYSCTL" "$ASK_RESULT" || { pause; return 1; }
      fi
      pause; return 0
    fi
    hint "Не подтверждены тип и права файла. Автоматически не удаляю и не форматирую его."
    pause; return 1
  fi

  local mem_mb def size swappiness
  mem_mb="$(awk '/^MemTotal:/ {print int($2/1024)}' /proc/meminfo)"
  [[ $mem_mb =~ ^[0-9]+$ ]] || { err "Не удалось определить RAM."; pause; return 1; }
  if (( mem_mb <= 8192 )); then def=2G; else def=1G; fi
  ask_re "Размер swap (например 512M, 1G, 2G)" "$def" '^[1-9][0-9]{0,8}[MG]$' "Формат: 512M, 1G, 2G."
  size=$ASK_RESULT
  swap_ask_swappiness 10
  swappiness=$ASK_RESULT
  confirm "Создать swap $size в $SWAPFILE?" Y || { info "Отменено."; pause; return 0; }
  if ! swap_create_apply "$size" "$swappiness"; then pause; return 1; fi
  echo; free -h
  pause
}

mod_btop() {
  header "btop — мониторинг ресурсов"
  if ! cmd_exists btop; then
    confirm "Установить btop из репозитория ОС?" Y || { info "Отменено."; pause; return 0; }
    apt_install btop || { pause; return 1; }
  fi
  if ! cmd_exists btop; then err "btop недоступен после установки."; pause; return 1; fi
  info "$(btop --version)"
  if confirm "Запустить btop сейчас? (q — выход)" Y; then btop; fi
  pause
}

mod_autoupdates() {
  header "Автообновления безопасности"
  hint "Некоторые обновления (ядро) вступают в силу только после перезагрузки."
  hint "Автоперезагрузка кратко прервёт ноду, но контейнеры с restart: always поднимутся сами."
  local reboot=0
  if confirm "Разрешить автоперезагрузку ночью (04:00), когда она нужна?" N; then reboot=1; fi
  echo
  autoupdates_apply "$reboot" || { pause; return 1; }

  ui_section "Состояние"
  ui_service_rows unattended-upgrades
  if [[ -f /var/log/unattended-upgrades/unattended-upgrades.log ]]; then
    ui_section "Последние записи журнала"
    tail -n 5 /var/log/unattended-upgrades/unattended-upgrades.log | sed 's/^/    /'
  fi
  pause
}

mod_conf_backup() {
  header "Бэкап конфигов сервера"
  info "Сохраняются (если существуют): SSH, fail2ban, UFW, nftables, Docker daemon.json, Remnanode, настройки скрипта."
  if backup_create configs \
      /etc/ssh/sshd_config /etc/ssh/sshd_config.d /etc/fail2ban/jail.d /etc/ufw /etc/nftables.conf \
      /etc/docker/daemon.json "$REMNA_DIR" "$CONF_FILE" /etc/sysctl.d/99-vpsmenu-bbr.conf /etc/sysctl.d/99-vpsmenu-swap.conf; then
    ok "Бэкап создан: $BACKUP_RESULT"
    warn "В архиве могут быть ключи и секреты. Доступ только у root — не выкладывай файл никуда."
    hint "Хранятся последние 10 копий. Восстановление вручную: tar -xzf <файл> -C /"
  fi
  pause
}

mod_backup_list() {
  header "Список бэкапов"
  local f found=0
  while IFS= read -r f; do
    found=1
    ui_kv "$(du -h "$f" | cut -f1)" "$f" 12
  done < <(backup_files '*')
  (( found )) || info "Бэкапов пока нет."
  echo
  hint "Каталог $BACKUP_DIR доступен только root."
  pause
}

menu_maint() {
  while true; do
    header "9. Оптимизация и обслуживание"
    menu_item 1 "Обновить систему (apt upgrade)"
    menu_item 2 "Часовой пояс и NTP"
    menu_item 3 "BBR (ускорение сети)"
    menu_item 4 "Swap"
    menu_item 5 "Автообновления безопасности"
    menu_item 6 "Бэкап конфигов сервера"
    menu_item 7 "Список бэкапов"
    menu_item 8 "IPv6 (включить / выключить)"
    menu_item 9 "btop (установить / запустить)"
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      1) mod_sys_update ;;
      2) mod_timezone_ntp ;;
      3) mod_bbr ;;
      4) mod_swap ;;
      5) mod_autoupdates ;;
      6) mod_conf_backup ;;
      7) mod_backup_list ;;
      8) mod_ipv6 ;;
      9) mod_btop ;;
      0) return 0 ;;
      *) warn "Нет такого пункта."; sleep 1 ;;
    esac
  done
}

sys_update_run() {
  step "apt update"
  if ! apt_run update -q; then err "apt update завершился с ошибкой."; return 1; fi
  APT_UPDATED=1
  step "apt upgrade"
  if ! apt_run -o Dpkg::Options::=--force-confold upgrade -y -q; then
    err "apt upgrade завершился с ошибкой."; return 1
  fi
  step "apt autoremove"
  apt_autoremove_safe -o APT::Get::Purge=false || { err "Обновление выполнено, но autoremove отменён или завершился ошибкой."; return 1; }
  ok "Система обновлена."
}

tz_ntp_apply() { # tz_ntp_apply ЧАСОВОЙ_ПОЯС (пусто — не менять)
  local tz=${1:-} tzs
  if [[ -n $tz ]]; then
    tzs="$(timedatectl list-timezones 2>/dev/null)"
    if ! grep -qxF "$tz" <<<"$tzs"; then
      err "Неизвестный часовой пояс: $tz (список: timedatectl list-timezones)"; return 1
    fi
    if timedatectl set-timezone "$tz"; then ok "Часовой пояс: $tz"; else err "Не удалось задать часовой пояс."; return 1; fi
  fi

  step "Синхронизация времени (NTP)"
  if is_pkg_installed chrony; then
    info "Используется chrony — синхронизация идёт через него."
    service_active chrony || systemctl enable --now chrony >/dev/null 2>&1 || { err "Не удалось запустить chrony."; return 1; }
  elif timedatectl set-ntp true 2>/dev/null; then
    ok "NTP включён."
  else
    warn "timedatectl не смог включить NTP — ставлю systemd-timesyncd."
    if apt_install systemd-timesyncd && systemctl enable --now systemd-timesyncd >/dev/null 2>&1 && timedatectl set-ntp true; then
      ok "systemd-timesyncd установлен, NTP включён."
    else
      err "Не удалось настроить NTP."; return 1
    fi
  fi
  sleep 2
  if [[ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" == yes ]]; then
    ok "Время синхронизировано."
  else
    warn "Синхронизация пока не подтверждена (может занять до минуты). Проверь позже: timedatectl"
  fi
}

bbr_apply() { # explicit path (also used by tests)
  local file=$1 virt cc qd avail tmp backup="" actual_cc actual_qd
  virt="$(systemd-detect-virt 2>/dev/null || true)"
  if [[ $virt == openvz || $virt == lxc* ]]; then
    warn "Виртуализация: $virt — менять сетевые параметры ядра в таком контейнере обычно нельзя."
  fi
  cc="$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)" && [[ -n $cc ]] || { err "TCP congestion control недоступен."; return 1; }
  qd="$(sysctl -n net.core.default_qdisc 2>/dev/null)" && [[ -n $qd ]] || { err "default_qdisc недоступен."; return 1; }
  [[ ! -L $file && ( ! -e $file || -f $file ) ]] || return 1
  modprobe tcp_bbr 2>/dev/null || true
  avail="$(sysctl -n net.ipv4.tcp_available_congestion_control 2>/dev/null)" || return 1
  if [[ " $avail " != *" bbr "* ]]; then err "Ядро не поддерживает BBR (доступно: ${avail:-?})."; return 1; fi
  tmp="$(mktemp "${file}.vpsmenu.XXXXXX")" || return 1
  if [[ -e $file ]]; then
    backup="$(mktemp "${file}.backup.XXXXXX")" || { rm -f -- "$tmp"; return 1; }
    cp -a -- "$file" "$backup" || { rm -f -- "$tmp" "$backup"; return 1; }
  fi
  if ! printf '# Создано %s\nnet.core.default_qdisc = fq\nnet.ipv4.tcp_congestion_control = bbr\n' "$APP_NAME" >"$tmp" || ! chmod 644 "$tmp" || ! mv -fT -- "$tmp" "$file"; then
    rm -f -- "$tmp"; [[ -z $backup ]] || rm -f -- "$backup"; return 1
  fi
  if sysctl -p "$file" >/dev/null 2>&1 &&
     actual_cc="$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)" &&
     actual_qd="$(sysctl -n net.core.default_qdisc 2>/dev/null)" &&
     [[ $actual_cc == bbr && $actual_qd == fq ]]; then
    if [[ $file == "$BBR_SYSCTL" && ! -e /etc/modules-load.d/${APP_NAME}-bbr.conf ]]; then
      printf 'tcp_bbr\n' >/etc/modules-load.d/"${APP_NAME}-bbr.conf" || warn "Не удалось сохранить загрузку модуля BBR; проверь после перезагрузки."
    fi
    [[ -z $backup ]] || rm -f -- "$backup"
    ok "BBR включён: $actual_cc / $actual_qd"
    return 0
  fi
  if [[ -n $backup ]]; then mv -fT -- "$backup" "$file" || err "Не удалось восстановить $file. Копия: $backup"; else rm -f -- "$file" || err "Не удалось удалить $file."; fi
  sysctl -w "net.ipv4.tcp_congestion_control=$cc" "net.core.default_qdisc=$qd" >/dev/null 2>&1 || warn "Не удалось полностью восстановить сетевые параметры."
  err "Не удалось подтвердить BBR + fq."; return 1
}

swap_persist_apply() { # file fstab sysctl_file swappiness
  local file=$1 fstab=$2 sysctl_file=$3 swappiness=$4 backup tmp rc=0
  swap_swappiness_valid "$swappiness" || return 1
  swap_fstab_state "$file" "$fstab" || rc=$?
  if (( rc == 2 )); then err "Конфликт записей fstab или файл недоступен. Swap не отключён."; return 1; fi
  if (( rc == 1 )); then
    backup="$(swap_fstab_backup "$fstab")" || { err "Не удалось сохранить fstab."; return 1; }
    tmp="$(mktemp "${fstab}.vpsmenu.XXXXXX")" || return 1
    if ! cp -a -- "$fstab" "$tmp" || ! printf '\n%s none swap sw 0 0\n' "$file" >>"$tmp" || ! mv -fT -- "$tmp" "$fstab"; then
      rm -f -- "$tmp"; err "Не удалось записать fstab. Копия: $backup"; return 1
    fi
    ok "Запись добавлена в fstab. Копия: $backup"
  fi
  swap_fstab_state "$file" "$fstab" || { err "Запись fstab не подтверждена."; return 1; }
  swap_reload_units || { err "Не удалось обновить systemd после настройки fstab."; return 1; }
  swap_tune_apply "$sysctl_file" "$swappiness"
}

swap_allocate() { # file size_mb; use fallocate only as a fast path
  local file=$1 size_mb=$2 active
  if fallocate -l "${size_mb}M" "$file" 2>/dev/null && mkswap "$file" >/dev/null && swapon "$file"; then
    active="$(swap_active_names)" && grep -Fxq -- "$file" <<<"$active"
    return $?
  fi
  active="$(swap_active_names)" || return 1
  if grep -Fxq -- "$file" <<<"$active"; then return 0; fi
  info "Быстрое создание не удалось; повторяю через dd (без дыр в файле)."
  dd if=/dev/zero of="$file" bs=1M count="$size_mb" status=none || return 1
  mkswap "$file" >/dev/null && swapon "$file" || return 1
  active="$(swap_active_names)" && grep -Fxq -- "$file" <<<"$active"
}

swap_create_apply() { # size swappiness [file fstab sysctl] (optional paths for tests)
  local size=$1 swappiness=${2:-10} file=${3:-$SWAPFILE} fstab=${4:-/etc/fstab} sf=${5:-$SWAP_SYSCTL}
  local size_mb avail_kb fstype active dir rc=0
  if [[ ! $size =~ ^[1-9][0-9]{0,8}[MG]$ ]] || ! swap_swappiness_valid "$swappiness"; then err "Некорректный размер swap или swappiness."; return 1; fi
  if ! active="$(swap_active_names)"; then err "Состояние swap недоступно — создание отменено."; return 1; fi
  if [[ -n $active ]]; then
    if grep -Fxq -- "$file" <<<"$active"; then
      [[ -f $file && ! -L $file ]] || { err "Необычный тип активного swap-файла."; return 1; }
      swap_persist_apply "$file" "$fstab" "$sf" "$swappiness"; return $?
    fi
    info "Найдена другая активная подкачка — новый файл не создаю; настройки не меняю."; return 0
  fi
  if [[ -e $file || -L $file ]]; then err "$file уже существует — проверь файл (Оптимизация → Swap)."; return 1; fi
  swap_fstab_state "$file" "$fstab" || rc=$?
  (( rc < 2 )) || { err "Конфликт записей fstab или файл недоступен."; return 1; }
  if [[ $size == *G ]]; then size_mb=$(( ${size%G} * 1024 )); else size_mb=${size%M}; fi
  dir="$(dirname -- "$file")" || return 1
  if ! avail_kb="$(LC_ALL=C df -Pk "$dir" | awk 'NR==2 {print $4}')" || [[ ! $avail_kb =~ ^[0-9]{1,15}$ ]]; then
    err "Не удалось определить свободное место."; return 1
  fi
  if (( (size_mb + 1024) * 1024 > avail_kb )); then err "Недостаточно места: нужно ${size_mb}M плюс запас 1G."; return 1; fi
  fstype="$(findmnt -n -o FSTYPE -T "$dir" 2>/dev/null)" || return 1
  case $fstype in
    btrfs|zfs|overlay|tmpfs|nfs|nfs4|fuse.*) err "На $fstype обычный swap-файл не поддерживается этим режимом. Нужна отдельная настройка."; return 1 ;;
    '') err "Тип файловой системы неизвестен."; return 1 ;;
  esac
  step "Создаю $file"
  # Reserve privately before writing any bytes; never overwrite a pre-existing path.
  if ! (umask 077; set -o noclobber; : >"$file"); then err "Не удалось безопасно создать $file."; return 1; fi
  if ! swap_allocate "$file" "$size_mb"; then
    err "Активация swap не подтверждена (проверь поддержку виртуализации и ФС)."
    if active="$(swap_active_names)" && ! grep -Fxq -- "$file" <<<"$active"; then rm -f -- "$file"; else warn "Состояние неопределённо — файл оставлен."; fi
    return 1
  fi
  ok "Swap подключён: $size"
  swap_persist_apply "$file" "$fstab" "$sf" "$swappiness"
}

autoupdates_apply() { # autoupdates_apply ПЕРЕЗАГРУЗКА(0|1)
  local reboot=${1:-0} f=/etc/apt/apt.conf.d/20auto-upgrades rf=/etc/apt/apt.conf.d/52vpsmenu-unattended.conf
  if is_pkg_installed unattended-upgrades; then
    ok "unattended-upgrades уже установлен."
  else
    apt_install unattended-upgrades || return 1
  fi
  if [[ -f $f ]] && grep -q 'Unattended-Upgrade "1"' "$f"; then
    ok "Автообновления уже включены."
  else
    printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' >"$f" || return 1
    ok "Автообновления включены. Набор обновлений определяется настройками Allowed-Origins/Origins-Pattern."
  fi
  if ! systemctl enable --now apt-daily.timer apt-daily-upgrade.timer >/dev/null 2>&1; then
    err "Не удалось включить таймеры APT."; return 1
  fi
  if [[ $reboot == 1 ]]; then
    printf 'Unattended-Upgrade::Automatic-Reboot "true";\nUnattended-Upgrade::Automatic-Reboot-Time "04:00";\n' >"$rf" || return 1
    ok "Автоперезагрузка включена (04:00)."
  else
    printf 'Unattended-Upgrade::Automatic-Reboot "false";\n' >"$rf" || return 1
    info "Автоперезагрузка отключена в конфигурации VPSMenu; учитывай другие настройки APT."
  fi
}

# ══════════════════════════ IPv6 ══════════════════════════
# Управление IPv6 через sysctl. Полное отключение иногда требует перезагрузки
# (уже выданные адреса могут остаться до reboot), но для большинства VPS sysctl достаточно.

IPV6_SYSCTL="${IPV6_SYSCTL:-/etc/sysctl.d/99-${APP_NAME}-ipv6.conf}"

ipv6_sysctl_val() { # ipv6_sysctl_val КЛЮЧ — печатает значение или пусто
  sysctl -n "$1" 2>/dev/null || true
}

ipv6_is_disabled() { # 0 = IPv6 сейчас выключен
  local v
  v="$(ipv6_sysctl_val net.ipv6.conf.all.disable_ipv6)"
  [[ $v == 1 ]]
}

ipv6_has_global() { # есть ли IPv6-адреса scope global (включая ULA)
  ip -6 -o addr show scope global 2>/dev/null | grep -E . >/dev/null
}

ipv6_addrs() { # печатает IPv6 scope global (по одному в строке)
  ip -6 -o addr show scope global 2>/dev/null | awk '!/ tentative| dadfailed/ {print $4}' | sed 's|/.*||'
}

ipv6_has_public() { ipv6_addrs | grep -iE '^[23][0-9a-f]{0,3}:' >/dev/null; }
ipv6_has_default_route() { ip -6 route show default 2>/dev/null | grep -E . >/dev/null; }
ipv6_test_connectivity() {
  ipv6_is_disabled && return 1
  ipv6_has_public || return 1
  ipv6_has_default_route || return 1
  command -v curl >/dev/null 2>&1 || return 2
  curl -6 -fsS --connect-timeout 3 --max-time 5 https://api64.ipify.org >/dev/null 2>&1
}
ipv6_local_state() {
  if ipv6_is_disabled; then echo "выключен"
  elif ipv6_has_public && ipv6_has_default_route; then echo "адрес и маршрут есть"
  elif ipv6_has_public; then echo "адрес есть, маршрута нет"
  elif ipv6_has_default_route; then echo "маршрут есть, публичного IPv6 нет"
  else echo "включён, публичный IPv6 не обнаружен"; fi
}

ipv6_ufw_ipv6() { # yes|no|? — поддержка IPv6 в UFW
  local f=/etc/default/ufw
  if [[ ! -r $f ]]; then echo "?"; return; fi
  if grep -qE '^[[:space:]]*IPV6=yes' "$f"; then echo yes
  elif grep -qE '^[[:space:]]*IPV6=no' "$f"; then echo no
  else echo "?"; fi
}

ipv6_status_lines() {
  local ufw a
  if ipv6_is_disabled; then
    ui_kv "IPv6 ядро" "$(badge ok 'выключен (sysctl)')" 14
  else
    ui_kv "IPv6 ядро" "$(badge warn 'включён в ядре')" 14
  fi
  if ipv6_has_public; then
    ui_kv "Публичный IP" "$(badge ok 'адрес обнаружен')" 14
    while read -r a; do
      [[ $a =~ ^[23][0-9a-fA-F]{0,3}: ]] && ui_wrap "    " "$a" "    "
    done < <(ipv6_addrs)
  else
    ui_kv "Публичный IP" "$(badge warn 'не обнаружен')" 14
  fi
  if ipv6_has_default_route; then
    ui_kv "Маршрут" "$(badge ok 'IPv6 default route есть')" 14
  else
    ui_kv "Маршрут" "$(badge warn 'IPv6 default route нет')" 14
  fi
  ui_kv "Интернет" "${C_DIM}не проверялся — нажми «Проверить связь»${C_RESET}" 14
  if [[ -f $IPV6_SYSCTL ]]; then
    ui_kv "Файл" "$IPV6_SYSCTL" 14
  else
    ui_kv "Файл" "${C_DIM}нет (настройка не через vpsmenu)${C_RESET}" 14
  fi
  ufw="$(ipv6_ufw_ipv6)"
  case $ufw in
    yes) ui_kv "UFW IPv6" "$(badge ok 'IPV6=yes')" 14 ;;
    no)  ui_kv "UFW IPv6" "$(badge warn 'IPV6=no')" 14 ;;
    *)   ui_kv "UFW IPv6" "${C_DIM}не определён${C_RESET}" 14 ;;
  esac
}

ipv6_disable_apply() {
  local virt old_all old_default bak=""
  virt="$(systemd-detect-virt 2>/dev/null || true)"
  if [[ $virt == openvz || $virt == lxc* ]]; then
    warn "Виртуализация: $virt — sysctl IPv6 в контейнере может не применяться."
  fi
  if ipv6_is_disabled && [[ "$(ipv6_sysctl_val net.ipv6.conf.default.disable_ipv6)" == 1 && -f $IPV6_SYSCTL ]]; then
    ok "IPv6 уже выключен через $IPV6_SYSCTL."
    return 0
  fi
  old_all="$(ipv6_sysctl_val net.ipv6.conf.all.disable_ipv6)"
  old_default="$(ipv6_sysctl_val net.ipv6.conf.default.disable_ipv6)"
  if [[ ! $old_all =~ ^[01]$ || ! $old_default =~ ^[01]$ ]]; then err "Исходное состояние IPv6 неизвестно."; return 1; fi
  if [[ -f $IPV6_SYSCTL ]]; then
    bak="$(mktemp)" || return 1
    cp -a "$IPV6_SYSCTL" "$bak" || { rm -f "$bak"; return 1; }
  fi
  if ! printf '# Создано %s — отключение IPv6\nnet.ipv6.conf.all.disable_ipv6 = 1\nnet.ipv6.conf.default.disable_ipv6 = 1\n' \
    "$APP_NAME" >"$IPV6_SYSCTL" ||
     ! sysctl -p "$IPV6_SYSCTL" >/dev/null 2>&1 || ! ipv6_is_disabled ||
     [[ "$(ipv6_sysctl_val net.ipv6.conf.default.disable_ipv6)" != 1 ]]; then
    if [[ -n $bak ]]; then cp -a "$bak" "$IPV6_SYSCTL" && rm -f "$bak" || warn "Не удалось восстановить файл IPv6: $bak"; else rm -f "$IPV6_SYSCTL" || warn "Не удалось удалить новый файл IPv6."; fi
    sysctl -w "net.ipv6.conf.all.disable_ipv6=$old_all" "net.ipv6.conf.default.disable_ipv6=$old_default" >/dev/null 2>&1 || warn "Не удалось восстановить исходные sysctl."
    err "Не удалось отключить IPv6. Выполнена попытка отката."
    return 1
  fi
  [[ -z $bak ]] || rm -f "$bak"
  ok "IPv6 выключен (net.ipv6.conf.all.disable_ipv6=1)."
  if ipv6_has_global; then
    warn "Глобальные IPv6-адреса ещё видны — полный эффект после перезагрузки."
    hint "Перезагрузка снимет уже выданные адреса. Без неё новые соединения по IPv6 уже не поднимутся."
  fi
  return 0
}

ipv6_enable_apply() {
  local ufw_state old_all old_default
  old_all="$(ipv6_sysctl_val net.ipv6.conf.all.disable_ipv6)"
  old_default="$(ipv6_sysctl_val net.ipv6.conf.default.disable_ipv6)"
  if [[ ! $old_all =~ ^[01]$ || ! $old_default =~ ^[01]$ ]]; then err "Исходное состояние IPv6 неизвестно."; return 1; fi
  if cmd_exists ufw && ufw_is_active; then
    ufw_state="$(ipv6_ufw_ipv6)"
    if [[ $ufw_state != yes ]]; then
      err "IPv6 не включён: UFW активен, но поддержка IPv6 не подтверждена (IPV6=${ufw_state})."
      hint "Сначала настрой IPV6=yes в /etc/default/ufw, проверь правила IPv6 и перезагрузи UFW."
      return 1
    fi
  fi
  if ! sysctl -w net.ipv6.conf.all.disable_ipv6=0 net.ipv6.conf.default.disable_ipv6=0 >/dev/null 2>&1 ||
     [[ "$(ipv6_sysctl_val net.ipv6.conf.all.disable_ipv6)" != 0 || "$(ipv6_sysctl_val net.ipv6.conf.default.disable_ipv6)" != 0 ]]; then
    sysctl -w "net.ipv6.conf.all.disable_ipv6=$old_all" "net.ipv6.conf.default.disable_ipv6=$old_default" >/dev/null 2>&1 || warn "Откат sysctl не подтверждён."
    warn "Не удалось выставить sysctl в 0 (возможно, права или контейнер). Файл постоянной настройки не изменён."
    return 1
  fi
  if [[ -f $IPV6_SYSCTL ]]; then
    if ! rm -f "$IPV6_SYSCTL"; then
      sysctl -w "net.ipv6.conf.all.disable_ipv6=$old_all" "net.ipv6.conf.default.disable_ipv6=$old_default" >/dev/null 2>&1 || warn "Откат sysctl не подтверждён."
      err "Не удалось удалить $IPV6_SYSCTL. Исходное состояние восстановления предпринято."
      return 1
    fi
    ok "Удалён $IPV6_SYSCTL."
  fi
  if ipv6_is_disabled; then
    warn "IPv6 всё ещё отключён. Возможно, его глушит другой файл в /etc/sysctl.d/ или параметр ядра."
    hint "Проверь: grep -r disable_ipv6 /etc/sysctl.conf /etc/sysctl.d/ 2>/dev/null"
    return 1
  fi
  ok "IPv6 доступен. Адреса появятся, если провайдер их выдаёт (иногда нужен reboot)."
  return 0
}

mod_ipv6() {
  while true; do
    header "IPv6"
    ipv6_status_lines
    echo
    hint "Отключение через sysctl уменьшает поверхность атаки и шум сканеров по IPv6."
    hint "Уже выданные адреса могут остаться до перезагрузки — это нормально."
    echo
    if ipv6_is_disabled; then
      menu_item 1 "Включить IPv6"
    else
      menu_item 1 "Выключить IPv6"
    fi
    menu_item 2 "Обновить локальный статус"
    menu_item 3 "Проверить связь с IPv6-интернетом"
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      1)
        if ipv6_is_disabled; then
          header "IPv6: включение"
          confirm "Включить IPv6?" Y || { info "Отменено."; pause; continue; }
          ipv6_enable_apply
          pause
        else
          header "IPv6: отключение"
          warn "После отключения сервер перестанет принимать новые соединения по IPv6."
          if ipv6_has_global; then
            warn "Сейчас есть глобальные IPv6 — полный эффект (адреса исчезнут) после reboot."
          fi
          confirm "Выключить IPv6?" Y || { info "Отменено."; pause; continue; }
          ipv6_disable_apply
          pause
        fi
        ;;
      2) ;;
      3)
        header "Проверка IPv6-интернета"
        if ipv6_is_disabled; then
          warn "IPv6 выключен в ядре."
        elif ! ipv6_has_public; then
          warn "Не найден публичный IPv6-адрес (2000::/3)."
        elif ! ipv6_has_default_route; then
          warn "Не найден маршрут IPv6 по умолчанию."
        elif ! command -v curl >/dev/null 2>&1; then
          warn "curl не установлен — внешнюю проверку выполнить нечем."
        elif ipv6_test_connectivity; then
          ok "Внешнее IPv6-соединение работает."
        else
          warn "Не удалось подтвердить IPv6-доступ в интернет."
          hint "Причиной могут быть DNS, маршрутизация, firewall или недоступность сервиса проверки."
        fi
        pause
        ;;
      0) return 0 ;;
      *) warn "Нет такого пункта."; sleep 1 ;;
    esac
  done
}

# ══════════════════════════ Диагностика сети и Speedtest ══════════════════════════

speedtest_bin() { # печатает имя команды, если speedtest-cli (или официальный speedtest) установлен
  if cmd_exists speedtest-cli; then echo speedtest-cli
  elif cmd_exists speedtest; then echo speedtest
  fi
}

speedtest_install() {
  local b
  b="$(speedtest_bin)"
  if [[ -n $b ]]; then
    ok "Speedtest уже установлен: $(command -v "$b") ($("$b" --version 2>&1 | head -n 1))"
    return 0
  fi
  info "speedtest-cli не найден — устанавливаю из репозитория APT."
  apt_install speedtest-cli || return 1
  if cmd_exists speedtest-cli; then
    ok "Установлен: $(speedtest-cli --version 2>&1 | head -n 1)"
  else
    err "Пакет установился, но команды speedtest-cli нет."; return 1
  fi
}

mod_speedtest_status() {
  header "Speedtest: установка и статус"
  local b
  b="$(speedtest_bin)"
  if [[ -n $b ]]; then
    ok "Установлен: $(command -v "$b")"
    info "Версия: $("$b" --version 2>&1 | head -n 1)"
    if [[ $b == speedtest ]]; then hint "Это официальный клиент Ookla (команда speedtest), не python-версия speedtest-cli."; fi
  else
    warn "Speedtest не установлен."
    if confirm "Установить speedtest-cli?" Y; then speedtest_install; fi
  fi
  pause
}

mod_speedtest_run() {
  header "Тест скорости"
  local b rc
  b="$(speedtest_bin)"
  if [[ -z $b ]]; then
    warn "Speedtest не установлен."
    confirm "Установить speedtest-cli?" Y || { pause; return 0; }
    speedtest_install || { pause; return 1; }
    b="$(speedtest_bin)"
  fi
  info "Запускаю тест (до 2,5 минут, Ctrl+C — прервать)…"
  if [[ $b == speedtest-cli ]]; then
    run_interruptible timeout 150 speedtest-cli --simple
    rc=$?
    if (( rc != 0 && rc != 130 )); then
      warn "Первая попытка не удалась — пробую через HTTPS (--secure)."
      run_interruptible timeout 150 speedtest-cli --secure --simple
    fi
  else
    run_interruptible timeout 150 speedtest --accept-license --accept-gdpr
  fi
  pause
}

mod_net_ping() {
  header "Задержка до серверов"
  if ! cmd_exists ping; then apt_install iputils-ping || { pause; return 1; }; fi
  local t out loss avg
  ui_section "Задержка и потери"
  for t in 1.1.1.1 8.8.8.8 ya.ru github.com; do
    out="$(ping -c 4 -W 2 -q "$t" 2>&1)"
    loss="$(grep -oE '[0-9]+(\.[0-9]+)?% packet loss' <<<"$out" | head -n 1 | awk '{print $1}')"
    avg="$(awk -F'/' '/^rtt|^round-trip/ {print $5}' <<<"$out")"
    if [[ -z $loss ]]; then
      ui_kv "$t" "$(badge bad 'недоступен или не резолвится')" 14
    elif [[ $loss == 100% ]]; then
      ui_kv "$t" "$(badge bad '100% потерь (ICMP может быть закрыт)')" 14
    else
      ui_kv "$t" "Потери $loss · среднее ${avg:-?} мс" 14
    fi
  done
  pause
}

mod_net_reach() {
  header "Доступность нужных ресурсов"
  ensure_curl || { pause; return 1; }
  local entry label url code t res apt_endpoint
  apt_endpoint="$(os_apt_endpoint "$OS_ID")" || apt_endpoint=""
  for entry in \
    "GitHub|https://github.com" \
    "GitHub raw|https://raw.githubusercontent.com" \
    "Docker Hub|https://registry-1.docker.io/v2/" \
    "get.docker.com|https://get.docker.com" \
    "GHCR|https://ghcr.io/v2/" \
    "$apt_endpoint"; do
    [[ -n $entry ]] || continue
    label=${entry%%|*}
    url=${entry##*|}
    res="$(curl -s -o /dev/null -w '%{http_code} %{time_total}' --connect-timeout 5 --max-time 10 "$url" 2>/dev/null)"
    code=${res%% *}
    t=${res##* }
    t="${t%"${t#*.??}"}"
    case $code in
      2??|3??|401|403) ui_kv "$label" "$(badge ok "HTTP $code · $t с")" 15 ;;
      *)               ui_kv "$label" "$(badge bad "недоступен (код ${code:-000})")" 15 ;;
    esac
  done
  echo
  hint "401/403 у Docker Hub и GHCR — нормально: сервис отвечает, просто просит авторизацию."
  pause
}

mod_net_ip() {
  header "Внешний IP"
  ensure_curl || { pause; return 1; }
  local ip4 ip6 u
  for u in https://api.ipify.org https://ifconfig.me https://icanhazip.com; do
    ip4="$(curl -4 -fsS --max-time 6 "$u" 2>/dev/null)" && [[ -n $ip4 ]] && break
    ip4=""
  done
  for u in https://api64.ipify.org https://ifconfig.co; do
    ip6="$(curl -6 -fsS --max-time 6 "$u" 2>/dev/null)" && [[ -n $ip6 ]] && break
    ip6=""
  done
  ui_kv "IPv4" "${ip4:-не определён}"
  ui_kv "IPv6" "${ip6:-нет или не определён}"
  info "Локальные адреса: $(hostname -I 2>/dev/null)"
  pause
}

mod_net_ports() {
  header "Какие порты слушает сервер"
  hint "Это то, что слушает сам сервер. Что реально доступно снаружи, решает ещё и файрвол (UFW, панель хостера)."
  echo
  ss -tulpn | show_paged
  pause
}

menu_net() {
  while true; do
    header "14. Диагностика сети"
    local b
    b="$(speedtest_bin)"
    if [[ -n $b ]]; then info "Speedtest: установлен ($b)"; else info "Speedtest: не установлен"; fi
    echo
    menu_item 1 "Тест скорости (speedtest-cli)"
    menu_item 2 "Установка / статус speedtest-cli"
    menu_item 3 "Задержка (ping до 1.1.1.1, 8.8.8.8, ya.ru, github.com)"
    menu_item 4 "Доступность ресурсов (GitHub, Docker Hub, apt…)"
    menu_item 5 "Внешний IP"
    menu_item 6 "Какие порты слушает сервер"
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      1) mod_speedtest_run ;;
      2) mod_speedtest_status ;;
      3) mod_net_ping ;;
      4) mod_net_reach ;;
      5) mod_net_ip ;;
      6) mod_net_ports ;;
      0) return 0 ;;
      *) warn "Нет такого пункта."; sleep 1 ;;
    esac
  done
}

# ══════════════════════════ Профили серверов ══════════════════════════

PROFILE_KEYS=(SYSTEM_UPDATE TIMEZONE NEW_USER COPY_ROOT_KEYS USER_SSH_KEY SSH_DISABLE_ROOT SSH_KEYS_ONLY
  UFW UFW_EXTRA_PORTS NFTABLES FAIL2BAN F2B_MAXRETRY F2B_FINDTIME F2B_BANTIME F2B_IGNOREIP
  DOCKER DOCKER_LOG_SIZE DOCKER_LOG_FILES BBR SWAP_SIZE SWAPPINESS AUTOUPDATES AUTOREBOOT
  SPEEDTEST NETBIRD REMNANODE WATCHDOG WATCHDOG_AUTORESTART WARP)

declare -A PROFILE_DEF=(
  [SYSTEM_UPDATE]=0 [TIMEZONE]="" [NEW_USER]="" [COPY_ROOT_KEYS]=1 [USER_SSH_KEY]=""
  [SSH_DISABLE_ROOT]=0 [SSH_KEYS_ONLY]=0 [UFW]=0 [UFW_EXTRA_PORTS]="" [NFTABLES]=0
  [FAIL2BAN]=0 [F2B_MAXRETRY]=3 [F2B_FINDTIME]=10m [F2B_BANTIME]=2d [F2B_IGNOREIP]="127.0.0.1/8 ::1"
  [DOCKER]=0 [DOCKER_LOG_SIZE]="" [DOCKER_LOG_FILES]=3 [BBR]=0 [SWAP_SIZE]="" [SWAPPINESS]=10
  [AUTOUPDATES]=0 [AUTOREBOOT]=0 [SPEEDTEST]=0 [NETBIRD]=0 [REMNANODE]=0 [WATCHDOG]=0 [WATCHDOG_AUTORESTART]=0 [WARP]=0
)

declare -A P=()
declare -a PLAN_IDS=() PLAN_TITLES=()
STEP_PAUSED=0

profile_reset() {
  local k
  P=()
  for k in "${PROFILE_KEYS[@]}"; do P[$k]="${PROFILE_DEF[$k]}"; done
}

profile_value_ok() { # profile_value_ok КЛЮЧ ЗНАЧЕНИЕ
  local k=$1 v=$2 re
  case $k in
    SYSTEM_UPDATE|COPY_ROOT_KEYS|SSH_DISABLE_ROOT|SSH_KEYS_ONLY|UFW|NFTABLES|FAIL2BAN|DOCKER|BBR|AUTOUPDATES|AUTOREBOOT|SPEEDTEST|NETBIRD|REMNANODE|WATCHDOG|WATCHDOG_AUTORESTART|WARP)
      re='^[01]$' ;;
    TIMEZONE) re='^[A-Za-z0-9_+/-]*$' ;;
    NEW_USER)
      if [[ -z $v || $v == ASK ]]; then return 0; fi
      re=$USERNAME_RE ;;
    USER_SSH_KEY)
      if [[ -z $v || $v == ASK ]]; then return 0; fi
      re='^(ssh-|ecdsa-|sk-)[^[:space:]]+ [A-Za-z0-9+/=]+( .*)?$' ;;
    UFW_EXTRA_PORTS) re='^$|^[0-9]{1,5}(/(tcp|udp))?( [0-9]{1,5}(/(tcp|udp))?)*$' ;;
    F2B_MAXRETRY|DOCKER_LOG_FILES) re='^[1-9][0-9]*$' ;;
    F2B_FINDTIME) re='^[0-9]+(s|m|h|d|w|mo|y)?$' ;;
    F2B_BANTIME) re='^(-1|[0-9]+(s|m|h|d|w|mo|y)?)$' ;;
    F2B_IGNOREIP) re='^[0-9a-fA-F:./ ]+$' ;;
    DOCKER_LOG_SIZE) re='^([1-9][0-9]*[kmg])?$' ;;
    SWAP_SIZE) re='^([1-9][0-9]*[MG])?$' ;;
    SWAPPINESS) re='^([0-9]|[1-9][0-9]|1[0-9][0-9]|200)$' ;;
    *) return 1 ;;
  esac
  [[ $v =~ $re ]]
}

profile_parse() { # читает КЛЮЧ=значение со stdin в массив P; ничего не исполняет
  local line k v bad=0
  profile_reset
  while IFS= read -r line || [[ -n $line ]]; do
    line="${line%$'\r'}"
    if [[ $line =~ ^[[:space:]]*(#|$) ]]; then continue; fi
    if [[ $line =~ ^([A-Z0-9_]+)=(.*)$ ]]; then
      k=${BASH_REMATCH[1]}
      v="$(trim "${BASH_REMATCH[2]}")"
      v="${v#\"}"; v="${v%\"}"
      if profile_value_ok "$k" "$v"; then
        P[$k]=$v
      else
        err "Профиль: недопустимый параметр или значение: $k=$v"; bad=1
      fi
    else
      err "Профиль: не понимаю строку: $line"; bad=1
    fi
  done
  return $bad
}

profile_preset_title() {
  case $1 in
    node-full) echo "Нода: полный стек (защита, Docker, Remnanode, WARP, оптимизация)" ;;
    minimal)   echo "Минимальная защита (пользователь, запрет root, UFW, Fail2ban)" ;;
    hardened)  echo "Усиленная защита (минимум + вход по ключам, автообновления, BBR, swap)" ;;
  esac
}

profile_preset_text() {
  case $1 in
    node-full) cat <<'EOF'
SYSTEM_UPDATE=1
TIMEZONE=UTC
NEW_USER=ASK
COPY_ROOT_KEYS=1
USER_SSH_KEY=ASK
SSH_DISABLE_ROOT=1
SSH_KEYS_ONLY=0
UFW=1
UFW_EXTRA_PORTS=
NFTABLES=1
FAIL2BAN=1
F2B_MAXRETRY=3
F2B_FINDTIME=10m
F2B_BANTIME=2d
F2B_IGNOREIP=127.0.0.1/8 ::1
DOCKER=1
DOCKER_LOG_SIZE=10m
DOCKER_LOG_FILES=3
BBR=1
SWAP_SIZE=2G
SWAPPINESS=10
AUTOUPDATES=1
AUTOREBOOT=0
SPEEDTEST=0
REMNANODE=1
WATCHDOG=1
WATCHDOG_AUTORESTART=0
WARP=1
EOF
      ;;
    minimal) cat <<'EOF'
SYSTEM_UPDATE=1
NEW_USER=ASK
COPY_ROOT_KEYS=1
SSH_DISABLE_ROOT=1
UFW=1
FAIL2BAN=1
F2B_MAXRETRY=3
F2B_FINDTIME=10m
F2B_BANTIME=2d
EOF
      ;;
    hardened) cat <<'EOF'
SYSTEM_UPDATE=1
TIMEZONE=UTC
NEW_USER=ASK
COPY_ROOT_KEYS=1
USER_SSH_KEY=ASK
SSH_DISABLE_ROOT=1
SSH_KEYS_ONLY=1
UFW=1
FAIL2BAN=1
F2B_MAXRETRY=3
F2B_FINDTIME=10m
F2B_BANTIME=7d
AUTOUPDATES=1
AUTOREBOOT=0
BBR=1
SWAP_SIZE=2G
SWAPPINESS=10
EOF
      ;;
    *) return 1 ;;
  esac
}

profile_load_preset() { profile_parse < <(profile_preset_text "$1"); }

profile_add() { PLAN_IDS+=("$1"); PLAN_TITLES+=("$2"); }

profile_plan() {
  PLAN_IDS=(); PLAN_TITLES=()
  if [[ ${P[SYSTEM_UPDATE]} == 1 ]]; then profile_add update "Обновление системы"; fi
  if [[ -n ${P[TIMEZONE]} ]]; then profile_add tz "Часовой пояс ${P[TIMEZONE]} и NTP"; fi
  if [[ -n ${P[NEW_USER]} ]]; then
    local who=${P[NEW_USER]}
    if [[ $who == ASK ]]; then who="имя спросим при применении"; fi
    profile_add user "Пользователь с sudo ($who)"
  fi
  if [[ ${P[SSH_DISABLE_ROOT]} == 1 ]]; then profile_add root "SSH: запрет входа под root"; fi
  if [[ ${P[SSH_KEYS_ONLY]} == 1 ]]; then profile_add keys "SSH: вход только по ключам"; fi
  if [[ ${P[UFW]} == 1 ]]; then
    local ut="UFW (порт SSH определится сам"
    if [[ -n ${P[UFW_EXTRA_PORTS]} ]]; then ut+="; ещё: ${P[UFW_EXTRA_PORTS]}"; fi
    profile_add ufw "$ut)"
  fi
  if [[ ${P[NFTABLES]} == 1 ]]; then profile_add nft "nftables"; fi
  if [[ ${P[FAIL2BAN]} == 1 ]]; then
    profile_add f2b "Fail2ban (maxretry ${P[F2B_MAXRETRY]}, findtime ${P[F2B_FINDTIME]}, bantime ${P[F2B_BANTIME]})"
  fi
  if [[ ${P[DOCKER]} == 1 ]]; then
    local dt="Docker"
    if [[ -n ${P[DOCKER_LOG_SIZE]} ]]; then dt+=" + ротация логов ${P[DOCKER_LOG_SIZE]}×${P[DOCKER_LOG_FILES]}"; fi
    profile_add docker "$dt"
  fi
  if [[ ${P[BBR]} == 1 ]]; then profile_add bbr "BBR"; fi
  if [[ -n ${P[SWAP_SIZE]} ]]; then profile_add swap "Swap ${P[SWAP_SIZE]} (swappiness ${P[SWAPPINESS]})"; fi
  if [[ ${P[AUTOUPDATES]} == 1 ]]; then
    local at="Автообновления безопасности"
    if [[ ${P[AUTOREBOOT]} == 1 ]]; then at+=" + автоперезагрузка"; fi
    profile_add autoupd "$at"
  fi
  if [[ ${P[SPEEDTEST]} == 1 ]]; then profile_add speedtest "Speedtest-cli"; fi
  if [[ ${P[NETBIRD]} == 1 ]]; then profile_add netbird "NetBird (установка; подключение — вручную по setup-ключу)"; fi
  if [[ ${P[REMNANODE]} == 1 ]]; then profile_add remna "Remnanode (папка, compose-файл, запуск)"; fi
  if [[ ${P[WATCHDOG]} == 1 ]]; then
    local wt="Watchdog Remnanode"
    if [[ ${P[WATCHDOG_AUTORESTART]} == 1 ]]; then wt+=" с автоперезапуском"; else wt+=" (автоперезапуск выключен)"; fi
    profile_add watchdog "$wt"
  fi
  if [[ ${P[WARP]} == 1 ]]; then profile_add warp "WARP Native"; fi
  return 0
}

profile_step_user() {
  local name=${P[NEW_USER]} key=${P[USER_SSH_KEY]}
  if [[ $name == ASK ]]; then
    ask_re "Имя нового пользователя" "" "$USERNAME_RE" "Допустимо: a-z, 0-9, _ и -, начинать с буквы, до 32 символов."
    name=$ASK_RESULT
  fi
  user_setup "$name" "${P[COPY_ROOT_KEYS]}" || return 1
  if [[ $key == ASK ]]; then
    echo
    ask "Публичный SSH-ключ для '$name' одной строкой (Enter — пропустить)"
    key=$ASK_RESULT
  fi
  if [[ -n $key ]]; then ssh_addkey_apply "$name" "$key" || return 1; fi
  return 0
}

profile_step_ufw() {
  if ! cmd_exists ufw; then apt_install ufw || return 1; fi
  local ports
  ports="$(ssh_access_ports)" || { err "SSH-порты не определены."; return 1; }
  ufw_apply "$ports" "${P[UFW_EXTRA_PORTS]}"
}

profile_step_f2b() {
  f2b_install_apply || return 1
  local ports
  ports="$(ssh_access_ports)" || { err "SSH-порты не определены."; return 1; }
  f2b_write_jail "${ports// /,}" "${P[F2B_MAXRETRY]}" "${P[F2B_FINDTIME]}" "${P[F2B_BANTIME]}" "${P[F2B_IGNOREIP]}"
}

profile_step_docker() {
  docker_install_apply || return 1
  if [[ -n ${P[DOCKER_LOG_SIZE]} ]]; then
    step "Ротация логов Docker"
    docker_logrotate_apply "${P[DOCKER_LOG_SIZE]}" "${P[DOCKER_LOG_FILES]}" || return 1
  fi
  return 0
}

profile_step() { # profile_step ШАГ; пункты с собственными подтверждениями сами делают pause
  STEP_PAUSED=0
  case $1 in
    update)    sys_update_run ;;
    tz)        tz_ntp_apply "${P[TIMEZONE]}" ;;
    user)      profile_step_user ;;
    root) STEP_PAUSED=1; mod_ssh_disable_root || return 1; [[ "$(sshd_effective permitrootlogin)" == no ]] || return 2 ;;
    keys) STEP_PAUSED=1; mod_ssh_keys_only || return 1; [[ "$(sshd_effective passwordauthentication)" == no && "$(sshd_effective kbdinteractiveauthentication)" == no ]] || return 2 ;;
    ufw)       profile_step_ufw ;;
    nft) STEP_PAUSED=1; mod_nft_setup || return 1; service_active nftables && service_enabled nftables || return 2 ;;
    f2b)       profile_step_f2b ;;
    docker)    profile_step_docker ;;
    bbr)       bbr_apply "$BBR_SYSCTL" ;;
    swap)      swap_create_apply "${P[SWAP_SIZE]}" "${P[SWAPPINESS]}" ;;
    autoupd)   autoupdates_apply "${P[AUTOREBOOT]}" ;;
    speedtest) speedtest_install ;;
    netbird)   nb_install_apply ;;
    remna) STEP_PAUSED=1; mod_remna_setup || return 1; remna_is_running || return 2 ;;
    watchdog)  watchdog_enable "${P[WATCHDOG_AUTORESTART]}" ;;
    warp) STEP_PAUSED=1; mod_warp || return 1; warp_detected || return 2 ;;
    *)         err "Неизвестный шаг: $1"; return 1 ;;
  esac
}

profile_apply() { # применяет профиль из массива P
  profile_plan
  local total=${#PLAN_IDS[@]} i n=0 id title rc failed=0 unverified=0 succeeded=0 user_failed=0
  if (( total == 0 )); then warn "В профиле нет ни одного включённого шага."; return 1; fi
  echo
  info "План ($total шагов):"
  for i in "${!PLAN_IDS[@]}"; do ui_numbered "$((i + 1))" "${PLAN_TITLES[$i]}"; done
  echo
  hint "Шаги, влияющие на доступ к серверу (запрет root, вход по ключам), как всегда, потребуют подтверждения."
  confirm "Применить профиль?" Y || { info "Отменено."; return 1; }

  for i in "${!PLAN_IDS[@]}"; do
    id=${PLAN_IDS[$i]}
    title=${PLAN_TITLES[$i]}
    n=$((n + 1))
    header "Профиль: шаг $n из $total"
    ui_wrap "  " "$C_BOLD$title$C_RESET" "    "
    echo
    if (( user_failed )) && [[ $id == root || $id == keys ]]; then
      warn "Шаг «$title» пропущен: настройка пользователя завершилась ошибкой."
      unverified=$((unverified + 1))
      continue
    fi
    if profile_step "$id"; then
      succeeded=$((succeeded + 1))
      log INFO "Профиль: шаг «$title» выполнен"
    else
      rc=$?
      if (( rc == 2 )) && (( STEP_PAUSED )); then
        unverified=$((unverified + 1))
        warn "Шаг «$title»: итоговое состояние не подтверждено."
      else
        failed=$((failed + 1))
        [[ $id != user ]] || user_failed=1
        warn "Шаг «$title» завершился с ошибкой."
      fi
      if (( ! STEP_PAUSED )); then pause; fi
      confirm "Продолжить со следующим шагом?" N || { info "Применение остановлено."; return 1; }
      continue
    fi
    if (( ! STEP_PAUSED )); then pause; fi
  done
  header "Итоги профиля"
  ui_section "Результат"
  ui_kv "Выполнено" "$succeeded/$total" 12
  ui_kv "Ошибки" "$failed" 12
  ui_kv "Не подтверждено или пропущено" "$unverified" 12
  if (( failed || unverified )); then warn "Профиль применён не полностью."; else ok "Все шаги выполнены."; fi
  hint "Итоговое состояние: главное меню → «Обзор системы»."
  reboot_prompt
  (( failed == 0 && unverified == 0 ))
}

pq_bool() { # pq_bool КЛЮЧ "Вопрос"
  local def=N
  if [[ ${P[$1]} == 1 ]]; then def=Y; fi
  if confirm "$2" "$def"; then P[$1]=1; else P[$1]=0; fi
}

pq_val() { # pq_val КЛЮЧ "Вопрос" ["Подсказка"]
  if [[ -n ${3:-} ]]; then hint "$3"; fi
  while true; do
    ask "$2" "${P[$1]}"
    if [[ $ASK_RESULT == "-" ]]; then ASK_RESULT=""; fi
    if profile_value_ok "$1" "$ASK_RESULT"; then P[$1]=$ASK_RESULT; return 0; fi
    err "Недопустимое значение."
  done
}

profile_questionnaire() {
  info "Отвечай на вопросы: Enter — оставить значение в скобках, «-» — очистить поле."
  step "Система"
  pq_bool SYSTEM_UPDATE "Обновить систему (apt upgrade)?"
  pq_val TIMEZONE "Часовой пояс" "Например UTC или Europe/Moscow. Пусто — не менять."
  step "Доступ"
  pq_val NEW_USER "Создать пользователя с sudo" "Имя пользователя, ASK — спросить при применении, пусто — не создавать."
  if [[ -n ${P[NEW_USER]} ]]; then
    pq_bool COPY_ROOT_KEYS "Скопировать ему SSH-ключи root?"
    pq_val USER_SSH_KEY "Публичный SSH-ключ для него" "Строка ключа целиком, ASK — спросить при применении, пусто — не добавлять."
  fi
  pq_bool SSH_DISABLE_ROOT "Запретить вход под root?"
  pq_bool SSH_KEYS_ONLY "Вход только по ключам (отключить пароль)?"
  step "Файрвол и защита"
  pq_bool UFW "Настроить UFW?"
  if [[ ${P[UFW]} == 1 ]]; then
    pq_val UFW_EXTRA_PORTS "Дополнительные порты" "Через пробел, например: 443/tcp 2222/tcp. Порт SSH откроется сам."
  fi
  pq_bool NFTABLES "Установить nftables?"
  pq_bool FAIL2BAN "Настроить Fail2ban для SSH?"
  if [[ ${P[FAIL2BAN]} == 1 ]]; then
    pq_val F2B_MAXRETRY "maxretry — попыток до бана" "Целое число, обычно 3–5."
    pq_val F2B_FINDTIME "findtime — окно подсчёта попыток" "Число + s/m/h/d/w, например 10m."
    pq_val F2B_BANTIME "bantime — срок бана" "Например 12h, 2d, 1w; -1 — навсегда."
    pq_val F2B_IGNOREIP "ignoreip — адреса вне бана" "Через пробел; добавь свой IP, чтобы не забанить себя."
  fi
  step "Docker и сеть"
  pq_bool DOCKER "Установить Docker?"
  if [[ ${P[DOCKER]} == 1 ]]; then
    pq_val DOCKER_LOG_SIZE "Ротация логов: max-size" "Например 10m. Пусто — ротацию не настраивать."
    if [[ -n ${P[DOCKER_LOG_SIZE]} ]]; then pq_val DOCKER_LOG_FILES "Ротация логов: max-file (сколько файлов)" ""; fi
  fi
  pq_bool BBR "Включить BBR?"
  pq_val SWAP_SIZE "Swap: размер" "Например 1G или 2G. Пусто — не создавать."
  if [[ -n ${P[SWAP_SIZE]} ]]; then pq_val SWAPPINESS "Swap: swappiness (0–200)" "Для VPS обычно 10."; fi
  pq_bool AUTOUPDATES "Включить автообновления безопасности?"
  if [[ ${P[AUTOUPDATES]} == 1 ]]; then pq_bool AUTOREBOOT "Разрешить ночную автоперезагрузку (04:00)?"; fi
  pq_bool SPEEDTEST "Установить speedtest-cli?"
  pq_bool NETBIRD "Установить NetBird (приватная сеть)?"
  step "Приложения"
  pq_bool REMNANODE "Настроить Remnanode?"
  pq_bool WATCHDOG "Включить watchdog для Remnanode?"
  if [[ ${P[WATCHDOG]} == 1 ]]; then pq_bool WATCHDOG_AUTORESTART "Автоперезапуск ноды при падении? (по умолчанию выключено)"; fi
  pq_bool WARP "Запустить установщик WARP Native?"
}

profile_save() { # сохраняет текущий P в /etc/vpsmenu/profiles/ИМЯ.conf
  local name file k
  ask_re "Имя профиля (a-z, 0-9, - и _)" "" '^[a-z0-9][a-z0-9_-]{0,30}$' "Допустимо: a-z, 0-9, - и _, до 31 символа."
  name=$ASK_RESULT
  file="$PROFILE_DIR/$name.conf"
  install -d -m 0700 "$PROFILE_DIR"
  if [[ -f $file ]]; then confirm "Профиль '$name' уже есть. Перезаписать?" N || return 1; fi
  {
    printf '# Профиль %s: %s (создан %s)\n' "$APP_NAME" "$name" "$(date '+%F %T')"
    printf '# Формат: КЛЮЧ=значение (значение до конца строки, без кавычек). 1/0 — включить/выключить шаг.\n'
    printf '# NEW_USER и USER_SSH_KEY могут быть ASK — тогда скрипт спросит при применении.\n'
    for k in "${PROFILE_KEYS[@]}"; do printf '%s=%s\n' "$k" "${P[$k]}"; done
  } >"$file"
  chmod 600 "$file"
  ok "Профиль сохранён: $file"
  hint "Чтобы взять его на другом сервере, положи файл в репозиторий: profiles/$name.conf — и скачай через «Профили → Скачать из GitHub»."
}

mod_profile_preset() {
  header "Профили: готовые наборы"
  menu_item 1 "$(profile_preset_title node-full)"
  menu_item 2 "$(profile_preset_title minimal)"
  menu_item 3 "$(profile_preset_title hardened)"
  menu_item 0 "Назад"
  echo; read_choice
  local id
  case $CHOICE in
    1) id=node-full ;;
    2) id=minimal ;;
    3) id=hardened ;;
    *) return 0 ;;
  esac
  profile_load_preset "$id" || { err "Не удалось загрузить набор."; pause; return 1; }
  header "Профиль: $(profile_preset_title "$id")"
  profile_apply
  pause
}

mod_profile_manual() {
  header "Профиль вручную"
  info "С каких значений начать? (дальше на каждый вопрос можно ответить своим)"
  menu_item 1 "$(profile_preset_title node-full)"
  menu_item 2 "$(profile_preset_title minimal)"
  menu_item 3 "$(profile_preset_title hardened)"
  menu_item 4 "С нуля (всё выключено)"
  menu_item 0 "Назад"
  echo; read_choice
  case $CHOICE in
    1) profile_load_preset node-full ;;
    2) profile_load_preset minimal ;;
    3) profile_load_preset hardened ;;
    4) profile_reset ;;
    *) return 0 ;;
  esac
  header "Профиль вручную: вопросы"
  profile_questionnaire
  profile_plan
  header "Профиль вручную: итог"
  if (( ${#PLAN_IDS[@]} == 0 )); then warn "Ничего не выбрано."; pause; return 0; fi
  local i
  for i in "${!PLAN_IDS[@]}"; do ui_numbered "$((i + 1))" "${PLAN_TITLES[$i]}"; done
  echo
  menu_item 1 "Применить сейчас"
  menu_item 2 "Сохранить как профиль"
  menu_item 3 "Применить и сохранить"
  menu_item 0 "Отмена"
  echo; read_choice
  case $CHOICE in
    1) profile_apply ;;
    2) profile_save ;;
    3) profile_save && profile_apply ;;
    *) info "Отменено." ;;
  esac
  pause
}

mod_profile_saved() {
  header "Сохранённые профили"
  local -a files=()
  local i=0 f
  mapfile -t files < <(find "$PROFILE_DIR" -maxdepth 1 -type f -name '*.conf' 2>/dev/null | sort)
  if (( ${#files[@]} == 0 )); then
    info "Сохранённых профилей пока нет (создай: «Настроить вручную» → «Сохранить»)."
    pause; return 0
  fi
  for f in "${files[@]}"; do i=$((i + 1)); ui_numbered "$i" "$(basename "$f" .conf)"; done
  ask_re "Номер профиля (Enter — отмена)" "" '^[0-9]*$' "Нужен номер из списка."
  [[ -z $ASK_RESULT ]] && return 0
  if (( 10#$ASK_RESULT < 1 || 10#$ASK_RESULT > ${#files[@]} )); then err "Нет такого номера."; pause; return 1; fi
  f="${files[$((10#$ASK_RESULT - 1))]}"
  echo
  menu_item 1 "Применить"
  menu_item 2 "Показать содержимое"
  menu_item 3 "Удалить"
  menu_item 0 "Назад"
  echo; read_choice
  case $CHOICE in
    1)
      if profile_parse <"$f"; then header "Профиль: $(basename "$f" .conf)"; profile_apply; else err "В профиле есть ошибки."; fi
      pause ;;
    2) sed 's/^/  /' "$f" | show_paged; pause ;;
    3) if confirm "Удалить профиль $(basename "$f" .conf)?" N; then rm -f "$f"; ok "Удалён."; fi; pause ;;
    *) return 0 ;;
  esac
}

mod_profile_download() {
  header "Профили: скачать из GitHub"
  if ! update_repo_ok; then
    warn "GitHub-репозиторий не задан."
    update_configure_repo || { pause; return 1; }
  fi
  info "Источник: github.com/$(update_repo) (ветка $(update_branch)), папка profiles/"
  ask_re "Имя профиля (файл profiles/<имя>.conf, Enter — отмена)" "" '^$|^[a-z0-9][a-z0-9_-]{0,30}$' "Допустимо: a-z, 0-9, - и _."
  local name=$ASK_RESULT
  [[ -z $name ]] && return 0
  ensure_curl || { pause; return 1; }
  local tmp
  tmp="$(mktemp)"
  if ! curl -fsSL --connect-timeout 10 --max-time 30 -o "$tmp" "$(update_url "profiles/$name.conf")"; then
    err "Не удалось скачать profiles/$name.conf (проверь имя и что файл есть в репозитории)."
    rm -f "$tmp"; pause; return 1
  fi
  if ! profile_parse <"$tmp"; then
    err "Профиль содержит ошибки — не сохраняю."
    rm -f "$tmp"; pause; return 1
  fi
  ok "Профиль прочитан и проверен."
  profile_plan
  local i
  for i in "${!PLAN_IDS[@]}"; do ui_numbered "$((i + 1))" "${PLAN_TITLES[$i]}"; done
  echo
  install -d -m 0700 "$PROFILE_DIR"
  if confirm "Сохранить локально как '$name'?" Y; then
    install -m 0600 "$tmp" "$PROFILE_DIR/$name.conf" && ok "Сохранено: $PROFILE_DIR/$name.conf"
  fi
  if confirm "Применить сейчас?" N; then header "Профиль: $name"; profile_apply; fi
  rm -f "$tmp"
  pause
}

menu_profiles() {
  while true; do
    header "13. Профили серверов"
    hint "Профиль — набор ответов для настройки нового сервера: применяется почти без вопросов."
    echo
    menu_item 1 "Применить готовый профиль"
    menu_item 2 "Настроить вручную (с вопросами), применить и/или сохранить"
    menu_item 3 "Сохранённые профили"
    menu_item 4 "Скачать профиль из GitHub (profiles/<имя>.conf)"
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      1) mod_profile_preset ;;
      2) mod_profile_manual ;;
      3) mod_profile_saved ;;
      4) mod_profile_download ;;
      0) return 0 ;;
      *) warn "Нет такого пункта."; sleep 1 ;;
    esac
  done
}

# ══════════════════════════ Мастер быстрой настройки ══════════════════════════

mod_wizard() {
  header "Мастер быстрой настройки"
  info "Пройдём по шагам по порядку. Каждый шаг можно пропустить."
  warn "Запрет root и вход только по ключам включай лишь после проверки входа пользователем в отдельном окне."
  hint "Смена порта SSH в мастер не входит — она в меню SSH."
  pause

  local -a steps=(
    "Обновление системы|mod_sys_update"
    "Часовой пояс и NTP|mod_timezone_ntp"
    "Пользователь с sudo|mod_user_create"
    "SSH: добавить публичный ключ|mod_ssh_addkey"
    "SSH: запрет входа под root|mod_ssh_disable_root"
    "SSH: вход только по ключам (необязательно)|mod_ssh_keys_only"
    "UFW (файрвол)|mod_ufw_setup"
    "nftables|mod_nft_setup"
    "Fail2ban|mod_f2b_setup"
    "Docker|mod_docker"
    "Docker: ротация логов|mod_docker_logrotate"
    "BBR (ускорение сети)|mod_bbr"
    "Swap|mod_swap"
    "Автообновления безопасности|mod_autoupdates"
    "Remnanode|mod_remna_setup"
    "WARP Native|mod_warp"
  )
  local total=${#steps[@]} i=0 entry title fn ans failed=0 skipped=0 completed=0 user_failed=0
  for entry in "${steps[@]}"; do
    i=$((i + 1))
    title=${entry%%|*}
    fn=${entry##*|}
    header "Мастер: шаг $i из $total"
    ui_wrap "  " "$C_BOLD$title$C_RESET" "    "
    echo
    read -r -p "  [Enter] выполнить · [s] пропустить · [q] выйти из мастера: " ans || { echo; exit 0; }
    case "${ans,,}" in
      s|ы) skipped=$((skipped + 1)); continue ;;
      q|й) info "Мастер завершён досрочно."; pause; return 0 ;;
    esac
    if (( user_failed )) && [[ $fn == mod_ssh_disable_root || $fn == mod_ssh_keys_only ]]; then
      warn "Шаг пропущен: настройка администратора не завершилась успешно."
      skipped=$((skipped + 1)); continue
    fi
    if "$fn"; then
      completed=$((completed + 1))
    else
      failed=$((failed + 1))
      [[ $fn != mod_user_create ]] || user_failed=1
      warn "Шаг завершился ошибкой."
      confirm "Продолжить мастер?" N || { info "Мастер остановлен."; pause; return 1; }
    fi
  done
  header "Мастер быстрой настройки"
  ui_section "Результат"
  ui_kv "Без ошибок" "$completed" 12
  ui_kv "Ошибки" "$failed" 12
  ui_kv "Пропущено" "$skipped" 12
  if (( failed )); then warn "Мастер завершён с ошибками."; else info "Проверь итоговое состояние сервера."; fi
  hint "Итоговое состояние: главное меню → «Обзор системы»."
  pause
  (( failed == 0 ))
}

# ══════════════════════════ Самообновление и установка скрипта ══════════════════════════

self_install() {
  if [[ ! -f $SELF ]]; then
    err "Скрипт запущен не из файла — сохрани его в файл и запусти оттуда."
    return 1
  fi
  if [[ $SELF == "$INSTALL_PATH" ]]; then
    ok "Запущена уже установленная копия: $INSTALL_PATH"
    return 0
  fi
  if [[ -f $INSTALL_PATH ]] && cmp -s "$SELF" "$INSTALL_PATH"; then
    ok "Установлена актуальная версия: $INSTALL_PATH"
    return 0
  fi
  if install -m 0755 -o root -g root "$SELF" "$INSTALL_PATH"; then
    ok "Установлено: $INSTALL_PATH"
    info "Теперь запускай из любого места командой:  ${C_BOLD}${APP_NAME}${C_RESET}"
  else
    err "Не удалось скопировать скрипт в $INSTALL_PATH"
    return 1
  fi
}

self_uninstall() {
  if [[ ! -f $INSTALL_PATH ]]; then warn "Скрипт не установлен в систему."; return 0; fi
  if confirm "Удалить $INSTALL_PATH? (лог $LOG_FILE останется)" N; then
    rm -f "$INSTALL_PATH" && ok "Удалено." || err "Не удалось удалить."
  fi
}

menu_self() {
  while true; do
    header "12. Скрипт ${APP_NAME}"
    ui_section "Состояние"
    ui_kv "Версия" "$APP_VERSION" 12
    ui_kv "Источник" "$(update_repo_ok && echo "github.com/$(update_repo) ($(update_branch))" || echo "не задан")" 12
    if [[ -f $INSTALL_PATH ]]; then ui_kv "Установка" "$INSTALL_PATH" 12; else ui_kv "Установка" "Не установлен в систему" 12; fi
    echo
    menu_item 1 "Обновить скрипт из GitHub"
    menu_item 2 "Откатить на предыдущую версию"
    menu_item 3 "Репозиторий GitHub (настройка)"
    menu_item 4 "Установить эту копию в систему"
    menu_item 5 "Удалить из системы"
    menu_item 6 "Показать лог действий (последние 100 строк)"
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      1) mod_update ;;
      2) mod_update_rollback ;;
      3) update_configure_repo; pause ;;
      4) self_install; pause ;;
      5) self_uninstall; pause ;;
      6) tail -n 100 "$LOG_FILE" | show_paged; pause ;;
      0) return 0 ;;
      *) warn "Нет такого пункта."; sleep 1 ;;
    esac
  done
}

first_run_offer() {
  [[ -f $SELF && $SELF != "$INSTALL_PATH" ]] || return 0
  if [[ ! -f $INSTALL_PATH ]]; then
    header "Установка команды"
    info "Скрипт ещё не установлен в систему."
    if confirm "Установить как команду '${APP_NAME}' (запуск из любого места)?" Y; then
      self_install; pause
    fi
  elif ! cmp -s "$SELF" "$INSTALL_PATH"; then
    header "Обновление команды"
    info "Установленная копия ($INSTALL_PATH) отличается от этого файла."
    if confirm "Обновить установленную копию?" N; then
      self_install; pause
    fi
  fi
}

update_repo() {
  local r
  r="$(conf_get GITHUB_REPO)"
  printf '%s' "${r:-$DEFAULT_REPO}"
}

update_branch() {
  local b
  b="$(conf_get GITHUB_BRANCH)"
  printf '%s' "${b:-$DEFAULT_BRANCH}"
}

update_repo_ok() {
  local r
  r="$(update_repo)"
  [[ $r =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ && $r != CHANGE_ME/* ]]
}

update_url() { printf '%s/%s/%s/%s?nocache=%s' "$RAW_BASE" "$(update_repo)" "$(update_branch)" "$1" "$(date +%s)"; }

update_state_write() { # $1 = версия в репозитории
  install -d -m 0755 "$STATE_DIR" 2>/dev/null
  printf '%s %s\n' "$(date +%s)" "${1:-}" >"$STATE_DIR/update-check" 2>/dev/null || true
}

update_fetch() { # update_fetch ФАЙЛ — скачивает и проверяет скрипт из репозитория
  ensure_curl || return 1
  if ! curl -fsSL --retry 2 --connect-timeout 10 --max-time 60 -o "$1" "$(update_url vpsmenu.sh)"; then
    err "Не удалось скачать скрипт из github.com/$(update_repo) (ветка $(update_branch))."
    hint "Проверь имя репозитория и ветку (меню «Сам скрипт» → «Репозиторий GitHub»), а также что репозиторий публичный."
    return 1
  fi
  if ! head -n 1 "$1" | grep -q '^#!.*bash' || ! grep -q '^readonly APP_NAME="vpsmenu"' "$1"; then
    err "Скачанный файл не похож на vpsmenu — обновление отменено."
    return 1
  fi
  if ! bash -n "$1" 2>/dev/null; then
    err "В скачанном файле синтаксическая ошибка — обновление отменено."
    return 1
  fi
  if [[ -z "$(script_version_of "$1")" ]]; then
    err "Не удалось определить версию в скачанном файле."
    return 1
  fi
}

update_configure_repo() {
  local def=""
  update_repo_ok && def="$(update_repo)"
  info "Укажи репозиторий в формате ник/имя, например: roman/vpsmenu"
  ask_re "GitHub-репозиторий" "$def" '^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$' "Формат: ник/репозиторий."
  conf_set GITHUB_REPO "$ASK_RESULT" || { err "Не удалось записать $CONF_FILE"; return 1; }
  ask_re "Ветка" "$(update_branch)" '^[A-Za-z0-9._/-]+$' "Допустимы буквы, цифры, . _ - /"
  conf_set GITHUB_BRANCH "$ASK_RESULT" || { err "Не удалось записать $CONF_FILE"; return 1; }
  ok "Сохранено в $CONF_FILE: $(update_repo), ветка $(update_branch)"
}

update_show_changelog() {
  local cl
  cl="$(curl -fsSL --max-time 8 "$(update_url CHANGELOG.md)" 2>/dev/null | head -n 25)" || true
  [[ -n $cl ]] || return 0
  echo
  printf '  %sЧто нового (начало CHANGELOG.md):%s\n' "$C_BOLD" "$C_RESET"
  printf '%s\n' "$cl" | sed 's/^/    /'
  echo
}

update_apply() { # update_apply СКАЧАННЫЙ_ФАЙЛ — ставит новую версию и перезапускает скрипт
  local new_ver old_ver ts src bak
  new_ver="$(script_version_of "$1")"
  old_ver="$APP_VERSION"
  ts="$(date +%Y%m%d-%H%M%S)"
  step "Подготовка резервной копии"
  backup_prepare || return 1
  src="$INSTALL_PATH"
  [[ -f $src ]] || src="$SELF"
  if [[ -f $src ]]; then
    bak="$BACKUP_DIR/${APP_NAME}-v${old_ver}-${ts}.sh"
    if cp -a "$src" "$bak"; then ok "Копия текущей версии: $bak"; fi
    backup_files "${APP_NAME}-v*.sh" | tail -n +6 | xargs -r rm -f
  fi
  # запоминаем репозиторий в конфиге: новая версия не потеряет источник обновлений
  if update_repo_ok && [[ -z "$(conf_get GITHUB_REPO)" ]]; then
    conf_set GITHUB_REPO "$(update_repo)"
    conf_set GITHUB_BRANCH "$(update_branch)"
  fi
  step "Установка проверенного файла"
  if ! install -m 0755 -o root -g root "$1" "$INSTALL_PATH"; then
    err "Не удалось записать $INSTALL_PATH."
    return 1
  fi
  rm -f "$1"
  ok "Обновлено до версии $new_ver."
  log INFO "Обновление $old_ver → $new_ver"
  update_state_write "$new_ver"
  info "Перезапускаю новую версию…"
  sleep 1
  exec "$INSTALL_PATH"
}

mod_update() {
  header "Обновление скрипта"
  if ! update_repo_ok; then
    warn "GitHub-репозиторий для обновлений не задан."
    update_configure_repo || { pause; return 1; }
  fi
  info "Источник: github.com/$(update_repo) (ветка $(update_branch))"
  info "Установлена версия: $APP_VERSION"

  local tmp remote
  tmp="$(mktemp)"
  step "Загрузка и проверка версии"
  if ! update_fetch "$tmp"; then rm -f "$tmp"; pause; return 1; fi
  remote="$(script_version_of "$tmp")"
  info "Версия в репозитории: $remote"
  update_state_write "$remote"

  if version_gt "$remote" "$APP_VERSION"; then
    ok "Доступна новая версия: $APP_VERSION → $remote"
    update_show_changelog
    confirm "Обновить?" Y || { info "Отменено."; rm -f "$tmp"; pause; return 0; }
  elif [[ $remote == "$APP_VERSION" ]]; then
    ok "У тебя актуальная версия."
    if { [[ -f $INSTALL_PATH ]] && cmp -s "$tmp" "$INSTALL_PATH"; } || { [[ -f $SELF ]] && cmp -s "$tmp" "$SELF"; }; then
      rm -f "$tmp"; pause; return 0
    fi
    warn "Номер версии тот же, но содержимое файла в репозитории отличается."
    confirm "Переустановить из репозитория?" N || { info "Отменено."; rm -f "$tmp"; pause; return 0; }
  else
    warn "В репозитории версия старее ($remote < $APP_VERSION)."
    confirm "Всё равно установить её (откат)?" N || { info "Отменено."; rm -f "$tmp"; pause; return 0; }
  fi

  local rc
  update_apply "$tmp"
  rc=$?
  rm -f "$tmp"
  pause
  return $rc
}

mod_update_rollback() {
  header "Откат на предыдущую версию скрипта"
  info "Копии, сохранённые при обновлениях:"
  backup_pick "${APP_NAME}-v*.sh" || { pause; return 0; }
  local f=$BACKUP_PICKED
  confirm "Установить $(basename "$f") как текущую версию?" N || { info "Отменено."; pause; return 0; }
  if install -m 0755 -o root -g root "$f" "$INSTALL_PATH"; then
    ok "Восстановлено: $(basename "$f")"
    sleep 1
    exec "$INSTALL_PATH"
  fi
  err "Не удалось восстановить."
  pause
}

update_check_cached() { # раз в сутки тихо проверяет репозиторий → $UPDATE_AVAILABLE
  UPDATE_AVAILABLE=""
  update_repo_ok || return 0
  cmd_exists curl || return 0
  install -d -m 0755 "$STATE_DIR" 2>/dev/null
  local f="$STATE_DIR/update-check" last=0 ver="" now tmp
  now="$(date +%s)"
  if [[ -f $f ]]; then read -r last ver <"$f" || true; fi
  if (( now - ${last:-0} > 86400 )); then
    tmp="$(mktemp)"
    if curl -fsSL --connect-timeout 3 --max-time 6 -o "$tmp" "$(update_url vpsmenu.sh)" 2>/dev/null &&
       grep -q '^readonly APP_NAME="vpsmenu"' "$tmp"; then
      ver="$(script_version_of "$tmp")"
    fi
    rm -f "$tmp"
    printf '%s %s\n' "$now" "${ver:-}" >"$f" 2>/dev/null || true
  fi
  if [[ -n $ver ]] && version_gt "$ver" "$APP_VERSION"; then UPDATE_AVAILABLE="$ver"; fi
}

# ══════════════════════════ Dashboard ══════════════════════════
# Моментальный снимок сервера из реальных данных (/proc, df, ip, systemctl, docker, journalctl).
# Это не постоянный мониторинг: данные собираются при открытии и по клавише r.

DASH_PREV_RX=""
DASH_PREV_TX=""
DASH_PREV_TS=0
DASH_PREV_IFACE=""
DASH_CPU_SAMPLE=""
DASH_CPU_PCT=""
DASH_CPU_WAIT=""
DASH_CPU_STEAL=""
DASH_CACHE_TS=0
DASH_UPD_ALL=""
DASH_UPD_SEC=""
DASH_UPD_HELD=""
DASH_SSH_FAILED=""
DASH_SSH_TOP=""
DASH_BANNED=""
DASH_BANNED_TOTAL=""

dash_uptime() {
  local up d h m
  read -r up _ </proc/uptime || return 1
  [[ $up =~ ^[0-9]+([.][0-9]+)?$ ]] || return 1
  up=${up%.*}; up=$((10#$up))
  d=$(( up / 86400 )); h=$(( up % 86400 / 3600 )); m=$(( up % 3600 / 60 ))
  if (( d > 0 )); then printf '%d д %d ч %d мин' "$d" "$h" "$m"
  elif (( h > 0 )); then printf '%d ч %d мин' "$h" "$m"
  else printf '%d мин' "$m"; fi
}

dash_cpu_sample() { awk '$1=="cpu" {if(NF<9)exit 1; for(i=2;i<=9;i++)if($i!~/^[0-9]+$/)exit 1; print; found=1;exit} END{if(!found)exit 1}' /proc/stat; }

dash_cpu_refresh() { # first sample uses 250ms, subsequent samples use elapsed render interval
  local sample delta
  DASH_CPU_PCT=""; DASH_CPU_WAIT=""; DASH_CPU_STEAL=""
  if ! sample="$(dash_cpu_sample)"; then DASH_CPU_SAMPLE=""; return 1; fi
  if [[ -z $DASH_CPU_SAMPLE ]]; then
    DASH_CPU_SAMPLE=$sample
    sleep 0.25
    if ! sample="$(dash_cpu_sample)"; then DASH_CPU_SAMPLE=""; return 1; fi
  fi
  if ! delta="$(doctor_cpu_delta "$DASH_CPU_SAMPLE" "$sample")"; then
    DASH_CPU_SAMPLE=$sample
    return 1
  fi
  DASH_CPU_SAMPLE=$sample
  read -r DASH_CPU_PCT DASH_CPU_WAIT DASH_CPU_STEAL <<<"$delta"
}

dash_cpu_pct() { dash_cpu_refresh && printf '%s' "$DASH_CPU_PCT"; }
dash_mem_sample() { resource_memory_snapshot /proc/meminfo; }
dash_load_sample() { awk 'NR==1 && $1~/^[0-9]+([.][0-9]+)?$/ && $2~/^[0-9]+([.][0-9]+)?$/ && $3~/^[0-9]+([.][0-9]+)?$/ {print $1,$2,$3;found=1} END{if(!found)exit 1}' /proc/loadavg; }
dash_disk_sample() { timeout -k 1 5 df -P -k -x tmpfs -x devtmpfs -x squashfs -x overlay -x efivarfs 2>/dev/null; }

# A real zero gets a normal meter; an unavailable source never gets an empty green bar.
dash_unknown() { ui_kv "$1" "$(badge unknown "${2:-данные недоступны}")"; }

dash_system() {
  local cores load kernel up mt ma mu mp st sf su sp rows size used avail pct mnt
  local shown=0 total=0 diskhot=0 invalid=0 details
  ui_section "Система"
  ui_kv "Хост" "$UI_HOST · $OS_PRETTY"
  kernel="$(uname -r 2>/dev/null)" || kernel=""
  up="$(dash_uptime 2>/dev/null)" || up=""
  ui_kv "Ядро" "${kernel:-неизвестно} · аптайм ${up:-неизвестно}"
  cores="$(nproc 2>/dev/null)" || cores=""
  [[ $cores =~ ^[1-9][0-9]*$ ]] || cores="неизвестно"
  load="$(dash_load_sample 2>/dev/null)" || load=""
  details="нагрузка ${load:-неизвестно} · ядер $cores"
  if dash_cpu_refresh; then
    ui_meter "CPU" "$DASH_CPU_PCT" "$details"
    ui_kv "CPU wait" "I/O $DASH_CPU_WAIT% · steal $DASH_CPU_STEAL%"
  else
    dash_unknown "CPU" "замер не получен"
    ui_kv "Load" "$details"
  fi

  local memory
  if memory="$(dash_mem_sample 2>/dev/null)"; then read -r mt ma st sf <<<"$memory"; else mt="?"; ma="?"; st="?"; sf="?"; fi
  if [[ $mt != "?" && $ma != "?" ]]; then
    mu=$(( mt - ma )); mp=$(( 100 * mu / mt ))
    ui_meter "RAM" "$mp" "$(ui_human_kb "$mu") / $(ui_human_kb "$mt")"
  else
    dash_unknown "RAM"
  fi
  if [[ $st == "?" || $sf == "?" ]]; then
    dash_unknown "Swap"
  elif (( st > 0 )); then
    su=$(( st - sf )); sp=$(( 100 * su / st ))
    ui_meter "Swap" "$sp" "$(ui_human_kb "$su") / $(ui_human_kb "$st")"
  else
    ui_kv "Swap" "${C_DIM}нет (0 KiB)${C_RESET}"
  fi

  if ! rows="$(dash_disk_sample)"; then
    dash_unknown "Диски" "df не завершился успешно"
    return 0
  fi
  while read -r _ size used avail pct mnt; do
    [[ -n $mnt && $size =~ ^[0-9]{1,13}$ && $used =~ ^[0-9]{1,13}$ && $avail =~ ^-?[0-9]+$ && $pct =~ ^[0-9]{1,8}%$ ]] || { invalid=1; continue; }
    pct=$((10#${pct%\%}))
    size=$((10#$size)); used=$((10#$used))
    if (( size == 0 )); then invalid=1; continue; fi
    total=$((total+1))
    if (( pct >= 85 )); then diskhot=1; fi
    if (( shown < 4 )); then
      ui_meter "$mnt" "$pct" "$(ui_human_kb "$used") / $(ui_human_kb "$size")"
      shown=$((shown+1))
    fi
  done < <(printf '%s\n' "$rows" | tail -n +2)
  if (( total == 0 )); then dash_unknown "Диски" "нет подтверждённых точек монтирования"; fi
  if (( invalid )); then ui_line unknown "Часть строк df не удалось разобрать"; fi
  if (( total > shown )); then hint "Показано $shown из $total точек. Полный список — пункт m."; fi
  if (( diskhot )); then ui_line warn "Диск заполнен на 85% или больше: открой анализ хранилища клавишей m"; fi
}

dash_net_counters() { # RX/TX bytes for the same interface, both required
  awk -v i="$1" '$1==i":" {if(NF<10 || $2!~/^[0-9]+$/ || $10!~/^[0-9]+$/)exit 1;print $2,$10;found=1;exit} END{if(!found)exit 1}' /proc/net/dev
}

dash_network() {
  local name state addrs col hidden=0 iface rx tx now dt rrx rtx rate nbs rows routes counters
  ui_section "Сеть"
  if rows="$(timeout -k 1 4 ip -brief addr 2>/dev/null)"; then
    local seen=0
    while read -r name state addrs; do
      [[ -n $name && $name != lo ]] || continue
      seen=$((seen+1))
      case $name in
        docker*|br-*|veth*|virbr*|cni*|flannel*) hidden=$(( hidden + 1 )); continue ;;
      esac
      case $state in UP) col=$C_GREEN ;; DOWN) col=$C_RED ;; *) col=$C_DIM ;; esac
      ui_kv "$name" "${col}${state:-неизвестно}${C_RESET} ${addrs:-—}"
    done <<<"$rows"
    if (( hidden > 0 )); then ui_kv "Docker" "${C_DIM}интерфейсов контейнеров: $hidden${C_RESET}"; fi
    if (( ! seen )); then ui_line off "Нет обнаруженных интерфейсов кроме loopback"; fi
  else
    dash_unknown "Интерфейсы"
  fi
  nbs="$(nb_summary)" || nbs="unknown|статус недоступен"
  if [[ ${nbs%%|*} != off ]]; then ui_kv "NetBird" "$(badge "${nbs%%|*}" "${nbs#*|}")"; fi

  if ! routes="$(timeout -k 1 4 ip route show default 2>/dev/null)"; then
    dash_unknown "Трафик" "маршрут по умолчанию недоступен"
    DASH_PREV_IFACE=""; return 0
  fi
  iface="$(awk '{for (i = 1; i < NF; i++) if ($i == "dev") {print $(i + 1); exit}}' <<<"$routes")"
  if [[ -z $iface ]]; then
    ui_kv "Трафик" "маршрут по умолчанию не найден"
    DASH_PREV_IFACE=""; return 0
  fi
  if ! counters="$(dash_net_counters "$iface")"; then
    dash_unknown "Трафик" "$iface: счётчики недоступны"
    DASH_PREV_IFACE=""; return 0
  fi
  read -r rx tx <<<"$counters"
  if [[ ! $rx =~ ^[0-9]{1,18}$ || ! $tx =~ ^[0-9]{1,18}$ ]]; then
    dash_unknown "Трафик" "$iface: некорректные счётчики"
    DASH_PREV_IFACE=""; return 0
  fi
  rx=$((10#$rx)); tx=$((10#$tx))
  now="$(date +%s)"
  rate=" · скорость: нужен следующий замер"
  if [[ $iface == "$DASH_PREV_IFACE" && -n $DASH_PREV_RX && -n $DASH_PREV_TX ]] && (( now > DASH_PREV_TS && rx >= DASH_PREV_RX && tx >= DASH_PREV_TX )); then
    dt=$(( now - DASH_PREV_TS ))
    rrx=$(( (rx - DASH_PREV_RX) / dt / 1024 )); rtx=$(( (tx - DASH_PREV_TX) / dt / 1024 ))
    rate=" · сейчас ↓ $(ui_human_kb "$rrx")/с ↑ $(ui_human_kb "$rtx")/с"
  fi
  ui_kv "Трафик" "$iface: ↓ $(ui_human_kb $(( rx / 1024 ))) ↑ $(ui_human_kb $(( tx / 1024 ))) накоплено${rate}"
  DASH_PREV_RX=$rx; DASH_PREV_TX=$tx; DASH_PREV_TS=$now; DASH_PREV_IFACE=$iface
}

dash_services() {
  local sysstate failed rows n=0 u rc=0
  ui_section "Службы"
  if ! cmd_exists systemctl; then ui_line unknown "systemd недоступен"; return 0; fi
  sysstate="$(timeout -k 1 4 systemctl is-system-running 2>/dev/null)" || rc=$?
  if (( rc >= 124 )) || [[ $sysstate == running && $rc != 0 ]]; then sysstate=""; fi
  case $sysstate in
    running) ui_kv "systemd" "$(badge ok "$sysstate")" ;;
    degraded|maintenance|stopping|starting|initializing) ui_kv "systemd" "$(badge warn "$sysstate")" ;;
    *) dash_unknown "systemd" "${sysstate:-состояние недоступно}" ;;
  esac
  if ! rows="$(LC_ALL=C timeout -k 1 4 systemctl --failed --no-legend --plain --no-pager 2>/dev/null)" || ! failed="$(systemd_failed_units <<<"$rows")"; then
    ui_line unknown "Список упавших юнитов недоступен"; return 0
  fi
  if [[ -z $failed ]]; then
    if [[ $sysstate == running ]]; then ui_line ok "Упавших юнитов нет"; else ui_line off "В выборке упавших юнитов нет"; fi
  else
    ui_line bad "Упавшие юниты: $(wc -l <<<"$failed")"
    while read -r u; do
      n=$(( n + 1 ))
      if (( n > 5 )); then break; fi
      ui_wrap "    " "$u" "    " "$C_RED"
    done <<<"$failed"
    hint "Разобраться: клавиша s в главном меню (управление службами)"
  fi
}

dash_docker() {
  local rows name state status up=0 total=0 shown=0 icon col rs unit
  ui_section "Docker"
  if ! cmd_exists docker; then ui_line off "Команда Docker не найдена"; return 0; fi
  if ! rows="$(timeout -k 1 5 docker ps -a --format '{{.Names}}|{{.State}}|{{.Status}}' 2>/dev/null)" || ! doctor_docker_counts <<<"$rows" >/dev/null; then
    unit="$(timeout -k 1 4 systemctl is-active docker 2>/dev/null)" || true
    case $unit in failed) ui_line bad "docker.service: failed" ;; inactive) ui_line warn "docker.service: inactive" ;; esac
    ui_line unknown "Список контейнеров недоступен"; return 0
  fi
  if [[ -z $rows ]]; then
    ui_line off "Контейнеров нет"
  else
    while IFS='|' read -r name state status; do
      total=$(( total + 1 ))
      case $state in
        running)
          up=$((up+1)); icon="●"; col=$C_GREEN
          if [[ $status == *"(unhealthy)"* ]]; then col=$C_RED
          elif [[ $status == *"(health: starting)"* ]]; then col=$C_YELLOW; fi ;;
        dead) icon="●"; col=$C_RED ;;
        restarting|paused|removing) icon="●"; col=$C_YELLOW ;;
        *) icon="○"; col=$C_DIM ;;
      esac
      if (( shown < 8 )); then
        ui_kv "$name" "$col$icon$C_RESET $status" 18
        shown=$(( shown + 1 ))
      fi
    done <<<"$rows"
    if (( total > shown )); then printf '    %sи ещё контейнеров: %d%s\n' "$C_DIM" "$(( total - shown ))" "$C_RESET"; fi
    ui_kv "Итого" "запущено $up из $total"
  fi
  if [[ -s $REMNA_COMPOSE ]]; then
    rs="$(remna_panel_state)"
    ui_kv "Remnanode" "$(badge "${rs%%|*}" "${rs#*|}")"
    unit="$(timeout -k 1 4 systemctl is-enabled "${APP_NAME}-watchdog.timer" 2>/dev/null)" || true
    case $unit in
      enabled|enabled-runtime) ui_kv "Watchdog" "автозапуск включён · перезапуск: $(wd_autorestart_on && echo включён || echo выключен)" ;;
      disabled|masked|masked-runtime) ui_kv "Watchdog" "${C_DIM}$unit${C_RESET}" ;;
      *) dash_unknown "Watchdog" "состояние автозапуска недоступно" ;;
    esac
  fi
}

dash_security_refresh() { # тяжёлые проверки — результат кэшируется на 2 минуты
  local out logtxt
  DASH_UPD_ALL=""; DASH_UPD_SEC=""; DASH_UPD_HELD=""; DASH_SSH_FAILED=""; DASH_SSH_TOP=""; DASH_BANNED=""; DASH_BANNED_TOTAL=""
  if cmd_exists apt-get && out="$(LC_ALL=C timeout -k 1 15 apt-get -s upgrade 2>/dev/null)" &&
     grep -Eq '^[0-9]+ upgraded, [0-9]+ newly installed, [0-9]+ to remove and [0-9]+ not upgraded\.$' <<<"$out"; then
    read -r DASH_UPD_ALL DASH_UPD_SEC < <(apt_security_stats <<<"$out")
    DASH_UPD_HELD="$(awk '/^[0-9]+ upgraded, [0-9]+ newly installed, [0-9]+ to remove and [0-9]+ not upgraded[.]$/ {print $10}' <<<"$out")"
    [[ $DASH_UPD_HELD =~ ^[0-9]+$ ]] || { DASH_UPD_ALL=""; DASH_UPD_SEC=""; DASH_UPD_HELD=""; }
  fi
  if logtxt="$(timeout -k 1 6 journalctl -u ssh -u sshd --since '24 hours ago' -o cat --no-pager -q 2>/dev/null)"; then
    if [[ -n $logtxt && $logtxt != "-- No entries --" ]]; then
      logtxt="$(grep -E 'Failed password|Invalid user|authentication failure' <<<"$logtxt")"
      if [[ -z $logtxt ]]; then
        DASH_SSH_FAILED=0
      else
        DASH_SSH_FAILED="$(wc -l <<<"$logtxt")"
        DASH_SSH_TOP="$(grep -oE '[0-9]{1,3}(\.[0-9]{1,3}){3}' <<<"$logtxt" | sort | uniq -c | sort -rn | awk 'NR <= 3 {printf "%s (%s)  ", $2, $1}')"
      fi
    fi
  fi
  if cmd_exists fail2ban-client && service_active fail2ban; then
    out="$(timeout -k 1 4 fail2ban-client status sshd 2>/dev/null)" || out=""
    DASH_BANNED="$(sed -n 's/.*Currently banned:[[:space:]]*//p' <<<"$out")"
    DASH_BANNED_TOTAL="$(sed -n 's/.*Total banned:[[:space:]]*//p' <<<"$out")"
    [[ $DASH_BANNED =~ ^[0-9]+$ ]] || DASH_BANNED=""
    [[ $DASH_BANNED_TOTAL =~ ^[0-9]+$ ]] || DASH_BANNED_TOTAL=""
  fi
  DASH_CACHE_TS="$(date +%s)"
}

dash_security() { # dash_security [force]
  local force=${1:-0} now who_n who_list lastaudit sessions
  now="$(date +%s)"
  ui_section "Безопасность"
  if (( force )) || (( now - DASH_CACHE_TS > 120 )); then
    if [[ -t 1 ]]; then printf '  %sсобираю данные…%s' "$C_DIM" "$C_RESET"; fi
    dash_security_refresh
    if [[ -t 1 ]]; then printf '\r\e[K'; fi
  fi

  if sessions="$(who 2>/dev/null)"; then
    who_n="$(awk 'NF {n++} END {print n+0}' <<<"$sessions")"
    who_list="$(awk 'NF {ip = $NF; gsub(/[()]/, "", ip); printf "%s%s  ", $1, (ip != $2 && ip != "" ? "@" ip : "")}' <<<"$sessions")"
    ui_kv "Сессии" "$who_n ${C_DIM}${who_list}${C_RESET}"
  else
    ui_kv "Сессии" "данные недоступны"
  fi
  lastaudit="$(audit_last_line)"
  if [[ -n $lastaudit ]]; then
    ui_kv "Аудит" "$(badge "${lastaudit%%|*}" "${lastaudit#*|}")  ${C_DIM}(клавиша a в главном меню)${C_RESET}"
  fi

  if [[ -n $DASH_SSH_FAILED ]]; then
    if (( DASH_SSH_FAILED == 0 )); then
      ui_line off "В доступном журнале SSH не найдено неудачных входов за 24 ч"
    elif (( DASH_SSH_FAILED < 50 )); then
      ui_line warn "Неудачных входов по SSH за 24 ч: $DASH_SSH_FAILED"
    else
      ui_line bad "Неудачных входов по SSH за 24 ч: $DASH_SSH_FAILED"
    fi
    if [[ -n $DASH_SSH_TOP ]]; then printf '      %sчаще всего: %s%s\n' "$C_DIM" "$DASH_SSH_TOP" "$C_RESET"; fi
  else
    ui_line unknown "Неудачные входы SSH: нет подтверждённых данных за 24 ч"
  fi
  if [[ -n $DASH_BANNED ]]; then
    ui_line off "Fail2ban: забанено сейчас $DASH_BANNED ${C_DIM}(всего ${DASH_BANNED_TOTAL:-?})${C_RESET}"
  elif cmd_exists fail2ban-client; then
    ui_line unknown "Fail2ban: состояние jail sshd не подтверждено"
  else
    ui_line off "Fail2ban не установлен"
  fi
  if [[ -n $DASH_UPD_ALL ]]; then
    if (( DASH_UPD_SEC > 0 )); then
      ui_line warn "По локальным индексам: security $DASH_UPD_SEC ${C_DIM}(всего пакетов: $DASH_UPD_ALL)${C_RESET}"
    elif (( DASH_UPD_ALL > 0 )); then
      ui_line off "Обновлений по локальным индексам: $DASH_UPD_ALL (security — 0)"
    else
      ui_line off "APT upgrade: по локальным индексам не выбрано пакетов"
    fi
    if (( DASH_UPD_HELD > 0 )); then ui_line warn "APT upgrade: не обновлено пакетов — $DASH_UPD_HELD"; fi
  else
    ui_line unknown "Обновления: данные недоступны"
  fi
  hint "Проверка журналов и APT: $(date -d "@$DASH_CACHE_TS" "+%H:%M:%S" 2>/dev/null || echo неизвестно); индексы APT не обновлялись."
  local reboot_rc=0
  reboot_state /var/run/reboot-required "$OS_ID" || reboot_rc=$?
  case $reboot_rc in
    0) ui_line warn "Нужна перезагрузка (обновилось ядро или библиотеки)" ;;
    2) if [[ $OS_ID == debian ]]; then ui_line off "Перезагрузка: маркер отсутствует, необходимость не подтверждена"; fi ;;
  esac
}

dash_render() { # dash_render [force] — выводит весь экран один раз
  local force=${1:-0}
  header "Панель состояния"
  dash_system
  dash_network
  dash_services
  dash_docker
  dash_security "$force"
  echo
  hint "Обновлено $(date '+%d.%m.%Y %H:%M:%S')"
}

mod_dashboard() {
  local auto=0 force=1 key rest rc
  if [[ ! -t 0 || ! -t 1 ]]; then dash_render 1; return 0; fi
  while true; do
    dash_render "$force"
    force=0
    echo
    ui_wrap "  " "${C_ACCENT}[r]$C_RESET обновить · ${C_ACCENT}[a]$C_RESET авто 5 с: $( ((auto)) && echo "вкл" || echo "выкл") · ${C_ACCENT}[q]$C_RESET назад" "  "
    key=""
    if (( auto )); then
      IFS= read -rsn1 -t 5 key
      rc=$?
      if (( rc > 128 )); then continue; fi
    else
      IFS= read -rsn1 key || return 0
    fi
    case $key in
      r|R|к|К) force=1 ;;
      a|A|ф|Ф) auto=$(( ! auto )) ;;
      q|Q|0|й|Й) return 0 ;;
      $'\e')
        rest=""
        IFS= read -rsn2 -t 0.05 rest || true
        while IFS= read -rsn1 -t 0.005 _; do :; done
        if [[ -z $rest ]]; then return 0; fi
        ;;
    esac
  done
}

# ══════════════════════════ Service Manager (службы systemd) ══════════════════════════
# Универсальный модуль для systemd: список с фильтрами и поиском, выбор службы из списка
# (без ввода названия), карточка службы, действия, журнал. Критичные службы защищены.

declare -a SVC_NAMES=() SVC_ACTIVE=() SVC_SUB=() SVC_ENABLED=() SVC_DESC=() SVC_VIEW=()
SVC_PICKED=""
SVC_FILTERS=(all running failed inactive enabled)

svc_filter_title() {
  case $1 in
    all)      echo "все" ;;
    running)  echo "работают" ;;
    failed)   echo "упавшие" ;;
    inactive) echo "не работают" ;;
    enabled)  echo "в автозапуске" ;;
  esac
}

svc_load() { # читает все службы: файлы юнитов + текущее состояние
  SVC_NAMES=(); SVC_ACTIVE=(); SVC_SUB=(); SVC_ENABLED=(); SVC_DESC=()
  local -A en=() act=() sub=() desc=()
  local u st load a s d
  while read -r u st _; do
    if [[ $u == *.service && $u != *@.service && $st != alias ]]; then en[$u]=$st; fi
  done < <(systemctl list-unit-files --type=service --no-legend --plain --no-pager 2>/dev/null)
  while read -r u load a s d; do
    [[ $u == *.service ]] || continue
    [[ $load == not-found ]] && continue
    act[$u]=$a; sub[$u]=$s; desc[$u]=$d
    [[ -n ${en[$u]:-} ]] || en[$u]=static   # экземпляры шаблонов и временные службы
  done < <(systemctl list-units --type=service --all --no-legend --plain --no-pager 2>/dev/null)
  for u in "${!en[@]}"; do
    SVC_NAMES+=("$u")
    SVC_ACTIVE+=("${act[$u]:-inactive}")
    SVC_SUB+=("${sub[$u]:-dead}")
    SVC_ENABLED+=("${en[$u]}")
    SVC_DESC+=("${desc[$u]:-}")
  done
}

svc_build_view() { # svc_build_view ФИЛЬТР [ПОИСК] → SVC_VIEW (индексы; упавшие и работающие — выше)
  SVC_VIEW=()
  local i f=$1 q=${2:-} k hay lines=""
  q=${q,,}
  for i in "${!SVC_NAMES[@]}"; do
    case $f in
      running)  [[ ${SVC_SUB[$i]} == running ]] || continue ;;
      failed)   [[ ${SVC_ACTIVE[$i]} == failed ]] || continue ;;
      inactive) [[ ${SVC_ACTIVE[$i]} != active ]] || continue ;;
      enabled)  [[ ${SVC_ENABLED[$i]} == enabled* ]] || continue ;;
    esac
    if [[ -n $q ]]; then
      hay="${SVC_NAMES[$i],,} ${SVC_DESC[$i],,}"
      [[ $hay == *"$q"* ]] || continue
    fi
    if [[ ${SVC_ACTIVE[$i]} == failed ]]; then k=0; elif [[ ${SVC_SUB[$i]} == running ]]; then k=1; else k=2; fi
    lines+="$k|${SVC_NAMES[$i]}|$i"$'\n'
  done
  if [[ -n $lines ]]; then
    mapfile -t SVC_VIEW < <(printf '%s' "$lines" | LC_ALL=C sort -t'|' -k1,1n -k2,2 | cut -d'|' -f3)
  fi
}

svc_critical_reason() { # печатает причину, если служба критична (пусто — обычная)
  case $1 in
    ssh.service|sshd.service|ssh.socket|sshd.socket)
      echo "SSH: остановка отрежет доступ к серверу" ;;
    networking.service|systemd-networkd.service|NetworkManager.service|systemd-resolved.service|netplan-*.service)
      echo "сеть: остановка может отрезать сервер" ;;
    docker.service|docker.socket|containerd.service)
      echo "Docker: остановятся все контейнеры, включая Remnanode" ;;
    ufw.service)
      echo "файрвол: остановка откроет порты наружу" ;;
    dbus.service|systemd-logind.service|systemd-journald.service|systemd-udevd.service)
      echo "системная служба: сбой может сделать сервер нестабильным" ;;
  esac
}

svc_row() { # svc_row НОМЕР ИНДЕКС — строка списка
  local n=$1 i=$2 name=${SVC_NAMES[$2]%.service} a=${SVC_ACTIVE[$2]} s=${SVC_SUB[$2]} e=${SVC_ENABLED[$2]}
  local col ic etxt ecol nm sb ev dw
  case $a in
    failed)                            col=$C_RED;    ic="●" ;;
    active) if [[ $s == running ]]; then col=$C_GREEN; ic="●"; else col=$C_GREEN; ic="○"; fi ;;
    activating|deactivating|reloading) col=$C_YELLOW; ic="●" ;;
    *)                                 col=$C_DIM;    ic="○" ;;
  esac
  case $e in
    enabled|enabled-runtime) etxt="вкл";    ecol=$C_GREEN ;;
    disabled)                etxt="выкл";   ecol=$C_DIM ;;
    masked*)                 etxt="masked"; ecol=$C_RED ;;
    *)                       etxt=$e;       ecol=$C_DIM ;;
  esac
  nm="$(ui_pad "$(ui_trunc "$name" 26)" 26)"
  sb="$(ui_pad "$(ui_trunc "$s" 9)" 9)"
  if (( UI_COMPACT || ${#name}>26 || ${#s}>9 || ${#etxt}>6 )); then
    ui_numbered "$n" "$col$ic$C_RESET $name"
    ui_wrap "    " "$s · автозапуск: $etxt" "    "
  else
    ev="$(ui_pad "$etxt" 6)"
    dw=$(( UI_W - 51 ))
    ui_table_line "$(printf '%s%d%s %s%s%s %s %s%s%s %s%s%s %s%s%s' "${C_BOLD}${C_ACCENT}" "$n" "$C_RESET" "$col" "$ic" "$C_RESET" "$nm" \
      "$col" "$sb" "$C_RESET" "$ecol" "$ev" "$C_RESET" "$C_DIM" "$( ((dw > 8)) && ui_trunc "${SVC_DESC[$i]}" "$dw" )" "$C_RESET")"
  fi
}

svc_pick() { # svc_pick [фильтр] ["заголовок"] → $SVC_PICKED; код 1 — отмена
  local filter=${1:-all} title=${2:-Выбор службы} query="" page=0 per=9
  local total pages i idx n key rest hintline fi_idx
  SVC_PICKED=""
  if [[ ! -t 0 ]]; then err "Выбор службы требует интерактивного терминала."; return 1; fi
  svc_load
  if (( ${#SVC_NAMES[@]} == 0 )); then err "Не удалось получить список служб (systemd недоступен?)."; return 1; fi
  while true; do
    svc_build_view "$filter" "$query"
    total=${#SVC_VIEW[@]}
    pages=$(( (total + per - 1) / per ))
    if (( pages < 1 )); then pages=1; fi
    if (( page >= pages )); then page=$(( pages - 1 )); fi
    header "$title"
    ui_kv "Фильтр" "$(svc_filter_title "$filter")" 10
    if [[ -n $query ]]; then ui_kv "Поиск" "$query" 10; fi
    ui_kv "Службы" "$total · стр. $((page+1))/$pages" 10
    echo
    if (( total == 0 )); then
      hint "Ничего не найдено — смени фильтр (f) или поиск (/)"
    else
      for (( i = 0; i < per; i++ )); do
        idx=$(( page * per + i ))
        if (( idx >= total )); then break; fi
        svc_row "$(( i + 1 ))" "${SVC_VIEW[$idx]}"
      done
    fi
    if (( UI_COMPACT )); then hintline="1–9 выбор · n/p стр. · f фильтр · / поиск · q выход"
    else hintline="1–9 выбрать · n/→ дальше · p/← назад · f фильтр · / поиск · q отмена"; fi
    echo
    hint "$hintline"
    printf '  %s❯%s ' "$C_ACCENT" "$C_RESET"
    IFS= read -rsn1 key || { echo; return 1; }
    case $key in
      [1-9])
        n=$key
        idx=$(( page * per + n - 1 ))
        if (( idx < total )); then
          SVC_PICKED="${SVC_NAMES[${SVC_VIEW[$idx]}]}"
          ui_swallow_enter
          echo
          return 0
        fi
        ;;
      n|N|т|Т|">") page=$(( (page + 1) % pages )) ;;
      p|P|з|З|"<") page=$(( (page + pages - 1) % pages )) ;;
      f|F|а|А)
        for fi_idx in "${!SVC_FILTERS[@]}"; do
          if [[ ${SVC_FILTERS[$fi_idx]} == "$filter" ]]; then break; fi
        done
        filter=${SVC_FILTERS[$(( (fi_idx + 1) % ${#SVC_FILTERS[@]} ))]}
        page=0
        ;;
      "/"|s|S|ы|Ы)
        echo
        ask "Поиск по названию и описанию (Enter — сбросить)" ""
        query=$ASK_RESULT
        page=0
        ;;
      q|Q|0|й|Й) echo; return 1 ;;
      $'\e')
        rest=""
        IFS= read -rsn2 -t 0.05 rest || true
        while IFS= read -rsn1 -t 0.005 _; do :; done
        case $rest in
          "[C") page=$(( (page + 1) % pages )) ;;
          "[D") page=$(( (page + pages - 1) % pages )) ;;
          "")   echo; return 1 ;;
        esac
        ;;
    esac
  done
}

svc_show_log_tail() { # svc_show_log_tail ЮНИТ [N]
  if cmd_exists journalctl; then
    journalctl -u "$1" -n "${2:-15}" --no-pager -o short 2>/dev/null | sed 's/^/    /'
  fi
}

svc_state_line() { printf '%s / автозапуск: %s' "$(systemctl is-active "$1" 2>/dev/null)" "$(systemctl is-enabled "$1" 2>/dev/null)"; }

svc_run() { # svc_run ДЕЙСТВИЕ ЮНИТ — действие с защитой критичных служб и проверкой результата
  local action=$1 unit=$2 reason out rc st
  reason="$(svc_critical_reason "$unit")"
  case $action in
    stop|disable|mask)
      if [[ -n $reason ]]; then
        warn "$unit — $reason."
        confirm_word "Выполнить «$action» для $unit?" "да" || { info "Отменено."; return 1; }
      elif ! confirm "Выполнить «$action» для $unit?" Y; then
        info "Отменено."; return 1
      fi
      ;;
    restart)
      if [[ -n $reason ]]; then
        warn "$unit — $reason."
        confirm "Перезапустить $unit?" N || { info "Отменено."; return 1; }
      fi
      ;;
  esac
  step "systemctl $action $unit"
  out="$(systemctl "$action" "$unit" 2>&1)"
  rc=$?
  if (( rc != 0 )); then
    err "systemctl $action не удалось: ${out:-нет сообщения}"
    hint "Последние записи журнала:"
    svc_show_log_tail "$unit" 10
    return 1
  fi
  ok "Выполнено: $action $unit"
  case $action in
    start|restart)
      sleep 1
      st="$(systemctl is-active "$unit" 2>/dev/null)"
      if [[ $st == active ]]; then
        ok "Служба работает (active)."
      else
        warn "Состояние после $action: ${st:-?}"
        hint "Последние записи журнала:"
        svc_show_log_tail "$unit" 15
        return 1
      fi
      ;;
  esac
  info "Сейчас: $(svc_state_line "$unit")"
  log INFO "systemctl $action $unit"
}

svc_autostart() { # svc_autostart ЮНИТ — переключает автозапуск
  local unit=$1 st
  st="$(systemctl is-enabled "$unit" 2>/dev/null)"
  info "Автозапуск сейчас: ${st:-?}"
  case $st in
    enabled|enabled-runtime)
      if svc_run disable "$unit" && [[ "$(systemctl is-active "$unit" 2>/dev/null)" == active ]]; then
        confirm "Остановить службу сейчас?" N && svc_run stop "$unit"
      fi
      ;;
    masked*)
      warn "Служба замаскирована — сначала размаскируй её (карточка службы → m)."
      ;;
    *)
      if svc_run enable "$unit" && [[ "$(systemctl is-active "$unit" 2>/dev/null)" != active ]]; then
        confirm "Запустить службу сейчас?" Y && svc_run start "$unit"
      fi
      ;;
  esac
}

svc_logs_menu() { # svc_logs_menu ЮНИТ
  local unit=$1
  if ! cmd_exists journalctl; then err "journalctl недоступен."; pause; return 1; fi
  while true; do
    header "Журнал: $unit"
    menu_item 1 "Последние 100 записей"
    menu_item 2 "Только ошибки (priority err и выше)"
    menu_item 3 "С момента загрузки системы"
    menu_item 4 "В реальном времени (Ctrl+C — выход)"
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      1) journalctl -u "$unit" -n 100 --no-pager 2>&1 | show_paged; pause ;;
      2) journalctl -u "$unit" -p err -n 100 --no-pager 2>&1 | show_paged; pause ;;
      3) journalctl -u "$unit" -b --no-pager 2>&1 | show_paged; pause ;;
      4) run_interruptible journalctl -u "$unit" -n 50 -f; pause ;;
      0) return 0 ;;
      *) warn "Нет такого пункта."; sleep 1 ;;
    esac
  done
}

svc_card_render() { # svc_card_render ЮНИТ — карточка службы
  local unit=$1 k v lvl txt reason mem
  local -A p=()
  header "$unit"
  while IFS='=' read -r k v; do p[$k]=$v; done < <(systemctl show "$unit" -p Description -p LoadState -p ActiveState \
    -p SubState -p UnitFileState -p MainPID -p MemoryCurrent -p ActiveEnterTimestamp -p NRestarts -p FragmentPath \
    -p Restart --no-pager 2>/dev/null)
  ui_kv "Описание" "${p[Description]:-—}" 11
  case ${p[ActiveState]:-} in
    active)
      if [[ ${p[SubState]:-} == running ]]; then lvl=ok; txt="работает (running)"; else lvl=ok; txt="выполнена (${p[SubState]:-active})"; fi ;;
    failed)  lvl=bad;  txt="упала (failed)" ;;
    activating|deactivating|reloading) lvl=warn; txt="${p[ActiveState]} (${p[SubState]:-})" ;;
    *)       lvl=off;  txt="остановлена (${p[SubState]:-inactive})" ;;
  esac
  ui_kv "Состояние" "$(badge "$lvl" "$txt")" 11
  case ${p[UnitFileState]:-} in
    enabled|enabled-runtime) ui_kv "Автозапуск" "${C_GREEN}включён${C_RESET}" 11 ;;
    masked*)                 ui_kv "Автозапуск" "${C_RED}masked (запуск запрещён)${C_RESET}" 11 ;;
    *)                       ui_kv "Автозапуск" "${p[UnitFileState]:-?}" 11 ;;
  esac
  if [[ -n ${p[MainPID]:-} && ${p[MainPID]} != 0 ]]; then ui_kv "PID" "${p[MainPID]}" 11; fi
  mem=${p[MemoryCurrent]:-}
  if [[ $mem =~ ^[0-9]+$ ]] && (( ${#mem} < 15 )); then ui_kv "Память" "$(ui_human_kb $(( mem / 1024 )))" 11; fi
  if [[ -n ${p[ActiveEnterTimestamp]:-} ]]; then ui_kv "С момента" "${p[ActiveEnterTimestamp]}" 11; fi
  if [[ -n ${p[NRestarts]:-} && ${p[NRestarts]} != 0 ]]; then ui_kv "Рестартов" "${C_YELLOW}${p[NRestarts]}${C_RESET}" 11; fi
  if [[ -n ${p[Restart]:-} ]]; then ui_kv "Перезапуск" "${p[Restart]}" 11; fi
  if [[ -n ${p[FragmentPath]:-} ]]; then ui_kv "Юнит" "$(ui_trunc "${p[FragmentPath]}" $(( UI_W - 15 )))" 11; fi
  reason="$(svc_critical_reason "$unit")"
  if [[ -n $reason ]]; then echo; ui_line warn "Критичная служба — $reason"; fi
  if cmd_exists journalctl; then
    ui_section "Последние записи журнала"
    timeout 3 journalctl -u "$unit" -n 5 --no-pager -o short 2>/dev/null | while IFS= read -r v; do
      printf '  %s%s%s\n' "$C_DIM" "$(ui_trunc "$v" $(( UI_W - 4 )))" "$C_RESET"
    done
  fi
  echo
}

svc_card() { # svc_card ЮНИТ — карточка со всеми действиями
  local unit=$1 uf
  while true; do
    svc_card_render "$unit"
    uf="$(systemctl show "$unit" -p UnitFileState --value 2>/dev/null)"
    menu_item s "Запустить"
    menu_item x "Остановить"
    menu_item r "Перезапустить"
    menu_item e "Автозапуск: включить / отключить"
    menu_item l "Журнал"
    menu_item i "Полный вывод systemctl status"
    if [[ $uf == masked* ]]; then menu_item m "Размаскировать (unmask)"; else menu_item m "Замаскировать (mask — запретить запуск)"; fi
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      s|S|ы|Ы) svc_run start "$unit"; pause ;;
      x|X|ч|Ч) svc_run stop "$unit"; pause ;;
      r|R|к|К) svc_run restart "$unit"; pause ;;
      e|E|у|У) svc_autostart "$unit"; pause ;;
      l|L|д|Д) svc_logs_menu "$unit" ;;
      i|I|ш|Ш) systemctl status "$unit" --no-pager -l 2>&1 | show_paged; pause ;;
      m|M|ь|Ь) if [[ $uf == masked* ]]; then svc_run unmask "$unit"; else svc_run mask "$unit"; fi; pause ;;
      0) return 0 ;;
      *) warn "Нет такого пункта."; sleep 1 ;;
    esac
  done
}

svc_browse() { # svc_browse ФИЛЬТР "Заголовок" — выбор службы и её карточка
  if svc_pick "$1" "$2"; then svc_card "$SVC_PICKED"; fi
}

svc_pick_action() { # svc_pick_action ФИЛЬТР "Заголовок" start|stop|restart|autostart|logs
  if ! svc_pick "$1" "$2"; then return 0; fi
  local unit=$SVC_PICKED
  case $3 in
    logs) svc_logs_menu "$unit"; return 0 ;;
  esac
  header "$2: $unit"
  case $3 in
    autostart) svc_autostart "$unit" ;;
    *)         svc_run "$3" "$unit" ;;
  esac
  pause
}

mod_svc_reset_failed() {
  header "Сбросить статус упавших служб"
  hint "Убирает пометку «failed» у служб (сами службы не запускаются)."
  confirm "Выполнить systemctl reset-failed?" Y || { info "Отменено."; pause; return 0; }
  if systemctl reset-failed; then ok "Статус упавших служб сброшен."; else err "Не удалось выполнить reset-failed."; fi
  pause
}

mod_svc_daemon_reload() {
  header "systemctl daemon-reload"
  hint "Перечитывает файлы юнитов — нужно после ручного редактирования unit-файлов."
  confirm "Выполнить daemon-reload?" Y || { info "Отменено."; pause; return 0; }
  if systemctl daemon-reload; then ok "daemon-reload выполнен."; else err "Не удалось выполнить daemon-reload."; fi
  pause
}

menu_services() {
  if ! cmd_exists systemctl || [[ ! -d /run/systemd/system ]]; then
    header "Управление службами"
    err "systemd недоступен на этой системе."
    pause
    return 1
  fi
  local nrun nfail
  while true; do
    header "Управление службами"
    nrun="$(systemctl list-units --type=service --state=running --no-legend --plain --no-pager 2>/dev/null | wc -l)"
    nfail="$(systemctl --failed --no-legend --plain --no-pager 2>/dev/null | wc -l)"
    ui_line ok "Работает служб: $nrun"
    if (( nfail > 0 )); then ui_line bad "Упавших служб: $nfail (пункт 3)"; else ui_line off "Упавших служб нет"; fi
    echo
    menu_item 1 "Все службы"
    menu_item 2 "Работающие"
    menu_item 3 "Упавшие"
    menu_item 4 "Запустить службу"
    menu_item 5 "Остановить службу"
    menu_item 6 "Перезапустить службу"
    menu_item 7 "Автозапуск: включить / отключить"
    menu_item 8 "Журнал службы"
    menu_item 9 "Подробности службы (карточка)"
    menu_item f "Сбросить статус упавших (reset-failed)"
    menu_item r "systemctl daemon-reload"
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      1) svc_browse all "Все службы" ;;
      2) svc_browse running "Работающие службы" ;;
      3) svc_browse failed "Упавшие службы" ;;
      4) svc_pick_action inactive "Запустить службу" start ;;
      5) svc_pick_action running "Остановить службу" stop ;;
      6) svc_pick_action running "Перезапустить службу" restart ;;
      7) svc_pick_action all "Автозапуск службы" autostart ;;
      8) svc_pick_action all "Журнал службы" logs ;;
      9) svc_browse all "Подробности службы" ;;
      f|F|а|А) mod_svc_reset_failed ;;
      r|R|к|К) mod_svc_daemon_reload ;;
      0) return 0 ;;
      *) warn "Нет такого пункта."; sleep 1 ;;
    esac
  done
}

# ══════════════════════════ Security Audit ══════════════════════════
# Проверка настроек безопасности с прозрачной оценкой: у каждой находки есть важность и штраф.
# Quick Scan — основные проверки за пару секунд, Full Scan — всё, включая права доступа и Docker.
# Это проверка конфигурации, а не поиск взлома: оценка — ориентир, а не сертификат.

AUDIT_PASSWD="${VPSMENU_AUDIT_PASSWD:-/etc/passwd}"
AUDIT_SHADOW="${VPSMENU_AUDIT_SHADOW:-/etc/shadow}"
AUDIT_SUDOERS="${VPSMENU_AUDIT_SUDOERS:-/etc/sudoers}"
AUDIT_SUDOERS_D="${VPSMENU_AUDIT_SUDOERS_D:-/etc/sudoers.d}"
AUDIT_SSHD_CONFIG="${VPSMENU_AUDIT_SSHD_CONFIG:-$SSHD_CONFIG}"
AUDIT_ETC="${VPSMENU_AUDIT_ETC:-/etc}"
AUDIT_REBOOT_FLAG="${VPSMENU_AUDIT_REBOOT_FLAG:-/var/run/reboot-required}"
AUDIT_APT_AUTO="${VPSMENU_AUDIT_APT_AUTO:-/etc/apt/apt.conf.d/20auto-upgrades}"
AUDIT_APT_STAMP="${VPSMENU_AUDIT_APT_STAMP:-/var/lib/apt/periodic/update-success-stamp}"
AUDIT_LAST_FILE="${STATE_DIR}/audit-last"

declare -A AUD_W=([critical]=20 [high]=10 [medium]=5 [low]=2)
declare -A AUD_CAP=([ports]=15 [dports]=15)   # лимиты штрафа: открытые порты хоста и порты Docker
declare -A AUD_CATNAME=([ssh]="SSH" [firewall]="Файрвол и защита" [users]="Пользователи" [ports]="Открытые порты"
  [docker]="Docker" [system]="Система" [files]="Файлы и права")
declare -A AUD_N=()
declare -a AUD_ID=() AUD_STATUS=() AUD_SEV=() AUD_CAT=() AUD_TITLE=() AUD_HINT=() AUD_FIX=() AUD_PEN=() AUD_ACC=()
AUD_SCORE=100
AUD_MODE=quick

# ── Накопление результатов ──────────────────────────────────────────────────
audit_reset() {
  AUD_ID=(); AUD_STATUS=(); AUD_SEV=(); AUD_CAT=(); AUD_TITLE=(); AUD_HINT=(); AUD_FIX=(); AUD_PEN=(); AUD_ACC=()
  AUD_SCORE=100
  AUD_N=([critical]=0 [high]=0 [medium]=0 [low]=0 [accepted]=0 [ok]=0 [info]=0 [skip]=0)
}

audit_add() { # audit_add ID СТАТУС ВАЖНОСТЬ КАТЕГОРИЯ ЗАГОЛОВОК [ПОДСКАЗКА] [ИСПРАВЛЕНИЕ]
  AUD_ID+=("$1"); AUD_STATUS+=("$2"); AUD_SEV+=("$3"); AUD_CAT+=("$4"); AUD_TITLE+=("$5")
  AUD_HINT+=("${6:-}"); AUD_FIX+=("${7:-}"); AUD_PEN+=(0); AUD_ACC+=(0)
}

audit_ok()    { audit_add "$1" ok "" "$2" "$3"; }

audit_info()  { audit_add "$1" info "" "$2" "$3" "${4:-}"; }

audit_skip()  { audit_add "$1" skip "" "$2" "$3"; }

audit_issue() { # audit_issue ID КАТЕГОРИЯ ВАЖНОСТЬ ЗАГОЛОВОК ПОДСКАЗКА [ИСПРАВЛЕНИЕ: fn:ИМЯ | chmod:РЕЖИМ:ПУТЬ | none]
  audit_add "$1" issue "$3" "$2" "$4" "${5:-}" "${6:-}"
}

audit_is_accepted() { [[ ",$(conf_get AUDIT_ACCEPTED)," == *",$1,"* ]]; }

audit_port_expected() { # audit_port_expected ПОРТ ПРОТОКОЛ
  local e list
  list="$(conf_get AUDIT_EXPECTED_PORTS)"
  for e in ${list//,/ }; do
    if [[ $e == "$1" || $e == "$1/$2" ]]; then return 0; fi
  done
  return 1
}

audit_score() { # считает штрафы, принятые риски и итоговую оценку
  local i id pen cat cur room total=0
  local -A catsum=()
  AUD_N=([critical]=0 [high]=0 [medium]=0 [low]=0 [accepted]=0 [ok]=0 [info]=0 [skip]=0)
  for i in "${!AUD_ID[@]}"; do
    AUD_PEN[i]=0; AUD_ACC[i]=0
    case ${AUD_STATUS[$i]} in
      ok)   AUD_N[ok]=$(( AUD_N[ok] + 1 )) ;;
      info) AUD_N[info]=$(( AUD_N[info] + 1 )) ;;
      skip) AUD_N[skip]=$(( AUD_N[skip] + 1 )) ;;
      issue)
        id=${AUD_ID[$i]}
        if audit_is_accepted "$id"; then
          AUD_ACC[i]=1; AUD_N[accepted]=$(( AUD_N[accepted] + 1 )); continue
        fi
        pen=${AUD_W[${AUD_SEV[$i]}]}
        case $id in port:*) cat=ports ;; dport:*) cat=dports ;; *) cat="" ;; esac
        if [[ -n $cat && -n ${AUD_CAP[$cat]:-} ]]; then
          cur=${catsum[$cat]:-0}
          room=$(( AUD_CAP[$cat] - cur ))
          if (( room < 0 )); then room=0; fi
          if (( pen > room )); then pen=$room; fi
          catsum[$cat]=$(( cur + pen ))
        fi
        AUD_PEN[i]=$pen
        total=$(( total + pen ))
        AUD_N[${AUD_SEV[$i]}]=$(( AUD_N[${AUD_SEV[$i]}] + 1 ))
        ;;
    esac
  done
  AUD_SCORE=$(( 100 - total ))
  if (( AUD_SCORE < 0 )); then AUD_SCORE=0; fi
}

audit_grade() { # печатает «уровень|слово»
  if (( AUD_SCORE >= 90 )); then echo "ok|отлично"
  elif (( AUD_SCORE >= 75 )); then echo "ok|хорошо"
  elif (( AUD_SCORE >= 50 )); then echo "warn|требует внимания"
  else echo "bad|опасно"; fi
}

# ── Источники данных (их можно подменить в тестах) ──────────────────────────
audit_apt_security_count() { # число пакетов безопасности, ждущих обновления (пусто — apt недоступен)
  cmd_exists apt-get || return 0
  local out all security
  out="$(LC_ALL=C timeout -k 1 15 apt-get -s upgrade 2>/dev/null)" || return 1
  read -r all security < <(apt_security_stats <<<"$out")
  [[ $all =~ ^[0-9]+$ ]] || return 1
  printf '%s\n' "$security"
}

audit_listen_list() { # «протокол порт процесс» для публичных слушающих портов (без loopback и частных адресов)
  ss -H -tulnp 2>/dev/null | awk '
    {
      proto = $1; loc = $5; proc = ""
      for (i = 7; i <= NF; i++) proc = proc $i
      n = split(loc, a, ":"); port = a[n]
      addr = substr(loc, 1, length(loc) - length(port) - 1)
      gsub(/[\[\]]/, "", addr); sub(/%.*/, "", addr)
      if (addr ~ /^127\./ || addr == "::1" || addr ~ /^fe80/ || addr ~ /^10\./ || addr ~ /^192\.168\./ || addr ~ /^172\.(1[6-9]|2[0-9]|3[01])\./) next
      name = "?"
      if (match(proc, /\(\("[^"]+"/)) name = substr(proc, RSTART + 3, RLENGTH - 4)
      print proto, port, name
    }' | sort -u
}

audit_docker_published() { # «контейнер порт/протокол» для портов, опубликованных на все интерфейсы
  if ! cmd_exists docker || ! service_active docker; then return 0; fi
  timeout 8 docker ps --format '{{.Names}}|{{.Ports}}' 2>/dev/null | awk -F'|' '
    {
      n = split($2, e, ", ")
      for (i = 1; i <= n; i++) {
        p = index(e[i], "->"); if (p == 0) continue
        host = substr(e[i], 1, p - 1); rest = substr(e[i], p + 2)
        m = split(host, h, ":"); port = h[m]
        addr = substr(host, 1, length(host) - length(port) - 1)
        gsub(/[\[\]]/, "", addr)
        if (addr != "0.0.0.0" && addr != "::" && addr != "") continue
        split(rest, r, "/")
        print $1, port "/" r[2]
      }
    }' | sort -u
}

audit_docker_inspect() { # «имя|privileged|монтирования|сеть» по запущенным контейнерам
  if ! cmd_exists docker || ! service_active docker; then return 0; fi
  local ids
  ids="$(timeout 8 docker ps -q 2>/dev/null)" || return 1
  [[ -n $ids ]] || return 0
  # shellcheck disable=SC2086
  timeout 10 docker inspect --format '{{.Name}}|{{.HostConfig.Privileged}}|{{range .Mounts}}{{.Source}},{{end}}|{{.HostConfig.NetworkMode}}' $ids 2>/dev/null
}

audit_ufw_allows() { # audit_ufw_allows ПОРТ ПРОТОКОЛ — есть ли в UFW правило «разрешить всем» для порта
  local rules
  if [[ ${3+x} ]]; then rules=$3; else rules="$(ufw_c status 2>/dev/null)" || return 1; fi
  sed 's/ (v6)//g' <<<"$rules" | awk -v port="$1" -v proto="$2" '
    {
      spec = $1
      if (spec == "Anywhere") next
      if ($2 !~ /^(ALLOW|LIMIT)/) next
      if ($NF != "Anywhere") next
      p = spec; pr = ""
      if (index(spec, "/")) { split(spec, s, "/"); p = s[1]; pr = s[2] }
      if (pr != "" && pr != proto) next
      if (index(p, ":")) { split(p, r, ":"); if (port + 0 >= r[1] + 0 && port + 0 <= r[2] + 0) found = 1 }
      else if (p + 0 == port + 0) found = 1
    }
    END { exit found ? 0 : 1 }'
}

audit_mode() { stat -c '%a' "$1" 2>/dev/null; }

audit_mode_bit() { # audit_mode_bit РЕЖИМ group|other БИТ(1,2,4) — установлен ли бит у группы/остальных
  local m=$1 who=$2 bit=$3 d
  [[ $m =~ ^[0-7]{3,4}$ ]] || return 1
  if [[ $who == group ]]; then d=${m: -2:1}; else d=${m: -1}; fi
  (( (10#$d & bit) != 0 ))
}

# ── Проверки ────────────────────────────────────────────────────────────────
audit_check_ssh() {
  local v
  if ! cmd_exists sshd; then audit_skip ssh_root ssh "SSH-сервер не установлен"; return 0; fi
  v="$(sshd_effective permitrootlogin)"
  case $v in
    no) audit_ok ssh_root ssh "SSH: вход под root запрещён" ;;
    prohibit-password|without-password)
      audit_issue ssh_root ssh low "SSH: root может входить по ключу" "Запрети вход root совсем: SSH → «Запретить вход под root»" fn:mod_ssh_disable_root ;;
    yes)
      audit_issue ssh_root ssh high "SSH: вход под root разрешён" "Создай пользователя с sudo и запрети root: SSH → «Запретить вход под root»" fn:mod_ssh_disable_root ;;
    *) audit_skip ssh_root ssh "SSH: не удалось прочитать PermitRootLogin" ;;
  esac
  v="$(sshd_effective passwordauthentication)"
  case $v in
    no)  audit_ok ssh_password ssh "SSH: вход по паролю отключён" ;;
    yes) audit_issue ssh_password ssh high "SSH: вход по паролю включён" "Перейди на ключи: SSH → «Добавить ключ», затем «Вход только по ключам»" fn:mod_ssh_keys_only ;;
    *)   audit_skip ssh_password ssh "SSH: не удалось прочитать PasswordAuthentication" ;;
  esac
}

audit_check_ssh_extra() {
  local v ports
  cmd_exists sshd || return 0
  v="$(sshd_effective permitemptypasswords)"
  if [[ $v == yes ]]; then
    audit_issue ssh_empty_pw ssh critical "SSH: разрешены пустые пароли" "Добавь PermitEmptyPasswords no в /etc/ssh/sshd_config.d/" none
  elif [[ -n $v ]]; then
    audit_ok ssh_empty_pw ssh "SSH: пустые пароли запрещены"
  fi
  v="$(sshd_effective maxauthtries)"
  if [[ $v =~ ^[0-9]+$ ]] && (( v > 4 )); then
    audit_issue ssh_maxauth ssh low "SSH: MaxAuthTries = $v (рекомендуется 3–4)" "Добавь MaxAuthTries 3 в /etc/ssh/sshd_config.d/" none
  elif [[ -n $v ]]; then
    audit_ok ssh_maxauth ssh "SSH: MaxAuthTries = $v"
  fi
  v="$(sshd_effective x11forwarding)"
  if [[ $v == yes ]]; then
    audit_issue ssh_x11 ssh low "SSH: включён X11Forwarding" "На сервере без графики он не нужен: X11Forwarding no" none
  elif [[ -n $v ]]; then
    audit_ok ssh_x11 ssh "SSH: X11Forwarding выключен"
  fi
  ports="$(detect_ssh_ports)"
  if [[ $ports == 22 ]]; then
    audit_info ssh_port22 ssh "SSH на стандартном порту 22 (больше автоматических сканирований)" "Смена порта: SSH → «Добавить новый порт»"
  fi
}

audit_check_firewall() {
  local pol rules
  if cmd_exists ufw && ufw_is_active; then
    pol="$(ufw_c status verbose 2>/dev/null | awk -F': ' '/^Default:/ {print $2}')"
    if [[ $pol == *"deny (incoming)"* || $pol == *"reject (incoming)"* ]]; then
      audit_ok firewall firewall "Файрвол UFW включён, входящие закрыты по умолчанию"
    else
      audit_issue firewall firewall high "UFW включён, но входящие не закрыты по умолчанию" "Политика: ${pol:-неизвестна}. Выполни: ufw default deny incoming" none
    fi
    return 0
  fi
  if cmd_exists nft; then
    rules="$(nft list ruleset 2>/dev/null)"
    if grep -qE 'policy (drop|reject)' <<<"$rules"; then
      audit_ok firewall firewall "Файрвол nftables: политика drop"
      return 0
    fi
  fi
  audit_issue firewall firewall high "Файрвол выключен" "Включи UFW: пункт «UFW» → «Установить / первичная настройка»" fn:mod_ufw_setup
}

audit_check_netbird() {
  local iface p public=0 via=0 unknown=0 rc detected
  local -a sshp=()
  nb_installed || return 0
  nb_collect
  nb_is_connected || return 0
  iface="$(nb_iface)"
  if ! detected="$(detect_ssh_ports)" || [[ -z $detected || -z $iface ]]; then
    audit_skip netbird_ssh firewall "SSH/NetBird: порты или интерфейс не определены"; return 0
  fi
  read -r -a sshp <<<"$detected"
  for p in "${sshp[@]}"; do
    rc=0; nb_ssh_public "$p" || rc=$?
    case $rc in 0) public=1 ;; 2) unknown=1 ;; esac
    rc=0; nb_ssh_rule_present "$p" "$iface" || rc=$?
    case $rc in 0) via=$((via+1)) ;; 2) unknown=1 ;; esac
  done
  if (( public )); then
    audit_info netbird_ssh firewall "UFW не исключает публичный SSH при подключённом NetBird" "Проверь доступ и правила отдельно: NetBird → «SSH только через NetBird»"
  elif (( unknown )); then
    audit_skip netbird_ssh firewall "SSH/NetBird: состояние правил не подтверждено"
  elif (( via == ${#sshp[@]} && via > 0 )); then
    audit_ok netbird_ssh firewall "Правила NetBird найдены для всех SSH-портов; публичные правила не найдены"
  else
    audit_info netbird_ssh firewall "Правила NetBird найдены не для всех SSH-портов" "Проверь UFW и вход через отдельную сессию."
  fi
}

audit_check_fail2ban() {
  if cmd_exists fail2ban-client && service_active fail2ban; then
    if fail2ban-client status sshd >/dev/null 2>&1; then
      audit_ok fail2ban firewall "Fail2ban защищает SSH"
    else
      audit_issue fail2ban firewall medium "Fail2ban работает, но jail sshd не включён" "Настрой защиту SSH: пункт «Fail2ban»" fn:mod_f2b_setup
    fi
  else
    audit_issue fail2ban firewall medium "Fail2ban не установлен или не запущен" "Установи: пункт «Fail2ban» → «Установить и настроить»" fn:mod_f2b_setup
  fi
}

audit_check_users() {
  local u
  if [[ -r $AUDIT_PASSWD ]]; then
    u="$(awk -F: '$3 == 0 && $1 != "root" {print $1}' "$AUDIT_PASSWD" | tr '\n' ' ')"
    if [[ -n $u ]]; then
      audit_issue uid0 users critical "Есть пользователи с UID 0 кроме root: ${u% }" "UID 0 — это полные права root. Проверь, зачем они, и удали лишние." none
    else
      audit_ok uid0 users "Других пользователей с UID 0 нет"
    fi
  fi
  if [[ -r $AUDIT_SHADOW ]]; then
    u="$(awk -F: '$2 == "" {print $1}' "$AUDIT_SHADOW" | tr '\n' ' ')"
    if [[ -n $u ]]; then
      audit_issue empty_pw users critical "Учётки без пароля: ${u% }" "Задай пароль (passwd) или заблокируй учётку (passwd -l)." none
    else
      audit_ok empty_pw users "Учёток без пароля нет"
    fi
  else
    audit_skip empty_pw users "Пустые пароли: нет доступа к shadow"
  fi
}

audit_check_sudo() {
  local n
  n="$(grep -rhsE '^[[:space:]]*[^#[:space:]].*NOPASSWD' "$AUDIT_SUDOERS" "$AUDIT_SUDOERS_D" | wc -l)"
  if (( n > 0 )); then
    audit_issue sudo_nopasswd users low "sudo без пароля: правил $n" "Часто это штатная настройка облачного образа. Если не нужно — убери NOPASSWD в /etc/sudoers.d/" none
  else
    audit_ok sudo_nopasswd users "sudo везде требует пароль"
  fi
}

audit_check_ports() {
  local proto port name sshp dp found=0 ufw_active=0 rules="" listeners
  sshp=" $(detect_ssh_ports) "
  dp=" $(audit_docker_published | awk '{print $2}' | tr '\n' ' ') "
  if ufw_is_active; then
    ufw_active=1
    rules="$(ufw_c status 2>/dev/null)" || { audit_skip ports_ok ports "Не удалось получить правила UFW"; return 0; }
  fi
  listeners="$(audit_listen_list)" || { audit_skip ports_ok ports "Список слушающих портов недоступен"; return 0; }
  while read -r proto port name; do
    [[ -n $proto ]] || continue
    [[ $sshp == *" $port "* ]] && continue
    [[ $proto == udp && $port == 68 ]] && continue                      # DHCP-клиент
    [[ $dp == *" $port/$proto "* || $name == docker-proxy ]] && continue # порты Docker проверяются отдельно
    audit_port_expected "$port" "$proto" && continue
    if (( ufw_active )) && ! audit_ufw_allows "$port" "$proto" "$rules"; then continue; fi   # слушает, но закрыт UFW
    audit_issue "port:$port/$proto" ports medium "Порт $port/$proto ($name) доступен снаружи" "Закрой в UFW или отметь порт как ожидаемый (принять риск)" fn:menu_ufw
    found=1
  done <<<"$listeners"
  if (( ! found )); then audit_ok ports_ok ports "Лишних открытых портов нет"; fi
}

audit_check_docker() {
  local name port clean=1 rows
  if ! cmd_exists docker || ! service_active docker; then
    audit_skip docker_ports docker "Docker не запущен — проверка портов пропущена"; return 0
  fi
  rows="$(audit_docker_published)" || { audit_skip docker_ports docker "Docker: список портов недоступен"; return 0; }
  while read -r name port; do
    [[ -n $name ]] || continue
    audit_port_expected "${port%/*}" "${port#*/}" && continue
    audit_issue "dport:$port" docker medium "Docker: порт $port ($name) опубликован наружу" "UFW порты Docker НЕ закрывает. В compose укажи 127.0.0.1:ПОРТ:ПОРТ или отметь порт как ожидаемый." none
    clean=0
  done <<<"$rows"
  if (( clean )); then audit_ok docker_ports docker "Docker не публикует лишних портов наружу"; fi
}

audit_check_docker_deep() {
  local name priv mounts privl="" sockl="" members rows
  if ! cmd_exists docker || ! service_active docker; then return 0; fi
  rows="$(audit_docker_inspect)" || { audit_skip docker_privileged docker "Docker inspect недоступен"; audit_skip docker_sock docker "Docker inspect недоступен"; return 0; }
  while IFS='|' read -r name priv mounts _; do
    name=${name#/}
    [[ -n $name ]] || continue
    if [[ $priv == true ]]; then privl+="$name "; fi
    if [[ $mounts == *docker.sock* ]]; then sockl+="$name "; fi
  done <<<"$rows"
  if [[ -n $privl ]]; then
    audit_issue docker_privileged docker medium "Docker: привилегированные контейнеры: ${privl% }" "privileged даёт контейнеру почти полный доступ к хосту. Используй точечные capabilities." none
  else
    audit_ok docker_privileged docker "Docker: привилегированных контейнеров нет"
  fi
  if [[ -n $sockl ]]; then
    audit_issue docker_sock docker high "Docker: docker.sock примонтирован в: ${sockl% }" "Доступ к сокету = root на хосте. Убери монтирование, если оно не критично." none
  else
    audit_ok docker_sock docker "Docker: docker.sock в контейнеры не монтируется"
  fi
  if audit_listen_list | awk '$1 == "tcp" && ($2 == 2375 || $2 == 2376) {f = 1} END {exit f ? 0 : 1}'; then
    audit_issue docker_tcp docker high "Обнаружен слушающий TCP-порт 2375/2376" "Проверь процесс, адрес привязки, TLS и правила firewall. Незащищённый Docker API даёт root-доступ." none
  fi
  members="$(getent group docker 2>/dev/null | cut -d: -f4 | tr ',' ' ')"
  if [[ -n ${members// /} ]]; then audit_info docker_group docker "В группе docker: ${members% } (это равно root-доступу)"; fi
}

audit_check_updates() {
  local n
  n="$(audit_apt_security_count)"
  if [[ -z $n ]]; then audit_skip updates system "Обновления безопасности: apt недоступен"; return 0; fi
  if (( n == 0 )); then
    audit_ok updates system "Обновления безопасности установлены"
  elif (( n < 10 )); then
    audit_issue updates system medium "Ждут обновления безопасности: пакетов $n" "Оптимизация → «Обновить систему»" fn:mod_sys_update
  else
    audit_issue updates system high "Ждут обновления безопасности: пакетов $n" "Оптимизация → «Обновить систему»" fn:mod_sys_update
  fi
}

audit_check_reboot() {
  if [[ -f $AUDIT_REBOOT_FLAG ]]; then
    audit_issue reboot system low "Нужна перезагрузка (обновлены ядро или библиотеки)" "Перезагрузи сервер в удобное время" fn:reboot_prompt
  elif [[ $OS_ID == debian ]]; then
    audit_skip reboot system "Маркер перезагрузки отсутствует; на Debian это не подтверждает актуальность ядра"
  else
    audit_ok reboot system "Маркер необходимости перезагрузки отсутствует"
  fi
}

audit_check_services() {
  local n rows
  if ! cmd_exists systemctl; then audit_skip services_failed system "systemd недоступен"; return 0; fi
  rows="$(systemctl --failed --no-legend --plain --no-pager 2>/dev/null)" || { audit_skip services_failed system "Состояние systemd недоступно"; return 0; }
  n="$(awk 'NF {n++} END {print n+0}' <<<"$rows")"
  if (( n == 0 )); then
    audit_ok services_failed system "Упавших служб нет"
  else
    audit_issue services_failed system low "Упавших служб: $n" "Разберись в Service Manager (клавиша s) или сбрось статус" fn:menu_services
  fi
}

audit_check_maintenance() {
  local v n days
  if [[ -f $AUDIT_APT_AUTO ]] && grep -q 'Unattended-Upgrade "1"' "$AUDIT_APT_AUTO"; then
    audit_ok unattended system "Автообновления безопасности включены"
  else
    audit_issue unattended system medium "Автообновления безопасности выключены" "Оптимизация → «Автообновления безопасности»" fn:mod_autoupdates
  fi
  if [[ -e $AUDIT_APT_STAMP ]]; then
    days=$(( ( $(date +%s) - $(stat -c %Y "$AUDIT_APT_STAMP") ) / 86400 ))
    if (( days > 7 )); then
      audit_issue apt_stale system low "Списки пакетов не обновлялись $days дн." "Оптимизация → «Обновить систему»" fn:mod_sys_update
    else
      audit_ok apt_stale system "Списки пакетов обновлялись недавно"
    fi
  fi
  if cmd_exists timedatectl; then
    v="$(timedatectl show -p NTPSynchronized --value 2>/dev/null)"
    if [[ $v == yes ]]; then
      audit_ok time_sync system "Время синхронизировано (NTP)"
    elif [[ -n $v ]]; then
      audit_issue time_sync system low "Время не синхронизируется" "Оптимизация → «Часовой пояс и NTP»" fn:mod_timezone_ntp
    fi
  fi
  n=""
  v="$(sysctl -n net.ipv4.tcp_syncookies 2>/dev/null)"
  if [[ -n $v && $v != 1 ]]; then n+="tcp_syncookies=$v "; fi
  v="$(sysctl -n net.ipv4.conf.all.accept_redirects 2>/dev/null)"
  if [[ -n $v && $v != 0 ]]; then n+="accept_redirects=$v "; fi
  if [[ -n $n ]]; then
    audit_issue sysctl system low "Сетевые параметры ядра: ${n% }" "Нужно tcp_syncookies=1 и accept_redirects=0 (sysctl -w …)" none
  else
    audit_ok sysctl system "Сетевые параметры ядра в порядке"
  fi
  v="$(df -P / 2>/dev/null | awk 'NR == 2 {gsub("%", "", $5); print $5}')"
  if [[ $v =~ ^[0-9]+$ ]] && (( v >= 90 )); then
    audit_issue disk system low "Корневой диск заполнен на $v%" "Найди, куда ушло место: Storage Analyzer (клавиша m)" fn:menu_storage
  elif [[ -n $v ]]; then
    audit_ok disk system "Свободное место на диске в норме ($v%)"
  fi
}

audit_check_files() {
  local m u uid h sh ak f bad found=0 ww
  # критичные системные файлы
  if [[ -e $AUDIT_SHADOW ]]; then
    m="$(audit_mode "$AUDIT_SHADOW")"
    if audit_mode_bit "$m" other 7; then
      audit_issue perm_shadow files critical "$AUDIT_SHADOW доступен всем (права $m)" "Должно быть 640 (читает только root и группа shadow)" "chmod:640:$AUDIT_SHADOW"
      found=1
    fi
  fi
  if [[ -e $AUDIT_SSHD_CONFIG ]]; then
    m="$(audit_mode "$AUDIT_SSHD_CONFIG")"
    if audit_mode_bit "$m" group 2 || audit_mode_bit "$m" other 2; then
      audit_issue perm_sshd_config files high "sshd_config доступен на запись не только root (права $m)" "Должно быть 644" "chmod:644:$AUDIT_SSHD_CONFIG"
      found=1
    fi
  fi
  # ключи пользователей
  while IFS=: read -r u _ uid _ _ h sh; do
    [[ -d $h/.ssh ]] || continue
    case $sh in */nologin|*/false) continue ;; esac
    if (( uid != 0 && uid < 1000 )); then continue; fi
    ak="$h/.ssh/authorized_keys"
    if [[ -e $ak ]]; then
      m="$(audit_mode "$ak")"
      if audit_mode_bit "$m" group 2 || audit_mode_bit "$m" other 2; then
        audit_issue "perm_authkeys:$u" files medium "authorized_keys пользователя $u доступен на запись другим (права $m)" "Должно быть 600" "chmod:600:$ak"
        found=1
      fi
    fi
    for f in "$h"/.ssh/id_*; do
      [[ -f $f && $f != *.pub ]] || continue
      m="$(audit_mode "$f")"
      if audit_mode_bit "$m" group 7 || audit_mode_bit "$m" other 7; then
        audit_issue "perm_privkey:$f" files high "Приватный ключ $f доступен другим (права $m)" "Должно быть 600" "chmod:600:$f"
        found=1
      fi
    done
  done <"$AUDIT_PASSWD"
  # файлы с записью для всех в /etc
  ww="$(find "$AUDIT_ETC" -xdev -type f -perm -0002 2>/dev/null | head -n 3 | tr '\n' ' ')"
  if [[ -n $ww ]]; then
    audit_issue world_writable_etc files high "В /etc есть файлы с записью для всех: ${ww% }" "Убери лишние права: chmod o-w <файл>" none
    found=1
  fi
  # секреты vpsmenu и Remnanode
  if [[ -e $REMNA_COMPOSE ]]; then
    m="$(audit_mode "$REMNA_COMPOSE")"
    if audit_mode_bit "$m" other 4; then
      audit_issue perm_remna files medium "docker-compose.yml Remnanode читается всеми (права $m)" "В нём ключи ноды. Должно быть 600" "chmod:600:$REMNA_COMPOSE"
      found=1
    fi
  fi
  if [[ -d $BACKUP_DIR ]]; then
    m="$(audit_mode "$BACKUP_DIR")"
    if audit_mode_bit "$m" group 7 || audit_mode_bit "$m" other 7; then
      audit_issue perm_backups files low "Каталог бэкапов доступен не только root (права $m)" "В бэкапах могут быть ключи. Должно быть 700" "chmod:700:$BACKUP_DIR"
      found=1
    fi
  fi
  if [[ -e $LOG_FILE ]]; then
    m="$(audit_mode "$LOG_FILE")"
    if audit_mode_bit "$m" group 7 || audit_mode_bit "$m" other 7; then
      audit_issue perm_log files low "Журнал vpsmenu доступен не только root (права $m)" "Должно быть 600" "chmod:600:$LOG_FILE"
      found=1
    fi
  fi
  bad=$found
  if (( ! bad )); then audit_ok files_ok files "Права на ключевые файлы и секреты в порядке"; fi
}

# ── Запуск проверок ─────────────────────────────────────────────────────────
audit_progress() { if [[ -t 1 ]]; then printf '\r\e[K  %sпроверяю: %s…%s' "$C_DIM" "$1" "$C_RESET"; fi; }

audit_scan() { # audit_scan quick|full
  AUD_MODE=$1
  audit_reset
  audit_progress "SSH";           audit_check_ssh
  if [[ $AUD_MODE == full ]]; then audit_check_ssh_extra; fi
  audit_progress "файрвол";       audit_check_firewall
  audit_progress "fail2ban";      audit_check_fail2ban
  if [[ $AUD_MODE == full ]]; then audit_progress "NetBird"; audit_check_netbird; fi
  audit_progress "пользователи";  audit_check_users
  if [[ $AUD_MODE == full ]]; then audit_check_sudo; fi
  audit_progress "порты";         audit_check_ports
  audit_progress "Docker";        audit_check_docker
  if [[ $AUD_MODE == full ]]; then audit_check_docker_deep; fi
  audit_progress "обновления";    audit_check_updates
  audit_check_reboot
  audit_check_services
  if [[ $AUD_MODE == full ]]; then
    audit_progress "обслуживание"; audit_check_maintenance
    audit_progress "права файлов"; audit_check_files
  fi
  if [[ -t 1 ]]; then printf '\r\e[K'; fi
  audit_score
  audit_state_write
}

audit_state_write() {
  install -d -m 0755 "$STATE_DIR" 2>/dev/null
  printf '%s %s %s %s %s\n' "$(date +%s)" "$AUD_SCORE" "$AUD_MODE" "${AUD_N[critical]}" "${AUD_N[high]}" >"$AUDIT_LAST_FILE" 2>/dev/null || true
}

audit_last_line() { # печатает «уровень|текст» про последний аудит (для Dashboard)
  local ts score mode age lvl
  [[ -f $AUDIT_LAST_FILE ]] || return 1
  read -r ts score mode _ <"$AUDIT_LAST_FILE" || return 1
  [[ $ts =~ ^[0-9]+$ && $score =~ ^[0-9]+$ ]] || return 1
  age=$(( ( $(date +%s) - ts ) / 86400 ))
  if (( score >= 75 )); then lvl=ok; elif (( score >= 50 )); then lvl=warn; else lvl=bad; fi
  if (( age == 0 )); then age="сегодня"; else age="$age дн. назад"; fi
  echo "$lvl|${score}/100 (${mode}, ${age})"
}

# ── Отчёт ───────────────────────────────────────────────────────────────────
audit_report() { # печатает находки по категориям (без очистки экрана)
  local i last="" mark col tw pen txt adaptive=${1:-0}
  tw=$(( UI_W - 14 ))
  for i in "${!AUD_ID[@]}"; do
    if [[ ${AUD_CAT[$i]} != "$last" ]]; then
      last=${AUD_CAT[$i]}
      if (( adaptive )); then ui_section "${AUD_CATNAME[$last]:-$last}"; else ui_section_legacy "${AUD_CATNAME[$last]:-$last}"; fi
    fi
    pen=""
    case ${AUD_STATUS[$i]} in
      ok)   mark="[ OK ]"; col=$C_GREEN ;;
      info) mark="[INFO]"; col=$C_DIM ;;
      skip) mark="[SKIP]"; col=$C_DIM ;;
      issue)
        if (( AUD_ACC[i] )); then mark="[ -- ]"; col=$C_DIM; pen="принято"
        elif [[ ${AUD_SEV[$i]} == critical || ${AUD_SEV[$i]} == high ]]; then mark="[FAIL]"; col=$C_RED; pen="-${AUD_PEN[$i]}"
        else mark="[WARN]"; col=$C_YELLOW; pen="-${AUD_PEN[$i]}"; fi
        ;;
    esac
    if (( adaptive )); then
      txt="${AUD_TITLE[$i]}"
      [[ -z $pen ]] || txt+=" · $pen"
      ui_wrap "  $col$mark$C_RESET " "$txt" "    "
    else
      txt="$(ui_pad "$(ui_trunc "${AUD_TITLE[$i]}" "$tw")" "$tw")"
      printf '  %s%s%s %s %s%s%s\n' "$col" "$mark" "$C_RESET" "$txt" "$col" "$pen" "$C_RESET"
    fi
    if [[ ${AUD_STATUS[$i]} == issue && ${AUD_ACC[$i]} == 0 && -n ${AUD_HINT[$i]} ]] || [[ ${AUD_STATUS[$i]} == info && -n ${AUD_HINT[$i]} ]]; then
      if (( adaptive )); then
        ui_wrap "    → " "$C_DIM${AUD_HINT[$i]}$C_RESET" "      "
      else
        printf '         %s→ %s%s\n' "$C_DIM" "$(ui_trunc "${AUD_HINT[$i]}" $(( UI_W - 12 )))" "$C_RESET"
      fi
    fi
  done
}

audit_summary() {
  local g lvl word col adaptive=${1:-0} bw
  g="$(audit_grade)"; lvl=${g%%|*}; word=${g#*|}
  case $lvl in ok) col=$C_GREEN ;; warn) col=$C_YELLOW ;; *) col=$C_RED ;; esac
  if (( adaptive )); then
    ui_section "Итог"
    ui_kv "Оценка" "$col$AUD_SCORE/100$C_RESET · $word" 10
    bw=$((UI_W-4)); (( bw<=20 )) || bw=20
    printf '  %s\n' "$(ui_bar "$AUD_SCORE" "$bw" good)"
    ui_kv "Критичные" "${AUD_N[critical]}" 10
    ui_kv "Высокие" "${AUD_N[high]}" 10
    ui_kv "Средние" "${AUD_N[medium]}" 10
    ui_kv "Низкие" "${AUD_N[low]}" 10
    ui_kv "Принято" "${AUD_N[accepted]}" 10
    ui_kv "Пройдено" "${AUD_N[ok]}" 10
    return 0
  fi
  ui_section_legacy "Итог"
  printf '  Оценка: %s%s%d/100%s · %s   %s\n' "$C_BOLD" "$col" "$AUD_SCORE" "$C_RESET" "$word" "$(ui_bar "$AUD_SCORE" 20 good legacy)"
  printf '  %sкритичных %d · высоких %d · средних %d · низких %d · принято %d · пройдено %d%s\n' "$C_DIM" \
    "${AUD_N[critical]}" "${AUD_N[high]}" "${AUD_N[medium]}" "${AUD_N[low]}" "${AUD_N[accepted]}" "${AUD_N[ok]}" "$C_RESET"
}

audit_show() { # экран с отчётом
  local title="Быстрая проверка"
  if [[ $AUD_MODE == full ]]; then title="Полная проверка"; fi
  header "$title"
  { audit_report 1; audit_summary 1; } | show_paged
}

audit_save_report() { # сохраняет отчёт в текстовый файл (только для root)
  local f
  backup_prepare || return 1
  f="$BACKUP_DIR/audit-${AUD_MODE}-$(date +%Y%m%d-%H%M%S).txt"
  (
    C_RESET=''; C_BOLD=''; C_DIM=''; C_RED=''; C_GREEN=''; C_YELLOW=''; C_CYAN=''; C_ACCENT=''
    printf 'Аудит безопасности (%s) · %s · %s\n' "$AUD_MODE" "$UI_HOST" "$(date '+%F %T')"
    audit_report
    audit_summary
  ) >"$f"
  chmod 600 "$f"
  backup_files 'audit-*.txt' | tail -n +11 | xargs -r rm -f
  ok "Отчёт сохранён: $f"
}

audit_cli() { # vpsmenu --audit [quick|full] — для скриптов; код выхода: 0 — всё в порядке, 1 — есть высокие, 2 — критичные
  local mode=${1:-quick}
  if [[ $mode != quick && $mode != full ]]; then echo "Использование: $APP_NAME --audit [quick|full]" >&2; return 64; fi
  audit_scan "$mode"
  printf 'Security Audit (%s) · %s · %s\n' "$mode" "$UI_HOST" "$(date '+%F %T')"
  audit_report
  audit_summary
  if (( AUD_N[critical] > 0 )); then return 2; fi
  if (( AUD_N[high] > 0 )); then return 1; fi
  return 0
}

# ── Исправление, исключения ─────────────────────────────────────────────────
audit_run_fix() { # audit_run_fix СПЕЦИФИКАЦИЯ — fn:ИМЯ | chmod:РЕЖИМ:ПУТЬ | none
  local spec=$1 rest mode path
  case $spec in
    fn:*) "${spec#fn:}" ;;
    chmod:*)
      rest=${spec#chmod:}; mode=${rest%%:*}; path=${rest#*:}
      header "Права доступа"
      info "$path: сейчас $(audit_mode "$path"), нужно $mode"
      if [[ -L $path || ! -e $path ]]; then err "Файл отсутствует или является символьной ссылкой."; pause; return 1; fi
      if confirm "Выставить права $mode на $path?" Y; then
        if chmod "$mode" "$path"; then ok "Готово: $(audit_mode "$path")"; else err "Не удалось изменить права."; pause; return 1; fi
      fi
      pause
      ;;
    *)
      info "Автоматического исправления нет — см. подсказку к пункту."
      pause
      ;;
  esac
}

audit_expected_add() { # audit_expected_add ПОРТ[/ПРОТОКОЛ]
  local list
  list="$(conf_get AUDIT_EXPECTED_PORTS)"
  if [[ " ${list//,/ } " == *" $1 "* ]]; then return 0; fi
  conf_set AUDIT_EXPECTED_PORTS "${list:+$list,}$1"
}

audit_accept() { # audit_accept ID — принять риск (порт — в список ожидаемых)
  local id=$1 list
  case $id in
    port:*|dport:*) audit_expected_add "${id#*:}" ;;
    *)
      list="$(conf_get AUDIT_ACCEPTED)"
      if [[ ",$list," != *",$id,"* ]]; then conf_set AUDIT_ACCEPTED "${list:+$list,}$id"; fi
      ;;
  esac
}

audit_issue_menu() { # audit_issue_menu ИНДЕКС — возвращает 0, если что-то изменилось (нужна перепроверка)
  local i=$1 fix=${AUD_FIX[$1]} id=${AUD_ID[$1]} has_fix=0 acc_txt="Принять риск (не учитывать в оценке)"
  if [[ -n $fix && $fix != none ]]; then has_fix=1; fi
  case $id in port:*|dport:*) acc_txt="Это ожидаемый порт — не считать проблемой" ;; esac
  header "${AUD_TITLE[$i]}"
  ui_kv "Важность" "${AUD_SEV[$i]} (штраф -${AUD_W[${AUD_SEV[$i]}]})" 11
  ui_kv "Причина" "${AUD_HINT[$i]:-—}" 11
  echo
  if (( has_fix )); then menu_item 1 "Исправить сейчас"; fi
  menu_item 2 "$acc_txt"
  menu_item 0 "Назад"
  echo; read_choice
  case $CHOICE in
    1) if (( has_fix )); then audit_run_fix "$fix"; return 0; fi ;;
    2) if confirm "Принять: «${AUD_TITLE[$i]}»? Оценка перестанет это учитывать." N; then audit_accept "$id"; ok "Принято."; pause; return 0; fi ;;
  esac
  return 1
}

audit_fix_menu() { # возвращает 0, если нужна перепроверка
  local lines="" i n shown ord sev col
  local -a order=()
  while true; do
    lines=""
    for i in "${!AUD_ID[@]}"; do
      if [[ ${AUD_STATUS[$i]} == issue && ${AUD_ACC[$i]} == 0 ]]; then lines+="${AUD_W[${AUD_SEV[$i]}]}|$i"$'\n'; fi
    done
    header "Исправить найденное"
    if [[ -z $lines ]]; then info "Нечего исправлять — проблем не найдено."; pause; return 1; fi
    mapfile -t order < <(printf '%s' "$lines" | sort -t'|' -k1,1nr -k2,2n | cut -d'|' -f2)
    shown=0
    for ord in "${order[@]}"; do
      shown=$(( shown + 1 ))
      if (( shown > 9 )); then break; fi
      sev=${AUD_SEV[$ord]}
      case $sev in critical|high) col=$C_RED ;; *) col=$C_YELLOW ;; esac
      menu_item "$shown" "${col}[${sev}]${C_RESET} $(ui_trunc "${AUD_TITLE[$ord]}" $(( UI_W - 18 )))"
    done
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      [1-9])
        n=$(( CHOICE - 1 ))
        if (( n < ${#order[@]} && n < 9 )); then
          if audit_issue_menu "${order[$n]}"; then return 0; fi
        fi
        ;;
      0) return 1 ;;
    esac
  done
}

mod_audit_rules() {
  header "Как считается оценка"
  cat <<EOF
  Оценка начинается со 100. Из неё вычитается штраф за каждую
  найденную проблему — в отчёте виден штраф у каждой строки.

    критичная  -20   (UID 0, пустые пароли, открытый Docker API…)
    высокая    -10   (вход root или по паролю, нет файрвола…)
    средняя     -5   (нет fail2ban, лишний открытый порт…)
    низкая      -2   (мелкие улучшения)

  Лимиты, чтобы один блок не обнулил оценку:
    открытые порты хоста — не больше -15, порты Docker — не больше -15.

  Не считаются: пройденные, справочные [INFO], пропущенные [SKIP]
  и принятые вами риски ([ -- ]). Оценка не ниже 0.

  90–100 отлично · 75–89 хорошо · 50–74 требует внимания · ниже 50 опасно

  Quick и Full считаются по разным наборам проверок, поэтому
  сравнивай оценки одного режима. Это проверка настроек, а не
  поиск взлома: оценка — ориентир, а не гарантия безопасности.
EOF
  echo
  pause
}

mod_audit_exceptions() {
  local p
  while true; do
    header "Исключения аудита"
    ui_kv "Ожидаемые порты" "$(conf_get AUDIT_EXPECTED_PORTS | sed 's/^$/—/')" 17
    ui_kv "Принятые риски" "$(conf_get AUDIT_ACCEPTED | sed 's/^$/—/')" 17
    echo
    menu_item 1 "Добавить ожидаемый порт (например 443 или 2222/tcp)"
    menu_item 2 "Убрать ожидаемый порт"
    menu_item 3 "Убрать принятый риск"
    menu_item 4 "Сбросить все исключения"
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      1)
        ask_re "Порт или порт/протокол (Enter — отмена)" "" '^$|^[0-9]{1,5}(/(tcp|udp))?$' "Формат: 443 или 443/tcp."
        p=$ASK_RESULT
        if [[ -n $p ]]; then audit_expected_add "$p"; ok "Добавлено: $p"; sleep 1; fi
        ;;
      2)
        ask_re "Какой порт убрать (Enter — отмена)" "" '^$|^[0-9]{1,5}(/(tcp|udp))?$' "Формат: 443 или 443/tcp."
        p=$ASK_RESULT
        if [[ -n $p ]]; then
          conf_set AUDIT_EXPECTED_PORTS "$(tr ',' '\n' <<<"$(conf_get AUDIT_EXPECTED_PORTS)" | grep -vxF "$p" | paste -sd, -)"
          ok "Убрано: $p"; sleep 1
        fi
        ;;
      3)
        ask_re "Какой риск убрать (id из списка, Enter — отмена)" "" '^[a-z0-9_:/.-]*$' "Допустимы латиница, цифры и _ : / . -"
        p=$ASK_RESULT
        if [[ -n $p ]]; then
          conf_set AUDIT_ACCEPTED "$(tr ',' '\n' <<<"$(conf_get AUDIT_ACCEPTED)" | grep -vxF "$p" | paste -sd, -)"
          ok "Убрано: $p"; sleep 1
        fi
        ;;
      4)
        if confirm "Сбросить все ожидаемые порты и принятые риски?" N; then
          conf_set AUDIT_EXPECTED_PORTS ""; conf_set AUDIT_ACCEPTED ""; ok "Исключения сброшены."; sleep 1
        fi
        ;;
      0) return 0 ;;
      *) warn "Нет такого пункта."; sleep 1 ;;
    esac
  done
}

audit_session() { # audit_session quick|full — отчёт с действиями
  local mode=$1 rescan=1
  while true; do
    if (( rescan )); then
      header "$([[ $mode == full ]] && echo "Полная проверка" || echo "Быстрая проверка")"
      audit_scan "$mode"
    fi
    rescan=0
    audit_show
    menu_item 1 "Исправить найденное / принять риск"
    menu_item r "Перепроверить"
    menu_item m "Режим: $([[ $mode == full ]] && echo "переключить на быструю" || echo "переключить на полную")"
    menu_item s "Сохранить отчёт в файл"
    menu_item h "Как считается оценка"
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      1) if audit_fix_menu; then rescan=1; fi ;;
      r|R|к|К) rescan=1 ;;
      m|M|ь|Ь) if [[ $mode == full ]]; then mode=quick; else mode=full; fi; rescan=1 ;;
      s|S|ы|Ы) audit_save_report; pause ;;
      h|H|р|Р) mod_audit_rules ;;
      0) return 0 ;;
      *) warn "Нет такого пункта."; sleep 1 ;;
    esac
  done
}

menu_audit() {
  local last
  while true; do
    header "Аудит безопасности"
    last="$(audit_last_line)"
    if [[ -n $last ]]; then ui_kv "Последний" "$(badge "${last%%|*}" "${last#*|}")" 10; echo; fi
    menu_item 1 "Быстрая проверка — основные проверки за пару секунд"
    menu_item 2 "Полная проверка — SSH, файрвол, пользователи, права, Docker, обновления, сеть"
    menu_item 3 "Исключения (ожидаемые порты, принятые риски)"
    menu_item 4 "Как считается оценка"
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      1) audit_session quick ;;
      2) audit_session full ;;
      3) mod_audit_exceptions ;;
      4) mod_audit_rules ;;
      0) return 0 ;;
      *) warn "Нет такого пункта."; sleep 1 ;;
    esac
  done
}

# ══════════════════════════ NetBird ══════════════════════════
# Приватная сеть на WireGuard. Установка официальным скриптом pkgs.netbird.io, подключение по setup-ключу
# (ключ вводится скрыто и передаётся клиенту через переменную окружения, в журнал и список процессов не попадает).
# Главная фишка для сервера: ограничить SSH интерфейсом NetBird — двумя безопасными шагами.

NETBIRD_INSTALL_URL="${VPSMENU_NETBIRD_URL:-https://pkgs.netbird.io/install.sh}"
NB_RAW=""

nb_installed() { cmd_exists netbird; }

nb_version() { timeout 5 netbird version 2>/dev/null | head -n 1; }

nb_service_active() { service_active netbird; }

nb_collect() { NB_RAW="$(timeout 8 netbird status 2>&1)"; }

nb_field() { awk -F': *' -v k="$1" '$1 == k {print $2; exit}' <<<"$NB_RAW"; }

nb_is_connected() { [[ "$(nb_field Management)" == Connected* ]]; }

nb_is_package() { dpkg -s netbird >/dev/null 2>&1; }

nb_iface() { # имя интерфейса NetBird (обычно wt0)
  local n
  if ip link show wt0 >/dev/null 2>&1; then echo wt0; return 0; fi
  n="$(ip -o link show 2>/dev/null | awk -F': ' '$2 ~ /^wt[0-9]+/ {print $2; exit}')"
  echo "${n%%@*}"
}

nb_ip() { # адрес NetBird без маски
  local i
  i="$(nb_iface)"
  [[ -n $i ]] || return 0
  ip -4 -o addr show dev "$i" 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n 1
}

nb_valid_key() { [[ $1 =~ ^[A-Za-z0-9-]{16,80}$ ]]; }

nb_valid_url() { [[ $1 =~ ^https?://[A-Za-z0-9._-]+(:[0-9]{1,5})?(/[A-Za-z0-9._~/-]*)?$ ]]; }

nb_summary() { # печатает «уровень|текст» (для Dashboard)
  if ! nb_installed; then echo "off|не установлен"; return 0; fi
  if ! nb_service_active; then echo "unknown|статус службы не подтверждён"; return 0; fi
  if ! nb_collect; then echo "unknown|запрос состояния не выполнен"; return 0; fi
  if [[ -z $(nb_field Management) ]]; then echo "unknown|статус Management недоступен"; return 0; fi
  if nb_is_connected; then
    echo "ok|подключён · $(nb_field 'NetBird IP' | cut -d/ -f1) · пиров $(nb_field 'Peers count' | awk '{print $1}')"
  else
    echo "warn|не подключён к сети (NetBird → «Подключить»)"
  fi
}

# ── SSH только через NetBird ────────────────────────────────────────────────
nb_ssh_rule_present() { # 0 matching rule; 1 absent; 2 unknown
  local s
  s="$(ufw_c status 2>/dev/null)" || return 2
  grep -q '^Status: active$' <<<"$s" || return 2
  awk -v port="$1/tcp" -v iface="$2" '
    $1==port && $2=="on" && $3==iface && ($4=="ALLOW" || $4=="LIMIT") {found=1}
    END {exit !found}' <<<"$s"
}

nb_ssh_public() { # 0 public rule or no active UFW; 1 no matching rule with deny incoming; 2 unknown
  local s
  cmd_exists ufw || return 0
  s="$(ufw_c status verbose 2>/dev/null)" || return 2
  if grep -q '^Status: inactive$' <<<"$s"; then return 0; fi
  grep -q '^Status: active$' <<<"$s" || return 2
  if audit_ufw_allows "$1" tcp "$s" || grep -qE '^OpenSSH( \(v6\))?[[:space:]]+(ALLOW|LIMIT)( IN)?[[:space:]]+Anywhere' <<<"$s"; then return 0; fi
  grep -q 'Default: deny (incoming)' <<<"$s" || return 2
  # Broad, application-profile and other unparsed public allowances are ambiguous.
  if awk '
    /[[:space:]](ALLOW|LIMIT)( IN)?[[:space:]]+Anywhere( \(v6\))?[[:space:]]*$/ {
      if ($0 ~ /[[:space:]]on[[:space:]]/) {if ($1=="Anywhere" || $1!~/^[0-9]+(:[0-9]+)?(\/(tcp|udp))?$/) unclear=1; next}
      if ($1!~/^[0-9]+(:[0-9]+)?(\/(tcp|udp))?$/) unclear=1
    } END {exit !unclear}' <<<"$s"; then return 2; fi
  return 1
}
nb_ssh_public_label() {
  local rc=0
  nb_ssh_public "$1" || rc=$?
  case $rc in
    0) badge warn "UFW не исключает публичный доступ" ;;
    1) badge off "Публичное правило не найдено" ;;
    *) badge warn "Состояние UFW неизвестно" ;;
  esac
}
nb_ssh_rule_label() {
  local rc=0
  nb_ssh_rule_present "$1" "$2" || rc=$?
  case $rc in
    0) printf 'правило NetBird: есть' ;;
    1) printf 'правило NetBird: нет' ;;
    *) printf 'правило NetBird: неизвестно' ;;
  esac
}

nb_ssh_step1() { # nb_ssh_step1 ИНТЕРФЕЙС IP ПОРТ…
  local iface=$1 ip=$2 p first rc
  shift 2
  first=$1
  for p in "$@"; do
    rc=0; nb_ssh_rule_present "$p" "$iface" || rc=$?
    if (( rc == 0 )); then
      ok "Правило для $p/tcp на интерфейсе $iface уже есть."
    elif (( rc != 1 )); then
      err "Правила UFW недоступны — изменение отменено."; return 1
    elif ufw allow in on "$iface" to any port "$p" proto tcp >/dev/null; then
      ok "UFW: SSH $p/tcp разрешён на интерфейсе $iface"
    else
      err "Не удалось добавить правило для $p/tcp."; return 1
    fi
  done
  echo
  warn "Публичный SSH пока открыт. Проверь вход через NetBird в ОТДЕЛЬНОМ окне,"
  hint "с устройства, подключённого к твоей сети NetBird:   ssh -p $first <пользователь>@$ip"
  hint "Когда вход проходит — переходи к шагу 2."
}

nb_ssh_step2() { # nb_ssh_step2 ИНТЕРФЕЙС ПОРТ…
  local iface=$1 p missing=0 s act rc
  shift
  (( $# > 0 )) || return 1
  s="$(ufw_c status verbose 2>/dev/null)" || { err "Статус UFW недоступен."; return 1; }
  if ! grep -q '^Status: active' <<<"$s" || ! grep -q 'Default: deny (incoming)' <<<"$s"; then
    err "Нужен активный UFW с политикой deny incoming."; return 1
  fi
  for p in "$@"; do
    if ! nb_ssh_rule_present "$p" "$iface"; then err "Правило NetBird для $p/tcp отсутствует или не подтверждено — сначала шаг 1."; missing=1; fi
    rc=0; nb_ssh_public "$p" || rc=$?
    if (( rc == 2 )); then err "Публичные правила $p/tcp не удалось оценить — проверь UFW вручную."; missing=1; fi
  done
  if (( missing )); then return 1; fi
  echo
  warn "Будут удалены распознанные публичные правила SSH. Потеря доступа возможна."
  hint "Сохрани текущую сессию и доступ к консоли хостера. Сложные правила UFW проверяй отдельно."
  hint "Если у хостера есть внешний файрвол — старый публичный доступ закрой и там."
  if ! confirm_word "Вход через NetBird проверен?" "да"; then info "Отменено. Изменений не вносилось."; return 1; fi
  for p in "$@"; do
    for act in allow limit; do
      s="$(ufw_c status 2>/dev/null)" || { err "Статус UFW недоступен. Проверь правила вручную."; return 1; }
      if grep -qE "^$p/tcp( \(v6\))?[[:space:]]+${act^^}[[:space:]]+Anywhere" <<<"$s"; then
        if ! ufw --force delete "$act" "$p/tcp" >/dev/null 2>&1; then
          err "Не удалось удалить публичное правило $p/tcp. Проверь правила вручную."; return 1
        fi
      fi
    done
  done
  s="$(ufw_c status 2>/dev/null)" || return 1
  if grep -qE '^OpenSSH[[:space:]]+ALLOW[[:space:]]+Anywhere' <<<"$s"; then
    ufw --force delete allow OpenSSH >/dev/null 2>&1 || { err "Не удалось удалить правило OpenSSH."; return 1; }
  fi
  s="$(ufw_c status verbose 2>/dev/null)" || return 1
  if ! grep -q '^Status: active' <<<"$s" || ! grep -q 'Default: deny (incoming)' <<<"$s"; then err "Политика UFW не подтверждена."; return 1; fi
  missing=0
  for p in "$@"; do
    rc=0; nb_ssh_public "$p" || rc=$?
    if (( rc != 1 )) || ! nb_ssh_rule_present "$p" "$iface"; then
      warn "Ограничение SSH $p/tcp не подтверждено — проверь UFW."; missing=1
    fi
  done
  (( ! missing )) || return 1
  ok "Публичные правила SSH не обнаружены; правило NetBird ($iface) сохранено."
  hint "Проверь доступ извне и через NetBird в отдельных сессиях."
  log INFO "Проверены правила SSH для интерфейса $iface"
}

nb_ssh_rollback() { # nb_ssh_rollback ПОРТ…
  local p failed=0
  (( $# > 0 )) || return 1
  for p in "$@"; do
    if ufw allow "${p}/tcp" >/dev/null; then ok "UFW: SSH $p/tcp снова открыт для всех."; else err "Не удалось открыть $p/tcp."; failed=1; fi
  done
  (( ! failed )) || return 1
  log INFO "Публичный SSH возвращён"
}

mod_nb_ssh() {
  local iface ip p
  local -a ports=()
  header "SSH только через NetBird"
  if ! nb_installed; then err "NetBird не установлен."; pause; return 1; fi
  nb_collect
  if ! nb_is_connected; then err "NetBird не подключён к сети — сначала «Подключить»."; pause; return 1; fi
  iface="$(nb_iface)"; ip="$(nb_ip)"
  if [[ -z $iface || -z $ip ]]; then err "Не найден интерфейс или адрес NetBird."; pause; return 1; fi
  if ! cmd_exists ufw || ! ufw_is_active; then
    err "UFW не включён — без файрвола ограничить SSH нельзя."
    if confirm "Настроить UFW сейчас?" Y; then mod_ufw_setup; fi
    if ! cmd_exists ufw || ! ufw_is_active; then return 1; fi
  fi
  local detected
  detected="$(ssh_access_ports)" || { err "SSH-порты не определены."; pause; return 1; }
  read -r -a ports <<<"$detected"
  while true; do
    header "SSH только через NetBird"
    ui_kv "NetBird" "$iface · $ip" 11
    for p in "${ports[@]}"; do
      ui_kv "SSH $p" "$(nb_ssh_public_label "$p") · $(nb_ssh_rule_label "$p" "$iface")" 11
    done
    echo
    hint "Безопасная схема: шаг 1 добавляет правило, ты проверяешь вход, шаг 2 закрывает публичный SSH."
    echo
    menu_item 1 "Шаг 1: разрешить SSH через NetBird (публичный доступ пока остаётся)"
    menu_item 2 "Шаг 2: закрыть публичный SSH (оставить только NetBird)"
    menu_item 3 "Откатить: снова открыть SSH для всех"
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      1) nb_ssh_step1 "$iface" "$ip" "${ports[@]}"; pause ;;
      2) nb_ssh_step2 "$iface" "${ports[@]}"; pause ;;
      3) if confirm "Открыть SSH для всех обратно?" Y; then nb_ssh_rollback "${ports[@]}"; fi; pause ;;
      0) return 0 ;;
      *) warn "Нет такого пункта."; sleep 1 ;;
    esac
  done
}

# ── Установка, подключение, обслуживание ────────────────────────────────────
nb_install_apply() {
  if nb_installed; then ok "NetBird уже установлен: $(nb_version)"; return 0; fi
  ensure_curl || return 1
  local tmp rc
  tmp="$(mktemp)"
  step "Скачиваю установщик NetBird"
  if ! download "$NETBIRD_INSTALL_URL" "$tmp"; then
    err "Не удалось скачать $NETBIRD_INSTALL_URL (проверь интернет, DNS, доступность сайта)."
    rm -f "$tmp"; return 1
  fi
  ok "Скачано."
  step "Устанавливаю NetBird"
  sh "$tmp"; rc=$?
  rm -f "$tmp"
  if (( rc != 0 )) || ! nb_installed; then
    err "Установка не удалась (код $rc). Смотри вывод выше."; return 1
  fi
  if ! nb_service_active; then
    info "Служба netbird не запущена — устанавливаю и запускаю."
    netbird service install >/dev/null 2>&1
    netbird service start >/dev/null 2>&1
  fi
  ok "NetBird установлен: $(nb_version)"
  log INFO "NetBird установлен"
}

mod_nb_install() {
  header "NetBird: установка"
  if nb_installed; then
    ok "NetBird уже установлен: $(nb_version)"
    echo "  Служба: $(systemctl is-active netbird 2>/dev/null) / автозапуск: $(systemctl is-enabled netbird 2>/dev/null)"
    hint "Подключить к сети: пункт «Подключить к сети (setup-ключ)»."
    pause; return 0
  fi
  info "Установка официальным скриптом $NETBIRD_INSTALL_URL (репозиторий NetBird через apt)."
  confirm "Установить NetBird?" Y || { info "Отменено."; pause; return 0; }
  if confirm "Сначала показать установочный скрипт?" N; then
    local tmp
    ensure_curl || { pause; return 1; }
    tmp="$(mktemp)"
    if download "$NETBIRD_INSTALL_URL" "$tmp"; then
      show_paged <"$tmp"
      confirm "Запускать?" Y || { info "Отменено."; rm -f "$tmp"; pause; return 0; }
    fi
    rm -f "$tmp"
  fi
  nb_install_apply || { pause; return 1; }
  echo
  hint "Дальше: «Подключить к сети (setup-ключ)». Ключ создаётся в панели NetBird: Setup Keys → Create Setup Key."
  pause
}

mod_nb_connect() {
  local key="" url="" rc
  header "NetBird: подключение к сети"
  if ! nb_installed; then err "NetBird не установлен (пункт «Установить»)."; pause; return 1; fi
  nb_collect
  if nb_is_connected; then
    ok "Уже подключён: $(nb_field 'NetBird IP')"
    confirm "Переподключить с другим ключом?" N || { pause; return 0; }
  fi
  hint "Setup-ключ создаётся в панели NetBird: Setup Keys → Create Setup Key. Скрипт его нигде не сохраняет."
  if confirm "Используешь свой сервер NetBird (self-hosted)?" N; then
    ask_re "Management URL (например https://netbird.example.com:443)" "" '^https?://.+' "Нужен адрес вида https://хост:порт."
    url=$ASK_RESULT
    if ! nb_valid_url "$url"; then err "Некорректный адрес Management URL."; pause; return 1; fi
  fi
  ui_flush_input
  IFS= read -r -s -p "  Setup-ключ (ввод скрыт): " key || { echo; return 1; }
  echo
  key="$(trim "$key")"
  if ! nb_valid_key "$key"; then
    err "Это не похоже на setup-ключ (нужны латиница, цифры и дефисы, 16–80 символов)."
    key=""; pause; return 1
  fi
  if ! nb_service_active; then
    info "Служба netbird не запущена — запускаю."
    netbird service install >/dev/null 2>&1
    netbird service start >/dev/null 2>&1
    sleep 2
  fi
  step "Подключаюсь (до 90 секунд)"
  ( export NB_SETUP_KEY="$key"; if [[ -n $url ]]; then export NB_MANAGEMENT_URL="$url"; fi; exec timeout 90 netbird up )
  rc=$?
  key=""
  if (( rc != 0 )); then
    err "netbird up завершился с ошибкой (код $rc). Проверь ключ (срок, лимит использований) и адрес сервера."
    log ERROR "netbird up: код $rc"
    pause; return 1
  fi
  for _ in 1 2 3 4 5 6 7 8; do
    nb_collect
    nb_is_connected && break
    sleep 1
  done
  if nb_is_connected; then
    ok "Подключено. NetBird IP: $(nb_field 'NetBird IP')"
    log INFO "NetBird подключён"
  else
    warn "Команда выполнена, но связь с Management ещё не установлена. Проверь: netbird status"
  fi
  pause
}

mod_nb_status() {
  header "NetBird: статус"
  if ! nb_installed; then warn "NetBird не установлен."; pause; return 0; fi
  nb_collect
  ui_kv "Версия" "$(nb_version)" 11
  ui_kv "Служба" "$(systemctl is-active netbird 2>/dev/null) / автозапуск: $(systemctl is-enabled netbird 2>/dev/null)" 11
  if nb_is_connected; then ui_kv "Сеть" "${C_GREEN}подключён${C_RESET}" 11; else ui_kv "Сеть" "${C_YELLOW}не подключён${C_RESET}" 11; fi
  ui_kv "Management" "$(nb_field Management)" 11
  ui_kv "Signal" "$(nb_field Signal)" 11
  ui_kv "NetBird IP" "$(nb_field 'NetBird IP')" 11
  ui_kv "Интерфейс" "$(nb_iface)" 11
  ui_kv "Пиры" "$(nb_field 'Peers count')" 11
  echo
  if confirm "Показать подробный вывод netbird status -d?" N; then timeout 10 netbird status -d 2>&1 | show_paged; fi
  pause
}

mod_nb_toggle() {
  header "NetBird: отключить / подключить"
  if ! nb_installed; then err "NetBird не установлен."; pause; return 1; fi
  nb_collect
  if nb_is_connected; then
    warn "Отключение разорвёт доступ к серверу через NetBird. Если SSH закрыт для интернета — ты потеряешь доступ."
    confirm "Отключить NetBird (netbird down)?" N || { info "Отменено."; pause; return 0; }
    if netbird down; then ok "NetBird отключён."; else err "Не удалось выполнить netbird down."; fi
  else
    info "Подключаю с сохранёнными данными (netbird up)."
    if timeout 60 netbird up; then ok "NetBird подключён."; else err "Не удалось подключиться — используй «Подключить к сети» с setup-ключом."; fi
  fi
  pause
}

mod_nb_update() {
  local before after
  header "NetBird: обновление"
  if ! nb_installed; then err "NetBird не установлен."; pause; return 1; fi
  before="$(nb_version)"
  info "Сейчас: $before"
  confirm "Обновить NetBird?" Y || { info "Отменено."; pause; return 0; }
  if nb_is_package; then
    apt_update_once || { pause; return 1; }
    if ! apt_run install --only-upgrade -y -q netbird; then err "Не удалось обновить пакет netbird."; pause; return 1; fi
    systemctl restart netbird 2>/dev/null
  else
    ensure_curl || { pause; return 1; }
    local tmp
    tmp="$(mktemp)"
    if ! download "$NETBIRD_INSTALL_URL" "$tmp"; then err "Не удалось скачать установщик."; rm -f "$tmp"; pause; return 1; fi
    netbird down >/dev/null 2>&1
    sh "$tmp" --update
    rm -f "$tmp"
    netbird up >/dev/null 2>&1
  fi
  after="$(nb_version)"
  if [[ $before == "$after" ]]; then ok "Установлена актуальная версия: $after"; else ok "Обновлено: $before → $after"; fi
  pause
}

mod_nb_logs() {
  header "NetBird: журнал"
  if ! cmd_exists journalctl; then err "journalctl недоступен."; pause; return 1; fi
  menu_item 1 "Последние 100 записей"
  menu_item 2 "В реальном времени (Ctrl+C — выход)"
  menu_item 0 "Назад"
  echo; read_choice
  case $CHOICE in
    1) journalctl -u netbird -n 100 --no-pager 2>&1 | show_paged; pause ;;
    2) run_interruptible journalctl -u netbird -n 50 -f; pause ;;
  esac
}

mod_nb_uninstall() {
  local iface p restricted=0 rc
  local -a sshp=()
  header "NetBird: удаление"
  if ! nb_installed; then warn "NetBird не установлен."; pause; return 0; fi
  iface="$(nb_iface)"
  local detected
  detected="$(ssh_access_ports)" || { err "Не удалось проверить SSH-порты — удаление отменено."; pause; return 1; }
  read -r -a sshp <<<"$detected"
  for p in "${sshp[@]}"; do
    rc=0; nb_ssh_public "$p" || rc=$?
    if (( rc != 0 )); then restricted=1; fi
  done
  if (( restricted )); then
    err "Публичный доступ SSH не подтверждён — удаление NetBird отменено."
    hint "Сначала проверь независимый вход и правила UFW; при необходимости используй «Откатить»."
    pause; return 1
  fi
  warn "NetBird будет остановлен и удалён вместе со службой."
  confirm_word "Удалить NetBird?" "да" || { info "Отменено."; pause; return 0; }
  netbird down >/dev/null 2>&1
  netbird service stop >/dev/null 2>&1
  netbird service uninstall >/dev/null 2>&1
  if nb_is_package; then
    apt_run remove --purge -y -q netbird || err "Не удалось удалить пакет netbird."
  else
    rm -f "$(command -v netbird)" && ok "Файл netbird удалён."
  fi
  if [[ -n $iface ]]; then
    for p in "${sshp[@]}"; do ufw --force delete allow in on "$iface" to any port "$p" proto tcp >/dev/null 2>&1; done
  fi
  if confirm "Удалить ещё и данные клиента (/etc/netbird, /var/lib/netbird)?" N; then rm -rf /etc/netbird /var/lib/netbird; ok "Данные удалены."; fi
  if nb_installed; then err "Команда netbird всё ещё найдена — проверь вручную."; else ok "NetBird удалён."; fi
  log INFO "NetBird удалён"
  pause
}

menu_netbird() {
  local s
  while true; do
    header "NetBird"
    s="$(nb_summary)"
    ui_kv "Состояние" "$(badge "${s%%|*}" "${s#*|}")" 11
    echo
    menu_item 1 "Статус"
    menu_item 2 "Установить"
    menu_item 3 "Подключить к сети (setup-ключ)"
    menu_item 4 "Отключить / подключить снова"
    menu_item 5 "SSH только через NetBird"
    menu_item 6 "Обновить"
    menu_item 7 "Журнал"
    menu_item 8 "Удалить"
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      1) mod_nb_status ;;
      2) mod_nb_install ;;
      3) mod_nb_connect ;;
      4) mod_nb_toggle ;;
      5) mod_nb_ssh ;;
      6) mod_nb_update ;;
      7) mod_nb_logs ;;
      8) mod_nb_uninstall ;;
      0) return 0 ;;
      *) warn "Нет такого пункта."; sleep 1 ;;
    esac
  done
}

# ══════════════════════════ Storage Analyzer ══════════════════════════
# Не просто «диск заполнен на 87%», а «куда именно ушло место»: топ каталогов (проводник с заходом внутрь),
# журнал systemd, логи, Docker (образы, тома, логи контейнеров), старые ядра, кэш apt, snap, дампы.
# Очистка только безопасных категорий и только с предпросмотром и подтверждением. Тома Docker и
# произвольные файлы автоматически НЕ удаляются: в них может быть то, что тебе нужно.

ST_LOG_DIR="${VPSMENU_ST_LOG_DIR:-/var/log}"
ST_APT_CACHE="${VPSMENU_ST_APT_CACHE:-/var/cache/apt/archives}"
ST_DOCKER_DIR="${VPSMENU_ST_DOCKER_DIR:-/var/lib/docker/containers}"
ST_SNAP_DIR="${VPSMENU_ST_SNAP_DIR:-/var/lib/snapd/snaps}"
ST_CRASH_DIRS="${VPSMENU_ST_CRASH_DIRS:-/var/crash /var/lib/systemd/coredump}"
ST_DU_TIMEOUT="${VPSMENU_ST_DU_TIMEOUT:-60}"
ST_REPORT_DIR="${VPSMENU_ST_REPORT_DIR:-/var/backups/vpsmenu}"
ST_JOURNAL_KEEP="200M"
ST_LOG_AGE_DAYS=14
ST_CRASH_AGE_DAYS=7

declare -a ST_ROWS=() ST_INODE_ROWS=() ST_PLAN_IDS=() ST_PLAN_TITLES=() ST_PLAN_EST=()
ST_REPORT_PATH=""
ST_TOTAL_KB=0
ST_PARTIAL=0

# ── Измерения ───────────────────────────────────────────────────────────────
st_avail_kb() { df -Pk / 2>/dev/null | awk 'NR == 2 {print $4}'; }

st_inode_scan() { # заполняет ST_INODE_ROWS: «процент|использовано|всего|точка|устройство»
  local fs total used pct mount
  ST_INODE_ROWS=()
  while read -r fs total used _ pct mount; do
    [[ $total =~ ^[0-9]+$ && $used =~ ^[0-9]+$ ]] || continue
    pct=${pct%\%}
    [[ $pct =~ ^[0-9]+$ ]] || continue
    ST_INODE_ROWS+=("$pct|$used|$total|$mount|$fs")
  done < <(df -Pi -x tmpfs -x devtmpfs -x squashfs -x overlay -x efivarfs 2>/dev/null | tail -n +2)
}

st_report_generate() { # формирует диагностический отчёт; путь возвращает в ST_REPORT_PATH
  local stamp
  ST_REPORT_PATH=""
  mkdir -p "$ST_REPORT_DIR" || return 1
  stamp="$(date +%Y%m%d-%H%M%S)"
  ST_REPORT_PATH="$ST_REPORT_DIR/storage-$stamp-${BASHPID}.txt"
  if ! {
    printf 'VPSMENU STORAGE ANALYZER REPORT\n'
    printf 'Date: %s\n' "$(date -Is 2>/dev/null || date)"
    printf '\n[FILESYSTEMS: SPACE]\n'
    df -PTk -x tmpfs -x devtmpfs -x squashfs -x overlay -x efivarfs 2>&1
    printf '\n[FILESYSTEMS: INODES]\n'
    df -Pi -x tmpfs -x devtmpfs -x squashfs -x overlay -x efivarfs 2>&1
    printf '\n[LARGEST DIRECTORIES: /]\n'
    timeout "$ST_DU_TIMEOUT" du -x -k -d 1 / 2>/dev/null | sort -rn | head -n 10
    printf '\n[DOCKER STORAGE]\n'
    if st_docker_ok; then timeout 15 docker system df 2>&1; else printf 'Docker unavailable or inactive\n'; fi
  } >"$ST_REPORT_PATH"; then
    rm -f "$ST_REPORT_PATH"
    ST_REPORT_PATH=""
    return 1
  fi
  chmod 600 "$ST_REPORT_PATH" || { rm -f "$ST_REPORT_PATH"; ST_REPORT_PATH=""; return 1; }
  return 0
}

st_dir_kb() { # размер каталога в КБ (0, если каталога нет)
  local v
  [[ -d $1 ]] || { echo 0; return 0; }
  v="$(du -sk -x "$1" 2>/dev/null | awk '{print $1}')"
  echo "${v:-0}"
}

st_du_scan() { # st_du_scan КАТАЛОГ [N] → ST_TOTAL_KB, ST_ROWS («КБ|путь», крупные первыми), ST_PARTIAL=1, если du не уложился во время
  local d=${1%/} n=${2:-9} out rc kb path sum=0
  [[ -n $d ]] || d=/
  ST_ROWS=(); ST_TOTAL_KB=0; ST_PARTIAL=0
  out="$(timeout "$ST_DU_TIMEOUT" du -x -k -d 1 "$d" 2>/dev/null)"
  rc=$?
  if (( rc != 0 )); then ST_PARTIAL=1; fi
  while IFS=$'\t' read -r kb path; do
    [[ $kb =~ ^[0-9]+$ ]] || continue
    if [[ $path == "$d" ]]; then ST_TOTAL_KB=$kb; continue; fi
    ST_ROWS+=("$kb|$path")
    sum=$(( sum + kb ))
  done <<<"$out"
  if (( ${#ST_ROWS[@]} > 0 )); then
    mapfile -t ST_ROWS < <(printf '%s\n' "${ST_ROWS[@]}" | sort -t'|' -k1,1nr | head -n "$n")
  fi
  if (( ST_TOTAL_KB == 0 )); then ST_TOTAL_KB=$sum; fi
}

st_journal_kb() { # размер журнала systemd в КБ (разбор «take up 1.4G in the file system»)
  local out v u int frac tenths
  cmd_exists journalctl || { echo 0; return 0; }
  out="$(journalctl --disk-usage 2>/dev/null)"
  v="$(grep -oE '[0-9]+(\.[0-9]+)?[KMGT]' <<<"$out" | head -n 1)"
  [[ -n $v ]] || { echo 0; return 0; }
  u=${v: -1}; v=${v%?}
  int=${v%%.*}
  frac=0
  if [[ $v == *.* ]]; then frac=${v#*.}; frac=${frac:0:1}; fi
  tenths=$(( 10#$int * 10 + 10#$frac ))
  case $u in
    K) echo $(( tenths / 10 )) ;;
    M) echo $(( tenths * 1024 / 10 )) ;;
    G) echo $(( tenths * 1048576 / 10 )) ;;
    T) echo $(( tenths * 1073741824 / 10 )) ;;
  esac
}

st_logs_rotated_list() { # старые архивы журналов: «байты<TAB>путь»
  [[ -d $ST_LOG_DIR ]] || return 0
  find "$ST_LOG_DIR" -xdev -type f \( -name '*.gz' -o -name '*.xz' -o -name '*.bz2' -o -name '*.zst' -o -name '*.old' -o -regex '.*\.[0-9]+' \) \
    -mtime +"$ST_LOG_AGE_DAYS" -printf '%s\t%p\n' 2>/dev/null
}

st_logs_big_list() { # st_logs_big_list МИН_МБ [N] — крупные файлы в каталоге журналов: «байты<TAB>путь»
  [[ -d $ST_LOG_DIR ]] || return 0
  find "$ST_LOG_DIR" -xdev -type f -size +"${1:-50}"M -printf '%s\t%p\n' 2>/dev/null | sort -rn | head -n "${2:-9}"
}

st_sum_bytes_kb() { awk -F'\t' '{s += $1} END {printf "%d", s / 1024}'; }

st_docker_ok() { cmd_exists docker && service_active docker; }

st_docker_names() { # «ID имя» всех контейнеров (для расшифровки каталогов логов)
  timeout 8 docker ps -a --format '{{.ID}} {{.Names}}' 2>/dev/null
}

st_docker_logs_list() { # «байты<TAB>имя<TAB>путь» логов контейнеров, крупные первыми
  local f dir id size name names
  local -A by_id=()
  [[ -d $ST_DOCKER_DIR ]] || return 0
  names="$(st_docker_names)"
  while read -r id name; do
    [[ -n $id && -n $name ]] && by_id[$id]=$name
  done <<<"$names"
  for f in "$ST_DOCKER_DIR"/*/*-json.log; do
    dir=${f%/*}
    [[ -f $f && ! -L $f && ! -L $dir ]] || continue
    id=${dir##*/}; id=${id:0:12}
    size="$(stat -c %s "$f" 2>/dev/null)" || continue
    printf '%s\t%s\t%s\n' "$size" "${by_id[$id]:-$id}" "$f"
  done | sort -rn
}

st_autoremove_sim() {
  local out
  out="$(LC_ALL=C timeout 15 apt-get -s autoremove 2>/dev/null)" || return 1
  awk '/^Remv /' <<<"$out"
}

st_old_kernels() { # «КБ<TAB>пакет» для устаревших ядер и их заголовков (то, что снимет autoremove)
  local pkg
  cmd_exists apt-get || return 0
  while read -r _ pkg _; do
    [[ $pkg == linux-image-* || $pkg == linux-modules-* || $pkg == linux-headers-* || $pkg == linux-tools-* ]] || continue
    printf '%s\t%s\n' "$(dpkg-query -W -f='${Installed-Size}' "$pkg" 2>/dev/null || echo 0)" "$pkg"
  done < <(st_autoremove_sim)
}

st_snap_old_list() { # отключённые (старые) ревизии snap: «КБ<TAB>имя<TAB>ревизия»
  local name ver rev rest sz
  cmd_exists snap || return 0
  while read -r name ver rev rest; do
    [[ $rest == *disabled* ]] || continue
    sz=0
    if [[ -f $ST_SNAP_DIR/${name}_${rev}.snap ]]; then sz=$(( $(stat -c %s "$ST_SNAP_DIR/${name}_${rev}.snap") / 1024 )); fi
    printf '%s\t%s\t%s\n' "$sz" "$name" "$rev"
  done < <(snap list --all 2>/dev/null | tail -n +2)
}

st_crash_list() { # старые дампы: «байты<TAB>путь»
  local d
  for d in $ST_CRASH_DIRS; do
    [[ -d $d ]] || continue
    find "$d" -xdev -type f -mtime +"$ST_CRASH_AGE_DAYS" -printf '%s\t%p\n' 2>/dev/null
  done
}

st_hint_for() { # подсказка по известному «тяжёлому» каталогу
  case $1 in
    /var/lib/docker*|/var/lib/containerd*) echo "Docker: образы, тома, логи (раздел «Docker: образы, тома, логи»)" ;;
    /var/log*)            echo "журналы: архивы и большие файлы можно почистить" ;;
    /var/cache*)          echo "кэши (в основном apt)" ;;
    /var/lib/snapd*|/snap*) echo "snap: старые ревизии можно удалить" ;;
    /var/lib/apt*|/var/lib/dpkg*) echo "база пакетов — не трогать" ;;
    /swapfile|*/swapfile) echo "swap-файл" ;;
    /home*)               echo "домашние каталоги пользователей" ;;
    /usr*)                echo "установленные программы" ;;
    /opt*)                echo "сторонние приложения (в том числе Remnanode)" ;;
    /tmp*|/var/tmp*)      echo "временные файлы" ;;
  esac
}

st_path_under_dir() { # st_path_under_dir ФАЙЛ КАТАЛОГ — обычный файл внутри каталога после разрешения ссылок
  local file=$1 base=$2 real_file real_base
  [[ -f $file && ! -L $file && -d $base ]] || return 1
  real_file="$(readlink -f -- "$file" 2>/dev/null)" || return 1
  real_base="$(readlink -f -- "$base" 2>/dev/null)" || return 1
  [[ -n $real_file && -n $real_base && $real_file == "$real_base/"* ]]
}

st_path_allowed() { # путь, который можно обнулять: только обычные файлы журналов и Docker JSON-логов
  local f=$1 parent
  st_path_under_dir "$f" "$ST_LOG_DIR" && return 0

  # Docker JSON-лог должен лежать непосредственно в каталоге конкретного контейнера.
  case ${f##*/} in *-json.log) ;; *) return 1 ;; esac
  parent="$(dirname -- "$f")"
  [[ "$(dirname -- "$parent")" == "$ST_DOCKER_DIR" ]] || return 1
  st_path_under_dir "$f" "$ST_DOCKER_DIR"
}

st_freed_report() { # st_freed_report ДО_КБ — сколько места освободилось по данным df
  local before=$1 after
  after="$(st_avail_kb)"
  if [[ $after =~ ^[0-9]+$ && $before =~ ^[0-9]+$ ]]; then
    if (( after > before )); then ok "Освободилось: $(ui_human_kb $(( after - before ))) (свободно теперь $(ui_human_kb "$after"))"
    else info "Свободного места: $(ui_human_kb "$after") (заметного изменения нет — удалённые файлы могли быть заняты процессами)"; fi
  fi
}

# ── Обзор: куда ушло место ──────────────────────────────────────────────────
st_overview_render() {
  local kb path pct shown=0 line jkb rkb rcount docker_kb ak kern_kb kcount snap_kb scount crash_kb name size used mnt t total active recl fs fstype
  local -a rows=()
  local snapshot
  ui_section "Диски и файловые системы"
  while read -r fs fstype size used _ pct mnt; do
    pct=${pct%\%}
    [[ $pct =~ ^[0-9]+$ ]] || continue
    ui_meter "$(ui_trunc "$mnt ($fstype)" 18)" "$pct" "$(ui_human_kb "$used") / $(ui_human_kb "$size")"
  done < <(df -PTk -x tmpfs -x devtmpfs -x squashfs -x overlay -x efivarfs 2>/dev/null | tail -n +2 | head -n 6)

  ui_section "Использование inode"
  st_inode_scan
  if (( ${#ST_INODE_ROWS[@]} == 0 )); then
    info "Нет данных об inode."
  else
    for line in "${ST_INODE_ROWS[@]}"; do
      IFS='|' read -r pct used size mnt fs <<<"$line"
      if (( pct >= 85 )); then
        ui_line warn "$mnt ($fs): $pct% · $used / $size inode"
      else
        ui_kv "$mnt" "$pct% · $used / $size inode" 18
      fi
    done
  fi

  ui_section "Самые большие каталоги (/)"
  st_du_scan / 10
  if (( ST_PARTIAL )); then ui_line warn "Диск большой: подсчёт остановлен по времени (${ST_DU_TIMEOUT} с), результат неполный"; fi
  for line in "${ST_ROWS[@]}"; do
    kb=${line%%|*}; path=${line#*|}
    pct=0; if (( ST_TOTAL_KB > 0 )); then pct=$(( 100 * kb / ST_TOTAL_KB )); fi
    ui_meter "$path" "$pct" "$(ui_human_kb "$kb")"
    line="$(st_hint_for "$path")"
    if [[ -n $line && $shown -lt 4 ]]; then hint "↳ $line"; shown=$(( shown + 1 )); fi
  done

  ui_section "Что можно почистить"
  jkb="$(st_journal_kb)"
  ui_kv "Журнал" "$(ui_human_kb "$jkb") ${C_DIM}systemd (journalctl)${C_RESET}" 11
  snapshot="$(st_logs_rotated_list)"
  read -r rkb rcount < <(awk -F '\t' 'NF {s+=$1;n++} END {printf "%d %d\n",s/1024,n}' <<<"$snapshot")
  ui_kv "Логи" "архивы старше ${ST_LOG_AGE_DAYS} дн.: $(ui_human_kb "${rkb:-0}") ${C_DIM}($rcount файлов)${C_RESET}" 11
  mapfile -t rows < <(st_logs_big_list 50 3)
  for line in "${rows[@]}"; do
    [[ -n $line ]] || continue
    ui_kv "$(ui_human_kb $(( ${line%%$'\t'*} / 1024 )))" "${line#*$'\t'}" 11
  done
  if st_docker_ok; then
    timeout 15 docker system df --format '{{.Type}}|{{.TotalCount}}|{{.Active}}|{{.Size}}|{{.Reclaimable}}' 2>/dev/null | while IFS='|' read -r t total active size recl; do
      ui_kv "Docker" "$t: $total шт., активных $active · $size · освобождаемо $recl" 11
    done
    snapshot="$(st_docker_logs_list)"
    docker_kb="$(st_sum_bytes_kb <<<"$snapshot")"
    if (( ${docker_kb:-0} > 0 )); then
      name="$(awk -F '\t' 'NR==1 {print $2}' <<<"$snapshot")"
      ui_kv "Docker" "логи контейнеров: $(ui_human_kb "$docker_kb") ${C_DIM}(больше всего у «$name»)${C_RESET}" 11
    fi
  else
    ui_kv "Docker" "${C_DIM}не запущен или не установлен${C_RESET}" 11
  fi
  ak="$(st_dir_kb "$ST_APT_CACHE")"
  ui_kv "Кэш apt" "$(ui_human_kb "$ak")" 11
  snapshot="$(st_old_kernels)"
  read -r kern_kb kcount < <(awk -F '\t' 'NF {s+=$1;n++} END {printf "%d %d\n",s,n}' <<<"$snapshot")
  ui_kv "Ядра" "устаревших пакетов: $kcount · $(ui_human_kb "${kern_kb:-0}") ${C_DIM}(снимет autoremove)${C_RESET}" 11
  if cmd_exists snap; then
    snapshot="$(st_snap_old_list)"
    read -r snap_kb scount < <(awk -F '\t' 'NF {s+=$1;n++} END {printf "%d %d\n",s,n}' <<<"$snapshot")
    ui_kv "Snap" "старых ревизий: $scount · $(ui_human_kb "${snap_kb:-0}")" 11
  fi
  crash_kb="$(st_crash_list | st_sum_bytes_kb)"
  ui_kv "Дампы" "$(ui_human_kb "${crash_kb:-0}") ${C_DIM}(старше ${ST_CRASH_AGE_DAYS} дн.)${C_RESET}" 11
  echo
  hint "Освободить безопасно: пункт «Безопасная очистка». Тома Docker и свои файлы скрипт сам не удаляет."
}

mod_st_overview() {
  header "Куда ушло место"
  if [[ -t 1 ]]; then printf '  %sсчитаю размеры (на большом диске до минуты)…%s\n' "$C_DIM" "$C_RESET"; fi
  st_overview_render
  pause
}

# ── Проводник по размерам ───────────────────────────────────────────────────
st_explore() { # st_explore [КАТАЛОГ] — цифра: зайти, u: вверх, q: назад
  local dir=${1:-/} scan=1 key rest line kb path pct i hintt
  while true; do
    if (( scan )); then
      header "Проводник: $dir"
      if [[ -t 1 ]]; then printf '  %sсчитаю размеры…%s' "$C_DIM" "$C_RESET"; fi
      st_du_scan "$dir" 9
      if [[ -t 1 ]]; then printf '\r\e[K'; fi
      scan=0
    fi
    header "Проводник: $dir"
    ui_kv "Всего" "$(ui_human_kb "$ST_TOTAL_KB")" 10
    if (( ST_PARTIAL )); then ui_line warn "Подсчёт остановлен по времени — результат неполный"; fi
    echo
    if (( ${#ST_ROWS[@]} == 0 )); then printf '  %sвнутри нет вложенных каталогов или файлов%s\n' "$C_DIM" "$C_RESET"; fi
    for i in "${!ST_ROWS[@]}"; do
      line=${ST_ROWS[$i]}; kb=${line%%|*}; path=${line#*|}
      pct=0; if (( ST_TOTAL_KB > 0 )); then pct=$(( 100 * kb / ST_TOTAL_KB )); fi
      ui_numbered "$((i+1))" "$path"
      ui_wrap "    " "$(ui_bar "$pct" 8) $pct% · $(ui_human_kb "$kb")" "    "
      hintt="$(st_hint_for "$path")"
      if [[ -n $hintt ]]; then hint "↳ $hintt"; fi
    done
    echo
    hint "1–9 зайти · u вверх · q назад"
    printf '  %s❯%s ' "$C_ACCENT" "$C_RESET"
    IFS= read -rsn1 key || { echo; return 0; }
    case $key in
      [1-9])
        i=$(( key - 1 ))
        if (( i < ${#ST_ROWS[@]} )); then
          path=${ST_ROWS[$i]#*|}
          if [[ -d $path ]]; then dir=$path; scan=1; else echo; warn "Это файл, а не каталог: $path"; sleep 1; fi
        fi
        ;;
      u|U|г|Г)
        if [[ $dir != / ]]; then dir="$(dirname "$dir")"; scan=1; fi
        ;;
      q|Q|0|й|Й) echo; return 0 ;;
      $'\e')
        rest=""
        IFS= read -rsn2 -t 0.05 rest || true
        while IFS= read -rsn1 -t 0.005 _; do :; done
        case $rest in
          "[D") if [[ $dir != / ]]; then dir="$(dirname "$dir")"; scan=1; fi ;;
          "")   echo; return 0 ;;
        esac
        ;;
    esac
  done
}

# ── Безопасная очистка ──────────────────────────────────────────────────────
st_plan_add() { ST_PLAN_IDS+=("$1"); ST_PLAN_TITLES+=("$2"); ST_PLAN_EST+=("$3"); }

st_keep_kb() { # ST_JOURNAL_KEEP (например 200M) в КБ
  case $ST_JOURNAL_KEEP in
    *G) echo $(( ${ST_JOURNAL_KEEP%G} * 1048576 )) ;;
    *M) echo $(( ${ST_JOURNAL_KEEP%M} * 1024 )) ;;
    *K) echo "${ST_JOURNAL_KEEP%K}" ;;
    *)  echo 0 ;;
  esac
}

st_safe_plan() { # собирает план безопасной очистки с оценками (КБ; -1 — неизвестно)
  local v keep
  ST_PLAN_IDS=(); ST_PLAN_TITLES=(); ST_PLAN_EST=()
  v="$(st_dir_kb "$ST_APT_CACHE")"
  if (( v > 0 )); then st_plan_add apt "Кэш apt (apt-get clean)" "$v"; fi
  v="$(st_journal_kb)"; keep="$(st_keep_kb)"
  if (( v > keep )); then st_plan_add journal "Журнал systemd: оставить $ST_JOURNAL_KEEP" "$(( v - keep ))"; fi
  v="$(st_logs_rotated_list | st_sum_bytes_kb)"
  if (( ${v:-0} > 0 )); then st_plan_add logs "Архивы журналов старше $ST_LOG_AGE_DAYS дн. в $ST_LOG_DIR" "$v"; fi
  v="$(st_snap_old_list | awk -F'\t' '{s += $1} END {printf "%d", s}')"
  if (( ${v:-0} > 0 )); then st_plan_add snap "Старые ревизии snap" "$v"; fi
  v="$(st_crash_list | st_sum_bytes_kb)"
  if (( ${v:-0} > 0 )); then st_plan_add crash "Дампы падений старше $ST_CRASH_AGE_DAYS дн." "$v"; fi
  if st_docker_ok; then st_plan_add docker "Docker: неиспользуемые («висячие») образы и кэш сборки" "-1"; fi
}

st_do_step() { # st_do_step ИДЕНТИФИКАТОР
  local name rev
  case $1 in
    apt)     apt-get clean ;;
    journal) journalctl --vacuum-size="$ST_JOURNAL_KEEP" ;;
    logs)
      find "$ST_LOG_DIR" -xdev -type f \( -name '*.gz' -o -name '*.xz' -o -name '*.bz2' -o -name '*.zst' -o -name '*.old' -o -regex '.*\.[0-9]+' \) \
        -mtime +"$ST_LOG_AGE_DAYS" -delete ;;
    snap)
      while IFS=$'\t' read -r _ name rev; do
        [[ -n $name ]] && snap remove "$name" --revision="$rev"
      done < <(st_snap_old_list) ;;
    crash)
      for name in $ST_CRASH_DIRS; do
        [[ -d $name ]] && find "$name" -xdev -type f -mtime +"$ST_CRASH_AGE_DAYS" -delete
      done ;;
    docker)
      docker image prune -f && docker builder prune -f ;;
    *) return 1 ;;
  esac
}

mod_st_safe_clean() {
  local i before total=0 est
  header "Безопасная очистка"
  st_safe_plan
  if (( ${#ST_PLAN_IDS[@]} == 0 )); then ok "Безопасно чистить пока нечего."; pause; return 0; fi
  info "Предпросмотр: что будет очищено"
  echo
  for i in "${!ST_PLAN_IDS[@]}"; do
    est=${ST_PLAN_EST[$i]}
    if (( est >= 0 )); then
      ui_line ok "${ST_PLAN_TITLES[$i]} · $(ui_human_kb "$est")"
      total=$(( total + est ))
    else
      ui_line ok "${ST_PLAN_TITLES[$i]} · по данным Docker"
    fi
  done
  echo
  ui_kv "Освободится" "Ориентировочно $(ui_human_kb "$total") и дополнительно в Docker" 12
  hint "Не затрагиваются: тома Docker, остановленные контейнеры, старые ядра, ваши файлы."
  echo
  confirm "Выполнить очистку?" N || { info "Отменено."; pause; return 0; }
  before="$(st_avail_kb)"
  for i in "${!ST_PLAN_IDS[@]}"; do
    step "${ST_PLAN_TITLES[$i]}"
    if st_do_step "${ST_PLAN_IDS[$i]}" >/dev/null 2>&1; then ok "Готово."; else err "Шаг завершился с ошибкой — продолжаю со следующим."; fi
  done
  log INFO "Безопасная очистка выполнена"
  echo
  st_freed_report "$before"
  pause
}

# ── Очистка по категориям ───────────────────────────────────────────────────
st_pick_file() { # st_pick_file «байты<TAB>[имя<TAB>]путь»… → $ST_PICKED (последнее поле строки); код 1 — отмена
  local -a lines=("$@")
  local i line sz label n
  ST_PICKED=""
  if (( ${#lines[@]} == 0 )); then warn "Подходящих файлов нет."; return 1; fi
  for i in "${!lines[@]}"; do
    if (( i >= 9 )); then break; fi
    line=${lines[$i]}
    sz=${line%%$'\t'*}
    label=${line#*$'\t'}
    menu_item "$(( i + 1 ))" "$(ui_human_kb $(( sz / 1024 ))) · ${label//$'\t'/  }"
  done
  menu_item 0 "Назад"
  echo; read_choice
  case $CHOICE in
    [1-9])
      n=$(( CHOICE - 1 ))
      if (( n < ${#lines[@]} && n < 9 )); then ST_PICKED=${lines[$n]##*$'\t'}; return 0; fi
      ;;
  esac
  return 1
}

st_truncate_file() { # st_truncate_file ПУТЬ — обнуляет файл (процесс продолжает писать в него)
  local f=$1 before
  if ! st_path_allowed "$f"; then err "Этот путь нельзя обнулять автоматически: $f"; return 1; fi
  before="$(stat -c %s "$f" 2>/dev/null)"
  if truncate -s 0 "$f"; then ok "Обнулён: $f (было $(ui_human_kb $(( ${before:-0} / 1024 ))))"; log INFO "Обнулён файл $f"; else err "Не удалось обнулить $f"; return 1; fi
}

mod_st_logs() {
  local -a rows=()
  local n kb
  while true; do
    header "Логи: архивы и большие файлы"
    kb="$(st_logs_rotated_list | st_sum_bytes_kb)"; n="$(st_logs_rotated_list | wc -l)"
    ui_kv "Архивы" "старше $ST_LOG_AGE_DAYS дн.: $n файлов · $(ui_human_kb "${kb:-0}")" 11
    ui_kv "Журнал" "systemd: $(ui_human_kb "$(st_journal_kb)")" 11
    echo
    menu_item 1 "Удалить старые архивы журналов (предпросмотр → подтверждение)"
    menu_item 2 "Обнулить крупный файл журнала (выбор из списка)"
    menu_item 3 "Журнал systemd: оставить только последнее (vacuum)"
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      1) mod_st_logs_rotated ;;
      2)
        header "Обнулить крупный файл журнала"
        hint "Файлы от 50 МБ в $ST_LOG_DIR. Содержимое будет потеряно, сам файл останется."
        mapfile -t rows < <(st_logs_big_list 50 9)
        if st_pick_file "${rows[@]}"; then
          warn "Будет обнулён: $ST_PICKED"
          if confirm "Обнулить?" N; then st_truncate_file "$ST_PICKED"; fi
        fi
        pause
        ;;
      3) mod_st_journal ;;
      0) return 0 ;;
      *) warn "Нет такого пункта."; sleep 1 ;;
    esac
  done
}

mod_st_logs_rotated() {
  local before kb n f
  header "Старые архивы журналов"
  kb="$(st_logs_rotated_list | st_sum_bytes_kb)"; n="$(st_logs_rotated_list | wc -l)"
  if (( n == 0 )); then ok "Архивов старше $ST_LOG_AGE_DAYS дн. нет."; pause; return 0; fi
  info "Будет удалено файлов: $n, около $(ui_human_kb "${kb:-0}"). Самые крупные:"
  st_logs_rotated_list | sort -rn | head -n 5 | while IFS=$'\t' read -r f path; do
    ui_kv "$(ui_human_kb $(( f / 1024 )))" "$path" 8
  done
  hint "Текущие (активные) журналы не затрагиваются."
  confirm "Удалить эти архивы?" N || { info "Отменено."; pause; return 0; }
  before="$(st_avail_kb)"
  if st_do_step logs; then ok "Архивы удалены."; else err "Не удалось удалить часть файлов."; fi
  st_freed_report "$before"
  pause
}

mod_st_journal() {
  local cur before
  header "Журнал systemd"
  cur="$(st_journal_kb)"
  info "Сейчас журнал занимает $(ui_human_kb "$cur")."
  hint "Старые записи удаляются, самые свежие остаются. Размер можно указать, например 200M, 500M, 1G."
  ask_re "Оставить не больше" "$ST_JOURNAL_KEEP" '^[1-9][0-9]*[MG]$' "Формат: 200M или 1G."
  ST_JOURNAL_KEEP=$ASK_RESULT
  confirm "Сжать журнал до $ST_JOURNAL_KEEP?" Y || { info "Отменено."; pause; return 0; }
  before="$(st_avail_kb)"
  if st_do_step journal >/dev/null 2>&1; then ok "Журнал сжат: теперь $(ui_human_kb "$(st_journal_kb)")."; else err "Не удалось выполнить vacuum."; fi
  st_freed_report "$before"
  pause
}

mod_st_docker() {
  local -a rows=()
  while true; do
    header "Docker: образы, тома, логи"
    if ! st_docker_ok; then err "Docker не установлен или не запущен."; pause; return 1; fi
    timeout 15 docker system df 2>/dev/null | sed 's/^/  /'
    echo
    local vols
    vols="$(timeout 10 docker volume ls -qf dangling=true 2>/dev/null | wc -l)"
    if (( vols > 0 )); then ui_line warn "Томов без контейнеров: $vols — я их не удаляю: в них могут быть данные (docker volume ls -f dangling=true)"; fi
    echo
    menu_item 1 "Обнулить крупный лог контейнера (выбор из списка)"
    menu_item 2 "Очистка образов и кэша (безопасная / глубокая)"
    menu_item 3 "Настроить ротацию логов (чтобы не росли снова)"
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      1)
        header "Обнулить лог контейнера"
        hint "Логи контейнеров от 1 МБ. Контейнер продолжит работать, история логов будет потеряна."
        mapfile -t rows < <(st_docker_logs_list | awk -F'\t' '$1 > 1048576' | head -n 9)
        if st_pick_file "${rows[@]}"; then
          warn "Будет обнулён лог: $ST_PICKED"
          if confirm "Обнулить?" N; then st_truncate_file "$ST_PICKED"; fi
        fi
        pause
        ;;
      2) mod_docker_cleanup ;;
      3) mod_docker_logrotate ;;
      0) return 0 ;;
      *) warn "Нет такого пункта."; sleep 1 ;;
    esac
  done
}

mod_st_packages() {
  local before n kb list pkg known=1 action="apt autoremove --purge"
  local -a flags=(--purge)
  if [[ $OS_ID == ubuntu && $OS_VERSION == 26.10 ]]; then
    action="apt autoremove"
    flags=(-o APT::Get::Purge=false)
  fi
  header "Пакеты: кэш apt и старые ядра"
  if [[ $action == "apt autoremove" ]]; then hint "Ubuntu 26.10: purge отключён для защиты общих файлов OpenSSH."; fi
  kb="$(st_dir_kb "$ST_APT_CACHE")"
  ui_kv "Кэш apt" "$(ui_human_kb "$kb")" 11
  list="$(st_autoremove_sim)" || known=0
  n="$(grep -c '^Remv' <<<"$list" || true)"
  if (( known )); then ui_kv "apt autoremove" "пакетов к удалению: $n" 11
  else warn "Не удалось получить список пакетов к удалению."; fi
  if (( n > 0 )); then
    while read -r _ pkg _; do
      [[ -n $pkg ]] && printf '    %s•%s %s\n' "$C_DIM" "$C_RESET" "$pkg"
    done <<<"$list"
  fi
  echo
  menu_item 1 "Очистить кэш apt (apt-get clean)"
  menu_item 2 "Удалить все пакеты из списка ($action)"
  menu_item 0 "Назад"
  echo; read_choice
  case $CHOICE in
    1)
      if confirm "Очистить кэш apt ($(ui_human_kb "$(st_dir_kb "$ST_APT_CACHE")"))?" Y; then
        before="$(st_avail_kb)"
        if st_do_step apt; then ok "Кэш apt очищен."; else err "Не удалось очистить кэш."; fi
        st_freed_report "$before"
      fi
      pause
      ;;
    2)
      if (( ! known )); then err "Список недоступен, удаление отменено."; pause; return 1; fi
      if (( n == 0 )); then ok "apt autoremove не предлагает пакетов к удалению."; pause; return 0; fi
      hint "Будут удалены все пакеты из списка выше, не только ядра. Apt сохраняет используемое ядро."
      if confirm "Выполнить $action для $n пакетов?" N; then
        before="$(st_avail_kb)"
        if apt_autoremove_safe "${flags[@]}"; then ok "Готово."; else err "apt autoremove отменён или завершился ошибкой."; fi
        st_freed_report "$before"
      fi
      pause
      ;;
  esac
}

mod_st_snap_crash() {
  local sn sk cn ck before
  header "Snap и дампы падений"
  sn="$(st_snap_old_list | wc -l)"; sk="$(st_snap_old_list | awk -F'\t' '{s += $1} END {printf "%d", s}')"
  cn="$(st_crash_list | wc -l)"; ck="$(st_crash_list | st_sum_bytes_kb)"
  if cmd_exists snap; then ui_kv "Snap" "старых ревизий: $sn · $(ui_human_kb "${sk:-0}")" 11; else ui_kv "Snap" "${C_DIM}не установлен${C_RESET}" 11; fi
  ui_kv "Дампы" "файлов старше ${ST_CRASH_AGE_DAYS} дн.: $cn · $(ui_human_kb "${ck:-0}")" 11
  echo
  menu_item 1 "Удалить старые ревизии snap"
  menu_item 2 "Удалить старые дампы падений"
  menu_item 0 "Назад"
  echo; read_choice
  case $CHOICE in
    1)
      if (( sn == 0 )); then ok "Старых ревизий snap нет."; pause; return 0; fi
      if confirm "Удалить $sn старых ревизий snap ($(ui_human_kb "${sk:-0}"))?" N; then
        before="$(st_avail_kb)"
        if st_do_step snap; then ok "Готово."; else err "Часть ревизий удалить не удалось."; fi
        st_freed_report "$before"
      fi
      pause
      ;;
    2)
      if (( cn == 0 )); then ok "Старых дампов нет."; pause; return 0; fi
      if confirm "Удалить $cn файлов дампов ($(ui_human_kb "${ck:-0}"))?" N; then
        before="$(st_avail_kb)"
        if st_do_step crash; then ok "Готово."; else err "Не удалось удалить часть файлов."; fi
        st_freed_report "$before"
      fi
      pause
      ;;
  esac
}

mod_st_report() {
  header "Отчёт анализатора хранилища"
  if st_report_generate; then
    ok "Отчёт сохранён: $ST_REPORT_PATH"
    hint "Права доступа: 600. В отчёте — файловые системы, inode, крупные каталоги и Docker."
  else
    err "Не удалось сформировать отчёт в $ST_REPORT_DIR."
  fi
  pause
}

mod_st_bigfiles() {
  local mb found
  header "Найти большие файлы"
  ask_re "Минимальный размер, МБ" "500" '^[1-9][0-9]{0,5}$' "Целое число мегабайт."
  mb=$ASK_RESULT
  if [[ -t 1 ]]; then printf '  %sищу файлы от %s МБ (до 90 с)…%s\n' "$C_DIM" "$mb" "$C_RESET"; fi
  found="$(timeout 90 find / -xdev -type f -size +"${mb}"M -printf '%s\t%p\n' 2>/dev/null | sort -rn | head -n 15)"
  if [[ -z $found ]]; then ok "Файлов от $mb МБ не найдено."; pause; return 0; fi
  echo
  while IFS=$'\t' read -r sz path; do
    ui_kv "$(ui_human_kb $(( sz / 1024 )))" "$path" 8
  done <<<"$found"
  echo
  hint "Удалять такие файлы автоматически я не берусь: это может быть база данных или образ."
  hint "Журналы можно обнулить в разделе «Логи», логи контейнеров — в «Docker: образы, тома, логи»."
  pause
}

menu_storage() {
  local av
  while true; do
    header "Анализ хранилища"
    av="$(df -P / 2>/dev/null | awk 'NR == 2 {gsub("%", "", $5); print $5}')"
    if [[ $av =~ ^[0-9]+$ ]]; then ui_meter "Диск /" "$av" "свободно $(ui_human_kb "$(st_avail_kb)")"; echo; fi
    menu_item 1 "Куда ушло место (обзор)"
    menu_item 2 "Проводник по каталогам (заходи по цифре)"
    menu_item 3 "Безопасная очистка (предпросмотр → подтверждение)"
    menu_item 4 "Логи: архивы, большие файлы, журнал systemd"
    menu_item 5 "Docker: образы, тома, логи контейнеров"
    menu_item 6 "Пакеты: кэш apt и старые ядра"
    menu_item 7 "Snap и дампы падений"
    menu_item 8 "Найти большие файлы"
    menu_item 9 "Сохранить диагностический отчёт"
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      1) mod_st_overview ;;
      2) st_explore / ;;
      3) mod_st_safe_clean ;;
      4) mod_st_logs ;;
      5) mod_st_docker ;;
      6) mod_st_packages ;;
      7) mod_st_snap_crash ;;
      8) mod_st_bigfiles ;;
      9) mod_st_report ;;
      0) return 0 ;;
      *) warn "Нет такого пункта."; sleep 1 ;;
    esac
  done
}

# ══════════════════════════ Анализ журналов ══════════════════════════
# Диагностика журналов. Модуль только читает логи и не меняет состояние сервера.

LA_REPORT_DIR=/var/backups/vpsmenu
LA_TIMEOUT=12
LA_SCAN_BUDGET=60
LA_DEADLINE=0
LA_PERIOD=24h
LA_PRIORITY=3
LA_RAW=
LA_GROUP_FILE=
LA_STATUS=
LA_SSH_OK=0
LA_SSH_FAIL=0

la_budget_remaining() {
  local remaining=$LA_TIMEOUT
  if (( LA_DEADLINE > 0 )); then
    remaining=$((LA_DEADLINE - SECONDS))
    (( remaining > 0 )) || return 1
    (( remaining <= LA_TIMEOUT )) || remaining=$LA_TIMEOUT
  fi
  printf '%s\n' "$remaining"
}

la_query() { # budget applies to external collection, not interactive context queries
  local limit
  limit="$(la_budget_remaining)" || return 124
  timeout -k 1 "$limit" "$@"
}

la_since() {
  case "$1" in
    1h) echo "1 hour ago" ;; 6h) echo "6 hours ago" ;; 24h) echo "24 hours ago" ;;
    3d) echo "3 days ago" ;; 7d) echo "7 days ago" ;; *) echo "24 hours ago" ;;
  esac
}

la_normalize_stream() {
  sed -E -e 's/[0-9]{1,3}(\.[0-9]{1,3}){3}/<IPV4>/g' \
    -e 's/([[:xdigit:]]{1,4}:){2,7}[[:xdigit:]]{0,4}/<IPV6>/g' \
    -e 's/(sshd(-session|-auth)?|sudo|dockerd|containerd|systemd)\[[0-9]+\]/\1[PID]/g' \
    -e 's/(pid|PID)[=: ]+[0-9]+/\1=<PID>/g' \
    -e 's/(port|PORT)[=: ]+[0-9]+/\1=<PORT>/g' \
    -e 's/(user|username)[=: ]+[^ ,;]+/\1=<USER>/g' \
    -e 's/for (invalid user|user) [^ ]+/for \1 <USER>/Ig'
}

la_normalize() { la_normalize_stream <<<"$1"; }

la_parse_lines() { # batch parsing: journal strips hostname, Docker strips timestamp only
  local src=$1 unit=$2 kind=$3 file=$4
  LA_PARSE_SRC="$src" LA_PARSE_UNIT="$unit" awk -v kind="$kind" -v priority="$LA_PRIORITY" '
    BEGIN {OFS="\t"; src=ENVIRON["LA_PARSE_SRC"]; unit=ENVIRON["LA_PARSE_UNIT"]}
    NF {
      ts=$1; body=$0
      sub(/^[^[:space:]]+[[:space:]]+/,"",body)
      if (kind=="journal") sub(/^[^[:space:]]+[[:space:]]+/,"",body)
      gsub(/[[:cntrl:]|]/," ",body)
      low=tolower(body)
      if (src=="system" && low ~ /sshd(-session|-auth)?(\[[0-9]+\])?:/) next
      if (kind=="docker" && low !~ /error|fatal|panic|failed|exception|critical/ &&
          (priority==3 || low !~ /warn(ing)?/)) next
      if (body!="") print src,unit,ts,body
    }
  ' "$file" >>"$LA_RAW"
}
la_collect_journal() {
  local src="$1" unit="$2" priority="$3" tmp rc
  shift 3
  if ! cmd_exists journalctl; then LA_STATUS="$LA_STATUS$src: unavailable"$'\n'; return 1; fi
  tmp="$(mktemp)" || { LA_STATUS="$LA_STATUS$src: temp-file error"$'\n'; return 1; }
  la_query journalctl --since "$(la_since "$LA_PERIOD")" --no-pager -o short-iso-precise -n 1500 -p "$priority" "$@" >"$tmp" 2>&1
  rc=$?
  if (( rc == 0 )); then
    if grep -qiE 'permission denied|access denied' "$tmp"; then LA_STATUS="$LA_STATUS$src: permission denied"$'\n'
    elif grep -qiE 'no journal files|journal files are not accessible' "$tmp"; then LA_STATUS="$LA_STATUS$src: unavailable"$'\n'
    elif [[ ! -s $tmp ]]; then LA_STATUS="$LA_STATUS$src: empty"$'\n'
    else
      if la_parse_lines "$src" "$unit" journal "$tmp"; then LA_STATUS+="$src: ok"$'\n'
      else LA_STATUS+="$src: parse failed"$'\n'; fi
    fi
  elif grep -qiE 'permission denied|access denied' "$tmp"; then LA_STATUS="$LA_STATUS$src: permission denied"$'\n'
  elif (( rc == 124 || rc == 137 )); then LA_STATUS="$LA_STATUS$src: timeout"$'\n'
  else LA_STATUS="$LA_STATUS$src: query failed (exit $rc)"$'\n'; fi
  rm -f "$tmp"
}
la_parse_ssh() {
  local file=$1 result ok_count fail_count details
  result="$(awk -v raw="$LA_RAW" '
    NF {
      ts=$1; body=$0
      sub(/^[^[:space:]]+[[:space:]]+/,"",body)
      sub(/^[^[:space:]]+[[:space:]]+/,"",body)
      gsub(/[[:cntrl:]|]/," ",body); low=tolower(body)
      if (low ~ /accepted (password|publickey|keyboard-interactive)/) {
        ok++; if(ok<=5) examples=examples "SSH accepted: " ts " " body "\n"
      } else if (low ~ /failed (password|publickey)|authentication failure|invalid user|maximum authentication attempts/) {
        fail++; printf "SSH\tsshd\t%s\t%s\n",ts,body >>raw
      }
    }
    END {printf "%d %d\n%s",ok,fail,examples}
  ' "$file")" || return 1
  read -r ok_count fail_count <<<"${result%%$'\n'*}"
  LA_SSH_OK=$ok_count; LA_SSH_FAIL=$fail_count
  if [[ $result == *$'\n'* ]]; then
    details=${result#*$'\n'}
    [[ -z $details ]] || LA_STATUS+="$details"$'\n'
  fi
}

la_collect_ssh() {
  local tmp rc
  if ! cmd_exists journalctl; then LA_STATUS="$LA_STATUS""SSH: unavailable"$'\n'; return; fi
  tmp="$(mktemp)" || { LA_STATUS="$LA_STATUS""SSH: temp-file error"$'\n'; return; }
  la_query journalctl --since "$(la_since "$LA_PERIOD")" --no-pager -o short-iso-precise -n 1500 -u ssh.service -u sshd.service -t sshd -t sshd-session -t sshd-auth >"$tmp" 2>&1
  rc=$?
  if (( rc == 0 )) && ! grep -qiE 'permission denied|access denied' "$tmp"; then
    if grep -qiE 'no journal files|journal files are not accessible' "$tmp"; then
      LA_STATUS+="SSH: unavailable"$'\n'
    elif [[ ! -s $tmp ]]; then
      LA_STATUS+="SSH: empty"$'\n'
    elif la_parse_ssh "$tmp"; then
      LA_STATUS+="SSH: проверено (успешных: $LA_SSH_OK; неудачных: $LA_SSH_FAIL)"$'\n'
    else
      LA_STATUS+="SSH: parse failed"$'\n'
    fi
  elif grep -qiE 'permission denied|access denied' "$tmp"; then LA_STATUS="$LA_STATUS""SSH: permission denied"$'\n'
  elif (( rc == 124 || rc == 137 )); then LA_STATUS="$LA_STATUS""SSH: timeout"$'\n'
  else LA_STATUS="$LA_STATUS""SSH: query failed (exit $rc)"$'\n'; fi
  rm -f "$tmp"
}
la_collect_systemd() {
  local tmp units unit rc count=0
  if ! cmd_exists systemctl || [[ ! -d /run/systemd/system ]]; then LA_STATUS="$LA_STATUS""systemd: unavailable"$'\n'; return; fi
  tmp="$(mktemp)" || { LA_STATUS="$LA_STATUS""systemd: temp-file error"$'\n'; return; }
  la_query systemctl --failed --type=service --no-legend --plain --no-pager >"$tmp" 2>&1
  rc=$?
  if (( rc != 0 )); then
    if grep -qiE 'permission denied|access denied' "$tmp"; then LA_STATUS="$LA_STATUS""systemd: permission denied"$'\n'
    elif (( rc == 124 || rc == 137 )); then LA_STATUS="$LA_STATUS""systemd: timeout"$'\n'
    else LA_STATUS="$LA_STATUS""systemd: query failed (exit $rc)"$'\n'; fi
    rm -f "$tmp"; return
  fi
  if grep -qiE 'permission denied|access denied' "$tmp"; then LA_STATUS="$LA_STATUS""systemd: permission denied"$'\n'; rm -f "$tmp"; return; fi
  units="$(awk 'NF {print $1}' "$tmp" | grep -E '^[A-Za-z0-9_.@:-]+\.service$' | head -n 10)"
  if [[ -z $units ]]; then
    LA_STATUS="$LA_STATUS""systemd failed units: none"$'\n'
  else
    while IFS= read -r unit; do
      [[ -n $unit ]] || continue
      count=$((count + 1))
      la_collect_journal systemd "$unit" "$LA_PRIORITY" -u "$unit"
    done <<<"$units"
    LA_STATUS="$LA_STATUS""systemd failed units: $count (limit 10)"$'\n'
  fi
  rm -f "$tmp"
}
la_collect_docker() {
  local tmp names name rc count=0 failed=0
  if ! cmd_exists docker; then LA_STATUS="$LA_STATUS""Docker: unavailable (docker missing)"$'\n'; return; fi
  la_query docker info >/dev/null 2>&1
  rc=$?
  if (( rc != 0 )); then
    if (( rc == 124 || rc == 137 )); then LA_STATUS="$LA_STATUS""Docker: timeout"$'\n'
    else LA_STATUS="$LA_STATUS""Docker: unavailable (daemon unreachable)"$'\n'; fi
    return
  fi
  tmp="$(mktemp)" || { LA_STATUS="$LA_STATUS""Docker: temp-file error"$'\n'; return; }
  la_query docker ps -a --format '{{.Names}}' >"$tmp" 2>&1
  rc=$?
  if (( rc != 0 )); then LA_STATUS="$LA_STATUS""Docker: container list failed (exit $rc)"$'\n'; rm -f "$tmp"; return; fi
  names="$(head -n 10 "$tmp")"
  if [[ -z $names ]]; then LA_STATUS="$LA_STATUS""Docker: no containers"$'\n'; rm -f "$tmp"; return; fi
  while IFS= read -r name; do
    [[ -n $name ]] || continue
    [[ $name == "$REMNA_CONTAINER" ]] && continue
    count=$((count + 1))
    la_query docker logs --since "$LA_PERIOD" --tail 300 --timestamps "$name" >"$tmp" 2>&1
    rc=$?
    if (( rc == 0 )); then
      la_parse_lines Docker "$name" docker "$tmp" || failed=$((failed + 1))
    else
      failed=$((failed + 1))
      if grep -qiE 'permission denied|access denied' "$tmp"; then LA_STATUS="$LA_STATUS""Docker/$name: permission denied"$'\n'
      elif (( rc == 124 || rc == 137 )); then LA_STATUS="$LA_STATUS""Docker/$name: timeout"$'\n'
      else LA_STATUS="$LA_STATUS""Docker/$name: query failed (exit $rc)"$'\n'; fi
    fi
  done <<<"$names"
  if (( failed == 0 )); then LA_STATUS="$LA_STATUS""Docker: проверено (контейнеров: $count)"$'\n'
  else LA_STATUS="$LA_STATUS""Docker: partial ($failed container log queries failed)"$'\n'; fi
  rm -f "$tmp"
}
la_build_groups() {
  local tmp group_tmp work timestamp
  work="$(mktemp -d)" || return 1
  tmp="$work/rows"
  group_tmp="$(mktemp)" || { rm -rf "$work"; return 1; }
  # Preserve empty TSV fields; normalize the messages in one sed invocation.
  if ! awk -F '\t' -v OFS='\t' 'NF>=4 && $1!="" && $3!="" && $4!="" {
      gsub(/[[:cntrl:]]/," ",$4); if ($2=="") $2="-"; print $1,$2,$3,$4
    }' "$LA_RAW" >"$work/raw" ||
    ! cut -f4 "$work/raw" | la_normalize_stream >"$work/normalized" ||
    ! cut -f3 "$work/raw" >"$work/timestamps"; then
    rm -rf "$work"; rm -f "$group_tmp"; return 1
  fi
  # GNU date accepts a batch of ISO timestamps. Fall back only for malformed input,
  # retaining a placeholder so every epoch stays aligned with its source record.
  if ! date -f "$work/timestamps" +%s >"$work/epochs" 2>/dev/null; then
    while IFS= read -r timestamp; do
      date -d "$timestamp" +%s 2>/dev/null || printf 'invalid\n'
    done <"$work/timestamps" >"$work/epochs"
  fi
  if ! paste "$work/raw" "$work/epochs" "$work/normalized" | awk -F '\t' -v OFS='\t' -v priority="$LA_PRIORITY" '
    $5 ~ /^-?[0-9]+$/ {
      severity=(priority==4 && tolower($4) !~ /error|fatal|panic|failed|exception|critical/) ? "warning" : "error"
      print $1,$2,$3,$5,severity,$4,$6
    }' >"$tmp"; then
    rm -rf "$work"; rm -f "$group_tmp"; return 1
  fi
  if ! awk -F '\t' -v OFS='\t' '
    NF >= 7 {
      key=$1 SUBSEP $2 SUBSEP $7
      count[key]++
      if (!(key in first_epoch) || $4+0 < first_epoch[key]) { first_epoch[key]=$4+0; first[key]=$3 }
      if (!(key in last_epoch) || $4+0 > last_epoch[key]) { last_epoch[key]=$4+0; last[key]=$3 }
      if ($5 == "error") has_error[key]=1
      if (!seen[key SUBSEP $6] && examples[key] < 3) { seen[key SUBSEP $6]=1; n=++examples[key]; example[key,n]=$6 }
      source[key]=$1; unit[key]=$2; normalized[key]=$7
    }
    END {
      for (key in count) {
        severity=(has_error[key] ? "error" : "warning")
        print count[key],source[key],unit[key],first[key],last[key],severity,normalized[key],example[key,1],example[key,2],example[key,3],first_epoch[key]
      }
    }' "$tmp" | sort -t "$(printf '\t')" -k1,1nr -k11,11n >"$group_tmp"; then
    rm -rf "$work"; rm -f "$group_tmp"; return 1
  fi
  rm -rf "$work"
  [[ -n $LA_GROUP_FILE ]] && rm -f "$LA_GROUP_FILE"
  LA_GROUP_FILE="$group_tmp"
}
la_scan() {
  # Bash dynamic scope shares one collection deadline across every collector.
  local LA_DEADLINE=$((SECONDS + LA_SCAN_BUDGET))
  [[ -n $LA_RAW && -f $LA_RAW ]] && rm -f "$LA_RAW"
  [[ -n $LA_GROUP_FILE && -f $LA_GROUP_FILE ]] && rm -f "$LA_GROUP_FILE"
  LA_RAW="$(mktemp)" || return 1
  chmod 600 "$LA_RAW" || { rm -f "$LA_RAW"; LA_RAW=; return 1; }
  LA_STATUS=; LA_SSH_OK=0; LA_SSH_FAIL=0
  la_collect_journal system "" "$LA_PRIORITY"
  la_collect_journal kernel kernel "$LA_PRIORITY" -k
  la_collect_ssh
  la_collect_systemd
  la_collect_docker
  if ! cmd_exists docker; then
    LA_STATUS+="Remnanode: unavailable (docker missing)"$'\n'
  else
    la_query docker inspect "$REMNA_CONTAINER" >/dev/null 2>&1
    local inspect_rc=$?
    if (( inspect_rc == 0 )); then
      local tmp rc
      tmp="$(mktemp)" || { LA_STATUS+="Remnanode: temp-file error"$'\n'; la_build_groups; return $?; }
      la_query docker logs --since "$LA_PERIOD" --tail 500 --timestamps "$REMNA_CONTAINER" >"$tmp" 2>&1
      rc=$?
      if (( rc == 0 )); then
        if la_parse_lines Remnanode "$REMNA_CONTAINER" docker "$tmp"; then LA_STATUS+="Remnanode: ok"$'\n'
        else LA_STATUS+="Remnanode: parse failed"$'\n'; fi
      elif (( rc == 124 || rc == 137 )); then LA_STATUS+="Remnanode: timeout"$'\n'
      elif grep -qiE 'permission denied|access denied' "$tmp"; then LA_STATUS+="Remnanode: permission denied"$'\n'
      else LA_STATUS+="Remnanode: query failed (exit $rc)"$'\n'; fi
      rm -f "$tmp"
    elif (( inspect_rc == 124 || inspect_rc == 137 )); then
      LA_STATUS+="Remnanode: timeout while checking container"$'\n'
    else
      LA_STATUS+="Remnanode: not configured (container not found)"$'\n'
    fi
  fi
  if (( SECONDS >= LA_DEADLINE )); then LA_STATUS+="Scan: partial (collection budget ${LA_SCAN_BUDGET}s exhausted)"$'\n'; fi
  la_build_groups || return 1
}
la_export() {
  local stamp path count source unit first last severity normalized e1 e2 e3 _epoch
  [[ -n $LA_RAW && -f $LA_RAW && -n $LA_GROUP_FILE && -f $LA_GROUP_FILE ]] || return 1
  mkdir -p "$LA_REPORT_DIR" || return 1
  chmod 700 "$LA_REPORT_DIR" 2>/dev/null || true
  umask 077
  stamp="$(date +%Y%m%d-%H%M%S)"
  path="$(mktemp "$LA_REPORT_DIR/log-analyzer-$stamp-XXXXXX.txt")" || return 1
  {
    echo "VPSMENU — АНАЛИЗ ЖУРНАЛОВ"
    echo "Создано: $(date -Is)"
    echo "Период: $LA_PERIOD; уровень: $LA_PRIORITY"
    echo "Событий: $(wc -l <"$LA_RAW"); групп: $(wc -l <"$LA_GROUP_FILE")"
    echo; echo "[СТАТУС ИСТОЧНИКОВ]"; printf '%s' "$LA_STATUS"
    echo; echo "[SSH]"; printf 'Успешные входы: %s\nНеудачные входы: %s\n' "$LA_SSH_OK" "$LA_SSH_FAIL"
    echo; echo "[СГРУППИРОВАННЫЕ СОБЫТИЯ]"
    printf 'Повторы\tИсточник\tОбъект\tПервое\tПоследнее\tТип\tШаблон\tПример 1\tПример 2\tПример 3\n'
    while IFS=$'\t' read -r count source unit first last severity normalized e1 e2 e3 _epoch; do
      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$count" "$source" "$unit" "$first" "$last" "$severity" "$normalized" "$e1" "$e2" "$e3"
    done <"$LA_GROUP_FILE"
    echo; echo "[СЫРЫЕ СОБЫТИЯ: первые 500]"; head -n 500 "$LA_RAW"
  } >"$path" || { rm -f "$path"; return 1; }
  chmod 600 "$path" || { rm -f "$path"; return 1; }
  printf '%s\n' "$path"
}
la_render_group() {
  local idx=$1 count=$2 severity=$3 source=$4 unit=$5 normalized=$6 row room
  row="$(printf '%2d. [%s] %-7s %-10s %-22s ' "$idx" "$count" "$severity" "$source" "$unit")"
  room=$((UI_W-2-${#row}))
  if (( UI_COMPACT || room<16 || ${#unit}>22 || ${#source}>10 || ${#severity}>7 )); then
    ui_numbered "$idx" "[$count] $severity · $source"
    ui_wrap "    " "$unit" "    "
    ui_wrap "    " "$(ui_trunc "$normalized" "$(( (UI_W-4)*2 ))")" "    "
  else
    ui_table_line "$row$(ui_trunc "$normalized" "$room")"
  fi
}
menu_logs() {
  local page pages index line count source unit first last severity normalized e1 e2 e3 _epoch report start end idx from until group_count
  while true; do
    header "Анализ журналов"
    ui_kv "Период" "$LA_PERIOD" 12
    ui_kv "Уровень" "$([[ $LA_PRIORITY == 3 ]] && echo ошибки || echo ошибки + предупреждения)" 12
    echo
    menu_item 1 "Сканировать журналы"
    menu_item 2 "Период: 1h / 6h / 24h / 3d / 7d"
    menu_item 3 "Ошибки / ошибки + предупреждения"
    menu_item 4 "Экспорт TXT-отчёта"
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      1)
        if ! la_scan; then err "Не удалось выполнить сканирование."; pause; continue; fi
        header "Сводка журналов"
        ui_section "Сводка"
        ui_kv "Период" "$LA_PERIOD" 12
        ui_kv "Приоритет" "$LA_PRIORITY" 12
        ui_kv "События" "$(wc -l <"$LA_RAW")" 12
        ui_kv "Группы" "$(wc -l <"$LA_GROUP_FILE")" 12
        ui_kv "SSH" "$LA_SSH_OK успешных / $LA_SSH_FAIL неудачных" 12
        echo
        printf '%s' "$LA_STATUS"
        page=1
        group_count="$(wc -l <"$LA_GROUP_FILE")"
        while true; do
          pages=$(( ( group_count + 14 ) / 15 ))
          (( pages > 0 )) || pages=1
          start=$(( (page - 1) * 15 + 1 )); end=$(( start + 14 ))
          (( end > group_count )) && end=$group_count
          ui_section "Группы $start–$end"
          ui_kv "Страница" "$page/$pages" 12
          echo
          idx=$((start - 1))
          while IFS=$'\t' read -r count source unit first last severity normalized e1 e2 e3 _epoch; do
            idx=$((idx + 1))
            la_render_group "$idx" "$count" "$severity" "$source" "$unit" "$normalized"
          done < <(if (( group_count > 0 )); then sed -n "${start},${end}p;${end}q" "$LA_GROUP_FILE"; fi)
          (( group_count == 0 )) && info "Событий не найдено."
          echo
          (( page > 1 )) && menu_item p "Предыдущая страница"
          (( page < pages )) && menu_item n "Следующая страница"
          (( group_count > 0 )) && menu_item o "Открыть группу по номеру"
          menu_item 0 "Назад к анализу журналов"
          echo; read_choice
          case $CHOICE in
            p|P) (( page > 1 )) && page=$((page - 1)) ;;
            n|N) (( page < pages )) && page=$((page + 1)) ;;
            o|O)
              ask "Номер группы (1-$group_count)" "1"
              index=$ASK_RESULT
              if [[ $index =~ ^[0-9]+$ ]] && (( index >= 1 && index <= group_count )); then
                line="$(sed -n "$index"'p' "$LA_GROUP_FILE")"
                IFS=$'\t' read -r count source unit first last severity normalized e1 e2 e3 _epoch <<<"$line"
                header "Контекст события"
                ui_kv "Источник" "$source · $unit" 12
                ui_kv "Повторов" "$count" 12
                ui_kv "Первое" "$first" 12
                ui_kv "Последнее" "$last" 12
                ui_kv "Шаблон" "$normalized" 12
                ui_section "Примеры"
                ui_wrap "    - " "$e1" "      "
                ui_wrap "    - " "$e2" "      "
                ui_wrap "    - " "$e3" "      "
                from="$(date -d "$first - 2 minutes" '+%Y-%m-%d %H:%M:%S' 2>/dev/null)"
                until="$(date -d "$first + 1 minute" '+%Y-%m-%d %H:%M:%S' 2>/dev/null)"
                if [[ $source == Docker || $source == Remnanode ]]; then
                  timeout "$LA_TIMEOUT" docker logs --since "$from" --until "$until" --timestamps "$unit" 2>&1 | tail -n 100 | show_paged
                elif [[ $source == SSH ]]; then
                  timeout "$LA_TIMEOUT" journalctl -t sshd -t sshd-session -t sshd-auth --since "$from" --until "$until" --no-pager -o short-iso-precise 2>&1 | tail -n 100 | show_paged
                elif [[ $unit == kernel ]]; then
                  timeout "$LA_TIMEOUT" journalctl -k --since "$from" --until "$until" --no-pager -o short-iso-precise 2>&1 | tail -n 100 | show_paged
                elif [[ -n $unit && $unit != "-" ]]; then
                  timeout "$LA_TIMEOUT" journalctl -u "$unit" --since "$from" --until "$until" --no-pager -o short-iso-precise 2>&1 | tail -n 100 | show_paged
                else
                  timeout "$LA_TIMEOUT" journalctl --since "$from" --until "$until" --no-pager -o short-iso-precise 2>&1 | tail -n 100 | show_paged
                fi
                pause
              else warn "Некорректный номер группы."; pause; fi ;;
            0|q|Q) break ;;
            *) warn "Нет такого пункта."; sleep 1 ;;
          esac
        done ;;
      2)
        ask "Период (1h, 6h, 24h, 3d, 7d)" "$LA_PERIOD"
        case $ASK_RESULT in 1h|6h|24h|3d|7d) LA_PERIOD=$ASK_RESULT ;; *) warn "Неизвестный период." ;; esac ;;
      3) [[ $LA_PRIORITY == 3 ]] && LA_PRIORITY=4 || LA_PRIORITY=3 ;;
      4)
        if [[ -z $LA_RAW || ! -f $LA_RAW ]]; then warn "Сначала выполни сканирование."
        elif report="$(la_export)"; then ok "Отчёт сохранён: $report"
        else err "Не удалось сохранить отчёт."; fi
        pause ;;
      0|q|Q)
        [[ -n $LA_RAW ]] && rm -f "$LA_RAW"
        [[ -n $LA_GROUP_FILE ]] && rm -f "$LA_GROUP_FILE"
        return 0 ;;
      *) warn "Нет такого пункта." ;;
    esac
  done
}

# ══════════════════════════ VPS Toolkit ══════════════════════════
# Fixed, owner-selected upstream diagnostic tools. Fetch on demand; do not
# source them into VPSMenu or pass arbitrary commands/URLs through the menu.

toolkit_require_iperf() {
  local -a packages=()
  cmd_exists iperf3 || packages+=(iperf3)
  cmd_exists jq || packages+=(jq)
  cmd_exists ping || packages+=(iputils-ping)
  (( ${#packages[@]} )) || return 0
  info "Для теста нужны пакеты: ${packages[*]}."
  confirm "Установить недостающие пакеты?" N || { info "Тест отменён."; return 2; }
  # Avoid an unnecessary listening iperf3 daemon on Debian package installation.
  # The test uses iperf3 only as a client.
  if [[ " ${packages[*]} " == *" iperf3 "* ]]; then
    if cmd_exists debconf-set-selections; then
      printf '%s\n' 'iperf3 iperf3/start_daemon boolean false' | debconf-set-selections || return 1
    fi
  fi
  apt_install "${packages[@]}" || return 1
  cmd_exists iperf3 && cmd_exists jq && cmd_exists ping || { err "Зависимости теста недоступны после установки."; return 1; }
}

toolkit_fetch_run() ( # separate process and private temporary directory; preserve terminal stdin
  local url=$1 rc tmp
  shift
  tmp="$(mktemp -d)" || { err "Не удалось создать временный каталог."; return 1; }
  trap 'rm -rf -- "$tmp"' EXIT
  info "Загрузка: $url"
  run_interruptible curl -fsSL --connect-timeout 10 --max-time 60 -o "$tmp/tool.sh" "$url"
  rc=$?
  if (( rc != 0 )); then
    if (( rc == 130 )); then info "Загрузка прервана."; else err "Не удалось загрузить инструмент (код $rc)."; fi
    return "$rc"
  fi
  if [[ ! -s $tmp/tool.sh ]] || ! bash -n "$tmp/tool.sh"; then
    err "Получен пустой или некорректный Bash-скрипт."
    return 1
  fi
  run_interruptible bash "$tmp/tool.sh" "$@"
  rc=$?
  case $rc in
    0) info "Инструмент завершился." ;;
    130) info "Тест прерван." ;;
    *) err "Инструмент завершился с кодом $rc." ;;
  esac
  return "$rc"
)

toolkit_run() {
  local name url rc=0
  local -a args=()
  case $1 in
    davoyan) name="Проверка региона IP (Davoyan)"
      url="https://raw.githubusercontent.com/Davoyan/ipregion/main/ipregion.sh" ;;
    ipregion) name="Проверка региона IP (vernette)"
      url="https://ipregion.vrnt.xyz" ;;
    geoblock) name="Проверка геоблокировок (CensorCheck)"
      url="https://github.com/vernette/censorcheck/raw/master/censorcheck.sh"
      args=(--mode geoblock) ;;
    iperf) name="Тест скорости до России (iPerf3)"
      url="https://github.com/itdoginfo/russian-iperf3-servers/raw/main/speedtest.sh" ;;
    bench) name="Комплексный тест VPS (bench.sh)"
      url="https://bench.sh" ;;
    *) return 2 ;;
  esac
  header "$name"
  hint "Сторонний инструмент · актуальная версия · Ctrl+C — прервать"
  if [[ $1 == iperf ]]; then
    toolkit_require_iperf || return $?
  fi
  if [[ $1 == iperf || $1 == bench ]]; then
    hint "Тест может занять несколько минут, использовать значительный трафик и нагрузить сервер."
  fi
  if ! cmd_exists curl; then
    confirm "Для загрузки нужен curl. Установить?" N || return 2
    ensure_curl || return 1
  fi
  toolkit_fetch_run "$url" "${args[@]}" || rc=$?
  return "$rc"
}

menu_toolkit() {
  while true; do
    header "VPS Toolkit"
    hint "Расширенная диагностика сервера"
    echo
    menu_item 1 "Проверка региона IP (Davoyan)"
    menu_item 2 "Проверка региона IP (vernette)"
    menu_item 3 "Проверка геоблокировок (CensorCheck)"
    echo
    menu_item 4 "Тест скорости до России (iPerf3)"
    menu_item 5 "Комплексный тест VPS (bench.sh)"
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      1) toolkit_run davoyan; pause ;;
      2) toolkit_run ipregion; pause ;;
      3) toolkit_run geoblock; pause ;;
      4) toolkit_run iperf; pause ;;
      5) toolkit_run bench; pause ;;
      0) return 0 ;;
      *) warn "Нет такого пункта."; sleep 1 ;;
    esac
  done
}

# ══════════════════════════ VPS Doctor: diagnostic engine ══════════════════════════
# Read-only collectors, explicit unknown state, no automatic repair or external scripts.
declare -a DOC_IDS=() DOC_GROUPS=() DOC_STATUS=() DOC_TITLES=() DOC_EVIDENCE=() DOC_ADVICE=()
declare -A DOC_FACT=() DOC_COUNTS=()
DOC_MODE=quick
DOC_DEADLINE=0
DOC_ELAPSED=0

doctor_reset() {
  DOC_IDS=(); DOC_GROUPS=(); DOC_STATUS=(); DOC_TITLES=(); DOC_EVIDENCE=(); DOC_ADVICE=()
  DOC_FACT=(); DOC_COUNTS=([ok]=0 [warn]=0 [bad]=0 [unknown]=0 [info]=0)
  doctor_causes_reset
}
doctor_add() { # stable id, group, status, title, evidence, advice
  local id=$1 state=$3
  [[ $id =~ ^[a-z0-9_]+$ ]] || return 1
  case $state in ok|warn|bad|unknown|info) ;; *) return 1 ;; esac
  local existing
  for existing in "${DOC_IDS[@]}"; do [[ $existing != "$id" ]] || return 1; done
  DOC_IDS+=("$id"); DOC_GROUPS+=("$2"); DOC_STATUS+=("$state"); DOC_TITLES+=("$4")
  DOC_EVIDENCE+=("${5:-}"); DOC_ADVICE+=("${6:-}")
  DOC_COUNTS[$state]=$((DOC_COUNTS[$state]+1))
}
doctor_query() {
  local remaining=$((DOC_DEADLINE-SECONDS)) limit=5
  (( remaining > 0 )) || return 124
  (( remaining >= limit )) || limit=$remaining
  LC_ALL=C timeout -k 1 "$limit" "$@"
}
doctor_fact() { printf '%s' "${DOC_FACT[$1]:-}"; }
doctor_uint() { [[ $1 =~ ^(0|[1-9][0-9]{0,12})$ ]]; }
doctor_exit_status() {
  if (( DOC_COUNTS[bad] )); then return 2; fi
  if (( DOC_COUNTS[warn] )); then return 1; fi
  if (( DOC_COUNTS[unknown] )); then return 3; fi
  return 0
}
doctor_scan() {
  case $1 in quick|full|resources|network|services) ;; *) return 64 ;; esac
  doctor_reset
  DOC_MODE=$1
  local start=$SECONDS budget
  case $DOC_MODE in quick) budget=15 ;; full) budget=60 ;; *) budget=30 ;; esac
  DOC_DEADLINE=$((start+budget))
  case $DOC_MODE in
    quick|full) doctor_system_collect; doctor_network_collect; doctor_services_collect ;;
    resources) doctor_system_collect ;;
    network) doctor_network_collect ;;
    services) doctor_services_collect ;;
  esac
  if (( SECONDS >= DOC_DEADLINE )); then
    doctor_add budget system unknown "Лимит времени диагностики достигнут" "Некоторые внешние проверки могли не выполниться." "Повтори нужную целевую диагностику."
  fi
  doctor_correlate
  DOC_ELAPSED=$((SECONDS-start))
  return 0
}

# ══════════════════════════ VPS Doctor: system resources ══════════════════════════

doctor_cpu_delta() { # two /proc/stat aggregate lines, guest already included in user/nice
  awk -v first="$1" -v second="$2" 'BEGIN {
    na=split(first,a); nb=split(second,b)
    if (na<9 || nb<9 || a[1]!="cpu" || b[1]!="cpu") exit 1
    for(i=2;i<=9;i++) {
      if(a[i]!~/^[0-9]+$/ || b[i]!~/^[0-9]+$/ || b[i]<a[i]) exit 1
      d[i]=b[i]-a[i]; total+=d[i]
    }
    if(total<=0) exit 1
    printf "%d %d %d\n",100*(total-d[5]-d[6]-d[9])/total,100*d[6]/total,100*d[9]/total
  }'
}
doctor_cpu() {
  local a b busy wait steal sample
  if ! read -r a </proc/stat; then
    doctor_add cpu resources unknown "CPU: нет данных" "" "Проверь /proc/stat."
    return
  fi
  sleep 1
  if ! read -r b </proc/stat || ! sample="$(doctor_cpu_delta "$a" "$b")"; then
    doctor_add cpu resources unknown "CPU: измерение не удалось" "" "Повтори замер."
    return
  fi
  read -r busy wait steal <<<"$sample"
  DOC_FACT[cpu_busy]=$busy; DOC_FACT[cpu_iowait]=$wait; DOC_FACT[cpu_steal]=$steal
  local state=ok advice="Наблюдай при повторении симптомов."
  if (( steal >= 15 )); then state=warn; advice="Повтори замеры под нагрузкой; возможна конкуренция за CPU гипервизора."
  elif (( wait >= 15 )); then state=warn; advice="Проверь задержки диска и процессы с интенсивным I/O."
  elif (( busy >= 90 )); then state=warn; advice="Проверь наиболее активные процессы."
  fi
  doctor_add cpu resources "$state" "CPU: короткий замер" "Загрузка $busy%, I/O wait $wait%, steal $steal% (окно 1 с)" "$advice"
}
# Independent validation: a missing swap field must not erase valid RAM,
# and a missing MemAvailable must never be substituted with zero.
resource_memory_snapshot() {
  LC_ALL=C awk '/^(MemTotal|MemAvailable|SwapTotal|SwapFree):/ {
      if($2!~/^[0-9]+$/ || length($2)>13 || $3!="kB" || seen[$1]++) bad[$1]=1
      v[$1]=$2+0
    }
    END {
      t=v["MemTotal:"];a=v["MemAvailable:"];s=v["SwapTotal:"];f=v["SwapFree:"]
      ram=seen["MemTotal:"]==1 && seen["MemAvailable:"]==1 && !bad["MemTotal:"] && !bad["MemAvailable:"] && t>0 && a<=t
      swap=seen["SwapTotal:"]==1 && seen["SwapFree:"]==1 && !bad["SwapTotal:"] && !bad["SwapFree:"] && f<=s
      if(ram)printf "%.0f %.0f ",t,a; else printf "? ? "
      if(swap)printf "%.0f %.0f\n",s,f; else print "? ?"
    }' "$1"
}
doctor_memory_values() { # compatibility for strict callers/fixtures
  local values t a s f
  values="$(resource_memory_snapshot "$1")" || return 1
  read -r t a s f <<<"$values"
  [[ $t != "?" && $s != "?" ]] || return 1
  printf '%d %s %d\n' "$((100*a/t))" "$s" "$((s>0?100*(s-f)/s:0))"
}
doctor_memory_sample() { resource_memory_snapshot /proc/meminfo; }
doctor_memory() {
  local values t a swap free available swap_pct evidence state=ok advice="Резерв памяти достаточен по текущему снимку."
  if ! values="$(doctor_memory_sample)"; then
    doctor_add memory resources unknown "RAM и Swap: данные недоступны" "" "Проверь /proc/meminfo."
    return
  fi
  read -r t a swap free <<<"$values"
  if [[ $swap == "?" ]]; then
    evidence="Swap: данные недоступны."
  elif (( swap == 0 )); then
    DOC_FACT[swap_total_kb]=0
    evidence="Swap не настроен (0 KiB)."
  else
    swap_pct=$((100*(swap-free)/swap))
    DOC_FACT[swap_total_kb]=$swap; DOC_FACT[swap_used_pct]=$swap_pct
    evidence="Swap $swap KiB, занят $swap_pct%."
  fi
  if [[ $t == "?" ]]; then
    doctor_add memory resources unknown "RAM: данные недоступны" "$evidence" "Проверь /proc/meminfo."
    return
  fi
  available=$((100*a/t))
  DOC_FACT[mem_available_pct]=$available
  if (( available <= 5 )); then state=bad; advice="Проверь потребителей RAM, OOM и давление памяти; не отключай swap."
  elif (( available <= 15 )); then state=warn; advice="Проверь потребителей RAM и динамику давления памяти."
  fi
  doctor_add memory resources "$state" "Оперативная память" "Доступно $available%; $evidence" "$advice"
  if [[ $swap == "?" ]]; then doctor_add swap resources unknown "Swap: данные недоступны" "" "Проверь /proc/meminfo."; fi
  return 0
}

doctor_load() {
  local load cores ratio state=ok
  if ! read -r load _ </proc/loadavg || ! cores="$(doctor_query nproc 2>/dev/null)" || ! doctor_uint "$cores" || (( cores == 0 )); then
    doctor_add load resources unknown "Load Average недоступен" "" ""
    return
  fi
  if ! ratio="$(awk -v l="$load" -v c="$cores" 'BEGIN {if(l!~/^[0-9]+([.][0-9]+)?$/) exit 1; printf "%d",100*l/c}')"; then
    doctor_add load resources unknown "Load Average недоступен" "" ""
    return
  fi
  DOC_FACT[load_per_cpu_pct]=$ratio
  (( ratio < 150 )) || state=warn
  doctor_add load resources "$state" "Нагрузка на ядро" "Load 1m $load; доступных CPU $cores; отношение $ratio%" "Высокий load может включать ожидание I/O, а не только CPU."
}
doctor_disk_observed() { # input df -P/-Pi, validate all rows; completeness separate from observed worst
  LC_ALL=C awk 'NR==1{header=($1=="Filesystem" && $NF=="on");next}
    NF {
      if(NF<6 || $2!~/^[0-9]+$/ || $3!~/^[0-9]+$/ || $4!~/^-?[0-9]+$/ || $5!~/^[0-9]+%$/ || length($5)>9) {partial=1;next}
      p=$5+0; if($6=="/")root=1
      if(!seen || p>max) {max=p;mount=$6;for(i=7;i<=NF;i++)mount=mount " " $i;gsub(/[[:cntrl:]]/,"?",mount);seen=1}
    }
    END {if(!header || !seen)exit 1; printf "%d|%d|%s\n",max,(partial||!root),mount}'
}
doctor_disk_summary() {
  local observed pct partial mount
  observed="$(doctor_disk_observed)" || return 1
  IFS='|' read -r pct partial mount <<<"$observed"
  (( partial == 0 )) || return 1
  printf '%s %s\n' "$pct" "$mount"
}
doctor_disks() {
  local kind data value pct partial mount state title evidence
  for kind in disk inode; do
    local -a options=(-P -k)
    [[ $kind != inode ]] || options=(-P -i)
    if ! data="$(doctor_query df "${options[@]}" -l -x tmpfs -x devtmpfs -x squashfs -x efivarfs 2>/dev/null)" || ! value="$(doctor_disk_observed <<<"$data")"; then
      doctor_add "$kind" resources unknown "$kind: данные недоступны" "" "Проверь df и точки монтирования."
      continue
    fi
    IFS='|' read -r pct partial mount <<<"$value"
    state=ok
    if (( pct >= 95 )); then state=bad; elif (( pct >= 85 )); then state=warn; fi
    title="$([[ $kind == disk ]] && echo 'Заполнение дисков' || echo 'Использование inode')"
    evidence="Максимум $pct% (локальная точка $mount)"
    if (( partial )); then
      evidence="Наблюдаемый максимум $pct% ($mount); выборка неполная."
      if [[ $state == ok ]]; then state=unknown
      else doctor_add "${kind}_coverage" resources unknown "$title: неполная выборка" "" "Проверь оставшиеся точки монтирования."; fi
    else
      DOC_FACT["${kind}_max_pct"]=$pct
    fi
    doctor_add "$kind" resources "$state" "$title" "$evidence" "При нехватке места открой Storage Analyzer; не удаляй файлы вслепую."
  done
}

doctor_pressure() {
  local kind path v state
  for kind in cpu memory io; do
    path="/proc/pressure/$kind"
    if [[ ! -r $path ]] || ! v="$(awk '$1=="some" {for(i=2;i<=NF;i++) if($i~/^avg10=[0-9]+([.][0-9]+)?$/){sub(/^avg10=/,"",$i); print int($i); found=1}} END{if(!found)exit 1}' "$path")"; then
      doctor_add "psi_$kind" resources unknown "PSI $kind недоступен" "" "Ядро или виртуализация могут не предоставлять PSI."
      continue
    fi
    DOC_FACT["psi_$kind"]=$v
    state=ok
    (( v < 20 )) || state=warn
    doctor_add "psi_$kind" resources "$state" "Давление ресурсов: $kind" "some avg10 ≈ $v%" "PSI отражает время ожидания ресурсов; оценивай вместе с другими измерениями."
  done
}
doctor_kernel() {
  local data oom io
  if ! cmd_exists journalctl || ! data="$(doctor_query journalctl -k --since '1 hour ago' -n 2000 --no-pager -o cat 2>/dev/null)"; then
    doctor_add kernel system unknown "Журнал ядра недоступен" "" "Проверь доступ к systemd journal."
    return
  fi
  if [[ -z $data || $data == '-- No entries --' ]]; then
    doctor_add kernel system unknown "Нет записей ядра в выборке" "" "Отсутствие записей не доказывает отсутствие ошибок."
    return
  fi
  oom="$(awk 'tolower($0) ~ /out of memory:|oom-kill:|killed process [0-9]+/ {n++} END{print n+0}' <<<"$data")"
  io="$(awk 'tolower($0) ~ /i\/o error|buffer i\/o|ext4-fs error|xfs.*corruption/ {n++} END{print n+0}' <<<"$data")"
  DOC_FACT[oom_records]=$oom; DOC_FACT[io_error_records]=$io
  if (( oom || io )); then
    doctor_add kernel system bad "В журнале ядра обнаружены ошибки" "OOM-записей $oom; I/O/FS-записей $io (до 2000 строк за час)" "Открой Log Analyzer; не считай число записей количеством отдельных инцидентов."
  else
    doctor_add kernel system ok "Известные признаки OOM/I/O не найдены" "Ограниченная выборка: до 2000 строк за час" "При повторении симптома расширь анализ журналов."
  fi
}
doctor_system_collect() {
  doctor_cpu
  doctor_memory
  doctor_load
  doctor_disks
  if [[ $DOC_MODE == full || $DOC_MODE == resources ]]; then
    doctor_pressure
    doctor_kernel
  fi
}

# ══════════════════════════ VPS Doctor: network ══════════════════════════
# Quick scan: local route lookup and passive counters, no external probes.
doctor_route() {
  local family=$1 dest=$2 output state rc=0
  output="$(doctor_query ip "-$family" route get "$dest" 2>&1)" || rc=$?
  if (( rc == 0 )) && [[ $output == *" dev "* && $output != unreachable* && $output != prohibit* && $output != blackhole* ]]; then
    DOC_FACT["route$family"]=present
    doctor_add "route$family" network ok "IPv$family: маршрут найден" "Локальный поиск маршрута; доступность интернета не проверена." ""
  elif (( rc != 0 && rc != 124 && rc != 137 )) && [[ $output == *"Network is unreachable"* || $output == *"No route to host"* ]]; then
    DOC_FACT["route$family"]=absent
    state=warn; [[ $family != 6 ]] || state=info
    doctor_add "route$family" network "$state" "IPv$family: нет маршрута к контрольному адресу" "" "Проверь маршрутизацию, если этот протокол нужен."
  else
    doctor_add "route$family" network unknown "IPv$family: маршрут не подтверждён" "" "Проверь iproute2 и policy routing."
  fi
}
doctor_tcp_values() {
  awk '$1=="Tcp:" && !header {for(i=2;i<=NF;i++) k[$i]=i; header=1; next}
    $1=="Tcp:" && header {
      if(!("OutSegs" in k) || !("RetransSegs" in k) || !("CurrEstab" in k)) exit 1
      a=$(k["OutSegs"]); b=$(k["RetransSegs"]); c=$(k["CurrEstab"])
      if(a!~/^[0-9]+$/ || b!~/^[0-9]+$/ || c!~/^[0-9]+$/) exit 1
      print a,b,c; found=1; exit
    } END{if(!found)exit 1}' "$1"
}
doctor_tcp_delta() {
  awk -v before="$1" -v after="$2" 'BEGIN {
    if(split(before,a)!=3 || split(after,b)!=3) exit 1
    for(i=1;i<=3;i++) if(a[i]!~/^[0-9]+$/ || b[i]!~/^[0-9]+$/) exit 1
    sent=b[1]-a[1]; ret=b[2]-a[2]; if(sent<0 || ret<0)exit 1
    printf "%.0f %.0f %s\n",sent,ret,b[3]
  }'
}
doctor_tcp() {
  local first second delta sent ret established state=info
  if ! first="$(doctor_tcp_values /proc/net/snmp)"; then
    doctor_add tcp network unknown "TCP: счётчики недоступны" "" ""
    return
  fi
  read -r sent ret established <<<"$first"
  if [[ $DOC_MODE == quick ]]; then
    doctor_add tcp network info "TCP: текущие соединения" "Established $established; накопленные retransmissions $ret (не текущие потери)." ""
    return
  fi
  sleep 1
  if ! second="$(doctor_tcp_values /proc/net/snmp)" || ! delta="$(doctor_tcp_delta "$first" "$second")"; then
    doctor_add tcp network unknown "TCP: изменение счётчиков не определено" "" "Повтори измерение."
    return
  fi
  read -r sent ret established <<<"$delta"
  DOC_FACT[tcp_sent]=$sent; DOC_FACT[tcp_retrans]=$ret
  if awk -v s="$sent" -v r="$ret" 'BEGIN {exit !(s>=100 && r>=5 && r/s>=0.05)}'; then state=warn; fi
  doctor_add tcp network "$state" "TCP: активность за 1 с" "OutSegs +$sent; RetransSegs +$ret; established $established." "Повторные передачи не равны потерям пакетов; повтори замер под нагрузкой."
}
doctor_external() {
  local family rc state
  if ! cmd_exists getent; then
    doctor_add dns network unknown "Resolver: getent недоступен" "" ""
  else
    rc=0; doctor_query getent ahostsv4 example.com >/dev/null 2>&1 || rc=$?
    if (( rc == 0 )); then
      DOC_FACT[dns]=ok
      doctor_add dns network ok "Разрешение имени example.com" "Системный resolver вернул IPv4-адрес (возможен кеш)." ""
    elif (( rc == 124 || rc == 137 )); then
      doctor_add dns network unknown "Resolver: истёк лимит запроса" "" ""
    else
      DOC_FACT[dns]=failed
      doctor_add dns network warn "Не удалось разрешить example.com" "Один контрольный запрос." "Проверь resolver, маршруты и другие домены."
    fi
  fi
  for family in 4 6; do
    if [[ $(doctor_fact "route$family") == absent ]]; then
      doctor_add "https$family" network info "HTTPS IPv$family: пропущено" "Нет маршрута к контрольному адресу." ""
      continue
    fi
    if ! cmd_exists curl; then
      doctor_add "https$family" network unknown "HTTPS IPv$family: curl недоступен" "" "Не устанавливается автоматически."
      continue
    fi
    rc=0
    doctor_query curl --disable "-$family" --noproxy '*' --connect-timeout 3 --max-time 4 -fsS -I https://example.com/ >/dev/null 2>&1 || rc=$?
    if (( rc == 0 )); then
      DOC_FACT["https$family"]=ok
      doctor_add "https$family" network ok "HTTPS IPv$family: контрольный ресурс доступен" "example.com, прямое соединение, проверка TLS включена." ""
    elif (( rc == 124 || rc == 137 )); then
      doctor_add "https$family" network unknown "HTTPS IPv$family: истёк лимит запроса" "" ""
    else
      DOC_FACT["https$family"]=failed; DOC_FACT["https${family}_rc"]=$rc
      state=warn; [[ $family != 6 ]] || state=info
      doctor_add "https$family" network "$state" "HTTPS IPv$family: запрос не прошёл" "curl code $rc; причина пока не установлена." "Проверь DNS, TLS, время и маршруты. Один ресурс не определяет состояние всего интернета."
    fi
  done
}
doctor_network_collect() {
  doctor_route 4 1.1.1.1
  doctor_route 6 2606:4700:4700::1111
  doctor_tcp
  if [[ $DOC_MODE == full || $DOC_MODE == network ]]; then doctor_external; fi
}

# ══════════════════════════ VPS Doctor: services and containers ══════════════════════════
systemd_failed_units() {
  LC_ALL=C awk 'NF {
    if(NF<4 || $1!~/[.][a-z]+$/ || $3!="failed" || seen[$1]++) {bad=1;next}
    print $1
  } END{if(bad)exit 1}'
}
doctor_systemd() {
  local rows units n state=ok
  if ! rows="$(doctor_query systemctl --failed --type=service --no-legend --plain --no-pager 2>/dev/null)" || ! units="$(systemd_failed_units <<<"$rows")"; then
    doctor_add systemd services unknown "Состояние systemd недоступно" "" "Проверь systemd и права доступа."
    return
  fi
  n="$(awk 'NF{n++} END{print n+0}' <<<"$units")"
  DOC_FACT[failed_services]=$n
  (( n == 0 )) || state=warn
  doctor_add systemd services "$state" "Службы systemd" "Failed services: $n" "Открой Service Manager и Log Analyzer."
}
doctor_unit_state() {
  local data
  data="$(doctor_query systemctl show "$1" -p LoadState -p ActiveState --no-pager 2>/dev/null)" || return 1
  awk -F= '$1=="LoadState"{l=$2;nl++} $1=="ActiveState"{a=$2;na++}
    END{if(nl!=1||na!=1||a!~/^(active|reloading|inactive|failed|activating|deactivating|maintenance|refreshing)$/)exit 1; if(l=="not-found"){print "missing";exit} if(l!~/^(loaded|masked|error|bad-setting|stub|merged)$/)exit 1;print a}' <<<"$data"
}
doctor_ssh() {
  local unit value active=0 known=0 missing=0 config ports
  for unit in ssh.service sshd.service ssh.socket sshd.socket; do
    if value="$(doctor_unit_state "$unit")"; then
      known=$((known+1))
      case $value in active) active=1; break ;; missing) missing=$((missing+1));; esac
    fi
  done
  if (( active )); then
    DOC_FACT[ssh_active]=yes
    doctor_add ssh services ok "SSH: активна служба или socket" "Удалённый вход не проверялся." ""
  elif (( known == 4 && missing == 4 )); then
    doctor_add ssh services info "SSH: стандартные юниты не обнаружены" "" "Может использоваться другой SSH-сервер."
  elif (( known == 4 )); then
    DOC_FACT[ssh_active]=no
    doctor_add ssh services warn "SSH: активные стандартные юниты не найдены" "" "Проверь текущую сессию и консоль хостера."
  else
    doctor_add ssh services unknown "SSH: состояние юнитов не подтверждено" "" ""
  fi
  if [[ $DOC_MODE == full || $DOC_MODE == services ]]; then
    if cmd_exists sshd && config="$(doctor_query sshd -T 2>/dev/null)" && ports="$(detect_ssh_ports "$config")"; then
      doctor_add ssh_config services info "SSH: эффективная конфигурация прочитана" "Порты sshd -T: $ports; фактическая доступность не подтверждена." ""
      doctor_ssh_listeners "$ports"
    else
      doctor_add ssh_config services unknown "SSH: конфигурация недоступна" "" "Проверь sshd -t вручную; Doctor не создаёт /run/sshd."
    fi
  fi
}
doctor_ssh_missing_ports() { # expected list, ss -H -ltn rows; no process identity inferred
  awk -v expected="$1" '
    BEGIN {n=split(expected,p,/ +/);if(n==0)exit 1}
    NF {if(NF<5 || $1!="LISTEN"){bad=1;next}; addr=$4;sub(/^.*:/,"",addr);if(addr!~/^[0-9]+$/){bad=1;next};seen[addr]=1}
    END {if(bad)exit 1; for(i=1;i<=n;i++)if(!(p[i] in seen))printf "%s%s",(out++?" ":""),p[i]}' <<<"$2"
}
doctor_ssh_listeners() {
  local rows missing
  if ! rows="$(doctor_query ss -H -ltn 2>/dev/null)" || ! missing="$(doctor_ssh_missing_ports "$1" "$rows")"; then
    doctor_add ssh_listeners services unknown "SSH: слушающие порты не подтверждены" "" ""
  elif [[ -n $missing ]]; then
    doctor_add ssh_listeners services warn "SSH: часть настроенных портов не слушается" "Не найдены TCP listener: $missing." "В socket-режиме проверь ListenStream и фактические порты. Не закрывай текущую SSH-сессию."
  else
    doctor_add ssh_listeners services info "TCP listener найдены для настроенных SSH-портов" "Не проверено, какой процесс владеет сокетом, и доступен ли он извне." ""
  fi
}
doctor_docker_counts() {
  awk -F'|' 'NF {
    if(NF!=3 || $3=="" || seen[$1]++ || $1!~/^[a-zA-Z0-9][a-zA-Z0-9_.-]*$/ || $2!~/^(created|running|paused|restarting|removing|exited|dead)$/) {bad=1;next}
    total++; if($2=="running")run++; if($2=="restarting")restart++; if($2=="dead")dead++;
    if($3~/[(]unhealthy[)]/)unhealthy++;
  } END{if(bad)exit 1;print total+0,run+0,restart+0,dead+0,unhealthy+0}'
}
doctor_docker() {
  local rows summary total running restarting dead unhealthy state=ok
  if ! cmd_exists docker; then
    DOC_FACT[docker]=absent
    doctor_add docker services info "Docker: команда не найдена" "" ""
    return
  fi
  if ! rows="$(doctor_query docker ps -a --format '{{.Names}}|{{.State}}|{{.Status}}' 2>/dev/null)" || ! summary="$(doctor_docker_counts <<<"$rows")"; then
    DOC_FACT[docker]=unknown
    local unit
    if unit="$(doctor_unit_state docker.service)"; then DOC_FACT[docker_unit]=$unit; fi
    doctor_add docker services unknown "Docker: состояние контейнеров недоступно" "" "Проверь службу Docker, контекст и доступность daemon."
    return
  fi
  DOC_FACT[docker]=ok
  read -r total running restarting dead unhealthy <<<"$summary"
  DOC_FACT[docker_restarting]=$restarting; DOC_FACT[docker_unhealthy]=$unhealthy
  DOC_FACT[remna_container_state]="$(awk -F'|' -v n="$REMNA_CONTAINER" '$1==n{print $2;exit}' <<<"$rows")"
  if (( dead || unhealthy )); then state=bad; elif (( restarting )); then state=warn; fi
  doctor_add docker services "$state" "Docker: контейнеры" "Всего $total; running $running; restarting $restarting; dead $dead; unhealthy $unhealthy." "Остановленные контейнеры могут быть намеренными."
  if [[ $DOC_MODE == full || $DOC_MODE == services ]]; then
    if doctor_query docker compose version >/dev/null 2>&1; then
      doctor_add compose services ok "Compose v2 доступен" "" ""
    else
      doctor_add compose services unknown "Compose v2 не подтверждён" "" "Проверь наличие совместимого плагина."
    fi
    doctor_docker_inspect
  fi
}
doctor_docker_inspect() {
  local ids summary count oom restarted id
  local -a containers=()
  if ! ids="$(doctor_query docker ps -aq --no-trunc 2>/dev/null)"; then
    doctor_add docker_inspect services unknown "Docker inspect: список недоступен" "" ""
    return
  fi
  if [[ -z $ids ]]; then
    doctor_add docker_inspect services info "Docker inspect: контейнеров нет" "" ""
    return
  fi
  mapfile -t containers <<<"$ids"
  if (( ${#containers[@]} > 40 )); then
    doctor_add docker_inspect services unknown "Docker inspect: превышен лимит 40 контейнеров" "" "Проверь конкретные контейнеры отдельно."
    return
  fi
  for id in "${containers[@]}"; do
    if [[ ! $id =~ ^[0-9a-f]{12,64}$ ]]; then
      doctor_add docker_inspect services unknown "Docker inspect: некорректный ID" "" ""
      return
    fi
  done
  if ! summary="$(doctor_query docker inspect --format '{{.State.OOMKilled}} {{.RestartCount}}' "${containers[@]}" 2>/dev/null | awk 'NF==2 && $1~/^(true|false)$/ && $2~/^[0-9]+$/ {n++;if($1=="true")oom++;if($2>0)r++;next} {bad=1} END{if(bad)exit 1;print n+0,oom+0,r+0}')"; then
    doctor_add docker_inspect services unknown "Docker inspect: запрос не выполнен" "" ""
    return
  fi
  read -r count oom restarted <<<"$summary"
  if (( count != ${#containers[@]} )); then
    doctor_add docker_inspect services unknown "Docker inspect: неполная выборка" "" ""
    return
  fi
  DOC_FACT[docker_oom]=$oom
  local state=info; (( oom == 0 )) || state=warn
  doctor_add docker_inspect services "$state" "Docker: OOM и история рестартов" "OOMKilled $oom; контейнеров с RestartCount > 0: $restarted." "Сохранённые состояния и накопленные счётчики, не доказательство текущего цикла."
}
doctor_remna() {
  local docker state stopped=0
  if [[ -e $REMNA_STOP_FLAG.restore-pending ]]; then
    DOC_FACT[remna_restore_pending]=yes
    doctor_add remna_restore services bad "Remnanode: восстановление не завершено" "Запуск, перезапуск и Watchdog заблокированы в VPSMenu." "Проверь резервную копию и заверши восстановление; не запускай ноду вручную."
  fi
  if [[ ! -s $REMNA_COMPOSE ]]; then
    doctor_add remna services info "Remnanode: Compose не настроен в стандартном каталоге" "" ""
    return
  fi
  DOC_FACT[remna_configured]=yes
  [[ ! -f $REMNA_STOP_FLAG ]] || stopped=1
  DOC_FACT[remna_stop_flag]=$stopped
  docker="$(doctor_fact docker)"; state="$(doctor_fact remna_container_state)"
  if [[ $docker != ok ]]; then
    doctor_add remna services unknown "Remnanode: зависит от доступности Docker" "Docker: ${docker:-unknown}." "Сначала установи причину недоступности Docker."
  elif [[ $state == running ]]; then
    DOC_FACT[remna]=running
    if (( stopped )); then
      doctor_add remna services warn "Remnanode работает при маркере ручной остановки" "" "Проверь согласованность состояния Watchdog."
    else
      doctor_add remna services ok "Remnanode: стандартный контейнер запущен" "Не проверяет работоспособность Xray." ""
    fi
  elif (( stopped )); then
    DOC_FACT[remna]=manual_stop
    doctor_add remna services info "Remnanode: отмечена ручная остановка" "" "Doctor ничего не запускает."
  elif [[ -z $state ]]; then
    doctor_add remna services unknown "Remnanode: стандартное имя контейнера не найдено" "" "Имя контейнера может отличаться; проверь проект Compose."
  else
    DOC_FACT[remna]=not_running
    doctor_add remna services warn "Remnanode: контейнер не в состоянии running" "Docker state: $state." "Проверь Compose и журналы; остановка могла быть намеренной."
  fi
  if [[ $DOC_MODE == full || $DOC_MODE == services ]]; then
    if [[ $docker == ok ]]; then
      if doctor_query docker compose --project-directory "$REMNA_DIR" -f "$REMNA_COMPOSE" config -q >/dev/null 2>&1; then
        doctor_add remna_config services ok "Remnanode: Compose config -q пройден" "" ""
      else
        doctor_add remna_config services unknown "Remnanode: Compose config -q не подтверждён" "" "Проверь YAML, переменные окружения и Compose."
      fi
    fi
    doctor_watchdog
  fi
}
doctor_watchdog() {
  local value last now age interval state
  if ! value="$(doctor_unit_state "${APP_NAME}-watchdog.timer")"; then
    doctor_add watchdog services unknown "Watchdog: статус таймера недоступен" "" ""
    return
  fi
  if [[ $value != active ]]; then
    doctor_add watchdog services info "Watchdog: таймер не активен" "Состояние $value; контроль необязателен." ""
    return
  fi
  last="$(wd_state_get last_check)"; now="$(date +%s)"; interval="$(wd_interval)"
  if ! doctor_uint "$last" || ! doctor_uint "$now" || (( last > now )); then
    doctor_add watchdog services unknown "Watchdog: время последней проверки недоступно" "" ""
    return
  fi
  age=$((now-last)); state=ok
  (( age <= interval*120+120 )) || state=warn
  doctor_add watchdog services "$state" "Watchdog: актуальность проверки" "Последняя проверка $age с назад; интервал $interval мин." "Проверь журнал таймера при устаревших данных."
}
doctor_firewall_time() {
  local out state
  if cmd_exists ufw; then
    if out="$(doctor_query ufw status 2>/dev/null)"; then
      case $out in "Status: active"*) doctor_add ufw services info "UFW: активен" "Не доказательство внешней доступности или блокировки." "" ;;
        "Status: inactive"*) doctor_add ufw services info "UFW: неактивен" "Возможны другие фильтры." "" ;;
        *) doctor_add ufw services unknown "UFW: неизвестный статус" "" "" ;; esac
    else doctor_add ufw services unknown "UFW: запрос не выполнен" "" ""; fi
  fi
  if cmd_exists nft; then
    if doctor_query nft list tables >/dev/null 2>&1; then
      doctor_add nft services info "nftables: таблицы доступны для чтения" "Не проверяет разрешения отдельных соединений." ""
    else doctor_add nft services unknown "nftables: запрос недоступен" "" ""; fi
  fi
  if ! out="$(doctor_query timedatectl show -p NTPSynchronized --value 2>/dev/null)"; then
    doctor_add ntp system unknown "NTP: статус синхронизации недоступен" "" ""
  elif [[ $out == yes || $out == no ]]; then
    state=ok; [[ $out == yes ]] || state=warn
    DOC_FACT[ntp]=$out
    doctor_add ntp system "$state" "Синхронизация времени" "NTPSynchronized=$out" "При ошибках TLS проверь время и службу NTP."
  else
    doctor_add ntp system unknown "NTP: неизвестный ответ" "" ""
  fi
}
doctor_services_collect() {
  doctor_systemd
  doctor_docker
  doctor_remna
  doctor_ssh
  if [[ $DOC_MODE == full || $DOC_MODE == services ]]; then doctor_firewall_time; fi
}

# ══════════════════════════ VPS Doctor: evidence-based correlation ══════════════════════════
# Hypotheses are separate from raw observations: no double counting, no automatic repair.
# Priority = investigation order, confidence = support for stated hypothesis, not a probability.
declare -a DOC_CAUSE_ID=() DOC_CAUSE_PRIORITY=() DOC_CAUSE_CONF=() DOC_CAUSE_TITLE=()
declare -a DOC_CAUSE_EVIDENCE=() DOC_CAUSE_NEXT=() DOC_CAUSE_LIMIT=()

doctor_causes_reset() {
  DOC_CAUSE_ID=(); DOC_CAUSE_PRIORITY=(); DOC_CAUSE_CONF=(); DOC_CAUSE_TITLE=()
  DOC_CAUSE_EVIDENCE=(); DOC_CAUSE_NEXT=(); DOC_CAUSE_LIMIT=()
}
doctor_cause_add() { # id priority confidence title evidence next limitation
  local id=$1
  [[ $id =~ ^[a-z0-9_]+$ ]] || return 1
  case $2 in urgent|high|normal) ;; *) return 1 ;; esac
  case $3 in observed|supported|possible) ;; *) return 1 ;; esac
  local seen
  for seen in "${DOC_CAUSE_ID[@]}"; do [[ $seen != "$id" ]] || return 1; done
  DOC_CAUSE_ID+=("$id"); DOC_CAUSE_PRIORITY+=("$2"); DOC_CAUSE_CONF+=("$3"); DOC_CAUSE_TITLE+=("$4")
  DOC_CAUSE_EVIDENCE+=("$5"); DOC_CAUSE_NEXT+=("$6"); DOC_CAUSE_LIMIT+=("$7")
}
doctor_fact_ge() {
  local value
  value="$(doctor_fact "$1")"
  doctor_uint "$value" && (( value >= $2 ))
}
doctor_fact_le() {
  local value
  value="$(doctor_fact "$1")"
  doctor_uint "$value" && (( value <= $2 ))
}
doctor_correlate_resources() {
  local mem oom docker_oom psi swap wait steal busy load io disk inode confidence evidence
  mem="$(doctor_fact mem_available_pct)"; oom="$(doctor_fact oom_records)"
  docker_oom="$(doctor_fact docker_oom)"; psi="$(doctor_fact psi_memory)"
  swap="$(doctor_fact swap_used_pct)"
  if doctor_fact_le mem_available_pct 15 && { doctor_fact_ge oom_records 1 || doctor_fact_ge docker_oom 1 || doctor_fact_ge psi_memory 20; }; then
    confidence=supported
    evidence="Доступно RAM $mem%; OOM-записи ${oom:-н/д}; OOMKilled контейнеров ${docker_oom:-н/д}; PSI memory ${psi:-н/д}%."
    doctor_cause_add memory_pressure urgent "$confidence" "Вероятная нехватка памяти под нагрузкой" "$evidence" "Сопоставь время OOM с симптомами, проверь процессы и лимиты контейнеров." "OOMKilled может относиться к лимиту контейнера или прошлому запуску; не доказано, что проблема общесистемная."
  elif doctor_fact_ge oom_records 1 || doctor_fact_ge docker_oom 1; then
    doctor_cause_add memory_oom high observed "Обнаружены признаки OOM" "OOM-записи ${oom:-н/д}; OOMKilled контейнеров ${docker_oom:-н/д}; доступно RAM ${mem:-н/д}%." "Проверь время событий, cgroup-лимиты и журналы." "Текущий объём RAM может быть нормальным после завершения процесса."
  elif doctor_fact_le mem_available_pct 5; then
    doctor_cause_add memory_low high observed "Мало доступной оперативной памяти" "Доступно RAM $mem%; swap занят ${swap:-н/д}%." "Проверь динамику RAM, PSI и потребителей памяти." "Один снимок не подтверждает OOM или постоянный дефицит."
  fi
  disk="$(doctor_fact disk_max_pct)"; inode="$(doctor_fact inode_max_pct)"
  if doctor_fact_ge disk_max_pct 95 || doctor_fact_ge inode_max_pct 95; then
    doctor_cause_add storage_capacity urgent observed "Риск исчерпания диска или inode" "Максимум заполнения диска ${disk:-н/д}%; inode ${inode:-н/д}%." "Открой Storage Analyzer и проверь затронутую точку монтирования." "Максимумы могут относиться к разным файловым системам; не установлена связь с конкретной службой."
  fi
  wait="$(doctor_fact cpu_iowait)"; io="$(doctor_fact psi_io)"
  if doctor_fact_ge io_error_records 1; then
    doctor_cause_add storage_errors urgent observed "Ошибки I/O или файловой системы в журнале" "Записи: $(doctor_fact io_error_records); I/O wait ${wait:-н/д}%; PSI I/O ${io:-н/д}%." "Проверь точное устройство, время ошибки и резервные копии; не запускай fsck на смонтированном диске." "Совпадение по времени с текущей нагрузкой не подтверждено."
  elif doctor_fact_ge cpu_iowait 15 && doctor_fact_ge psi_io 20; then
    doctor_cause_add io_pressure high supported "Вероятное узкое место I/O" "I/O wait $wait%; PSI I/O $io%." "Повтори измерения, проверь интенсивность I/O по процессам и задержки диска." "I/O wait и PSI не различают нагрузку гостя и проблемы хранилища хостера."
  elif doctor_fact_ge cpu_iowait 15; then
    doctor_cause_add io_wait normal possible "Возможное ожидание I/O" "I/O wait $wait%; PSI I/O ${io:-н/д}%." "Повтори замер под нагрузкой и проверь диск." "Одного короткого измерения недостаточно для определения причины."
  fi
  steal="$(doctor_fact cpu_steal)"; busy="$(doctor_fact cpu_busy)"; load="$(doctor_fact load_per_cpu_pct)"
  if doctor_fact_ge cpu_steal 15; then
    doctor_cause_add cpu_steal high supported "Возможна конкуренция за CPU гипервизора" "Steal $steal%; собственная загрузка ${busy:-н/д}%; load/CPU ${load:-н/д}%." "Повтори замеры в разные моменты, сохрани результаты для хостера." "Steal наблюдался в коротком окне; причины планирования CPU и состояние соседей неизвестны."
  elif doctor_fact_ge cpu_busy 90 && doctor_fact_ge load_per_cpu_pct 150; then
    if doctor_fact_le cpu_iowait 14 && doctor_fact_le cpu_steal 14; then
      doctor_cause_add cpu_saturation high supported "Вероятная перегрузка доступных CPU" "CPU $busy%; load/CPU $load%; I/O wait $wait%; steal $steal%." "Проверь наиболее активные процессы и ограничения CPU." "Load усреднён за минуту, CPU — за секунду; повтори замеры."
    else
      doctor_cause_add cpu_load normal possible "Повышенная нагрузка на CPU" "CPU $busy%; load/CPU $load%." "Проверь процессы, I/O и steal." "Не все альтернативные причины исключены."
    fi
  fi
}
doctor_correlate_network() {
  local dns https rc route ntp sent ret
  dns="$(doctor_fact dns)"; https="$(doctor_fact https4)"; rc="$(doctor_fact https4_rc)"
  route="$(doctor_fact route4)"; ntp="$(doctor_fact ntp)"
  if [[ $route == absent ]]; then
    doctor_cause_add ipv4_route high observed "Нет IPv4-маршрута к контрольному адресу" "Локальный ip route get не нашёл маршрут." "Проверь интерфейсы, таблицы маршрутов и policy routing; не меняй их в текущей SSH-сессии вслепую." "Не проверено, нужен ли IPv4 на этом сервере; другие адреса могут маршрутизироваться иначе."
  elif [[ $dns == failed && $https == failed && $rc == 6 && $route == present ]]; then
    doctor_cause_add dns_failure high supported "Вероятная проблема разрешения имён" "Маршрут найден, getent не разрешил example.com, curl code 6." "Проверь системный resolver и другие домены." "Один домен и локальный маршрут не доказывают общую доступность сети или отказ всех DNS."
  elif [[ $https == failed && $rc == 60 && $ntp == no ]]; then
    doctor_cause_add tls_time high possible "Возможная связь ошибки TLS с системным временем" "curl code 60; NTPSynchronized=no." "Сравни фактическое время UTC, срок сертификата и цепочку доверия; не отключай TLS-проверку." "Отсутствие синхронизации не означает неверное время; возможна проблема CA или сертификата."
  elif [[ $https == failed ]]; then
    case $rc in
      6) doctor_cause_add dns_probe normal possible "Контрольный HTTPS-запрос не разрешил имя" "curl code 6; getent: ${dns:-н/д}." "Сравни resolver и другие домены." "Недостаточно данных для общего диагноза DNS." ;;
      7|28) doctor_cause_add connection_probe normal possible "Контрольное соединение не установлено или превысило лимит" "curl code $rc; маршрут: ${route:-н/д}." "Проверь другие ресурсы и путь до них." "Причина может быть локальной, внешней или связана с удалённым сервером." ;;
      35|60) doctor_cause_add tls_probe normal possible "Ошибка TLS контрольного соединения" "curl code $rc; NTP: ${ntp:-н/д}." "Проверь время, CA и сертификат." "Причина не установлена." ;;
    esac
  fi
  sent="$(doctor_fact tcp_sent)"; ret="$(doctor_fact tcp_retrans)"
  if doctor_uint "$sent" && doctor_uint "$ret" && (( sent >= 100 && ret >= 5 )) && awk -v s="$sent" -v r="$ret" 'BEGIN{exit !(r/s>=0.05)}'; then
    doctor_cause_add tcp_retrans normal possible "Повышенные повторные передачи TCP" "OutSegs +$sent; RetransSegs +$ret за короткое окно." "Повтори измерение во время проблемы; сравни направления и удалённые узлы." "Счётчики не дают точный процент потерь и не указывают, на каком участке проблема."
  fi
}
doctor_correlate_services() {
  local docker unit remna flag
  docker="$(doctor_fact docker)"; unit="$(doctor_fact docker_unit)"
  remna="$(doctor_fact remna)"; flag="$(doctor_fact remna_stop_flag)"
  if [[ $(doctor_fact remna_restore_pending) == yes ]]; then
    doctor_cause_add remna_restore_pending urgent observed "Незавершённое восстановление Remnanode" "Сохранён защитный маркер восстановления." "Открой Remnanode и проверь резервную копию; заверши восстановление." "Маркер не доказывает остановку уже работающего контейнера; не обходи защиту ручным запуском."
  elif [[ $(doctor_fact remna_configured) == yes && $flag == 0 && $docker != ok && -n $docker ]]; then
    case $unit in
      inactive|failed)
        doctor_cause_add docker_dependency high supported "Сначала проверь Docker, затем Remnanode" "Docker API недоступен; docker.service=$unit; Compose Remnanode настроен." "Открой Service Manager и журналы Docker, затем повтори диагностику ноды." "Не установлено, почему служба остановлена; возможен иной Docker context." ;;
      *)
        doctor_cause_add docker_dependency high observed "Диагностика Remnanode ограничена доступом к Docker" "Docker: $docker; состояние юнита ${unit:-н/д}." "Проверь daemon, контекст и доступ к Docker." "Недоступные данные не доказывают, что Docker или Xray упали." ;;
    esac
  elif [[ $remna == not_running && $flag == 0 ]]; then
    doctor_cause_add remna_state high observed "Remnanode не в состоянии running" "Docker доступен; стандартный контейнер $(doctor_fact remna_container_state)." "Проверь Compose и журналы контейнера; только потом решай, нужен ли запуск." "Причина остановки и работоспособность Xray неизвестны."
  elif [[ $remna == running && $flag == 1 ]]; then
    doctor_cause_add remna_marker normal observed "Несогласованность маркера ручной остановки" "Контейнер running, маркер остановки присутствует." "Проверь, как была запущена нода, и состояние Watchdog." "Не удаляй маркер автоматически."
  fi
}
doctor_correlate() {
  doctor_causes_reset
  doctor_correlate_resources
  doctor_correlate_network
  doctor_correlate_services
  return 0
}
doctor_render_causes() {
  local p i conf title
  ui_section "Приоритетные причины"
  if (( ${#DOC_CAUSE_ID[@]} == 0 )); then
    if (( DOC_COUNTS[unknown] )); then
      hint "Недостаточно данных для уверенного вывода."
    else
      hint "Правила корреляции не выявили приоритетных причин."
    fi
    hint "Это не гарантирует исправность сервера; смотри отдельные проверки."
    return 0
  fi
  for p in urgent high normal; do
    case $p in urgent) title="Срочно проверить" ;; high) title="Высокий приоритет" ;; normal) title="Дополнительно проверить" ;; esac
    for i in "${!DOC_CAUSE_ID[@]}"; do
      [[ ${DOC_CAUSE_PRIORITY[i]} == "$p" ]] || continue
      case ${DOC_CAUSE_CONF[i]} in observed) conf="наблюдаемый факт" ;; supported) conf="поддержано данными" ;; possible) conf="гипотеза" ;; esac
      ui_wrap "  " "${C_CYAN}[$title]$C_RESET ${DOC_CAUSE_TITLE[i]} ($conf)" "    "
      ui_wrap "    " "Факты: ${DOC_CAUSE_EVIDENCE[i]}" "    "
      ui_wrap "    " "Далее: ${DOC_CAUSE_NEXT[i]}" "    "
      ui_wrap "    " "Ограничение: ${DOC_CAUSE_LIMIT[i]}" "    "
    done
  done
}

# ══════════════════════════ VPS Doctor: guided recovery ══════════════════════════
# Fixed dispatch only; no eval, command strings, or automatic repair.
doctor_action_route() {
  case $1 in
    memory_pressure|memory_oom|memory_low|cpu_steal|cpu_saturation|cpu_load|io_pressure|io_wait) echo resources ;;
    storage_capacity) echo storage ;;
    storage_errors) echo logs ;;
    ipv4_route|dns_failure|dns_probe|connection_probe|tls_time|tls_probe|tcp_retrans) echo network ;;
    docker_dependency) echo services ;;
    remna_state|remna_marker|remna_restore_pending) echo remna ;;
    *) return 1 ;;
  esac
}
doctor_action_open() {
  local route
  route="$(doctor_action_route "$1")" || return 1
  case $route in
    resources) mod_dashboard ;;
    storage) menu_storage ;;
    logs) menu_logs ;;
    network) menu_net ;;
    services) menu_services ;;
    remna) menu_remna ;;
    *) return 1 ;;
  esac
}
doctor_actions_menu() {
  local i pick
  header "VPS Doctor — рекомендации"
  if (( ${#DOC_CAUSE_ID[@]} == 0 )); then info "Приоритетных направлений нет. Изучи отдельные проверки."; pause; return 0; fi
  for i in "${!DOC_CAUSE_ID[@]}"; do
    ui_numbered "$((i+1))" "${DOC_CAUSE_TITLE[i]}"
    hint "${DOC_CAUSE_NEXT[i]}"
  done
  ask_re "Номер рекомендации (0 — назад)" "0" '^[0-9]{1,2}$' "Укажи номер."
  pick=$((10#$ASK_RESULT))
  (( pick > 0 && pick <= ${#DOC_CAUSE_ID[@]} )) || return 0
  i=$((pick-1))
  hint "${DOC_CAUSE_LIMIT[i]}"
  warn "Откроется существующий модуль. Doctor сам ничего не изменяет; действия выполняются по его штатным подтверждениям."
  confirm "Открыть инструмент?" N || return 0
  doctor_action_open "${DOC_CAUSE_ID[i]}" || warn "Инструмент завершился с ошибкой или был прерван."
  info "После проверки или исправления выбери повторную диагностику, чтобы сравнить состояние."
  pause
}

# ══════════════════════════ VPS Doctor: private history and reports ══════════════════════════
# Persist only a closed set of structured IDs, states and numeric facts.
# No hostnames, IPs, mount names, command lines, raw logs or config contents.
DOC_HISTORY_LIMIT=30
DOC_SAVED_PATH=""
DOC_PREVIOUS_PATH=""
declare -a DOC_HISTORY_FILES=()

doctor_history_dir() { printf '%s/doctor-history' "$STATE_DIR"; }
doctor_history_safe_dir() { # reject foreign or writable directory, including symlink
  local owner mode
  [[ -d $1 && ! -L $1 ]] || return 1
  read -r owner mode < <(stat -c '%u %a' -- "$1") || return 1
  [[ $owner == "$EUID" && $mode =~ ^[0-7]{3,4}$ ]] || return 1
  (( (8#$mode & 0022) == 0 ))
}
doctor_history_prepare() {
  local dir
  dir="$(doctor_history_dir)"
  [[ ! -L $STATE_DIR && ! -L $dir ]] || return 1
  (umask 077; mkdir -p -- "$STATE_DIR") || return 1
  doctor_history_safe_dir "$STATE_DIR" || return 1
  (umask 077; mkdir -p -- "$dir") || return 1
  doctor_history_safe_dir "$dir" || return 1
  chmod 700 -- "$dir"
}
doctor_history_safe_file() {
  local owner links mode
  [[ -f $1 && ! -L $1 ]] || return 1
  read -r owner links mode < <(stat -c '%u %h %a' -- "$1") || return 1
  [[ $owner == "$EUID" && $links == 1 && $mode == 600 ]]
}
doctor_fact_keys() {
  printf '%s\n' cpu_busy cpu_iowait cpu_steal mem_available_pct swap_total_kb swap_used_pct load_per_cpu_pct disk_max_pct inode_max_pct psi_cpu psi_memory psi_io oom_records io_error_records tcp_sent tcp_retrans failed_services docker_restarting docker_unhealthy docker_oom
}
doctor_snapshot_write() {
  local i key value
  local stamp
  stamp="$(date -u +%FT%TZ)" || return 1
  printf 'schema\t1\nmode\t%s\ntime\t%s\n' "$DOC_MODE" "$stamp" || return 1
  for i in "${!DOC_IDS[@]}"; do
    [[ ${DOC_IDS[i]} =~ ^[a-z0-9_]+$ ]] || continue
    case ${DOC_STATUS[i]} in ok|warn|bad|unknown|info) printf 'finding\t%s\t%s\n' "${DOC_IDS[i]}" "${DOC_STATUS[i]}" || return 1 ;; esac
  done
  for i in "${!DOC_CAUSE_ID[@]}"; do
    [[ ${DOC_CAUSE_ID[i]} =~ ^[a-z0-9_]+$ ]] || continue
    printf 'cause\t%s\t%s\t%s\n' "${DOC_CAUSE_ID[i]}" "${DOC_CAUSE_PRIORITY[i]}" "${DOC_CAUSE_CONF[i]}" || return 1
  done
  while IFS= read -r key; do
    value="$(doctor_fact "$key")"
    if doctor_uint "$value"; then printf 'fact\t%s\t%s\n' "$key" "$value" || return 1; fi
  done < <(doctor_fact_keys)
  return 0
}
doctor_history_list() {
  local dir path
  dir="$(doctor_history_dir)"
  DOC_HISTORY_FILES=()
  doctor_history_safe_dir "$STATE_DIR" && doctor_history_safe_dir "$dir" || return 0
  while IFS= read -r path; do
    doctor_history_safe_file "$path" || continue
    [[ ${path##*/} =~ ^[0-9]{8}T[0-9]{6}Z-[0-9]{9}-(quick|full|resources|network|services)\.tsv$ ]] || continue
    DOC_HISTORY_FILES+=("$path")
  done < <(find "$dir" -maxdepth 1 -type f -name '*.tsv' -print | LC_ALL=C sort -r)
  return 0
}
doctor_history_save_locked() {
  local dir tmp stamp path i
  doctor_history_prepare || return 1
  dir="$(doctor_history_dir)"
  [[ ! -L $dir/.lock ]] || return 1
  if [[ -e $dir/.lock ]]; then
    # Upgrade the old root-owned regular lock (created with the old umask).
    local owner links
    [[ -f $dir/.lock ]] || return 1
    read -r owner links < <(stat -c '%u %h' -- "$dir/.lock") || return 1
    [[ $owner == "$EUID" && $links == 1 ]] || return 1
    chmod 600 -- "$dir/.lock" || return 1
  fi
  umask 077
  exec 8>>"$dir/.lock" || return 1
  doctor_history_safe_file "$dir/.lock" || return 1
  flock -x -w 5 8 || return 1
  stamp="$(date -u +%Y%m%dT%H%M%SZ-%N)" || return 1
  path="$dir/$stamp-$DOC_MODE.tsv"
  tmp="$(mktemp "$dir/.snapshot.XXXXXXXX")" || return 1
  if ! doctor_snapshot_write >"$tmp" || ! chmod 600 "$tmp" || ! doctor_snapshot_valid "$tmp" || ! mv -T -- "$tmp" "$path"; then
    rm -f -- "$tmp"; return 1
  fi
  doctor_history_list
  for ((i=DOC_HISTORY_LIMIT;i<${#DOC_HISTORY_FILES[@]};i++)); do
    rm -f -- "${DOC_HISTORY_FILES[i]}" || true
  done
  printf '%s\n' "$path"
}
doctor_history_save() {
  local previous=$DOC_SAVED_PATH
  DOC_SAVED_PATH=""
  DOC_PREVIOUS_PATH=""
  # Command substitution confines lock descriptor to child.
  DOC_SAVED_PATH="$(doctor_history_save_locked)" || return 1
  local path
  if [[ -n $previous && $previous != "$DOC_SAVED_PATH" && $previous == *-"$DOC_MODE".tsv ]] && doctor_snapshot_valid "$previous"; then
    DOC_PREVIOUS_PATH=$previous; return 0
  fi
  doctor_history_list
  for path in "${DOC_HISTORY_FILES[@]}"; do
    [[ $path < "$DOC_SAVED_PATH" && $path == *-"$DOC_MODE".tsv ]] || continue
    doctor_snapshot_valid "$path" || continue
    DOC_PREVIOUS_PATH=$path; break
  done
  return 0
}
doctor_snapshot_valid() {
  doctor_history_safe_file "$1" || return 1
  local bytes
  bytes="$(stat -c %s -- "$1")" || return 1
  (( bytes > 0 && bytes <= 65536 )) || return 1
  LC_ALL=C awk -F '\t' -v allowed="$(doctor_fact_keys | paste -sd ' ' -)" '
    BEGIN {n=split(allowed,k," ");for(i=1;i<=n;i++)keys[k[i]]=1}
    NR==1 {if(NF!=2 || $1!="schema" || $2!="1")exit 1;next}
    NR==2 {if(NF!=2 || $1!="mode" || $2!~/^(quick|full|resources|network|services)$/)exit 1;next}
    NR==3 {if(NF!=2 || $1!="time" || $2!~/^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$/)exit 1;next}
    $1=="finding" && NF==3 && length($2)<=64 && $2~/^[a-z0-9_]+$/ && $3~/^(ok|warn|bad|unknown|info)$/ {if(seen[$1,$2]++)exit 1;next}
    $1=="cause" && NF==4 && length($2)<=64 && $2~/^[a-z0-9_]+$/ && $3~/^(urgent|high|normal)$/ && $4~/^(observed|supported|possible)$/ {if(seen[$1,$2]++)exit 1;next}
    $1=="fact" && NF==3 && ($2 in keys) && $3~/^(0|[1-9][0-9]{0,12})$/ {if(seen[$1,$2]++)exit 1;next}
    {exit 1} END{if(NR<3 || NR>300)exit 1}' "$1"
}
doctor_compare() {
  local before=$1 after=$2
  doctor_snapshot_valid "$before" && doctor_snapshot_valid "$after" || return 1
  [[ $(awk -F '\t' '$1=="mode"{print $2}' "$before") == "$(awk -F '\t' '$1=="mode"{print $2}' "$after")" ]] || return 1
  awk -F '\t' '
    NR==FNR {if($1=="finding") old[$2]=$3;if($1=="fact") f[$2]=$3;next}
    $1=="finding" {
      present[$2]=1
      if($2 in old && old[$2]!=$3) {
        if(old[$2]=="unknown" || $3=="unknown" || old[$2]=="info" || $3=="info") label="Изменилась доступность/категория"
        else if($3=="ok") label="Проверка теперь OK"
        else if(old[$2]=="ok" || (old[$2]=="warn" && $3=="bad")) label="Ухудшение"
        else label="Изменение"
        printf "  %s: %s (%s → %s)\n",label,$2,old[$2],$3; n++
      } else if(!($2 in old)) {printf "  Новая проверка: %s (%s)\n",$2,$3;n++}
    }
    $1=="fact" && $2 in f && $3!=f[$2] && $2 !~ /^(tcp_|oom_records|io_error_records)/ {
      printf "  Метрика %s: %s → %s\n",$2,f[$2],$3;n++
    }
    END {
      for(k in old)if(!(k in present)){printf "  Не проверено повторно: %s (было %s)\n",k,old[k];n++}
      if(!n)print "  Изменений сопоставимых статусов и метрик не найдено."
      print "  Сравнение снимков не доказывает устранение первопричины."
    }' "$before" "$after"
}
doctor_report_txt() {
  doctor_snapshot_valid "$1" || return 1
  printf 'VPS Doctor — структурированный отчёт\n'
  awk -F '\t' '{if($1=="finding")printf "Проверка: %s — %s\n",$2,$3;else if($1=="cause")printf "Гипотеза: %s — %s / %s\n",$2,$3,$4;else if($1=="fact")printf "Метрика: %s = %s\n",$2,$3;else printf "%s: %s\n",$1,$2}' "$1"
}
doctor_report_json() {
  # All interpolated tokens are validated by doctor_snapshot_valid. No arbitrary text.
  doctor_snapshot_valid "$1" || return 1
  awk -F '\t' '
    $1=="schema"{schema=$2}
    $1=="mode"{mode=$2}
    $1=="time"{time=$2}
    $1=="finding"{a[++n]=sprintf("{\"id\":\"%s\",\"status\":\"%s\"}",$2,$3)}
    $1=="cause"{b[++m]=sprintf("{\"id\":\"%s\",\"priority\":\"%s\",\"support\":\"%s\"}",$2,$3,$4)}
    $1=="fact"{c[++k]=sprintf("\"%s\":%s",$2,$3)}
    END {
      printf "{\"schema\":%s,\"mode\":\"%s\",\"time\":\"%s\",\"findings\":[",schema,mode,time
      for(i=1;i<=n;i++)printf "%s%s",(i>1?",":""),a[i]
      printf "],\"causes\":["
      for(i=1;i<=m;i++)printf "%s%s",(i>1?",":""),b[i]
      printf "],\"facts\":{"
      for(i=1;i<=k;i++)printf "%s%s",(i>1?",":""),c[i]
      print "}}"
    }' "$1"
}
doctor_export() ( # explicit export; private independent pair, no overwrite
  local snapshot=$1 dir out
  doctor_snapshot_valid "$snapshot" || return 1
  doctor_history_prepare || return 1
  dir="$(doctor_history_dir)"
  out="$(mktemp -d "$dir/export.XXXXXXXX")" || return 1
  umask 077
  if ! doctor_report_txt "$snapshot" >"$out/report.txt" || ! doctor_report_json "$snapshot" >"$out/report.json"; then
    rm -rf -- "$out"; return 1
  fi
  printf '  TXT:  %s/report.txt\n  JSON: %s/report.json\n' "$out" "$out"
)
doctor_history_menu() {
  local i pick selected
  header "VPS Doctor — история"
  if ! doctor_history_prepare; then err "История недоступна: проверь владельца и права каталога."; pause; return 1; fi
  doctor_history_list
  if (( ${#DOC_HISTORY_FILES[@]} == 0 )); then info "История пока пуста."; pause; return 0; fi
  for i in "${!DOC_HISTORY_FILES[@]}"; do
    ui_numbered "$((i+1))" "${DOC_HISTORY_FILES[i]##*/}"
  done
  ask_re "Номер снимка (0 — назад)" "0" '^[0-9]{1,2}$' "Укажи номер."
  pick=$((10#$ASK_RESULT))
  (( pick > 0 && pick <= ${#DOC_HISTORY_FILES[@]} )) || return 0
  selected="${DOC_HISTORY_FILES[pick-1]}"
  if ! doctor_snapshot_valid "$selected"; then err "Снимок повреждён или недоступен."; pause; return 1; fi
  doctor_report_txt "$selected" | show_paged
  if confirm "Экспортировать TXT и JSON?" N; then doctor_export "$selected" || err "Не удалось экспортировать."; fi
  pause
}

# ══════════════════════════ VPS Doctor: interface ══════════════════════════

doctor_render_summary() {
  ui_section "Результат"
  ui_kv "Пунктов" "${#DOC_IDS[@]} · $DOC_ELAPSED с" 12
  if (( DOC_COUNTS[bad] > 0 )); then ui_line bad "Проблемы: ${DOC_COUNTS[bad]}"; else ui_line off "Проблемы: 0"; fi
  if (( DOC_COUNTS[warn] > 0 )); then ui_line warn "Предупреждения: ${DOC_COUNTS[warn]}"; else ui_line off "Предупреждения: 0"; fi
  if (( DOC_COUNTS[ok] > 0 )); then ui_line ok "OK: ${DOC_COUNTS[ok]}"; else ui_line off "OK: 0"; fi
  if (( DOC_COUNTS[unknown] > 0 )); then
    ui_line unknown "Не подтверждено: ${DOC_COUNTS[unknown]}"
    hint "Неподтверждённые пункты не считаются успешными."
  else
    ui_line off "Не подтверждено: 0"
  fi
  ui_kv "Информация" "${DOC_COUNTS[info]}" 12
  echo
  doctor_render_causes
  hint "Снимок состояния, не постоянный мониторинг. Выводы ограничены проверенными источниками."
}
doctor_render_details() {
  local i state label color
  ui_section "Отдельные проверки"
  for state in bad warn unknown ok info; do
    case $state in
      bad) label="ПРОБЛЕМА"; color=$C_RED ;;
      warn) label="ВНИМАНИЕ"; color=$C_YELLOW ;;
      unknown) label="НЕ ПОДТВЕРЖДЕНО"; color=$C_CYAN ;;
      ok) label="OK"; color=$C_GREEN ;;
      info) label="ИНФО"; color=$C_CYAN ;;
    esac
    for i in "${!DOC_IDS[@]}"; do
      [[ ${DOC_STATUS[i]} == "$state" ]] || continue
      if (( UI_W < 40 )); then
        ui_wrap "  " "[$label]" "    " "$color"
        ui_wrap "    " "${DOC_TITLES[i]}" "    "
      else
        ui_wrap "  ${color}[$label]$C_RESET " "${DOC_TITLES[i]}" "    "
      fi
      [[ -z ${DOC_EVIDENCE[i]} ]] || ui_wrap "    " "${DOC_EVIDENCE[i]}" "    "
      if [[ $state != ok && -n ${DOC_ADVICE[i]} ]]; then ui_wrap "    → " "${DOC_ADVICE[i]}" "      "; fi
    done
  done
  echo
}
doctor_render() {
  doctor_render_summary
  hr
  doctor_render_details
}
doctor_session_result() {
  header "VPS Doctor — результат"
  doctor_render_summary
  if [[ -n $DOC_PREVIOUS_PATH && -n $DOC_SAVED_PATH ]]; then
    hint "Доступно сравнение с предыдущим снимком того же режима (пункт 5)."
  fi
}
doctor_cli() {
  case $1 in quick|full|resources|network|services) ;; *) err "Режим Doctor: quick, full, resources, network, services"; return 64 ;; esac
  doctor_scan "$1" || return $?
  doctor_render
  doctor_exit_status
}
doctor_session() {
  local mode=$1
  while true; do
    header "VPS Doctor — диагностика"
    info "Собираю системные данные (без изменения настроек)…"
    doctor_scan "$mode" || return $?
    if ! doctor_history_save; then warn "Не удалось сохранить снимок; диагностика доступна."; fi
    doctor_session_result
    while true; do
      UI_MENU_ITEMS=()
      echo
      menu_item 1 "Рекомендации и переход к инструменту"
      menu_item 2 "Повторить диагностику"
      menu_item 3 "Экспорт TXT и JSON"
      menu_item 4 "Подробные результаты"
      menu_item 5 "Сравнение диагностик"
      menu_item 0 "Назад"
      read_choice
      case $CHOICE in
        1) doctor_actions_menu; doctor_session_result ;;
        2) break ;;
        3) if [[ -n $DOC_SAVED_PATH ]]; then doctor_export "$DOC_SAVED_PATH" || err "Не удалось экспортировать."; else warn "Снимок не сохранён."; fi; pause; doctor_session_result ;;
        4) doctor_render_details | show_paged; pause; doctor_session_result ;;
        5) if [[ -n $DOC_PREVIOUS_PATH && -n $DOC_SAVED_PATH ]]; then doctor_compare "$DOC_PREVIOUS_PATH" "$DOC_SAVED_PATH" | show_paged || warn "Сравнение недоступно."; else info "Нет предыдущего сопоставимого снимка."; fi; pause; doctor_session_result ;;
        0) return 0 ;;
        *) warn "Нет такого пункта." ;;
      esac
    done
  done
}
mod_doctor_scan() {
  # Child owns scan/results; interruption cannot terminate parent menu.
  run_interruptible bash -c 'VPSMENU_SOURCE_ONLY=1 source "$1"; os_pretty_init; doctor_session "$2"' _ "$SELF" "$1"
}
menu_doctor() {
  while true; do
    header "VPS Doctor"
    hint "Диагностика и поиск причин неисправностей"
    echo
    menu_item 1 "Быстрая проверка (локальная)"
    menu_item 2 "Полная диагностика (включая внешние запросы)"
    echo
    menu_item 3 "Сервер тормозит — ресурсы и ядро"
    menu_item 4 "Проблемы с сетью и интернетом"
    menu_item 5 "Службы, Docker, Remnanode и SSH"
    menu_item 6 "История диагностик"
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      1) mod_doctor_scan quick ;;
      2) mod_doctor_scan full ;;
      3) mod_doctor_scan resources ;;
      4) mod_doctor_scan network ;;
      5) mod_doctor_scan services ;;
      6) doctor_history_menu ;;
      0) return 0 ;;
      *) warn "Нет такого пункта."; sleep 1 ;;
    esac
  done
}

# ══════════════════════════ Панель статусов и обзор системы ══════════════════════════

status_panel() {
  local s ports pass txt ssh_data

  if cmd_exists sshd; then
    ssh_data="$(sshd_snapshot)" || ssh_data=""
    s="$(sshd_effective permitrootlogin "$ssh_data")"
    ports="$(detect_ssh_ports "$ssh_data")"
    pass="$(sshd_effective passwordauthentication "$ssh_data")"
    if [[ $pass == yes ]]; then pass=да; elif [[ $pass == no ]]; then pass=нет; else pass="?"; fi
    txt="порт ${ports:-?} · пароль: ${pass}"
    if [[ $s == no ]]; then ui_kv "SSH" "$(badge ok "root запрещён · $txt")" 10
    elif [[ -n $s ]]; then ui_kv "SSH" "$(badge warn "root разрешён · $txt")" 10
    else ui_kv "SSH" "$(badge warn "конфигурация недоступна")" 10; fi
  else
    ui_kv "SSH" "$(badge off 'sshd не найден')" 10
  fi

  local public6=0
  ipv6_has_public && public6=1
  if ipv6_is_disabled; then
    ui_kv "IPv6" "$(badge ok 'выключен')" 10
  elif (( public6 )) && ipv6_has_default_route; then
    ui_kv "IPv6" "$(badge ok 'публичный адрес и маршрут есть')" 10
  elif (( public6 )); then
    ui_kv "IPv6" "$(badge warn 'адрес есть, маршрута нет')" 10
  else
    ui_kv "IPv6" "$(badge warn 'включён, публичный адрес не найден')" 10
  fi

  if ! cmd_exists ufw; then ui_kv "UFW" "$(badge off 'не установлен')" 10
  elif ufw_is_active; then ui_kv "UFW" "$(badge ok 'активен')" 10
  else ui_kv "UFW" "$(badge warn 'установлен, выключен')" 10; fi

  if ! cmd_exists nft; then ui_kv "nftables" "$(badge off 'не установлен')" 10
  elif service_active nftables; then ui_kv "nftables" "$(badge ok 'активен')" 10
  else ui_kv "nftables" "$(badge warn 'установлен, служба не запущена')" 10; fi

  if ! cmd_exists fail2ban-client; then ui_kv "Fail2ban" "$(badge off 'не установлен')" 10
  elif service_active fail2ban; then ui_kv "Fail2ban" "$(badge ok 'работает')" 10
  else ui_kv "Fail2ban" "$(badge warn 'установлен, не запущен')" 10; fi

  if ! cmd_exists docker; then ui_kv "Docker" "$(badge off 'не установлен')" 10
  elif service_active docker; then ui_kv "Docker" "$(badge ok 'работает')" 10
  else ui_kv "Docker" "$(badge warn 'установлен, не запущен')" 10; fi

  local rs
  rs="$(remna_panel_state)"
  ui_kv "Remnanode" "$(badge "${rs%%|*}" "${rs#*|}")" 10

  if warp_detected; then ui_kv "WARP" "$(badge ok 'обнаружен')" 10
  else ui_kv "WARP" "$(badge off 'не обнаружен')" 10; fi

  local cc swp lvl=ok
  cc="$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)"
  swp="$(free -h 2>/dev/null | awk '/^Swap:/ {print $2}')"
  if [[ $cc == bbr ]]; then txt="BBR вкл"; else txt="BBR выкл"; lvl=warn; fi
  if [[ -n $swp && $swp != 0B ]]; then txt+=" · swap $swp"; else txt+=" · swap нет"; lvl=warn; fi
  if [[ -f /etc/apt/apt.conf.d/20auto-upgrades ]] && grep -q 'Unattended-Upgrade "1"' /etc/apt/apt.conf.d/20auto-upgrades; then
    txt+=" · автообновл. вкл"
  else
    txt+=" · автообновл. выкл"; lvl=warn
  fi
  ui_kv "Оптимизация" "$(badge "$lvl" "$txt")" 10
}

mod_overview() {
  header "9. Обзор системы"
  ui_kv "Ядро" "$(uname -r)" 10
  ui_kv "Аптайм" "$(uptime -p 2>/dev/null | sed 's/^up //')" 10
  ui_kv "IP-адрес" "$(hostname -I 2>/dev/null | awk '{print $1}')" 10
  ui_kv "Память" "$(free -h | awk '/^Mem:/ {print $3 " / " $2}')" 10
  ui_kv "Диск /" "$(df -h / | awk 'NR==2 {print $3 " / " $2 " (" $5 ")"}')" 10
  hr
  status_panel
  hr
  info "Лог действий скрипта: $LOG_FILE"
  pause
}

# ══════════════════════════ Главное меню и точка входа ══════════════════════════

main_menu_render() {
  header "Главное меню"
  if (( ! UI_COMPACT )); then
    ui_section "Состояние сервера"
    status_panel
  else
    hint "Статусы сервера — пункт 11."
  fi
  if [[ -n $UPDATE_AVAILABLE ]]; then
    ui_line warn "Доступна новая версия: $APP_VERSION → $UPDATE_AVAILABLE (пункт 12 → 1)"
  fi
  ui_section "Наблюдение"
  menu_item d "Панель состояния сервера"
  menu_item s "Управление службами systemd"
  menu_item a "Аудит безопасности"
  menu_item n "NetBird — приватная сеть (VPN)"
  menu_item m "Анализ диска и хранилища"
  menu_item l "Журналы и ошибки"
  ui_section "Доступ и защита"
  menu_item 1 "Пользователи"
  menu_item 2 "SSH: root, ключи, порт"
  menu_item 3 "UFW (файрвол)"
  menu_item 4 "nftables"
  menu_item 5 "Fail2ban"
  ui_section "Контейнеры и сеть"
  menu_item 6 "Docker"
  menu_item 7 "Remnanode"
  menu_item 8 "WARP Native"
  ui_section "Обслуживание"
  menu_item 9 "Оптимизация и обслуживание"
  menu_item 10 "Мастер быстрой настройки"
  menu_item 11 "Обзор системы"
  menu_item 12 "Управление скриптом (установка, обновление)"
  menu_item 13 "Профили серверов"
  ui_section "Диагностика"
  menu_item 14 "Диагностика сети (speedtest, ping)"
  menu_item 15 "VPS Toolkit — расширенная диагностика"
  menu_item 16 "VPS Doctor — поиск причин неисправностей"
  echo
  menu_item 0 "Выход"
}

main_menu() {
  while true; do
    main_menu_render
    echo; read_choice
    case $CHOICE in
      d|D|в|В) mod_dashboard ;;
      s|S|ы|Ы) menu_services ;;
      a|A|ф|Ф) menu_audit ;;
      n|N|т|Т) menu_netbird ;;
      m|M|ь|Ь) menu_storage ;;
      l|L|д|Д) menu_logs ;;
      1)  mod_user ;;
      2)  menu_ssh ;;
      3)  menu_ufw ;;
      4)  menu_nft ;;
      5)  menu_f2b ;;
      6)  menu_docker ;;
      7)  menu_remna ;;
      8)  mod_warp ;;
      9)  menu_maint ;;
      10) mod_wizard ;;
      11) mod_overview ;;
      12) menu_self ;;
      13) menu_profiles ;;
      14) menu_net ;;
      15) menu_toolkit ;;
      16) menu_doctor ;;
      0|q|Q) echo; ok "Пока!"; exit 0 ;;
      *)  warn "Нет такого пункта."; sleep 1 ;;
    esac
  done
}

main() {
  case "${1:-}" in
    --install)  self_install; exit $? ;;
    --update)   check_os; mod_update; exit $? ;;
    --watchdog) watchdog_run; exit $? ;;
    --geodata-update) remna_locked geo_auto_apply; exit $? ;;
    --dashboard) os_pretty_init; dash_render 1; exit 0 ;;
    --audit)    os_pretty_init; audit_cli "${2:-quick}"; exit $? ;;
    --doctor)   os_pretty_init; doctor_cli "${2:-quick}"; exit $? ;;
    "") ;;
    *) err "Неизвестный аргумент: $1"; usage; exit 2 ;;
  esac
  check_os
  log INFO "Запуск ${APP_NAME} ${APP_VERSION} (${SUDO_USER:-root})"
  first_run_offer
  update_check_cached
  main_menu
}

if [[ -z ${VPSMENU_SOURCE_ONLY:-} ]]; then
  main "$@"
fi

