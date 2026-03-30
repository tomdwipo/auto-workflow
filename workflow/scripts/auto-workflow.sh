#!/bin/bash
set -euo pipefail

# ── Load Config ──
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/parse-config.sh"

mkdir -p "$WF_LOG_DIR"

log() {
  echo "[$(date '+%Y-%m-%dT%H:%M:%S')] $1" >> "$WF_LOG_FILE"
}

extract_json_array() {
  local input="$1"
  local json_array
  json_array=$(echo "$input" | grep -o '\[.*\]' | head -1 2>/dev/null || echo "")
  if [ -n "$json_array" ] && echo "$json_array" | jq empty 2>/dev/null; then
    echo "$json_array"
  else
    echo "[]"
  fi
}

notify() {
  local ticket_id="$1"
  local message="$2"
  log "NOTIFY [$ticket_id]: $message"

  [ -z "$WF_TOOLS_NOTIFY" ] && return 0

  cd "$WF_PROJECT_DIR"
  $WF_CLAUDE_BIN -p "
    Using the Atlassian MCP add comment tool, add a comment to issue $ticket_id with this body:

    *[Auto-Workflow Notification]*
    $message
    _Timestamp: $(date '+%Y-%m-%d %H:%M:%S UTC')_
    _Source: auto-workflow ($WF_PROJECT_NAME)_
  " --allowedTools "$WF_TOOLS_NOTIFY" \
    --output-format json \
    >> "$WF_LOG_DIR/notify.log" 2>&1 || log "WARN: Failed to post notification to $ticket_id"
}

# ── Gate: enabled? ──
if [ ! -f "$WF_ENABLED_FLAG" ]; then
  exit 0
fi

# ── Gate: lock ──
if [ -f "$WF_LOCK_FILE" ]; then
  if [ "$(uname)" = "Darwin" ]; then
    lock_age=$(( $(date +%s) - $(stat -f %m "$WF_LOCK_FILE" 2>/dev/null || echo 0) ))
  else
    lock_age=$(( $(date +%s) - $(stat -c %Y "$WF_LOCK_FILE" 2>/dev/null || echo 0) ))
  fi
  if [ "$lock_age" -gt "$WF_LOCK_TIMEOUT" ]; then
    log "WARN: Stale lock detected (${lock_age}s old). Removing."
    rm -f "$WF_LOCK_FILE"
  else
    log "SKIP: Previous run still active (lock age: ${lock_age}s)"
    exit 0
  fi
fi

touch "$WF_LOCK_FILE"
trap "rm -f $WF_LOCK_FILE" EXIT

log "=== ORCHESTRATOR START === (project: $WF_PROJECT_NAME, type: $WF_PROJECT_TYPE)"

# ── Load /do-implementation skill (if exists) ──
SKILL_FILE="$WF_PROJECT_DIR/.claude/commands/do-implementation.md"
if [ -f "$SKILL_FILE" ]; then
  SKILL_PROMPT=$(cat "$SKILL_FILE")
  log "Loaded skill: do-implementation ($(wc -c < "$SKILL_FILE") bytes)"
else
  SKILL_PROMPT=""
  log "WARN: do-implementation skill not found at $SKILL_FILE"
fi

# ── Pre-build step (if configured) ──
if [ -n "$WF_BUILD_PRE" ]; then
  log "Running pre-build: $WF_BUILD_PRE"
  cd "$WF_PROJECT_DIR"
  eval "$WF_BUILD_PRE" >> "$WF_LOG_DIR/pre-build.log" 2>&1 || log "WARN: pre-build failed"
fi

# ── Phase 1: Query Jira ──
log "Phase 1: Querying Jira (project=$WF_PROJECT_KEY, assignee=$WF_ASSIGNEE, statuses=$WF_JQL_STATUSES)..."

TICKETS_FILE="$WF_LOG_DIR/tickets.json"
TODAY_DATE=$(date '+%Y/%m/%d')

# Build auto-transition type check for Phase 1 prompt
AUTO_TRANSITION_PROMPT=""
if [ -n "$WF_AUTO_TRANSITION" ]; then
  IFS=',' read -ra ATYPES <<< "$WF_AUTO_TRANSITION"
  for atype in "${ATYPES[@]}"; do
    AUTO_TRANSITION_PROMPT="$AUTO_TRANSITION_PROMPT
For each ticket with type=$atype AND status = 'Selected for Development':
  - Use the get transitions tool to find the 'In Progress' transition
  - Use the transition issue tool to move it to 'In Progress'"
  done
fi

cd "$WF_PROJECT_DIR"
$WF_CLAUDE_BIN -p "
Using the Atlassian MCP Jira search tool, search Jira with this exact JQL:
  project = $WF_PROJECT_KEY AND assignee = \"$WF_ASSIGNEE\" AND status IN ($WF_JQL_STATUSES) ORDER BY priority DESC

