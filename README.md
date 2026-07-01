# claude-execute

**`/execute` is `/goal` for the lazy.**

Claude Code's built-in `/goal <condition>` arms a Stop-hook that blocks Claude from ending its
turn until a fast judge model confirms your stated condition holds — but you have to write that
condition every time. Bare `/execute` arms a ready-made "don't abandon something you already
committed to" check as your default — no condition to author. Need something specific instead?
`/execute <goal>` behaves exactly like `/goal <goal>`, condition and all.

```
/execute                 arm the default policy: don't quietly abandon committed work
/execute strict          arm the strict execution-protocol preset (see below)
/execute <goal text>     arm with <goal text> as the condition — identical to /goal <goal>
/execute clear|stop|off  disarm this session
/execute status          show the active condition + auto-continuation count
```

## Install

```bash
/plugin marketplace add FailSpy/claude-execute
/plugin install claude-execute@claude-execute
```

That's it — no `settings.json` editing, no manual file copying. The plugin registers its own
`/execute` command and Stop hooks on install; disable or remove it the same way
(`/plugin disable claude-execute`, `/plugin uninstall claude-execute`).

For local development instead of a marketplace install:
```bash
claude --plugin-dir /path/to/claude-execute
```

## The two presets

**Default (bare `/execute`)** — loose, general-audience: `ok:true` unless Claude is stopping
mid-task on something it explicitly said it would do and then didn't (a half-applied edit, an
unrun command it promised to run, handing back an already-agreed step as a question with no real
reason to pause). Ordinary stops — offering further help, answering a question, ending a
research/chat turn — are always fine, even later in a session that also did real work. On
genuine uncertainty it defaults to `ok:true`: this gate exists to catch premature abandonment,
not to enforce a particular definition of thoroughness. This is the "for the lazy" default
because it needs zero authoring and won't nag you out of ordinary conversations.

**`/execute strict`** — the author's own disciplined, build-to-fully-landed execution protocol.
Much stricter: every approved piece of work must build, test, and integrate end-to-end before a
stop counts as legitimate, and it explicitly treats hedge phrases like "for now," "MVP," and
"should I proceed?" as violations. It's a genuinely useful preset for long autonomous
implementation pushes where you want zero premature stops — but it's opinionated enough that it's
opt-in rather than the default, since it'll feel naggy on exploratory or conversational sessions.
Read the condition text in `hooks/execute-arm.sh` (`STRICT_CONDITION`) before turning it on so you
know what you're signing up for.

Both presets, and any custom `/execute <goal>`, are edited/extended the same way `/goal` is —
`DEFAULT_CONDITION` and `STRICT_CONDITION` in `hooks/execute-arm.sh` are plain prose blocks you
can rewrite to taste.

## Why it's built this way

The obvious idea — "make `/execute` just run `/goal <condition>`" — turns out to be impossible
from inside a session, but the thing `/goal` is *made of* is fully reusable.

- **`/goal` is itself a prompt-based Stop hook.** Setting a goal registers a session-scoped
  `type:"prompt"` Stop hook. After every turn the condition + transcript go to the small/fast
  model, which returns `{ok, reason, impossible?}`. `ok:false` blocks the stop and feeds
  `reason` back to Claude as hook feedback; `ok:true` clears the goal; `ok:false,
  impossible:true` gives up. A loop guard force-ends after `CLAUDE_CODE_STOP_HOOK_BLOCK_CAP`
  (default 8) consecutive blocks.

- **A custom slash command cannot invoke `/goal` directly.** `/goal` is a `local`/`local-jsx`
  command, and only `type:"prompt"` commands are model-invocable — there's no in-session path
  from a custom command to `/goal`.

- **So this plugin declares the same primitive itself.** `commands/execute.md` writes a
  per-session sentinel file (the condition text) instead of trying to reach `/goal`.
  `hooks/execute-goal.sh` is registered as a `Stop` hook and, on every stop, checks for that
  sentinel: absent → exits instantly (zero cost, the common case); present → extracts recent
  transcript text, calls the fast judge model, and either blocks the stop (work not done) or
  clears the sentinel and allows it (condition met).

This gets `/goal`'s exact behavior with opt-in `/execute` semantics, at near-zero cost when not
armed (one `stat()` per stop) and a few cents + ~1-2s per stop while armed.

## Files

