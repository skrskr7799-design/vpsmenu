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
