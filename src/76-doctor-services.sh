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
