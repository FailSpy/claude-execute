#!/usr/bin/env bash
# execute-arm.sh — arm / clear / status for the /execute stop-gate, called by the /execute
# slash command at expansion time. Its STDOUT becomes the turn's directive that Claude reads.
#
#   /execute                       -> arm with DEFAULT_CONDITION (a loose "don't abandon committed
#                                      work" policy check — no condition to author, /goal for the lazy)
#   /execute strict                -> arm with STRICT_CONDITION (an opinionated, disciplined
#                                      build-to-landed preset — see README for who this is for)
#   /execute <goal text>           -> arm with <goal text> as the condition (general /goal case)
#   /execute clear|stop|off        -> disarm this session
#   /execute status                -> show current goal + auto-continuation count
#
# (Compact-and-continue needs no re-arm here: /compact does NOT rotate the session_id, so the
# per-session .goal survives compaction on disk and keeps gating automatically — see
# execute-compact-continue.md.)
#
# Args: $1 = session id (from ${CLAUDE_SESSION_ID}). The goal / subcommand arrives on STDIN.

SID="${1:-}"
# Read the goal / subcommand from STDIN. /execute pipes it via a quoted here-doc, so shell
# metacharacters in the goal ($(...), backticks, ;, ") are passed literally and never
# interpreted — there is no shell-injection surface. A tty stdin (manual run with no pipe) is
# treated as empty args (arms the default).
if [ -t 0 ]; then ARGS=""; else ARGS="$(cat)"; fi
ARGS="$(printf '%s' "$ARGS" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"

DIR="$HOME/.claude/execute-goals"
mkdir -p "$DIR"
GOAL_FILE="$DIR/$SID.goal"
ITER_FILE="$DIR/$SID.iter"

# GC orphaned compact-and-continue sentinels (.compacting) left by dead sessions. Only this
# short-lived transient is swept, and only when >1 day old, so a live armed session's .goal/.iter
# are never touched. Best-effort; never fails the arm.
find "$DIR" -maxdepth 1 -type f -name '*.compacting' -mtime +1 -delete 2>/dev/null || true

if [ -z "$SID" ]; then
  echo "/execute: could not resolve \${CLAUDE_SESSION_ID}; stop-gate not armed."
  exit 0
fi

# DEFAULT_CONDITION (bare `/execute`) — a loose, general-audience policy: don't let the assistant
# quietly abandon something it already committed to in THIS turn/session. Deliberately biased toward
# ok:true on uncertainty — false "let it stop" is cheap, false "keep blocking" is the annoying failure
# mode for a zero-argument default that fires on every turn-end. Edit this to taste.
read -r -d '' DEFAULT_CONDITION <<'EOF'
Return ok:true UNLESS the assistant is stopping while clearly mid-task on something it already committed to doing in this session — e.g. it said it would take an action and then stopped without taking it, left work visibly half-applied (a partial edit, an unrun command it said it would run), or is explicitly handing back an unfinished, previously-agreed step as a question ("should I go ahead and do the thing I just said I'd do?") without a real reason to pause. Return ok:false only in that narrow case, and quote the specific unfinished commitment. Do NOT return ok:false merely because the assistant offered further help, asked what to do next, gave a status update, answered a question, or ended a research/discussion/brainstorming turn — those are always legitimate stops regardless of whether other work happened earlier in the session. When genuinely unsure whether a commitment was left unfinished, prefer ok:true — this gate exists to stop premature abandonment of committed work, not to enforce a particular definition of thoroughness. Use impossible:true only when blocked on something only the user can provide.
EOF

