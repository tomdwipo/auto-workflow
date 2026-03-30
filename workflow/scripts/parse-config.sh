#!/bin/bash
# parse-config.sh — Load workflow config into shell variables.
# Usage: source parse-config.sh                           (uses default path)
#        WORKFLOW_CONFIG=/path/to/config source parse-config.sh  (custom path)
#
# Requires: yq (https://github.com/mikefarah/yq)
# Install:  sudo wget -qO /usr/local/bin/yq https://github.com/mikefarah/yq/releases/latest/download/yq_linux_amd64 && sudo chmod +x /usr/local/bin/yq
#           brew install yq  (macOS)

# Use env var (safe when sourced — $1 would inherit caller's args)
CONFIG_FILE="${WORKFLOW_CONFIG:-$HOME/.claude/workflow-config.yaml}"

if ! command -v yq &>/dev/null; then
  echo "ERROR: yq not found." >&2
  echo "  Linux: sudo wget -qO /usr/local/bin/yq https://github.com/mikefarah/yq/releases/latest/download/yq_linux_amd64 && sudo chmod +x /usr/local/bin/yq" >&2
  echo "  macOS: brew install yq" >&2
  return 1 2>/dev/null || exit 1
fi

if [ ! -f "$CONFIG_FILE" ]; then
  echo "ERROR: Config not found: $CONFIG_FILE" >&2
  echo "  cp workflow-config.example.yaml ~/.claude/workflow-config.yaml" >&2
  return 1 2>/dev/null || exit 1
fi

# Helper: read a value, return default if null/empty
cfg() {
  local result
  result=$(yq eval "$1" "$CONFIG_FILE" 2>/dev/null)
  if [ "$result" = "null" ] || [ -z "$result" ]; then
    echo "${2:-}"
  else
    echo "$result"
  fi
}

# ── Project ──
WF_PROJECT_NAME=$(cfg '.project.name')
WF_PROJECT_DIR=$(eval echo "$(cfg '.project.dir')")
WF_PROJECT_TYPE=$(cfg '.project.type' 'backend')

# ── Issue Tracker ──
WF_TRACKER_PROVIDER=$(cfg '.issue_tracker.provider' 'jira')
WF_PROJECT_KEY=$(cfg '.issue_tracker.project_key')
WF_ASSIGNEE=$(cfg '.issue_tracker.assignee')
WF_DONE_STATUS=$(cfg '.issue_tracker.done_status' 'Code Review')

# JQL statuses as: 'In Progress', 'Selected for Development'
WF_JQL_STATUSES=$(yq eval '.issue_tracker.jql_statuses[]' "$CONFIG_FILE" 2>/dev/null | sed "s/.*/'&'/" | paste -sd ',' - | sed 's/,/, /g')

# Auto-transition types as comma-separated
WF_AUTO_TRANSITION=$(yq eval '.issue_tracker.auto_transition_types[]' "$CONFIG_FILE" 2>/dev/null | paste -sd ',' - || echo "Task")

# ── Git ──
WF_GIT_PROVIDER=$(cfg '.git.provider' 'bitbucket')
WF_GIT_BASE=$(cfg '.git.default_base' 'master')
WF_GIT_COMMIT_FORMAT=$(cfg '.git.commit_format' '{type}: {summary} ({ticket_id})')
WF_GIT_AUTHOR_NAME=$(cfg '.git.author_name')
WF_GIT_AUTHOR_EMAIL=$(cfg '.git.author_email')
WF_GIT_BRANCH_TASK=$(cfg '.git.branch_pattern.Task' 'task/{ticket_id}')
WF_GIT_BRANCH_BUG=$(cfg '.git.branch_pattern.Bug' 'bugfix/{ticket_id}')
WF_GIT_BRANCH_STORY=$(cfg '.git.branch_pattern.Story' 'feature/{ticket_id}')
WF_GIT_BRANCH_SUBTASK=$(cfg '.git.branch_pattern.Sub-task' 'task/{ticket_id}')

