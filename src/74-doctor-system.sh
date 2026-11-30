# ══════════════════════════ VPS Doctor: system resources ══════════════════════════

doctor_cpu_delta() { # two /proc/stat aggregate lines, guest already included in user/nice
  awk -v first="$1" -v second="$2" 'BEGIN {
    na=split(first,a); nb=split(second,b)
    if (na<9 || nb<9 || a[1]!="cpu" || b[1]!="cpu") exit 1
    for(i=2;i<=9;i++) {
      if(a[i]!~/^[0-9]+$/ || b[i]!~/^[0-9]+$/ || b[i]<a[i]) exit 1
      d[i]=b[i]-a[i]; total+=d[i]
    }
    if(total<=0) exit 1
    printf "%d %d %d\n",100*(total-d[5]-d[6]-d[9])/total,100*d[6]/total,100*d[9]/total
  }'
}
doctor_cpu() {
  local a b busy wait steal sample
  if ! read -r a </proc/stat; then
    doctor_add cpu resources unknown "CPU: нет данных" "" "Проверь /proc/stat."
    return
  fi
  sleep 1
  if ! read -r b </proc/stat || ! sample="$(doctor_cpu_delta "$a" "$b")"; then
    doctor_add cpu resources unknown "CPU: измерение не удалось" "" "Повтори замер."
    return
  fi
  read -r busy wait steal <<<"$sample"
  DOC_FACT[cpu_busy]=$busy; DOC_FACT[cpu_iowait]=$wait; DOC_FACT[cpu_steal]=$steal
  local state=ok advice="Наблюдай при повторении симптомов."
  if (( steal >= 15 )); then state=warn; advice="Повтори замеры под нагрузкой; возможна конкуренция за CPU гипервизора."
  elif (( wait >= 15 )); then state=warn; advice="Проверь задержки диска и процессы с интенсивным I/O."
  elif (( busy >= 90 )); then state=warn; advice="Проверь наиболее активные процессы."
  fi
  doctor_add cpu resources "$state" "CPU: короткий замер" "Загрузка $busy%, I/O wait $wait%, steal $steal% (окно 1 с)" "$advice"
}
doctor_memory_values() {
  awk '/^(MemTotal|MemAvailable|SwapTotal|SwapFree):/ {
      if($2!~/^[0-9]+$/ || $3!="kB" || seen[$1]++) bad=1
      v[$1]=$2+0
    }
    END {t=v["MemTotal:"];a=v["MemAvailable:"];s=v["SwapTotal:"];f=v["SwapFree:"]
      if(bad || t<=0 || !seen["MemAvailable:"] || a>t || !seen["SwapTotal:"] || !seen["SwapFree:"] || f>s) exit 1
      printf "%d %.0f %d\n",100*a/t,s,(s>0?100*(s-f)/s:0)}' "$1"
}
doctor_memory() {
  local values available swap swap_pct state=ok advice="Резерв памяти достаточен по текущему снимку."
  if ! values="$(doctor_memory_values /proc/meminfo)"; then
    doctor_add memory resources unknown "RAM: данные недоступны" "" "Проверь /proc/meminfo."
    return
  fi
  read -r available swap swap_pct <<<"$values"
  DOC_FACT[mem_available_pct]=$available; DOC_FACT[swap_total_kb]=$swap; DOC_FACT[swap_used_pct]=$swap_pct
  if (( available <= 5 )); then state=bad; advice="Проверь потребителей RAM, OOM и давление памяти; не отключай swap."
  elif (( available <= 15 )); then state=warn; advice="Проверь потребителей RAM и динамику давления памяти."
  fi
  doctor_add memory resources "$state" "Оперативная память" "Доступно $available%; swap $swap KiB, занят $swap_pct%" "$advice"
}
doctor_load() {
  local load cores ratio state=ok
  if ! read -r load _ </proc/loadavg || ! cores="$(doctor_query nproc 2>/dev/null)" || ! doctor_uint "$cores" || (( cores == 0 )); then
    doctor_add load resources unknown "Load Average недоступен" "" ""
    return
  fi
  if ! ratio="$(awk -v l="$load" -v c="$cores" 'BEGIN {if(l!~/^[0-9]+([.][0-9]+)?$/) exit 1; printf "%d",100*l/c}')"; then
    doctor_add load resources unknown "Load Average недоступен" "" ""
    return
  fi
  DOC_FACT[load_per_cpu_pct]=$ratio
  (( ratio < 150 )) || state=warn
  doctor_add load resources "$state" "Нагрузка на ядро" "Load 1m $load; доступных CPU $cores; отношение $ratio%" "Высокий load может включать ожидание I/O, а не только CPU."
}
doctor_disk_summary() { # input df -P / df -Pi output; root mount required, choose worst observed mount
  awk 'NR>1 && $5~/^[0-9]+%$/ {p=$5+0; if($6=="/") root=1; if(!seen || p>max){max=p; mount=$6; for(i=7;i<=NF;i++)mount=mount " " $i; gsub(/[[:cntrl:]]/,"?",mount); seen=1}}
    END {if(!seen || !root) exit 1; print max,mount}'
}
doctor_disks() {
  local kind data value pct mount state
  for kind in disk inode; do
    local -a options=(-P -k)
    [[ $kind != inode ]] || options=(-P -i)
    if ! data="$(doctor_query df "${options[@]}" -l -x tmpfs -x devtmpfs -x squashfs -x efivarfs 2>/dev/null)" || ! value="$(doctor_disk_summary <<<"$data")"; then
      doctor_add "$kind" resources unknown "$kind: данные недоступны" "" "Проверь df и точки монтирования."
      continue
    fi
    read -r pct mount <<<"$value"
    DOC_FACT["${kind}_max_pct"]=$pct
    state=ok
    if (( pct >= 95 )); then state=bad; elif (( pct >= 85 )); then state=warn; fi
    doctor_add "$kind" resources "$state" "$([[ $kind == disk ]] && echo 'Заполнение дисков' || echo 'Использование inode')" "Максимум $pct% (локальная точка $mount)" "При нехватке места открой Storage Analyzer; не удаляй файлы вслепую."
  done
}
doctor_pressure() {
  local kind path v state
  for kind in cpu memory io; do
    path="/proc/pressure/$kind"
    if [[ ! -r $path ]] || ! v="$(awk '$1=="some" {for(i=2;i<=NF;i++) if($i~/^avg10=[0-9]+([.][0-9]+)?$/){sub(/^avg10=/,"",$i); print int($i); found=1}} END{if(!found)exit 1}' "$path")"; then
      doctor_add "psi_$kind" resources unknown "PSI $kind недоступен" "" "Ядро или виртуализация могут не предоставлять PSI."
      continue
    fi
    DOC_FACT["psi_$kind"]=$v
    state=ok
    (( v < 20 )) || state=warn
    doctor_add "psi_$kind" resources "$state" "Давление ресурсов: $kind" "some avg10 ≈ $v%" "PSI отражает время ожидания ресурсов; оценивай вместе с другими измерениями."
  done
}
doctor_kernel() {
  local data oom io
  if ! cmd_exists journalctl || ! data="$(doctor_query journalctl -k --since '1 hour ago' -n 2000 --no-pager -o cat 2>/dev/null)"; then
    doctor_add kernel system unknown "Журнал ядра недоступен" "" "Проверь доступ к systemd journal."
    return
  fi
  if [[ -z $data || $data == '-- No entries --' ]]; then
    doctor_add kernel system unknown "Нет записей ядра в выборке" "" "Отсутствие записей не доказывает отсутствие ошибок."
    return
  fi
  oom="$(awk 'tolower($0) ~ /out of memory:|oom-kill:|killed process [0-9]+/ {n++} END{print n+0}' <<<"$data")"
  io="$(awk 'tolower($0) ~ /i\/o error|buffer i\/o|ext4-fs error|xfs.*corruption/ {n++} END{print n+0}' <<<"$data")"
  DOC_FACT[oom_records]=$oom; DOC_FACT[io_error_records]=$io
  if (( oom || io )); then
    doctor_add kernel system bad "В журнале ядра обнаружены ошибки" "OOM-записей $oom; I/O/FS-записей $io (до 2000 строк за час)" "Открой Log Analyzer; не считай число записей количеством отдельных инцидентов."
  else
    doctor_add kernel system ok "Известные признаки OOM/I/O не найдены" "Ограниченная выборка: до 2000 строк за час" "При повторении симптома расширь анализ журналов."
  fi
}
doctor_system_collect() {
  doctor_cpu
  doctor_memory
  doctor_load
  doctor_disks
  if [[ $DOC_MODE == full || $DOC_MODE == resources ]]; then
    doctor_pressure
    doctor_kernel
  fi
}
