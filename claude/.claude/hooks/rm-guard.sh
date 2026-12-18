#!/bin/zsh
# Denies rm with variables, command substitution, or globs. Claude Code asks for
# approval on those, and an unattended agent freezes on the prompt.
cmd=$(python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("tool_input",{}).get("command",""))')
if print -r -- "$cmd" | grep -qE '(^|[;&|(`[:space:]])rm[[:space:]][^;&|]*[$`*?]'; then
  print -r -- '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"rm with variables, command substitution, or globs is blocked. Rerun with literal absolute paths only, or avoid rm (for example, overwrite the file instead)."}}'
fi
exit 0
