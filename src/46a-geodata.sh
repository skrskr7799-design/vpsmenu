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