| Path | Role |
|---|---|
| `.claude-plugin/plugin.json` | plugin manifest |
| `.claude-plugin/marketplace.json` | self-referencing single-plugin marketplace (`source: "./"`) |
| `commands/execute.md` | the `/execute` slash command |
| `hooks/hooks.json` | registers the two Stop hooks below |
| `hooks/execute-arm.sh` | arm / clear / status; holds `DEFAULT_CONDITION` and `STRICT_CONDITION` |
| `hooks/execute-goal.sh` | the gated Stop-hook judge (replays the `/goal` evaluator) + compact-and-continue |
| `hooks/execute-watchdog.sh` | `asyncRewake` Stop hook: a bounded "wait OR 15 min" background-task timer |
| `~/.claude/execute-goals/<sid>.goal` / `.iter` / `.watchdog` | per-session condition + loop counter + watchdog lock (created at runtime, not part of this repo) |

## Background-task awareness

If the Stop payload shows a subagent, workflow, backgrounded shell, or MCP monitor still
in flight, stopping is a legitimate "paused, waiting to be re-woken" yield — the gate allows
the stop **without** spending a judge call. That task's completion notification re-wakes the
loop, and the gate re-engages on the next stop once nothing is in flight.

`execute-watchdog.sh` is the safety net for that trust: a second Stop hook registered with
`asyncRewake: true`, which runs detached after the turn ends and does not hold the session
open. It waits until either the transcript advances (the notification arrived and work
resumed → no-op) or `EXECUTE_WATCHDOG_SECS` (default 900s / 15 min) of silence elapses, in
which case it force-wakes the model with a "check your background task" nudge — so a
lost/orphaned notification can't strand the session indefinitely.

## Compact-and-continue

When the judge says work is **not done** and either the live context is at/over
`EXECUTE_COMPACT_TOKENS` (default 450000 tokens) or the model's last turn signals it wants a
fresh/new session, the gate doesn't just nag "keep working" onto an oversized context or let
the work bleed into a new session. Instead it directs the model to schedule two one-shot,
session-only crons — `/compact <guidance>` then a plain-text "continue" — and go idle so the
`/compact` can fire at turn-end (crons only fire when the REPL is idle). `/compact` does not
rotate the session id, so this gate's per-session state file survives the compaction and
keeps gating automatically; the second cron re-wakes the (now much smaller) session and work
resumes. The whole mechanism is self-cleaning: one-shot crons auto-delete on fire, and the
in-flight sentinel is cleared on the post-compact wake.

This requires `CronCreate` to be available to the model (Claude Code's built-in scheduling
tool) — no extra install needed, but if your Claude Code build doesn't have it, the model
will fall back to a plain "keep working" nag instead of compacting.

## Tuning

- **Judge model:** `ANTHROPIC_SMALL_FAST_MODEL` env var (defaults to `claude-haiku-4-5`). Set
  it to a stronger model for a stricter judge, at higher per-stop cost.
- **Persistence loop budget:** `CLAUDE_CODE_STOP_HOOK_BLOCK_CAP` (default 8) — consecutive
  auto-continuations before the gate yields control back (it stays armed for the next push).
- **Watchdog timer:** `EXECUTE_WATCHDOG_SECS` (default 900), `EXECUTE_WATCHDOG_SETTLE`
  (default 10), `EXECUTE_WATCHDOG_POLL` (default 20). Keep the `hooks.json` `timeout` on
  the watchdog hook (960s as shipped) above `EXECUTE_WATCHDOG_SECS`.
- **Compact threshold:** `EXECUTE_COMPACT_TOKENS` (default 450000).

## Caveats

- Requires a trusted workspace; disabled under `disableAllHooks` / `allowManagedHooksOnly`
  (same gate as the built-in `/goal`).
- The judge reads only what's in the transcript (it never runs commands itself) — phrase
  custom `/execute <goal>` conditions as things Claude's own output can demonstrate, e.g.
  "`npm test` was run and exited 0", not "the code is correct".
- `/execute <goal>` passes the goal through a quoted here-doc, so shell metacharacters in the
  goal text are taken literally — no shell-injection surface, no escaping needed. One
  residual edge case: a goal containing a literal triple-backtick fence may get truncated
  (it closes the command's fenced block); plain prose is unaffected.
- Cost: roughly $0.003 and 1-2s per stop *while armed* (negligible next to normal usage;
  zero when not armed — the hook's fast path is a single file-existence check).

## License

MIT — see [LICENSE](LICENSE).