# STRICT_CONDITION (`/execute strict`) — an opt-in preset: FailSpy's own disciplined
# build-to-fully-landed execution protocol. Much stricter than DEFAULT_CONDITION — treats "for now",
# "MVP", "should I proceed?" etc. as violations, and requires every approved piece of work to be
# built, tested, and integrated before a stop is legitimate. Good fit for long autonomous
# implementation pushes; likely to feel naggy for exploratory/research/chat sessions — that's why
# it's opt-in rather than the default. See README for the full case-by-case rationale.
read -r -d '' STRICT_CONDITION <<'EOF'
This is a LEGITIMATE stopping point under the execution protocol. Return ok:true ONLY if one of these holds: (A) every piece of approved / in-scope work from this session is fully LANDED — it builds, tests pass, docs are updated, and it is integrated end-to-end (no placeholders; "working and tested, or unstarted"); or (B) the assistant is genuinely blocked on one of the four valid stops — (1) a build/test failure that survived the retry cap, (2) a credential, tool, or input only the user can provide, (3) a destructive out-of-scope action awaiting the user's one-time confirmation, or (4) a discovery that materially invalidates a later phase, surfaced together WITH a revised plan; or (C) NO approved multi-step task exists anywhere in this session — a direct question was answered, or a genuine clarifying question was asked on a real fork. A continuation, status, or progress turn of an IN-PROGRESS approved task is NOT case (C): if approved multi-step work appears earlier in the session and is not yet fully landed, case (C) does not apply even when the latest turn looks like isolated Q&A. Return ok:false if the assistant is DEFERRING in-scope approved work, drifting into planning/managerial mode, or handing work back as a question instead of doing it. Apply a GENERAL semantic test for deferral/drift — return ok:false whenever the assistant defers, hedges, or hands work back, INCLUDING BUT NOT LIMITED TO these illustrative markers (the list is examples, not a closed set — catch paraphrases too): "for now", "later", "future work", "another day", "next session", "this deserves its own session", "natural pause/stopping point", "MVP", "iterate later", renumbering skipped work as a future phase (P5.1 / Phase N+1), and the offer-as-question family ("want me to also", "would you like", "should I proceed", "before I continue", "I can also", "let me know if you'd like", "happy to also", "ready when you are", "on your go-ahead", "awaiting confirmation"). Observations about size, complexity, or it being a "good stopping point" are NOT valid stops. When ok:false, quote the exact deferral/offer phrase or name the specific unfinished step. Use impossible:true only when blocked by valid-stop (1) or (2) and unable to proceed without the user.
EOF

first=$(printf '%s' "$ARGS" | tr '[:upper:]' '[:lower:]' | awk '{print $1}')

case "$first" in
  clear|stop|off|reset|none|cancel)
    rm -f "$GOAL_FILE" "$ITER_FILE" "$DIR/$SID.compacting"
    echo "✓ /execute disarmed for this session. The stop-gate is off — I'll stop normally now. No action needed."
    exit 0
    ;;
  status)
    if [ -f "$GOAL_FILE" ]; then
      i=0; [ -f "$ITER_FILE" ] && i=$(cat "$ITER_FILE" 2>/dev/null)
      echo "● /execute is ACTIVE this session (auto-continuations in the current push: ${i:-0})."
      echo
      echo "Condition being enforced at every turn-end:"
      sed 's/^/  /' "$GOAL_FILE"
      echo
      echo "(This is a status check — just report it to the user; do not start working.)"
    else
      echo "○ No /execute goal active in this session. Use /execute <goal> to arm one, bare /execute for the default no-abandoned-work policy, or /execute strict for the disciplined execution-protocol preset."
    fi
    exit 0
    ;;
  "")
    printf '%s' "$DEFAULT_CONDITION" > "$GOAL_FILE"
    : > "$ITER_FILE"
    LABEL="the default policy (don't abandon committed work)"
    ;;
  strict|protocol)
    printf '%s' "$STRICT_CONDITION" > "$GOAL_FILE"
    : > "$ITER_FILE"
    LABEL="the strict execution-protocol preset"
    ;;
  *)
    printf '%s' "$ARGS" > "$GOAL_FILE"
    : > "$ITER_FILE"
    LABEL="your stated goal"
    ;;
esac

# Arm directive — printed to Claude as the turn content (mirrors the harness /goal directive).
CONDSHOWN=$(cat "$GOAL_FILE")
cat <<EOF
🎯 /execute ARMED for this session — a self-hosted, permanent /goal pointed at ${LABEL}.

A stop-gate is now active: every time I try to end a turn, a fast model checks the condition below against the transcript and BLOCKS stopping until it holds. It auto-clears the moment the condition is met. \`/execute clear\` aborts early; \`/execute status\` inspects it.

Condition:
${CONDSHOWN}

Now: briefly acknowledge the goal, then immediately begin (or continue) working toward it — treat the condition itself as my directive. Do not pause to ask what to do; decompose, act, and land artifacts until the condition holds.
EOF
exit 0
