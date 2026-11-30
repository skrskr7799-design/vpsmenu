# ══════════════════════════ VPS Doctor: private history and reports ══════════════════════════
# Persist only a closed set of structured IDs, states and numeric facts.
# No hostnames, IPs, mount names, command lines, raw logs or config contents.
DOC_HISTORY_LIMIT=30
DOC_SAVED_PATH=""
DOC_PREVIOUS_PATH=""
declare -a DOC_HISTORY_FILES=()

doctor_history_dir() { printf '%s/doctor-history' "$STATE_DIR"; }
doctor_history_safe_dir() { # reject foreign or writable directory, including symlink
  local owner mode
  [[ -d $1 && ! -L $1 ]] || return 1
  read -r owner mode < <(stat -c '%u %a' -- "$1") || return 1
  [[ $owner == "$EUID" && $mode =~ ^[0-7]{3,4}$ ]] || return 1
  (( (8#$mode & 0022) == 0 ))
}
doctor_history_prepare() {
  local dir
  dir="$(doctor_history_dir)"
  [[ ! -L $STATE_DIR && ! -L $dir ]] || return 1
  (umask 077; mkdir -p -- "$STATE_DIR") || return 1
  doctor_history_safe_dir "$STATE_DIR" || return 1
  (umask 077; mkdir -p -- "$dir") || return 1
  doctor_history_safe_dir "$dir" || return 1
  chmod 700 -- "$dir"
}
doctor_history_safe_file() {
  local owner links mode
  [[ -f $1 && ! -L $1 ]] || return 1
  read -r owner links mode < <(stat -c '%u %h %a' -- "$1") || return 1
  [[ $owner == "$EUID" && $links == 1 && $mode == 600 ]]
}
doctor_fact_keys() {
  printf '%s\n' cpu_busy cpu_iowait cpu_steal mem_available_pct swap_total_kb swap_used_pct load_per_cpu_pct disk_max_pct inode_max_pct psi_cpu psi_memory psi_io oom_records io_error_records tcp_sent tcp_retrans failed_services docker_restarting docker_unhealthy docker_oom
}
doctor_snapshot_write() {
  local i key value
  local stamp
  stamp="$(date -u +%FT%TZ)" || return 1
  printf 'schema\t1\nmode\t%s\ntime\t%s\n' "$DOC_MODE" "$stamp" || return 1
  for i in "${!DOC_IDS[@]}"; do
    [[ ${DOC_IDS[i]} =~ ^[a-z0-9_]+$ ]] || continue
    case ${DOC_STATUS[i]} in ok|warn|bad|unknown|info) printf 'finding\t%s\t%s\n' "${DOC_IDS[i]}" "${DOC_STATUS[i]}" || return 1 ;; esac
  done
  for i in "${!DOC_CAUSE_ID[@]}"; do
    [[ ${DOC_CAUSE_ID[i]} =~ ^[a-z0-9_]+$ ]] || continue
    printf 'cause\t%s\t%s\t%s\n' "${DOC_CAUSE_ID[i]}" "${DOC_CAUSE_PRIORITY[i]}" "${DOC_CAUSE_CONF[i]}" || return 1
  done
  while IFS= read -r key; do
    value="$(doctor_fact "$key")"
    if doctor_uint "$value"; then printf 'fact\t%s\t%s\n' "$key" "$value" || return 1; fi
  done < <(doctor_fact_keys)
  return 0
}
doctor_history_list() {
  local dir path
  dir="$(doctor_history_dir)"
  DOC_HISTORY_FILES=()
  doctor_history_safe_dir "$STATE_DIR" && doctor_history_safe_dir "$dir" || return 0
  while IFS= read -r path; do
    doctor_history_safe_file "$path" || continue
    [[ ${path##*/} =~ ^[0-9]{8}T[0-9]{6}Z-[0-9]{9}-(quick|full|resources|network|services)\.tsv$ ]] || continue
    DOC_HISTORY_FILES+=("$path")
  done < <(find "$dir" -maxdepth 1 -type f -name '*.tsv' -print | LC_ALL=C sort -r)
  return 0
}
doctor_history_save_locked() {
  local dir tmp stamp path i
  doctor_history_prepare || return 1
  dir="$(doctor_history_dir)"
  [[ ! -L $dir/.lock ]] || return 1
  if [[ -e $dir/.lock ]]; then
    # Upgrade the old root-owned regular lock (created with the old umask).
    local owner links
    [[ -f $dir/.lock ]] || return 1
    read -r owner links < <(stat -c '%u %h' -- "$dir/.lock") || return 1
    [[ $owner == "$EUID" && $links == 1 ]] || return 1
    chmod 600 -- "$dir/.lock" || return 1
  fi
  umask 077
  exec 8>>"$dir/.lock" || return 1
  doctor_history_safe_file "$dir/.lock" || return 1
  flock -x -w 5 8 || return 1
  stamp="$(date -u +%Y%m%dT%H%M%SZ-%N)" || return 1
  path="$dir/$stamp-$DOC_MODE.tsv"
  tmp="$(mktemp "$dir/.snapshot.XXXXXXXX")" || return 1
  if ! doctor_snapshot_write >"$tmp" || ! chmod 600 "$tmp" || ! doctor_snapshot_valid "$tmp" || ! mv -T -- "$tmp" "$path"; then
    rm -f -- "$tmp"; return 1
  fi
  doctor_history_list
  for ((i=DOC_HISTORY_LIMIT;i<${#DOC_HISTORY_FILES[@]};i++)); do
    rm -f -- "${DOC_HISTORY_FILES[i]}" || true
  done
  printf '%s\n' "$path"
}
doctor_history_save() {
  local previous=$DOC_SAVED_PATH
  DOC_SAVED_PATH=""
  DOC_PREVIOUS_PATH=""
  # Command substitution confines lock descriptor to child.
  DOC_SAVED_PATH="$(doctor_history_save_locked)" || return 1
  local path
  if [[ -n $previous && $previous != "$DOC_SAVED_PATH" && $previous == *-"$DOC_MODE".tsv ]] && doctor_snapshot_valid "$previous"; then
    DOC_PREVIOUS_PATH=$previous; return 0
  fi
  doctor_history_list
  for path in "${DOC_HISTORY_FILES[@]}"; do
    [[ $path < "$DOC_SAVED_PATH" && $path == *-"$DOC_MODE".tsv ]] || continue
    doctor_snapshot_valid "$path" || continue
    DOC_PREVIOUS_PATH=$path; break
  done
  return 0
}
doctor_snapshot_valid() {
  doctor_history_safe_file "$1" || return 1
  local bytes
  bytes="$(stat -c %s -- "$1")" || return 1
  (( bytes > 0 && bytes <= 65536 )) || return 1
  LC_ALL=C awk -F '\t' -v allowed="$(doctor_fact_keys | paste -sd ' ' -)" '
    BEGIN {n=split(allowed,k," ");for(i=1;i<=n;i++)keys[k[i]]=1}
    NR==1 {if(NF!=2 || $1!="schema" || $2!="1")exit 1;next}
    NR==2 {if(NF!=2 || $1!="mode" || $2!~/^(quick|full|resources|network|services)$/)exit 1;next}
    NR==3 {if(NF!=2 || $1!="time" || $2!~/^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$/)exit 1;next}
    $1=="finding" && NF==3 && length($2)<=64 && $2~/^[a-z0-9_]+$/ && $3~/^(ok|warn|bad|unknown|info)$/ {if(seen[$1,$2]++)exit 1;next}
    $1=="cause" && NF==4 && length($2)<=64 && $2~/^[a-z0-9_]+$/ && $3~/^(urgent|high|normal)$/ && $4~/^(observed|supported|possible)$/ {if(seen[$1,$2]++)exit 1;next}
    $1=="fact" && NF==3 && ($2 in keys) && $3~/^(0|[1-9][0-9]{0,12})$/ {if(seen[$1,$2]++)exit 1;next}
    {exit 1} END{if(NR<3 || NR>300)exit 1}' "$1"
}
doctor_compare() {
  local before=$1 after=$2
  doctor_snapshot_valid "$before" && doctor_snapshot_valid "$after" || return 1
  [[ $(awk -F '\t' '$1=="mode"{print $2}' "$before") == "$(awk -F '\t' '$1=="mode"{print $2}' "$after")" ]] || return 1
  awk -F '\t' '
    NR==FNR {if($1=="finding") old[$2]=$3;if($1=="fact") f[$2]=$3;next}
    $1=="finding" {
      present[$2]=1
      if($2 in old && old[$2]!=$3) {
        if(old[$2]=="unknown" || $3=="unknown" || old[$2]=="info" || $3=="info") label="Изменилась доступность/категория"
        else if($3=="ok") label="Проверка теперь OK"
        else if(old[$2]=="ok" || (old[$2]=="warn" && $3=="bad")) label="Ухудшение"
        else label="Изменение"
        printf "  %s: %s (%s → %s)\n",label,$2,old[$2],$3; n++
      } else if(!($2 in old)) {printf "  Новая проверка: %s (%s)\n",$2,$3;n++}
    }
    $1=="fact" && $2 in f && $3!=f[$2] && $2 !~ /^(tcp_|oom_records|io_error_records)/ {
      printf "  Метрика %s: %s → %s\n",$2,f[$2],$3;n++
    }
    END {
      for(k in old)if(!(k in present)){printf "  Не проверено повторно: %s (было %s)\n",k,old[k];n++}
      if(!n)print "  Изменений сопоставимых статусов и метрик не найдено."
      print "  Сравнение снимков не доказывает устранение первопричины."
    }' "$before" "$after"
}
doctor_report_txt() {
  doctor_snapshot_valid "$1" || return 1
  printf 'VPS Doctor — структурированный отчёт\n'
  awk -F '\t' '{if($1=="finding")printf "Проверка: %s — %s\n",$2,$3;else if($1=="cause")printf "Гипотеза: %s — %s / %s\n",$2,$3,$4;else if($1=="fact")printf "Метрика: %s = %s\n",$2,$3;else printf "%s: %s\n",$1,$2}' "$1"
}
doctor_report_json() {
  # All interpolated tokens are validated by doctor_snapshot_valid. No arbitrary text.
  doctor_snapshot_valid "$1" || return 1
  awk -F '\t' '
    $1=="schema"{schema=$2}
    $1=="mode"{mode=$2}
    $1=="time"{time=$2}
    $1=="finding"{a[++n]=sprintf("{\"id\":\"%s\",\"status\":\"%s\"}",$2,$3)}
    $1=="cause"{b[++m]=sprintf("{\"id\":\"%s\",\"priority\":\"%s\",\"support\":\"%s\"}",$2,$3,$4)}
    $1=="fact"{c[++k]=sprintf("\"%s\":%s",$2,$3)}
    END {
      printf "{\"schema\":%s,\"mode\":\"%s\",\"time\":\"%s\",\"findings\":[",schema,mode,time
      for(i=1;i<=n;i++)printf "%s%s",(i>1?",":""),a[i]
      printf "],\"causes\":["
      for(i=1;i<=m;i++)printf "%s%s",(i>1?",":""),b[i]
      printf "],\"facts\":{"
      for(i=1;i<=k;i++)printf "%s%s",(i>1?",":""),c[i]
      print "}}"
    }' "$1"
}
doctor_export() ( # explicit export; private independent pair, no overwrite
  local snapshot=$1 dir out
  doctor_snapshot_valid "$snapshot" || return 1
  doctor_history_prepare || return 1
  dir="$(doctor_history_dir)"
  out="$(mktemp -d "$dir/export.XXXXXXXX")" || return 1
  umask 077
  if ! doctor_report_txt "$snapshot" >"$out/report.txt" || ! doctor_report_json "$snapshot" >"$out/report.json"; then
    rm -rf -- "$out"; return 1
  fi
  printf '  TXT:  %s/report.txt\n  JSON: %s/report.json\n' "$out" "$out"
)
doctor_history_menu() {
  local i pick selected
  header "VPS Doctor — история"
  if ! doctor_history_prepare; then err "История недоступна: проверь владельца и права каталога."; pause; return 1; fi
  doctor_history_list
  if (( ${#DOC_HISTORY_FILES[@]} == 0 )); then info "История пока пуста."; pause; return 0; fi
  for i in "${!DOC_HISTORY_FILES[@]}"; do
    ui_numbered "$((i+1))" "${DOC_HISTORY_FILES[i]##*/}"
  done
  ask_re "Номер снимка (0 — назад)" "0" '^[0-9]{1,2}$' "Укажи номер."
  pick=$((10#$ASK_RESULT))
  (( pick > 0 && pick <= ${#DOC_HISTORY_FILES[@]} )) || return 0
  selected="${DOC_HISTORY_FILES[pick-1]}"
  if ! doctor_snapshot_valid "$selected"; then err "Снимок повреждён или недоступен."; pause; return 1; fi
  doctor_report_txt "$selected" | show_paged
  if confirm "Экспортировать TXT и JSON?" N; then doctor_export "$selected" || err "Не удалось экспортировать."; fi
  pause
}
