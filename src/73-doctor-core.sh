# ══════════════════════════ VPS Doctor: diagnostic engine ══════════════════════════
# Read-only collectors, explicit unknown state, no automatic repair or external scripts.
declare -a DOC_IDS=() DOC_GROUPS=() DOC_STATUS=() DOC_TITLES=() DOC_EVIDENCE=() DOC_ADVICE=()
declare -A DOC_FACT=() DOC_COUNTS=()
DOC_MODE=quick
DOC_DEADLINE=0
DOC_ELAPSED=0

doctor_reset() {
  DOC_IDS=(); DOC_GROUPS=(); DOC_STATUS=(); DOC_TITLES=(); DOC_EVIDENCE=(); DOC_ADVICE=()
  DOC_FACT=(); DOC_COUNTS=([ok]=0 [warn]=0 [bad]=0 [unknown]=0 [info]=0)
}
doctor_add() { # stable id, group, status, title, evidence, advice
  local id=$1 state=$3
  [[ $id =~ ^[a-z0-9_]+$ ]] || return 1
  case $state in ok|warn|bad|unknown|info) ;; *) return 1 ;; esac
  local existing
  for existing in "${DOC_IDS[@]}"; do [[ $existing != "$id" ]] || return 1; done
  DOC_IDS+=("$id"); DOC_GROUPS+=("$2"); DOC_STATUS+=("$state"); DOC_TITLES+=("$4")
  DOC_EVIDENCE+=("${5:-}"); DOC_ADVICE+=("${6:-}")
  DOC_COUNTS[$state]=$((DOC_COUNTS[$state]+1))
}
doctor_query() {
  local remaining=$((DOC_DEADLINE-SECONDS)) limit=5
  (( remaining > 0 )) || return 124
  (( remaining >= limit )) || limit=$remaining
  LC_ALL=C timeout -k 1 "$limit" "$@"
}
doctor_uint() { [[ $1 =~ ^(0|[1-9][0-9]{0,12})$ ]]; }
doctor_exit_status() {
  if (( DOC_COUNTS[bad] )); then return 2; fi
  if (( DOC_COUNTS[warn] )); then return 1; fi
  if (( DOC_COUNTS[unknown] )); then return 3; fi
  return 0
}
doctor_scan() {
  case $1 in quick|full|resources) ;; *) return 64 ;; esac
  doctor_reset
  DOC_MODE=$1
  local start=$SECONDS budget=10
  [[ $DOC_MODE != full ]] || budget=35
  DOC_DEADLINE=$((start+budget))
  doctor_system_collect
  DOC_ELAPSED=$((SECONDS-start))
  return 0
}
