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
