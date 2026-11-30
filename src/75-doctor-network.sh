# ══════════════════════════ VPS Doctor: network ══════════════════════════
# Quick scan: local route lookup and passive counters, no external probes.
doctor_route() {
  local family=$1 dest=$2 output state rc=0
  output="$(doctor_query ip "-$family" route get "$dest" 2>&1)" || rc=$?
  if (( rc == 0 )) && [[ $output == *" dev "* && $output != unreachable* && $output != prohibit* && $output != blackhole* ]]; then
    DOC_FACT["route$family"]=present
    doctor_add "route$family" network ok "IPv$family: маршрут найден" "Локальный поиск маршрута; доступность интернета не проверена." ""
  elif (( rc != 0 && rc != 124 && rc != 137 )) && [[ $output == *"Network is unreachable"* || $output == *"No route to host"* ]]; then
    DOC_FACT["route$family"]=absent
    state=warn; [[ $family != 6 ]] || state=info
    doctor_add "route$family" network "$state" "IPv$family: нет маршрута к контрольному адресу" "" "Проверь маршрутизацию, если этот протокол нужен."
  else
    doctor_add "route$family" network unknown "IPv$family: маршрут не подтверждён" "" "Проверь iproute2 и policy routing."
  fi
}
doctor_tcp_values() {
  awk '$1=="Tcp:" && !header {for(i=2;i<=NF;i++) k[$i]=i; header=1; next}
    $1=="Tcp:" && header {
      if(!("OutSegs" in k) || !("RetransSegs" in k) || !("CurrEstab" in k)) exit 1
      a=$(k["OutSegs"]); b=$(k["RetransSegs"]); c=$(k["CurrEstab"])
      if(a!~/^[0-9]+$/ || b!~/^[0-9]+$/ || c!~/^[0-9]+$/) exit 1
      print a,b,c; found=1; exit
    } END{if(!found)exit 1}' "$1"
}
doctor_tcp_delta() {
  awk -v before="$1" -v after="$2" 'BEGIN {
    if(split(before,a)!=3 || split(after,b)!=3) exit 1
    for(i=1;i<=3;i++) if(a[i]!~/^[0-9]+$/ || b[i]!~/^[0-9]+$/) exit 1
    sent=b[1]-a[1]; ret=b[2]-a[2]; if(sent<0 || ret<0)exit 1
    printf "%.0f %.0f %s\n",sent,ret,b[3]
  }'
}
doctor_tcp() {
  local first second delta sent ret established state=info
  if ! first="$(doctor_tcp_values /proc/net/snmp)"; then
    doctor_add tcp network unknown "TCP: счётчики недоступны" "" ""
    return
  fi
  read -r sent ret established <<<"$first"
  if [[ $DOC_MODE == quick ]]; then
    doctor_add tcp network info "TCP: текущие соединения" "Established $established; накопленные retransmissions $ret (не текущие потери)." ""
    return
  fi
  sleep 1
  if ! second="$(doctor_tcp_values /proc/net/snmp)" || ! delta="$(doctor_tcp_delta "$first" "$second")"; then
    doctor_add tcp network unknown "TCP: изменение счётчиков не определено" "" "Повтори измерение."
    return
  fi
  read -r sent ret established <<<"$delta"
  DOC_FACT[tcp_sent]=$sent; DOC_FACT[tcp_retrans]=$ret
  if awk -v s="$sent" -v r="$ret" 'BEGIN {exit !(s>=100 && r>=5 && r/s>=0.05)}'; then state=warn; fi
  doctor_add tcp network "$state" "TCP: активность за 1 с" "OutSegs +$sent; RetransSegs +$ret; established $established." "Повторные передачи не равны потерям пакетов; повтори замер под нагрузкой."
}
doctor_external() {
  local family rc state
  if ! cmd_exists getent; then
    doctor_add dns network unknown "Resolver: getent недоступен" "" ""
  else
    rc=0; doctor_query getent ahostsv4 example.com >/dev/null 2>&1 || rc=$?
    if (( rc == 0 )); then
      DOC_FACT[dns]=ok
      doctor_add dns network ok "Разрешение имени example.com" "Системный resolver вернул IPv4-адрес (возможен кеш)." ""
    elif (( rc == 124 || rc == 137 )); then
      doctor_add dns network unknown "Resolver: истёк лимит запроса" "" ""
    else
      DOC_FACT[dns]=failed
      doctor_add dns network warn "Не удалось разрешить example.com" "Один контрольный запрос." "Проверь resolver, маршруты и другие домены."
    fi
  fi
  for family in 4 6; do
    if [[ $(doctor_fact "route$family") == absent ]]; then
      doctor_add "https$family" network info "HTTPS IPv$family: пропущено" "Нет маршрута к контрольному адресу." ""
      continue
    fi
    if ! cmd_exists curl; then
      doctor_add "https$family" network unknown "HTTPS IPv$family: curl недоступен" "" "Не устанавливается автоматически."
      continue
    fi
    rc=0
    doctor_query curl --disable "-$family" --noproxy '*' --connect-timeout 3 --max-time 4 -fsS -I https://example.com/ >/dev/null 2>&1 || rc=$?
    if (( rc == 0 )); then
      DOC_FACT["https$family"]=ok
      doctor_add "https$family" network ok "HTTPS IPv$family: контрольный ресурс доступен" "example.com, прямое соединение, проверка TLS включена." ""
    elif (( rc == 124 || rc == 137 )); then
      doctor_add "https$family" network unknown "HTTPS IPv$family: истёк лимит запроса" "" ""
    else
      DOC_FACT["https$family"]=failed; DOC_FACT["https${family}_rc"]=$rc
      state=warn; [[ $family != 6 ]] || state=info
      doctor_add "https$family" network "$state" "HTTPS IPv$family: запрос не прошёл" "curl code $rc; причина пока не установлена." "Проверь DNS, TLS, время и маршруты. Один ресурс не определяет состояние всего интернета."
    fi
  done
}
doctor_network_collect() {
  doctor_route 4 1.1.1.1
  doctor_route 6 2606:4700:4700::1111
  doctor_tcp
  if [[ $DOC_MODE == full || $DOC_MODE == network ]]; then doctor_external; fi
}
