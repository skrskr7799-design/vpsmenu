# ══════════════════════════ VPS Doctor: interface ══════════════════════════

doctor_render_summary() {
  ui_section "Результат"
  ui_kv "Пунктов" "${#DOC_IDS[@]} · $DOC_ELAPSED с" 12
  if (( DOC_COUNTS[bad] > 0 )); then ui_line bad "Проблемы: ${DOC_COUNTS[bad]}"; else ui_line off "Проблемы: 0"; fi
  if (( DOC_COUNTS[warn] > 0 )); then ui_line warn "Предупреждения: ${DOC_COUNTS[warn]}"; else ui_line off "Предупреждения: 0"; fi
  if (( DOC_COUNTS[ok] > 0 )); then ui_line ok "OK: ${DOC_COUNTS[ok]}"; else ui_line off "OK: 0"; fi
  if (( DOC_COUNTS[unknown] > 0 )); then
    ui_line unknown "Не подтверждено: ${DOC_COUNTS[unknown]}"
    hint "Неподтверждённые пункты не считаются успешными."
  else
    ui_line off "Не подтверждено: 0"
  fi
  ui_kv "Информация" "${DOC_COUNTS[info]}" 12
  echo
  doctor_render_causes
  hint "Снимок состояния, не постоянный мониторинг. Выводы ограничены проверенными источниками."
}
doctor_render_details() {
  local i state label color
  ui_section "Отдельные проверки"
  for state in bad warn unknown ok info; do
    case $state in
      bad) label="ПРОБЛЕМА"; color=$C_RED ;;
      warn) label="ВНИМАНИЕ"; color=$C_YELLOW ;;
      unknown) label="НЕ ПОДТВЕРЖДЕНО"; color=$C_CYAN ;;
      ok) label="OK"; color=$C_GREEN ;;
      info) label="ИНФО"; color=$C_CYAN ;;
    esac
    for i in "${!DOC_IDS[@]}"; do
      [[ ${DOC_STATUS[i]} == "$state" ]] || continue
      if (( UI_W < 40 )); then
        ui_wrap "  " "[$label]" "    " "$color"
        ui_wrap "    " "${DOC_TITLES[i]}" "    "
      else
        ui_wrap "  ${color}[$label]$C_RESET " "${DOC_TITLES[i]}" "    "
      fi
      [[ -z ${DOC_EVIDENCE[i]} ]] || ui_wrap "    " "${DOC_EVIDENCE[i]}" "    "
      if [[ $state != ok && -n ${DOC_ADVICE[i]} ]]; then ui_wrap "    → " "${DOC_ADVICE[i]}" "      "; fi
    done
  done
  echo
}
doctor_render() {
  doctor_render_summary
  hr
  doctor_render_details
}
doctor_session_result() {
  header "VPS Doctor — результат"
  doctor_render_summary
  if [[ -n $DOC_PREVIOUS_PATH && -n $DOC_SAVED_PATH ]]; then
    hint "Доступно сравнение с предыдущим снимком того же режима (пункт 5)."
  fi
}
doctor_cli() {
  case $1 in quick|full|resources|network|services) ;; *) err "Режим Doctor: quick, full, resources, network, services"; return 64 ;; esac
  doctor_scan "$1" || return $?
  doctor_render
  doctor_exit_status
}
doctor_session() {
  local mode=$1
  while true; do
    header "VPS Doctor — диагностика"
    info "Собираю системные данные (без изменения настроек)…"
    doctor_scan "$mode" || return $?
    if ! doctor_history_save; then warn "Не удалось сохранить снимок; диагностика доступна."; fi
    doctor_session_result
    while true; do
      UI_MENU_ITEMS=()
      echo
      menu_item 1 "Рекомендации и переход к инструменту"
      menu_item 2 "Повторить диагностику"
      menu_item 3 "Экспорт TXT и JSON"
      menu_item 4 "Подробные результаты"
      menu_item 5 "Сравнение диагностик"
      menu_item 0 "Назад"
      read_choice
      case $CHOICE in
        1) doctor_actions_menu; doctor_session_result ;;
        2) break ;;
        3) if [[ -n $DOC_SAVED_PATH ]]; then doctor_export "$DOC_SAVED_PATH" || err "Не удалось экспортировать."; else warn "Снимок не сохранён."; fi; pause; doctor_session_result ;;
        4) doctor_render_details | show_paged; pause; doctor_session_result ;;
        5) if [[ -n $DOC_PREVIOUS_PATH && -n $DOC_SAVED_PATH ]]; then doctor_compare "$DOC_PREVIOUS_PATH" "$DOC_SAVED_PATH" | show_paged || warn "Сравнение недоступно."; else info "Нет предыдущего сопоставимого снимка."; fi; pause; doctor_session_result ;;
        0) return 0 ;;
        *) warn "Нет такого пункта." ;;
      esac
    done
  done
}
mod_doctor_scan() {
  # Child owns scan/results; interruption cannot terminate parent menu.
  run_interruptible bash -c 'VPSMENU_SOURCE_ONLY=1 source "$1"; os_pretty_init; doctor_session "$2"' _ "$SELF" "$1"
}
menu_doctor() {
  while true; do
    header "VPS Doctor"
    hint "Диагностика и поиск причин неисправностей"
    echo
    menu_item 1 "Быстрая проверка (локальная)"
    menu_item 2 "Полная диагностика (включая внешние запросы)"
    echo
    menu_item 3 "Сервер тормозит — ресурсы и ядро"
    menu_item 4 "Проблемы с сетью и интернетом"
    menu_item 5 "Службы, Docker, Remnanode и SSH"
    menu_item 6 "История диагностик"
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      1) mod_doctor_scan quick ;;
      2) mod_doctor_scan full ;;
      3) mod_doctor_scan resources ;;
      4) mod_doctor_scan network ;;
      5) mod_doctor_scan services ;;
      6) doctor_history_menu ;;
      0) return 0 ;;
      *) warn "Нет такого пункта."; sleep 1 ;;
    esac
  done
}
