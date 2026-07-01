---
description: "/goal for the lazy: arm a per-session stop-gate that blocks stopping until a condition holds. Bare /execute uses a ready-made no-abandoned-work policy (no condition to write); /execute <goal> behaves exactly like /goal <goal>. Usage: /execute [strict | <goal> | clear | status]"
argument-hint: "[strict | <goal> | clear | status]"
allowed-tools: Bash(*)
---

```!
"${CLAUDE_PLUGIN_ROOT}"/hooks/execute-arm.sh "${CLAUDE_SESSION_ID}" <<'__EXECUTE_ARGS_b7f3a9__'
$ARGUMENTS
__EXECUTE_ARGS_b7f3a9__
```
