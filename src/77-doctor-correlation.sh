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
