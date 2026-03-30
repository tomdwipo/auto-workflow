#!/bin/bash
INPUT=$(cat)
COMMAND=$(echo "$INPUT" | jq -r '.tool_input.command // empty')

BLOCKED_PATTERNS=(
  "git push --force"
  "git push -f "
  "git reset --hard"
  "rm -rf /"
  "git checkout ."
  "git clean -f"
  "git branch -D"
  "DROP TABLE"
  "DROP DATABASE"
)

for pattern in "${BLOCKED_PATTERNS[@]}"; do
  if echo "$COMMAND" | grep -qF "$pattern"; then
    echo "{\"decision\": \"block\", \"reason\": \"Blocked by auto-workflow hook: $pattern\"}"
    exit 2
  fi
done

exit 0
