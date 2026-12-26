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
