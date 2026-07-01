#!/usr/bin/env bash
# execute-watchdog.sh — an asyncRewake Stop hook: a bounded "wait-for-notification OR N minutes"
# timer for the /execute gate.
#
# WHY: when execute-goal.sh allows a stop because a background task is in flight, it trusts that
# task's completion notification to re-wake the session. If that notification is lost/orphaned (or
# the task hangs), the session could sit idle forever mid-goal. This hook is the dead-man's switch:
# it runs DETACHED after the turn ends (asyncRewake implies async — it does NOT hold the turn open)
# and waits until EITHER the session wakes on its own (the transcript advances → the notification
# arrived) OR EXECUTE_WATCHDOG_SECS elapse with the session silent — whichever comes first.
#   - woke first   -> exit 0 (no-op; the natural path won)
#   - timeout first -> exit 2 -> the harness re-wakes the model (asyncRewake) with our message.
#
# MECHANISM (verified in cli.js): a hook with `asyncRewake:true` "runs in background and wakes the
# model on exit code 2". Its stderr is shown to the model after the configured `rewakeMessage`
# prefix; `rewakeSummary` is the one-line terminal note. The hook's `timeout` must exceed the wait.
#
# Self-gating: only watchdogs when /execute is ARMED for this session AND a non-terminal background
# task is in flight. Every other stop -> instant exit 0 (no wake). Fail-safe: any error -> exit 0.

INPUT=$(cat 2>/dev/null)
[ -n "${EXECUTE_GOAL_JUDGE:-}" ] && exit 0            # never run inside the judge subprocess
command -v jq >/dev/null 2>&1 || exit 0

SID=$(printf '%s' "$INPUT" | jq -r '.session_id // empty' 2>/dev/null)
TRANSCRIPT=$(printf '%s' "$INPUT" | jq -r '.transcript_path // empty' 2>/dev/null)
[ -z "$SID" ] && exit 0

DIR="$HOME/.claude/execute-goals"
GOAL_FILE="$DIR/$SID.goal"
LOCK="$DIR/$SID.watchdog"

# Only when armed...
[ -f "$GOAL_FILE" ] || exit 0
# ...and a non-terminal background task is in flight (the exact case the gate trusts a notification).
BG=$(printf '%s' "$INPUT" | jq '
  [ (.background_tasks // [])[]
    | (.status // "" | ascii_downcase) as $s
    | select($s != "completed" and $s != "cancelled" and $s != "canceled"
        and $s != "failed" and $s != "archived" and $s != "rejected"
        and $s != "done" and $s != "error" and $s != "timeout") ]
  | length' 2>/dev/null | tr -dc '0-9')
[ "${BG:-0}" -gt 0 ] 2>/dev/null || exit 0

[ -n "$TRANSCRIPT" ] && [ -f "$TRANSCRIPT" ] || exit 0

WAIT="${EXECUTE_WATCHDOG_SECS:-900}"      # 15 min
SETTLE="${EXECUTE_WATCHDOG_SETTLE:-10}"   # absorb turn-end / stop writes before baselining
POLL="${EXECUTE_WATCHDOG_POLL:-20}"

# Single watchdog per session: a newer stop supersedes an older timer (the lock token wins).
TOKEN="$$-$(date +%s 2>/dev/null || echo n)"
echo "$TOKEN" > "$LOCK"

mtime(){ stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || echo 0; }

sleep "$SETTLE" 2>/dev/null
[ "$(cat "$LOCK" 2>/dev/null)" = "$TOKEN" ] || exit 0     # superseded during settle
[ -f "$GOAL_FILE" ] || { rm -f "$LOCK"; exit 0; }         # goal met/cleared during settle
BASE=$(mtime "$TRANSCRIPT")

elapsed="$SETTLE"
while [ "$elapsed" -lt "$WAIT" ]; do
  sleep "$POLL" 2>/dev/null
  elapsed=$((elapsed + POLL))
  [ "$(cat "$LOCK" 2>/dev/null)" = "$TOKEN" ] || exit 0    # a newer stop took over -> stand down
  [ -f "$GOAL_FILE" ] || { rm -f "$LOCK"; exit 0; }        # goal met/cleared -> nothing to guard
  NOW=$(mtime "$TRANSCRIPT")
  if [ "$NOW" != "$BASE" ]; then rm -f "$LOCK"; exit 0; fi # session advanced -> it woke -> no wake
done

# WAIT seconds of silence while a background task was supposedly in flight: the notification never
# came. Re-wake the model (exit 2) so a lost/orphaned task can't strand the session.
rm -f "$LOCK"
printf '%s\n' "A background task this session was waiting on has not reported back in $((WAIT/60)) minute(s) and the turn never resumed. Check its status (TaskList / TaskOutput / BashOutput) and either integrate its result or continue the approved work toward the /execute goal — do not keep waiting passively. (Abort with /execute clear.)" >&2
exit 2
