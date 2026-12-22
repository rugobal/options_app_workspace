#!/usr/bin/env bash
# conductor-switch-claude.sh <terminal> <prompt-file> <log-file>
# Waits for the Claude conductor terminal to be quiet, sends /clear (clear context), then pastes the prompt.
set -u
TERM_ID=$1 PROMPT=$2 LOG=$3
export PATH="$HOME/.local/bin:$PATH"
log() { printf '%s %s\n' "$(date -Ins)" "$*" >> "$LOG"; }
look() { hc get "$TERM_ID" --json 2> /dev/null | jq -r '"\(.status.state // "unknown") \(.foreground.name // "none") \(.foreground.pid // 0)"' 2> /dev/null || echo "unknown none 0"; }
quiet_for_three() {
  local deadline=$(( $(date +%s) + $1 )) ok=0 s
  while [ "$(date +%s)" -lt "$deadline" ]; do
    s=$(look); set -- $s
    if [ "$2" = claude ] && [ "$1" != working ] && [ "$1" != blocked ] && [ "$1" != unknown ]; then
      ok=$((ok + 1)); [ "$ok" -ge 3 ] && { log "quiet: $s"; return 0; }
    else
      ok=0
    fi
    sleep 10
  done
  log "not quiet within $1 s (last: $(look))"; return 1
}
[ -s "$PROMPT" ] || { log "prompt file missing or empty: $PROMPT"; exit 1; }
log "switch started for $TERM_ID with $PROMPT (pid $$) $(look)"
read -r _ _ PID0 <<< "$(look)"
quiet_for_three 3600 || exit 1
read -r _ _ PID1 <<< "$(look)"
[ "$PID0" = "$PID1" ] || { log "foreground pid changed ($PID0 -> $PID1); not typing"; exit 1; }
out=$(hc send --json "$TERM_ID" "/clear" 2>&1); rc=$?; log "send /clear rc=$rc $out"
[ $rc -eq 0 ] || exit 1
sleep 8
quiet_for_three 300 || exit 1
for attempt in 1 2 3; do
  out=$(hc send --json "$TERM_ID" "$(< "$PROMPT")" 2>&1); rc=$?
  log "send prompt (attempt $attempt) rc=$rc $(printf '%s' "$out" | head -c 400)"
  if [ $rc -eq 0 ]; then
    for _ in $(seq 1 18); do
      sleep 5; s=$(look); set -- $s
      [ "$1" = working ] && { log "new conductor working: $s"; exit 0; }
    done
    log "no working state seen within 90 s after the prompt (last: $(look))"
  fi
  quiet_for_three 300 || exit 1
done
log "gave up after three prompt attempts"; exit 1
