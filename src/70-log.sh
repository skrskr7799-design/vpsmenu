# ══════════════════════════ Анализ журналов ══════════════════════════
# Диагностика журналов. Модуль только читает логи и не меняет состояние сервера.

LA_REPORT_DIR=/var/backups/vpsmenu
LA_TIMEOUT=12
LA_SCAN_BUDGET=60
LA_DEADLINE=0
LA_PERIOD=24h
LA_PRIORITY=3
LA_RAW=
LA_GROUP_FILE=
LA_STATUS=
LA_SSH_OK=0
LA_SSH_FAIL=0

la_budget_remaining() {
  local remaining=$LA_TIMEOUT
  if (( LA_DEADLINE > 0 )); then
    remaining=$((LA_DEADLINE - SECONDS))
    (( remaining > 0 )) || return 1
    (( remaining <= LA_TIMEOUT )) || remaining=$LA_TIMEOUT
  fi
  printf '%s\n' "$remaining"
}

la_query() { # budget applies to external collection, not interactive context queries
  local limit
  limit="$(la_budget_remaining)" || return 124
  timeout -k 1 "$limit" "$@"
}

la_since() {
  case "$1" in
    1h) echo "1 hour ago" ;; 6h) echo "6 hours ago" ;; 24h) echo "24 hours ago" ;;
    3d) echo "3 days ago" ;; 7d) echo "7 days ago" ;; *) echo "24 hours ago" ;;
  esac
}

la_normalize_stream() {
  sed -E -e 's/[0-9]{1,3}(\.[0-9]{1,3}){3}/<IPV4>/g' \
    -e 's/([[:xdigit:]]{1,4}:){2,7}[[:xdigit:]]{0,4}/<IPV6>/g' \
    -e 's/(sshd(-session|-auth)?|sudo|dockerd|containerd|systemd)\[[0-9]+\]/\1[PID]/g' \
    -e 's/(pid|PID)[=: ]+[0-9]+/\1=<PID>/g' \
    -e 's/(port|PORT)[=: ]+[0-9]+/\1=<PORT>/g' \
    -e 's/(user|username)[=: ]+[^ ,;]+/\1=<USER>/g' \
    -e 's/for (invalid user|user) [^ ]+/for \1 <USER>/Ig'
}

la_normalize() { la_normalize_stream <<<"$1"; }

