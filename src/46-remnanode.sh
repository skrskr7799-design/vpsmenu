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
