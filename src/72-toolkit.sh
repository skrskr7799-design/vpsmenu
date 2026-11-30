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
