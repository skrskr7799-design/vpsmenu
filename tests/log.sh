#!/usr/bin/env bash
# Regression tests for Log Analyzer parsing and grouping.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export VPSMENU_SOURCE_ONLY=1 NO_COLOR=1
export VPSMENU_LOG_FILE="$TMP/log" VPSMENU_CONF_FILE="$TMP/conf"
export VPSMENU_BACKUP_DIR="$TMP/backups" VPSMENU_STATE_DIR="$TMP/state"
export VPSMENU_PROFILE_DIR="$TMP/profiles"
# shellcheck source=/dev/null
source ./vpsmenu.sh
PASS=0; FAIL=0
eq() {
  if [[ "$1" == "$2" ]]; then PASS=$((PASS+1))
  else FAIL=$((FAIL+1)); echo "FAIL: $3 expected [$1], got [$2]"; fi
}
has() {
  if grep -Fq -- "$1" <<<"$2"; then PASS=$((PASS+1))
  else FAIL=$((FAIL+1)); echo "FAIL: $3 missing [$1] in [$2]"; fi
}

eq "1 hour ago" "$(la_since 1h)" "period 1h"
eq "6 hours ago" "$(la_since 6h)" "period 6h"
eq "24 hours ago" "$(la_since 24h)" "period 24h"
eq "3 days ago" "$(la_since 3d)" "period 3d"
eq "7 days ago" "$(la_since 7d)" "period 7d"
eq "24 hours ago" "$(la_since invalid)" "fallback for invalid period"

normalized="$(la_normalize 'sshd[1234]: Failed password for user roman from 203.0.113.9 port 55221')"
eq 'sshd[PID]: Failed password for user=<USER> from <IPV4> port=<PORT>' "$normalized" "normalize pid, user, IPv4 and port"
eq 'sshd-session[PID]: error' "$(la_normalize 'sshd-session[123]: error')" "session daemon PID"
eq 'sshd-auth[PID]: error' "$(la_normalize 'sshd-auth[456]: error')" "auth daemon PID"

LA_RAW="$TMP/raw"
LA_GROUP_FILE=
cat >"$LA_RAW" <<'EOF'
SSH	sshd	2026-11-12T10:05:00+00:00	sshd[202]: Failed password for user alice from 198.51.100.7 port 45000 code=503
SSH	sshd	2026-11-12T10:00:00+00:00	sshd[101]: Failed password for user roman from 203.0.113.1 port 22001 code=503
SSH	sshd	2026-11-12T10:02:00+00:00	sshd[303]: Failed password for user bob from 203.0.113.8 port 33221 code=503
kernel	kernel	2026-11-12T10:03:00+00:00	sshd[404]: Failed password for user bob from 203.0.113.8 port 33221 code=503
SSH	sshd	2026-11-12T10:04:00+00:00	sshd[505]: Failed password for user bob from 203.0.113.8 port 33221 code=504
EOF
la_build_groups
eq "3" "$(wc -l <"$LA_GROUP_FILE" | tr -d ' ')" "group separation by source and error code"
first="$(head -n 1 "$LA_GROUP_FILE")"
eq "3" "$(cut -f1 <<<"$first")" "repeat count"
eq "2026-11-12T10:00:00+00:00" "$(cut -f4 <<<"$first")" "first timestamp independent of input order"
eq "2026-11-12T10:05:00+00:00" "$(cut -f5 <<<"$first")" "last timestamp independent of input order"
examples="$(cut -f8-10 <<<"$first")"
has "roman" "$examples" "example 1 retained"
has "alice" "$examples" "example 2 retained"
has "bob" "$examples" "example 3 retained"

# Batch grouping preserves empty units, time zones, and invalid-date alignment.
cat >"$LA_RAW" <<'EOF'
system		2026-11-12T12:00:00+02:00	error example
system		bad-date	error example
system		2026-11-12T10:05:00Z	error example
EOF
la_build_groups || { echo "FAIL: batch grouping"; exit 1; }
first="$(head -n 1 "$LA_GROUP_FILE")"
eq "2" "$(cut -f1 <<<"$first")" "invalid timestamps skipped"
eq "-" "$(cut -f3 <<<"$first")" "empty unit preserved for display"
eq "2026-11-12T12:00:00+02:00" "$(cut -f4 <<<"$first")" "offset-aware first timestamp"
eq "2026-11-12T10:05:00Z" "$(cut -f5 <<<"$first")" "offset-aware last timestamp"
: >"$LA_RAW"
printf '%s\n' '2026-11-12T10:00:00Z host sshd[12]: Failed password' '2026-11-12T10:00:01Z host sshd-session[13]: Failed password' '2026-11-12T10:00:02Z host sshd-auth[14]: Invalid user' '2026-11-12T10:00:00Z host kernel: error' >"$TMP/input"
la_parse_lines system "" journal "$TMP/input"
eq "1" "$(wc -l <"$LA_RAW" | tr -d ' ')" "system journal excludes SSH duplicates"
has "kernel: error" "$(cat "$LA_RAW")" "journal body retained"
: >"$LA_RAW"
printf '%s\n' '2026-11-12T10:00:00Z ERROR failed' '2026-11-12T10:00:01Z INFO fine' '2026-11-12T10:00:02Z Warning slow' >"$TMP/input"
export LA_PRIORITY=3
la_parse_lines Docker app docker "$TMP/input"
eq "1" "$(wc -l <"$LA_RAW" | tr -d ' ')" "Docker error filter"
LA_PRIORITY=4
: >"$LA_RAW"
la_parse_lines Docker app docker "$TMP/input"
eq "2" "$(wc -l <"$LA_RAW" | tr -d ' ')" "Docker warning filter"
# SSH batch counts and examples; expired deadline must not execute a command.
: >"$LA_RAW"
LA_STATUS=""
printf '%s\n' '2026-11-12T10:00:00Z host sshd-session[1]: Accepted publickey for alice' '2026-11-12T10:00:01Z host sshd-auth[2]: Failed password for bob' '2026-11-12T10:00:02Z host sshd[3]: Invalid user guest' '2026-11-12T10:00:03Z host sshd[4]: Connection closed' >"$TMP/ssh"
la_parse_ssh "$TMP/ssh" || exit 1
eq 1 "$LA_SSH_OK" "SSH accepted count"
eq 2 "$LA_SSH_FAIL" "SSH failed count"
eq 2 "$(wc -l <"$LA_RAW" | tr -d ' ')" "SSH failure rows"
has "SSH accepted:" "$LA_STATUS" "SSH accepted example"
LA_DEADLINE=$((SECONDS + 1))
eq 1 "$(la_budget_remaining)" "remaining deadline"
SECONDS=$((LA_DEADLINE + 1))
la_query touch "$TMP/must-not-exist"
eq 124 "$?" "expired collection deadline"
eq no "$([[ -e $TMP/must-not-exist ]] && echo yes || echo no)" "expired query skipped"
LA_DEADLINE=0
eq "$LA_TIMEOUT" "$(la_budget_remaining)" "normal per-query limit"
echo "Log Analyzer tests: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
