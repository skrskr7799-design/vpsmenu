# ══════════════════════════ VPS Doctor: guided recovery ══════════════════════════
# Fixed dispatch only; no eval, command strings, or automatic repair.
doctor_action_route() {
  case $1 in
    memory_pressure|memory_oom|memory_low|cpu_steal|cpu_saturation|cpu_load|io_pressure|io_wait) echo resources ;;
    storage_capacity) echo storage ;;
    storage_errors) echo logs ;;
    ipv4_route|dns_failure|dns_probe|connection_probe|tls_time|tls_probe|tcp_retrans) echo network ;;
    docker_dependency) echo services ;;
    remna_state|remna_marker|remna_restore_pending) echo remna ;;
    *) return 1 ;;
  esac
}
doctor_action_open() {
  local route
  route="$(doctor_action_route "$1")" || return 1
  case $route in
    resources) mod_dashboard ;;
    storage) menu_storage ;;
    logs) menu_logs ;;
    network) menu_net ;;
    services) menu_services ;;
    remna) menu_remna ;;
    *) return 1 ;;
  esac
}
doctor_actions_menu() {
  local i pick
  header "VPS Doctor — рекомендации"
  if (( ${#DOC_CAUSE_ID[@]} == 0 )); then info "Приоритетных направлений нет. Изучи отдельные проверки."; pause; return 0; fi
  for i in "${!DOC_CAUSE_ID[@]}"; do
    ui_numbered "$((i+1))" "${DOC_CAUSE_TITLE[i]}"
    hint "${DOC_CAUSE_NEXT[i]}"
  done
  ask_re "Номер рекомендации (0 — назад)" "0" '^[0-9]{1,2}$' "Укажи номер."
  pick=$((10#$ASK_RESULT))
  (( pick > 0 && pick <= ${#DOC_CAUSE_ID[@]} )) || return 0
  i=$((pick-1))
  hint "${DOC_CAUSE_LIMIT[i]}"
  warn "Откроется существующий модуль. Doctor сам ничего не изменяет; действия выполняются по его штатным подтверждениям."
  confirm "Открыть инструмент?" N || return 0
  doctor_action_open "${DOC_CAUSE_ID[i]}" || warn "Инструмент завершился с ошибкой или был прерван."
  info "После проверки или исправления выбери повторную диагностику, чтобы сравнить состояние."
  pause
}