la_parse_lines() { # batch parsing: journal strips hostname, Docker strips timestamp only
  local src=$1 unit=$2 kind=$3 file=$4
  LA_PARSE_SRC="$src" LA_PARSE_UNIT="$unit" awk -v kind="$kind" -v priority="$LA_PRIORITY" '
    BEGIN {OFS="\t"; src=ENVIRON["LA_PARSE_SRC"]; unit=ENVIRON["LA_PARSE_UNIT"]}
    NF {
      ts=$1; body=$0
      sub(/^[^[:space:]]+[[:space:]]+/,"",body)
      if (kind=="journal") sub(/^[^[:space:]]+[[:space:]]+/,"",body)
      gsub(/[[:cntrl:]|]/," ",body)
      low=tolower(body)
      if (src=="system" && low ~ /sshd(-session|-auth)?(\[[0-9]+\])?:/) next
      if (kind=="docker" && low !~ /error|fatal|panic|failed|exception|critical/ &&
          (priority==3 || low !~ /warn(ing)?/)) next
      if (body!="") print src,unit,ts,body
    }
  ' "$file" >>"$LA_RAW"
}
la_collect_journal() {
  local src="$1" unit="$2" priority="$3" tmp rc
  shift 3
  if ! cmd_exists journalctl; then LA_STATUS="$LA_STATUS$src: unavailable"$'\n'; return 1; fi
  tmp="$(mktemp)" || { LA_STATUS="$LA_STATUS$src: temp-file error"$'\n'; return 1; }
  la_query journalctl --since "$(la_since "$LA_PERIOD")" --no-pager -o short-iso-precise -n 1500 -p "$priority" "$@" >"$tmp" 2>&1
  rc=$?
  if (( rc == 0 )); then
    if grep -qiE 'permission denied|access denied' "$tmp"; then LA_STATUS="$LA_STATUS$src: permission denied"$'\n'
    elif grep -qiE 'no journal files|journal files are not accessible' "$tmp"; then LA_STATUS="$LA_STATUS$src: unavailable"$'\n'
    elif [[ ! -s $tmp ]]; then LA_STATUS="$LA_STATUS$src: empty"$'\n'
    else
      if la_parse_lines "$src" "$unit" journal "$tmp"; then LA_STATUS+="$src: ok"$'\n'
      else LA_STATUS+="$src: parse failed"$'\n'; fi
    fi
  elif grep -qiE 'permission denied|access denied' "$tmp"; then LA_STATUS="$LA_STATUS$src: permission denied"$'\n'
  elif (( rc == 124 || rc == 137 )); then LA_STATUS="$LA_STATUS$src: timeout"$'\n'
  else LA_STATUS="$LA_STATUS$src: query failed (exit $rc)"$'\n'; fi
  rm -f "$tmp"
}
la_parse_ssh() {
  local file=$1 result ok_count fail_count details
  result="$(awk -v raw="$LA_RAW" '
    NF {
      ts=$1; body=$0
      sub(/^[^[:space:]]+[[:space:]]+/,"",body)
      sub(/^[^[:space:]]+[[:space:]]+/,"",body)
      gsub(/[[:cntrl:]|]/," ",body); low=tolower(body)
      if (low ~ /accepted (password|publickey|keyboard-interactive)/) {
        ok++; if(ok<=5) examples=examples "SSH accepted: " ts " " body "\n"
      } else if (low ~ /failed (password|publickey)|authentication failure|invalid user|maximum authentication attempts/) {
        fail++; printf "SSH\tsshd\t%s\t%s\n",ts,body >>raw
      }
    }
    END {printf "%d %d\n%s",ok,fail,examples}
  ' "$file")" || return 1
  read -r ok_count fail_count <<<"${result%%$'\n'*}"
  LA_SSH_OK=$ok_count; LA_SSH_FAIL=$fail_count
  if [[ $result == *$'\n'* ]]; then
    details=${result#*$'\n'}
    [[ -z $details ]] || LA_STATUS+="$details"$'\n'
  fi
}

la_collect_ssh() {
  local tmp rc
  if ! cmd_exists journalctl; then LA_STATUS="$LA_STATUS""SSH: unavailable"$'\n'; return; fi
  tmp="$(mktemp)" || { LA_STATUS="$LA_STATUS""SSH: temp-file error"$'\n'; return; }
  la_query journalctl --since "$(la_since "$LA_PERIOD")" --no-pager -o short-iso-precise -n 1500 -u ssh.service -u sshd.service -t sshd -t sshd-session -t sshd-auth >"$tmp" 2>&1
  rc=$?
  if (( rc == 0 )) && ! grep -qiE 'permission denied|access denied' "$tmp"; then
    if grep -qiE 'no journal files|journal files are not accessible' "$tmp"; then
      LA_STATUS+="SSH: unavailable"$'\n'
    elif [[ ! -s $tmp ]]; then
      LA_STATUS+="SSH: empty"$'\n'
    elif la_parse_ssh "$tmp"; then
      LA_STATUS+="SSH: проверено (успешных: $LA_SSH_OK; неудачных: $LA_SSH_FAIL)"$'\n'
    else
      LA_STATUS+="SSH: parse failed"$'\n'
    fi
  elif grep -qiE 'permission denied|access denied' "$tmp"; then LA_STATUS="$LA_STATUS""SSH: permission denied"$'\n'
  elif (( rc == 124 || rc == 137 )); then LA_STATUS="$LA_STATUS""SSH: timeout"$'\n'
  else LA_STATUS="$LA_STATUS""SSH: query failed (exit $rc)"$'\n'; fi
  rm -f "$tmp"
}
la_collect_systemd() {
  local tmp units unit rc count=0
  if ! cmd_exists systemctl || [[ ! -d /run/systemd/system ]]; then LA_STATUS="$LA_STATUS""systemd: unavailable"$'\n'; return; fi
  tmp="$(mktemp)" || { LA_STATUS="$LA_STATUS""systemd: temp-file error"$'\n'; return; }
  la_query systemctl --failed --type=service --no-legend --plain --no-pager >"$tmp" 2>&1
  rc=$?
  if (( rc != 0 )); then
    if grep -qiE 'permission denied|access denied' "$tmp"; then LA_STATUS="$LA_STATUS""systemd: permission denied"$'\n'
    elif (( rc == 124 || rc == 137 )); then LA_STATUS="$LA_STATUS""systemd: timeout"$'\n'
    else LA_STATUS="$LA_STATUS""systemd: query failed (exit $rc)"$'\n'; fi
    rm -f "$tmp"; return
  fi
  if grep -qiE 'permission denied|access denied' "$tmp"; then LA_STATUS="$LA_STATUS""systemd: permission denied"$'\n'; rm -f "$tmp"; return; fi
  units="$(awk 'NF {print $1}' "$tmp" | grep -E '^[A-Za-z0-9_.@:-]+\.service$' | head -n 10)"
  if [[ -z $units ]]; then
    LA_STATUS="$LA_STATUS""systemd failed units: none"$'\n'
  else
    while IFS= read -r unit; do
      [[ -n $unit ]] || continue
      count=$((count + 1))
      la_collect_journal systemd "$unit" "$LA_PRIORITY" -u "$unit"
    done <<<"$units"
    LA_STATUS="$LA_STATUS""systemd failed units: $count (limit 10)"$'\n'
  fi
  rm -f "$tmp"
}
la_collect_docker() {
  local tmp names name rc count=0 failed=0
  if ! cmd_exists docker; then LA_STATUS="$LA_STATUS""Docker: unavailable (docker missing)"$'\n'; return; fi
  la_query docker info >/dev/null 2>&1
  rc=$?
  if (( rc != 0 )); then
    if (( rc == 124 || rc == 137 )); then LA_STATUS="$LA_STATUS""Docker: timeout"$'\n'
    else LA_STATUS="$LA_STATUS""Docker: unavailable (daemon unreachable)"$'\n'; fi
    return
  fi
  tmp="$(mktemp)" || { LA_STATUS="$LA_STATUS""Docker: temp-file error"$'\n'; return; }
  la_query docker ps -a --format '{{.Names}}' >"$tmp" 2>&1
  rc=$?
  if (( rc != 0 )); then LA_STATUS="$LA_STATUS""Docker: container list failed (exit $rc)"$'\n'; rm -f "$tmp"; return; fi
  names="$(head -n 10 "$tmp")"
  if [[ -z $names ]]; then LA_STATUS="$LA_STATUS""Docker: no containers"$'\n'; rm -f "$tmp"; return; fi
  while IFS= read -r name; do
    [[ -n $name ]] || continue
    [[ $name == "$REMNA_CONTAINER" ]] && continue
    count=$((count + 1))
    la_query docker logs --since "$LA_PERIOD" --tail 300 --timestamps "$name" >"$tmp" 2>&1
    rc=$?
    if (( rc == 0 )); then
      la_parse_lines Docker "$name" docker "$tmp" || failed=$((failed + 1))
    else
      failed=$((failed + 1))
      if grep -qiE 'permission denied|access denied' "$tmp"; then LA_STATUS="$LA_STATUS""Docker/$name: permission denied"$'\n'
      elif (( rc == 124 || rc == 137 )); then LA_STATUS="$LA_STATUS""Docker/$name: timeout"$'\n'
      else LA_STATUS="$LA_STATUS""Docker/$name: query failed (exit $rc)"$'\n'; fi
    fi
  done <<<"$names"
  if (( failed == 0 )); then LA_STATUS="$LA_STATUS""Docker: проверено (контейнеров: $count)"$'\n'
  else LA_STATUS="$LA_STATUS""Docker: partial ($failed container log queries failed)"$'\n'; fi
  rm -f "$tmp"
}
la_build_groups() {
  local tmp group_tmp work timestamp
  work="$(mktemp -d)" || return 1
  tmp="$work/rows"
  group_tmp="$(mktemp)" || { rm -rf "$work"; return 1; }
  # Preserve empty TSV fields; normalize the messages in one sed invocation.
  if ! awk -F '\t' -v OFS='\t' 'NF>=4 && $1!="" && $3!="" && $4!="" {
      gsub(/[[:cntrl:]]/," ",$4); if ($2=="") $2="-"; print $1,$2,$3,$4
    }' "$LA_RAW" >"$work/raw" ||
    ! cut -f4 "$work/raw" | la_normalize_stream >"$work/normalized" ||
    ! cut -f3 "$work/raw" >"$work/timestamps"; then
    rm -rf "$work"; rm -f "$group_tmp"; return 1
  fi
  # GNU date accepts a batch of ISO timestamps. Fall back only for malformed input,
  # retaining a placeholder so every epoch stays aligned with its source record.
  if ! date -f "$work/timestamps" +%s >"$work/epochs" 2>/dev/null; then
    while IFS= read -r timestamp; do
      date -d "$timestamp" +%s 2>/dev/null || printf 'invalid\n'
    done <"$work/timestamps" >"$work/epochs"
  fi
  if ! paste "$work/raw" "$work/epochs" "$work/normalized" | awk -F '\t' -v OFS='\t' -v priority="$LA_PRIORITY" '
    $5 ~ /^-?[0-9]+$/ {
      severity=(priority==4 && tolower($4) !~ /error|fatal|panic|failed|exception|critical/) ? "warning" : "error"
      print $1,$2,$3,$5,severity,$4,$6
    }' >"$tmp"; then
    rm -rf "$work"; rm -f "$group_tmp"; return 1
  fi
  if ! awk -F '\t' -v OFS='\t' '
    NF >= 7 {
      key=$1 SUBSEP $2 SUBSEP $7
      count[key]++
      if (!(key in first_epoch) || $4+0 < first_epoch[key]) { first_epoch[key]=$4+0; first[key]=$3 }
      if (!(key in last_epoch) || $4+0 > last_epoch[key]) { last_epoch[key]=$4+0; last[key]=$3 }
      if ($5 == "error") has_error[key]=1
      if (!seen[key SUBSEP $6] && examples[key] < 3) { seen[key SUBSEP $6]=1; n=++examples[key]; example[key,n]=$6 }
      source[key]=$1; unit[key]=$2; normalized[key]=$7
    }
    END {
      for (key in count) {
        severity=(has_error[key] ? "error" : "warning")
        print count[key],source[key],unit[key],first[key],last[key],severity,normalized[key],example[key,1],example[key,2],example[key,3],first_epoch[key]
      }
    }' "$tmp" | sort -t "$(printf '\t')" -k1,1nr -k11,11n >"$group_tmp"; then
    rm -rf "$work"; rm -f "$group_tmp"; return 1
  fi
  rm -rf "$work"
  [[ -n $LA_GROUP_FILE ]] && rm -f "$LA_GROUP_FILE"
  LA_GROUP_FILE="$group_tmp"
}
la_scan() {
  # Bash dynamic scope shares one collection deadline across every collector.
  local LA_DEADLINE=$((SECONDS + LA_SCAN_BUDGET))
  [[ -n $LA_RAW && -f $LA_RAW ]] && rm -f "$LA_RAW"
  [[ -n $LA_GROUP_FILE && -f $LA_GROUP_FILE ]] && rm -f "$LA_GROUP_FILE"
  LA_RAW="$(mktemp)" || return 1
  chmod 600 "$LA_RAW" || { rm -f "$LA_RAW"; LA_RAW=; return 1; }
  LA_STATUS=; LA_SSH_OK=0; LA_SSH_FAIL=0
  la_collect_journal system "" "$LA_PRIORITY"
  la_collect_journal kernel kernel "$LA_PRIORITY" -k
  la_collect_ssh
  la_collect_systemd
  la_collect_docker
  if ! cmd_exists docker; then
    LA_STATUS+="Remnanode: unavailable (docker missing)"$'\n'
  else
    la_query docker inspect "$REMNA_CONTAINER" >/dev/null 2>&1
    local inspect_rc=$?
    if (( inspect_rc == 0 )); then
      local tmp rc
      tmp="$(mktemp)" || { LA_STATUS+="Remnanode: temp-file error"$'\n'; la_build_groups; return $?; }
      la_query docker logs --since "$LA_PERIOD" --tail 500 --timestamps "$REMNA_CONTAINER" >"$tmp" 2>&1
      rc=$?
      if (( rc == 0 )); then
        if la_parse_lines Remnanode "$REMNA_CONTAINER" docker "$tmp"; then LA_STATUS+="Remnanode: ok"$'\n'
        else LA_STATUS+="Remnanode: parse failed"$'\n'; fi
      elif (( rc == 124 || rc == 137 )); then LA_STATUS+="Remnanode: timeout"$'\n'
      elif grep -qiE 'permission denied|access denied' "$tmp"; then LA_STATUS+="Remnanode: permission denied"$'\n'
      else LA_STATUS+="Remnanode: query failed (exit $rc)"$'\n'; fi
      rm -f "$tmp"
    elif (( inspect_rc == 124 || inspect_rc == 137 )); then
      LA_STATUS+="Remnanode: timeout while checking container"$'\n'
    else
      LA_STATUS+="Remnanode: not configured (container not found)"$'\n'
    fi
  fi
  if (( SECONDS >= LA_DEADLINE )); then LA_STATUS+="Scan: partial (collection budget ${LA_SCAN_BUDGET}s exhausted)"$'\n'; fi
  la_build_groups || return 1
}
la_export() {
  local stamp path count source unit first last severity normalized e1 e2 e3 _epoch
  [[ -n $LA_RAW && -f $LA_RAW && -n $LA_GROUP_FILE && -f $LA_GROUP_FILE ]] || return 1
  mkdir -p "$LA_REPORT_DIR" || return 1
  chmod 700 "$LA_REPORT_DIR" 2>/dev/null || true
  umask 077
  stamp="$(date +%Y%m%d-%H%M%S)"
  path="$(mktemp "$LA_REPORT_DIR/log-analyzer-$stamp-XXXXXX.txt")" || return 1
  {
    echo "VPSMENU — АНАЛИЗ ЖУРНАЛОВ"
    echo "Создано: $(date -Is)"
    echo "Период: $LA_PERIOD; уровень: $LA_PRIORITY"
    echo "Событий: $(wc -l <"$LA_RAW"); групп: $(wc -l <"$LA_GROUP_FILE")"
    echo; echo "[СТАТУС ИСТОЧНИКОВ]"; printf '%s' "$LA_STATUS"
    echo; echo "[SSH]"; printf 'Успешные входы: %s\nНеудачные входы: %s\n' "$LA_SSH_OK" "$LA_SSH_FAIL"
    echo; echo "[СГРУППИРОВАННЫЕ СОБЫТИЯ]"
    printf 'Повторы\tИсточник\tОбъект\tПервое\tПоследнее\tТип\tШаблон\tПример 1\tПример 2\tПример 3\n'
    while IFS=$'\t' read -r count source unit first last severity normalized e1 e2 e3 _epoch; do
      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$count" "$source" "$unit" "$first" "$last" "$severity" "$normalized" "$e1" "$e2" "$e3"
    done <"$LA_GROUP_FILE"
    echo; echo "[СЫРЫЕ СОБЫТИЯ: первые 500]"; head -n 500 "$LA_RAW"
  } >"$path" || { rm -f "$path"; return 1; }
  chmod 600 "$path" || { rm -f "$path"; return 1; }
  printf '%s\n' "$path"
}
la_render_group() {
  local idx=$1 count=$2 severity=$3 source=$4 unit=$5 normalized=$6 row room
  row="$(printf '%2d. [%s] %-7s %-10s %-22s ' "$idx" "$count" "$severity" "$source" "$unit")"
  room=$((UI_W-2-${#row}))
  if (( UI_COMPACT || room<16 || ${#unit}>22 || ${#source}>10 || ${#severity}>7 )); then
    ui_numbered "$idx" "[$count] $severity · $source"
    ui_wrap "    " "$unit" "    "
    ui_wrap "    " "$(ui_trunc "$normalized" "$(( (UI_W-4)*2 ))")" "    "
  else
    ui_table_line "$row$(ui_trunc "$normalized" "$room")"
  fi
}
menu_logs() {
  local page pages index line count source unit first last severity normalized e1 e2 e3 _epoch report start end idx from until group_count
  while true; do
    header "Анализ журналов"
    ui_kv "Период" "$LA_PERIOD" 12
    ui_kv "Уровень" "$([[ $LA_PRIORITY == 3 ]] && echo ошибки || echo ошибки + предупреждения)" 12
    echo
    menu_item 1 "Сканировать журналы"
    menu_item 2 "Период: 1h / 6h / 24h / 3d / 7d"
    menu_item 3 "Ошибки / ошибки + предупреждения"
    menu_item 4 "Экспорт TXT-отчёта"
    menu_item 0 "Назад"
    echo; read_choice
    case $CHOICE in
      1)
        if ! la_scan; then err "Не удалось выполнить сканирование."; pause; continue; fi
        header "Сводка журналов"
        ui_section "Сводка"
        ui_kv "Период" "$LA_PERIOD" 12
        ui_kv "Приоритет" "$LA_PRIORITY" 12
        ui_kv "События" "$(wc -l <"$LA_RAW")" 12
        ui_kv "Группы" "$(wc -l <"$LA_GROUP_FILE")" 12
        ui_kv "SSH" "$LA_SSH_OK успешных / $LA_SSH_FAIL неудачных" 12
        echo
        printf '%s' "$LA_STATUS"
        page=1
        group_count="$(wc -l <"$LA_GROUP_FILE")"
        while true; do
          pages=$(( ( group_count + 14 ) / 15 ))
          (( pages > 0 )) || pages=1
          start=$(( (page - 1) * 15 + 1 )); end=$(( start + 14 ))
          (( end > group_count )) && end=$group_count
          ui_section "Группы $start–$end"
          ui_kv "Страница" "$page/$pages" 12
          echo
          idx=$((start - 1))
          while IFS=$'\t' read -r count source unit first last severity normalized e1 e2 e3 _epoch; do
            idx=$((idx + 1))
            la_render_group "$idx" "$count" "$severity" "$source" "$unit" "$normalized"
          done < <(if (( group_count > 0 )); then sed -n "${start},${end}p;${end}q" "$LA_GROUP_FILE"; fi)
          (( group_count == 0 )) && info "Событий не найдено."
          echo
          (( page > 1 )) && menu_item p "Предыдущая страница"
          (( page < pages )) && menu_item n "Следующая страница"
          (( group_count > 0 )) && menu_item o "Открыть группу по номеру"
          menu_item 0 "Назад к анализу журналов"
          echo; read_choice
          case $CHOICE in
            p|P) (( page > 1 )) && page=$((page - 1)) ;;
            n|N) (( page < pages )) && page=$((page + 1)) ;;
            o|O)
              ask "Номер группы (1-$group_count)" "1"
              index=$ASK_RESULT
              if [[ $index =~ ^[0-9]+$ ]] && (( index >= 1 && index <= group_count )); then
                line="$(sed -n "$index"'p' "$LA_GROUP_FILE")"
                IFS=$'\t' read -r count source unit first last severity normalized e1 e2 e3 _epoch <<<"$line"
                header "Контекст события"
                ui_kv "Источник" "$source · $unit" 12
                ui_kv "Повторов" "$count" 12
                ui_kv "Первое" "$first" 12
                ui_kv "Последнее" "$last" 12
                ui_kv "Шаблон" "$normalized" 12
                ui_section "Примеры"
                ui_wrap "    - " "$e1" "      "
                ui_wrap "    - " "$e2" "      "
                ui_wrap "    - " "$e3" "      "
                from="$(date -d "$first - 2 minutes" '+%Y-%m-%d %H:%M:%S' 2>/dev/null)"
                until="$(date -d "$first + 1 minute" '+%Y-%m-%d %H:%M:%S' 2>/dev/null)"
                if [[ $source == Docker || $source == Remnanode ]]; then
                  timeout "$LA_TIMEOUT" docker logs --since "$from" --until "$until" --timestamps "$unit" 2>&1 | tail -n 100 | show_paged
                elif [[ $source == SSH ]]; then
                  timeout "$LA_TIMEOUT" journalctl -t sshd -t sshd-session -t sshd-auth --since "$from" --until "$until" --no-pager -o short-iso-precise 2>&1 | tail -n 100 | show_paged
                elif [[ $unit == kernel ]]; then
                  timeout "$LA_TIMEOUT" journalctl -k --since "$from" --until "$until" --no-pager -o short-iso-precise 2>&1 | tail -n 100 | show_paged
                elif [[ -n $unit && $unit != "-" ]]; then
                  timeout "$LA_TIMEOUT" journalctl -u "$unit" --since "$from" --until "$until" --no-pager -o short-iso-precise 2>&1 | tail -n 100 | show_paged
                else
                  timeout "$LA_TIMEOUT" journalctl --since "$from" --until "$until" --no-pager -o short-iso-precise 2>&1 | tail -n 100 | show_paged
                fi
                pause
              else warn "Некорректный номер группы."; pause; fi ;;
            0|q|Q) break ;;
            *) warn "Нет такого пункта."; sleep 1 ;;
          esac
        done ;;
      2)
        ask "Период (1h, 6h, 24h, 3d, 7d)" "$LA_PERIOD"
        case $ASK_RESULT in 1h|6h|24h|3d|7d) LA_PERIOD=$ASK_RESULT ;; *) warn "Неизвестный период." ;; esac ;;
      3) [[ $LA_PRIORITY == 3 ]] && LA_PRIORITY=4 || LA_PRIORITY=3 ;;
      4)
        if [[ -z $LA_RAW || ! -f $LA_RAW ]]; then warn "Сначала выполни сканирование."
        elif report="$(la_export)"; then ok "Отчёт сохранён: $report"
        else err "Не удалось сохранить отчёт."; fi
        pause ;;
      0|q|Q)
        [[ -n $LA_RAW ]] && rm -f "$LA_RAW"
        [[ -n $LA_GROUP_FILE ]] && rm -f "$LA_GROUP_FILE"
        return 0 ;;
      *) warn "Нет такого пункта." ;;
    esac
  done
}
