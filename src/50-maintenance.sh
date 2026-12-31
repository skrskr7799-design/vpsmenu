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