# ── Build ──
WF_BUILD_PRE=$(cfg '.build.pre_build' '')
WF_BUILD_TEST=$(cfg '.build.test_command' '')
WF_BUILD_LINT=$(cfg '.build.lint_command' '')
WF_BUILD_CMD=$(cfg '.build.build_command' '')

# ── Context ──
WF_CONTEXT_DIRS=$(yq eval '.context.entry_points[]' "$CONFIG_FILE" 2>/dev/null | paste -sd ' ' - || echo "src/")
WF_CONVENTIONS_FILE=$(cfg '.context.conventions_file' 'CLAUDE.md')
WF_DOCS_PATTERN=$(cfg '.context.docs_pattern' '.docs/{YYYY}/{MM}/{DD}/{ticket_id}/')

# ── Schedule ──
WF_CRON=$(cfg '.schedule.cron' '*/10 * * * *')
WF_MAX_RETRIES=$(cfg '.schedule.max_retries' '3')
WF_LOCK_TIMEOUT=$(cfg '.schedule.lock_timeout_seconds' '3600')

# ── Allowed Tools (strip whitespace/newlines from YAML multiline) ──
clean_tools() {
  cfg "$1" "$2" | tr -d ' \n'
}
WF_TOOLS_PHASE1=$(clean_tools '.allowed_tools.phase1' '')
WF_TOOLS_PHASE2=$(clean_tools '.allowed_tools.phase2' '')
WF_TOOLS_PHASE3=$(clean_tools '.allowed_tools.phase3' '')
WF_TOOLS_NOTIFY=$(clean_tools '.allowed_tools.notify' '')
WF_TOOLS_SMART=$(clean_tools '.allowed_tools.smart_detect' '')

# ── Environment Variables ──
while IFS= read -r line; do
  if [ -n "$line" ] && [ "$line" != "null" ]; then
    local_key="${line%%=*}"
    local_val="${line#*=}"
    local_val=$(eval echo "$local_val")
    export "$local_key=$local_val"
  fi
done < <(yq eval '.environment // {} | to_entries[] | .key + "=" + .value' "$CONFIG_FILE" 2>/dev/null)

# ── Extra PATH entries (expanded after env vars are set) ──
EXTRA_PATH=""
while IFS= read -r p; do
  if [ -n "$p" ] && [ "$p" != "null" ]; then
    p=$(eval echo "$p")
    [ -d "$p" ] && EXTRA_PATH="$p:$EXTRA_PATH"
  fi
done < <(yq eval '.extra_path[]' "$CONFIG_FILE" 2>/dev/null)

export PATH="${EXTRA_PATH}$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin:$PATH"

# ── Derived ──
WF_TICKET_PREFIX="${WF_PROJECT_KEY}-"
WF_LOG_DIR="/tmp/auto-workflow"
WF_LOG_FILE="$WF_LOG_DIR/auto-workflow.log"
WF_LOCK_FILE="$WF_LOG_DIR/auto-workflow.lock"
WF_ENABLED_FLAG="$HOME/.claude/auto-workflow-enabled"
WF_CLAUDE_BIN="$(which claude 2>/dev/null || echo 'claude')"

# ── PR creation method ──
# Bitbucket uses MCP, GitHub uses gh CLI
if [ "$WF_GIT_PROVIDER" = "github" ]; then
  WF_PR_METHOD="gh"
else
  WF_PR_METHOD="mcp"
fi

# ── Branch name helper ──
# Usage: wf_branch_name "Task" "DS-1234"
wf_branch_name() {
  local ticket_type="$1"
  local ticket_id="$2"
  local pattern
  case "$ticket_type" in
    Bug)      pattern="$WF_GIT_BRANCH_BUG" ;;
    Story)    pattern="$WF_GIT_BRANCH_STORY" ;;
    Sub-task) pattern="$WF_GIT_BRANCH_SUBTASK" ;;
    *)        pattern="$WF_GIT_BRANCH_TASK" ;;
  esac
  echo "${pattern//\{ticket_id\}/$ticket_id}"
}