$AUTO_TRANSITION_PROMPT

CRITICAL INSTRUCTION: Your entire response must be ONLY a valid JSON array. No text before it. No text after it. No markdown code fences. No explanation.

Example of correct response:
[{\"id\": \"$WF_PROJECT_KEY-123\", \"summary\": \"ticket summary\", \"type\": \"Task\", \"description\": \"full description\", \"has_attachments\": true, \"parent_key\": null}]

If no tickets found, respond with exactly: []
" --allowedTools "$WF_TOOLS_PHASE1" \
  --output-format json \
  > "$TICKETS_FILE" 2>> "$WF_LOG_FILE"

RAW_RESULT=$(jq -r '.result // empty' "$TICKETS_FILE" 2>/dev/null)
log "Raw result length: ${#RAW_RESULT} chars"

TICKET_JSON=$(extract_json_array "$RAW_RESULT")
TICKET_COUNT=$(echo "$TICKET_JSON" | jq 'length' 2>/dev/null || echo "0")
log "Found $TICKET_COUNT tickets"

if [ "$TICKET_COUNT" -eq 0 ] || [ "$TICKET_COUNT" = "0" ]; then
  log "No tickets to process. Exiting."
  exit 0
fi

# ── Build test command instruction for prompts ──
TEST_INSTRUCTION=""
if [ -n "$WF_BUILD_TEST" ]; then
  TEST_INSTRUCTION="## Test Command
$WF_BUILD_TEST"
fi

LINT_INSTRUCTION=""
if [ -n "$WF_BUILD_LINT" ]; then
  LINT_INSTRUCTION="## Lint Command
$WF_BUILD_LINT"
fi

# ── Build PR instruction based on git provider ──
PR_INSTRUCTION=""
if [ "$WF_GIT_PROVIDER" = "github" ]; then
  PR_INSTRUCTION="- Create PR via \`gh pr create\` CLI command to the target branch
  - PR title: [\$TICKET_ID] {summary}
  - PR body: Summary of changes + Jira link + test plan"
else
  PR_INSTRUCTION="- Create PR via Bitbucket MCP create_pr to the target branch
  - PR title: [\$TICKET_ID] {summary}
  - PR body: Summary of changes + Jira link + test plan"
fi

# ── Process each ticket ──
echo "$TICKET_JSON" | jq -c '.[]' 2>/dev/null | while read -r ticket; do
  TICKET_ID=$(echo "$ticket" | jq -r '.id')
  SUMMARY=$(echo "$ticket" | jq -r '.summary')
  TICKET_TYPE=$(echo "$ticket" | jq -r '.type')
  TICKET_DIR="$WF_LOG_DIR/$TICKET_ID"
  TICKET_ID_LOWER=$(echo "$TICKET_ID" | tr '[:upper:]' '[:lower:]')

  if [ -f "$TICKET_DIR/.done" ]; then
    log "SKIP $TICKET_ID: already done"
    continue
  fi
  if [ -f "$TICKET_DIR/.skip" ]; then
    log "SKIP $TICKET_ID: marked for human attention"
    continue
  fi

  RETRY_COUNT=0
  if [ -f "$TICKET_DIR/.retry-count" ]; then
    RETRY_COUNT=$(cat "$TICKET_DIR/.retry-count")
  fi
  if [ "$RETRY_COUNT" -ge "$WF_MAX_RETRIES" ]; then
    touch "$TICKET_DIR/.skip"
    notify "$TICKET_ID" "NEEDS HUMAN ATTENTION: Failed $WF_MAX_RETRIES times. Check logs at VPS:/tmp/auto-workflow/$TICKET_ID/"
    log "SKIP $TICKET_ID: max retries reached ($RETRY_COUNT)"
    continue
  fi

  log "Processing $TICKET_ID: $SUMMARY (attempt $((RETRY_COUNT + 1)))"
  mkdir -p "$TICKET_DIR/images" "$TICKET_DIR/videos" "$TICKET_DIR/frames"
  touch "$TICKET_DIR/.started"

  # Compute branch name
  BRANCH_NAME=$(wf_branch_name "$TICKET_TYPE" "$TICKET_ID")

  # ── Phase 2: Gather FULL Context ──
  log "Phase 2: Gathering context for $TICKET_ID (Jira + attachments + videos + Figma + codebase)..."

  cd "$WF_PROJECT_DIR"
  $WF_CLAUDE_BIN -p "
You are a context gatherer for auto-workflow. Collect ALL context for Jira ticket $TICKET_ID.
You have access to Jira, attachment download, video frame extraction, and Figma MCPs.

Follow these steps IN ORDER:

### Step 1: Get Jira Issue Data
Use the Atlassian MCP get issue tool to get full details of $TICKET_ID.
Extract: summary, description, status, type, labels, comments, parent key.

### Step 2: Download Image Attachments
Use the jira-attachment MCP list_attachments tool to check if $TICKET_ID has attachments.
If there are image attachments (png, jpg, jpeg, gif):
  Use the jira-attachment MCP download_all_images tool with issue_key=$TICKET_ID
  and output_dir=$TICKET_DIR/images/
Note the downloaded file paths.

### Step 3: Download Video Attachments + Extract Frames
If there are video attachments (mp4, mov, avi):
  Use the jira-attachment MCP download_all_videos tool with issue_key=$TICKET_ID
  and output_dir=$TICKET_DIR/videos/
  Then for each downloaded video:
    Use the video-to-image MCP extract_frames_by_interval tool with:
      video_path={path to video}
      interval_seconds=1
      output_dir=$TICKET_DIR/frames/{video_name}/
Note the frame file paths for the worker to read.

### Step 4: Fetch Figma Specs (if URL found)
Parse the Jira description for Figma URLs like:
  https://figma.com/file/{file_key}/.../node-id={node_id}
  https://www.figma.com/design/{file_key}/...
If found:
  Use the Figma MCP get_file_nodes tool to get component structure, colors, spacing
  Use the Figma MCP get_image_render tool to render the design as PNG
  Save rendered image to $TICKET_DIR/images/figma-{node_id}.png

### Step 5: Explore Codebase
Based on the ticket description and module/package affected:
  - Use Glob to find relevant files in: $WF_CONTEXT_DIRS
  - Use Grep to search for related classes, functions, or patterns mentioned in the ticket
  - Use Read to examine key files that will need changes
  - Check if $WF_CONVENTIONS_FILE exists in the project root and read it for conventions
  - Note the file paths and patterns discovered for the worker
Include a \"## Codebase Context\" section in prompt.md with:
  - Key files that need changes (with paths)
  - Existing patterns to follow

### Step 6: Determine Git Details
- Parse description for 'Source branch: XXX' or 'Branch: XXX' (default: $WF_GIT_BASE)
- Branch name: $BRANCH_NAME

### Step 7: Write prompt.md
Write the prompt file to: $TICKET_DIR/prompt.md

Structure EXACTLY like this:

# Task: $TICKET_ID -- {summary}

## Jira Description
{full description from Jira}

## Acceptance Criteria
{extracted from description, or generate from the steps}

## Human Comments
{all comments, newest first}

## Implementation Plan
{extract the Steps section from Jira description as numbered steps}
{if Jira references a .docs/ implementation plan file, note its FULL path so the worker can read it}

## Codebase Context
{key files that need changes, with full paths}
{existing patterns to follow}

## Design References
### Jira Attachments
{list downloaded image paths at $TICKET_DIR/images/ or 'None'}

### Video Frames
{list frame directories at $TICKET_DIR/frames/ or 'None'}
{e.g., $TICKET_DIR/frames/demo-video/ contains frame_001.png through frame_015.png}

### Figma Specs
{Figma URL, component structure summary, rendered image path, or 'None'}

## Git Instructions
Source branch: {detected or $WF_GIT_BASE}
New branch: $BRANCH_NAME
PR target: {source_branch}
Commit message format: $WF_GIT_COMMIT_FORMAT
Author: $WF_GIT_AUTHOR_NAME <$WF_GIT_AUTHOR_EMAIL>
NO AI attribution in commit message.

## AC File Path
.docs/$TODAY_DATE/$TICKET_ID_LOWER/$TICKET_ID_LOWER-acceptance-criteria.md

$TEST_INSTRUCTION

$LINT_INSTRUCTION

## Module/Package Affected
{detect from description which module, package, or service is affected}
" --allowedTools "$WF_TOOLS_PHASE2" \
    --output-format json \
    > "$TICKET_DIR/context-result.json" 2>> "$WF_LOG_FILE"


  if [ ! -f "$TICKET_DIR/prompt.md" ]; then
    CONTEXT_RESULT=$(jq -r ".result // empty" "$TICKET_DIR/context-result.json" 2>/dev/null)
    if echo "$CONTEXT_RESULT" | grep -qiE "already (done|complet|merged|implement|removed|deleted|cleaned)|PR.*(exist|created|raised|already)|appears.*already|no.*changes.*necessary|all.*criteria.*passed"; then
      log "SMART-DETECT $TICKET_ID: Work already done. Moving to $WF_DONE_STATUS."
      touch "$TICKET_DIR/.done"
      if [ -n "$WF_TOOLS_SMART" ]; then
        cd "$WF_PROJECT_DIR"
        $WF_CLAUDE_BIN -p "Using Atlassian MCP: 1) Get transitions for $TICKET_ID 2) Find transition to $WF_DONE_STATUS 3) Transition the issue 4) Add comment: *[Auto-Workflow]* Implementation already completed (PR exists). Auto-moved to $WF_DONE_STATUS. Return ONLY: done" \
          --allowedTools "$WF_TOOLS_SMART" \
          --output-format json >> "$WF_LOG_DIR/smart-detect.log" 2>&1
      fi
      notify "$TICKET_ID" "Work already done. Moved to $WF_DONE_STATUS automatically."
      log "SUCCESS $TICKET_ID: Auto-detected as done, moved to $WF_DONE_STATUS"
    else
      log "ERROR $TICKET_ID: Context gathering failed -- no prompt.md created"
      echo $((RETRY_COUNT + 1)) > "$TICKET_DIR/.retry-count"
      rm -f "$TICKET_DIR/.started"
    fi
    continue
  fi

  # Count gathered assets
  IMG_COUNT=$(find "$TICKET_DIR/images" -type f 2>/dev/null | wc -l || echo 0)
  VID_COUNT=$(find "$TICKET_DIR/videos" -type f 2>/dev/null | wc -l || echo 0)
  FRAME_COUNT=$(find "$TICKET_DIR/frames" -type f 2>/dev/null | wc -l || echo 0)

  notify "$TICKET_ID" "Starting implementation: $SUMMARY (images: $IMG_COUNT, videos: $VID_COUNT, frames: $FRAME_COUNT)"

  # ── Phase 3: Implement ──
  log "Phase 3: Implementing $TICKET_ID..."

  COMBINED_PROMPT="$TICKET_DIR/combined-prompt.md"
  cat > "$COMBINED_PROMPT" << COMBINEDEOF
# Auto-Workflow Implementation Instructions

You are an automated implementation worker. Follow these rules strictly.

## Process Rules (from /do-implementation skill)

$SKILL_PROMPT

## Additional Auto-Workflow Rules

- Read $WF_CONVENTIONS_FILE in the project root for architecture and conventions
- Don't add any comments in real code except TODO comments
- If the Implementation Plan section references a .docs/ implementation plan file, READ that file FIRST and follow it step by step
- If Design References lists image paths, READ those images for visual context before implementing UI
- If Design References lists video frame paths, READ key frames to understand the flow
- If Design References lists Figma specs, follow the exact colors, spacing, and component structure
$([ -n "$WF_BUILD_TEST" ] && echo "- Run the test command specified in the ticket context BEFORE creating the AC file")
$([ -n "$WF_BUILD_LINT" ] && echo "- Run the lint command to verify code style")
- Create the Acceptance Criteria (AC) file at the path specified in the ticket context
- AC file must be max 5000 characters
- After all code changes + AC file are ready:
  1. git add specific changed files only (never git add -A)
  2. git commit with the message from Git Instructions (NO AI attribution)
  3. git push -u origin {branch_name}
$(if [ "$WF_GIT_PROVIDER" = "github" ]; then
echo "- Create PR via \`gh pr create --base {target_branch} --title '[$TICKET_ID] {summary}' --body '{summary + jira link + test plan}'\`"
else
echo "- Create PR via Bitbucket MCP create_pr to the target branch specified in Git Instructions
  - PR title: [$TICKET_ID] {summary}
  - PR body: Summary of changes + Jira link + test plan"
fi)
- Transition Jira $TICKET_ID to '$WF_DONE_STATUS' via Atlassian MCP
- Add Jira comment with PR link and change summary

## Ticket Context

$(cat "$TICKET_DIR/prompt.md")
COMBINEDEOF

  log "Combined prompt: $(wc -c < "$COMBINED_PROMPT") bytes"

  cd "$WF_PROJECT_DIR"
  $WF_CLAUDE_BIN -p "$(cat "$COMBINED_PROMPT")" \
    --allowedTools "$WF_TOOLS_PHASE3" \
    --output-format json \
    > "$TICKET_DIR/result.json" 2>> "$WF_LOG_FILE"

  IMPL_EXIT=$?

  if [ $IMPL_EXIT -eq 0 ]; then
    touch "$TICKET_DIR/.done"
    notify "$TICKET_ID" "Implementation COMPLETE. PR created. Check for review."
    log "SUCCESS $TICKET_ID: Implementation complete"
  else
    echo $((RETRY_COUNT + 1)) > "$TICKET_DIR/.retry-count"
    rm -f "$TICKET_DIR/.started"
    notify "$TICKET_ID" "Implementation FAILED (attempt $((RETRY_COUNT + 1))/$WF_MAX_RETRIES). Will retry on next poll."
    log "FAILURE $TICKET_ID: exit code $IMPL_EXIT"
  fi

done

log "=== ORCHESTRATOR END ==="
