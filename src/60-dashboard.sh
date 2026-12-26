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
