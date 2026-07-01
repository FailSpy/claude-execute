---
description: "Arm a per-session stop-gate that keeps working until a condition holds — a permanent, self-hosted /goal pointed (by default) at the execution protocol. Usage: /execute [<goal> | clear | status]"
argument-hint: "[<goal> | clear | status]"
allowed-tools: Bash(*)
---

```!
${CLAUDE_PLUGIN_ROOT}/hooks/execute-arm.sh "${CLAUDE_SESSION_ID}" <<'__EXECUTE_ARGS_b7f3a9__'
$ARGUMENTS
__EXECUTE_ARGS_b7f3a9__
```
