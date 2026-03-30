#!/bin/bash
# check-workflow.sh — Human-readable workflow status

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Try to load config; fall back to defaults
if [ -f "$SCRIPT_DIR/parse-config.sh" ]; then
  source "$SCRIPT_DIR/parse-config.sh" 2>/dev/null
elif [ -f "$HOME/.claude/scripts/parse-config.sh" ]; then
  source "$HOME/.claude/scripts/parse-config.sh" 2>/dev/null
fi

WORKFLOW_DIR="${WF_LOG_DIR:-/tmp/auto-workflow}"
ENABLED_FLAG="${WF_ENABLED_FLAG:-$HOME/.claude/auto-workflow-enabled}"
TICKET_PREFIX="${WF_TICKET_PREFIX:-}"
PROJECT_NAME="${WF_PROJECT_NAME:-unknown}"

echo "=== Auto-Workflow Status (${PROJECT_NAME}) ==="
[ -f "$ENABLED_FLAG" ] && echo "Status: ENABLED" || echo "Status: DISABLED"
[ -f "$WORKFLOW_DIR/auto-workflow.lock" ] && echo "Lock: ACTIVE (running now)" || echo "Lock: none"
echo ""
echo "=== Cron Schedule ==="
crontab -l 2>/dev/null | grep auto-workflow || echo "No cron entry"
echo ""
echo "=== Recent Tickets ==="
ls -d "$WORKFLOW_DIR"/${TICKET_PREFIX}*/ 2>/dev/null | while read -r d; do
  tid=$(basename "$d")
  status="IN PROGRESS"
  [ -f "$d/.done" ] && status="DONE"
  [ -f "$d/.skip" ] && status="SKIP (needs human)"
  echo "  $tid: $status"
done || echo "  No tickets processed yet"
echo ""
echo "=== Last 10 Log Lines ==="
tail -10 "$WORKFLOW_DIR/auto-workflow.log" 2>/dev/null || echo "  No logs yet"
