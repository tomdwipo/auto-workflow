#!/bin/bash
set -euo pipefail

# ============================================================================
# Auto-Workflow — One-Command Installer
# ============================================================================
# Two modes:
#   --local    Install on THIS Mac (launchd scheduler, no SSH).
#   (default)  Install on a remote VPS via SSH (cron scheduler).
#
# Usage:
#   ./install.sh setup-template.yaml              # VPS mode
#   ./install.sh setup-template.yaml --local      # Local Mac mode
#   ./install.sh my-config.yaml --verify          # Verify VPS only
#   ./install.sh my-config.yaml --local --verify  # Verify local only
#   ./install.sh --help
# ============================================================================

BOLD='\033[1m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
CYAN='\033[0;36m'
NC='\033[0m'

info()  { echo -e "${BOLD}[INFO]${NC} $1"; }
ok()    { echo -e "${GREEN}[ OK ]${NC} $1"; }
warn()  { echo -e "${YELLOW}[WARN]${NC} $1"; }
fail()  { echo -e "${RED}[FAIL]${NC} $1"; }
step()  { echo -e "\n${CYAN}━━━ Step $1: $2 ━━━${NC}"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ── Help ──
show_help() {
  cat << 'EOF'
Auto-Workflow Installer

Usage:
  ./install.sh <config.yaml>              VPS setup via SSH (default)
  ./install.sh <config.yaml> --local      Local Mac setup (launchd)
  ./install.sh <config.yaml> --verify     Verify only (VPS)
  ./install.sh <config.yaml> --local --verify   Verify only (local)
  ./install.sh --help                     Show this help

The config file is your filled-in copy of setup-template.yaml.
Tokens can be overridden with environment variables:
  JIRA_API_TOKEN, GIT_APP_PASSWORD, FIGMA_TOKEN, VPS_PASSWORD

Requirements (local Mac mode):
  - macOS + Homebrew (brew)
  - yq, ffmpeg, node, python3, uv (auto-installed via brew/npm)
  - Claude Code (auto-installed via npm)

Requirements (VPS mode, run from your Mac):
  - yq (auto-installed via Homebrew if missing)
  - ssh + scp
  - An SSH key at ~/.ssh/id_ed25519 (or password via VPS_PASSWORD)

What it does:
  VPS mode:
    1. Reads your YAML config
    2. Tests SSH connection to VPS
    3. Installs dependencies on VPS
    4. Clones your repo on VPS
    5. Generates workflow-config.yaml → deploys to VPS
    6. Generates .mcp.json → deploys to VPS project dir
    7. Deploys workflow scripts
    8. Sets up safety hooks
    9. Sets up cron scheduler
    10. Runs verification

  Local Mac mode:
    1. Reads your YAML config
    2. Checks macOS dependencies (brew-installed if missing)
    3. Installs MCP servers into ~/mcp-servers/
    4. Clones your repo (if project.local_dir not already populated)
    5. Generates ~/.claude/workflow-config.yaml
    6. Generates .mcp.json in project dir (chmod 600)
    7. Deploys workflow scripts to ~/.claude/scripts/
    8. Sets up safety hooks in project dir
    9. Sets up launchd agent (~/Library/LaunchAgents)
    10. Runs verification
EOF
  exit 0
}

# ── Parse Args ──
CONFIG_FILE=""
VERIFY_ONLY=false
LOCAL_MODE=false

for arg in "$@"; do
  case "$arg" in
    --help|-h) show_help ;;
    --verify)  VERIFY_ONLY=true ;;
    --local)   LOCAL_MODE=true ;;
    *)
      if [ -z "$CONFIG_FILE" ] && [ -f "$arg" ]; then
        CONFIG_FILE="$arg"
      fi
      ;;
  esac
done

if [ -z "$CONFIG_FILE" ]; then
  fail "Usage: ./install.sh <config.yaml> [--local] [--verify]"
  echo "  Copy setup-template.yaml, fill it in, then run this."
  exit 1
fi

# ── Ensure yq is installed locally ──
if ! command -v yq &>/dev/null; then
  info "Installing yq (YAML parser)..."
  if command -v brew &>/dev/null; then
    brew install yq
  else
    fail "yq not found and Homebrew not available. Install yq: https://github.com/mikefarah/yq"
    exit 1
  fi
fi

# ── Read Config ──
y() { yq "$1" "$CONFIG_FILE" | sed 's/^null$//' | sed 's/^""$//'; }

VPS_HOST=$(y '.vps.host')
VPS_PORT=$(y '.vps.port // 22')
VPS_USER=$(y '.vps.user')

PROJECT_NAME=$(y '.project.name')
PROJECT_REPO=$(y '.project.repo_url')
PROJECT_TYPE=$(y '.project.type')
PROJECT_BASE=$(y '.project.base_branch // "main"')
PROJECT_LOCAL_DIR=$(y '.project.local_dir')

BUILD_TEST=$(y '.build.test_command')
BUILD_LINT=$(y '.build.lint_command')
BUILD_BUILD=$(y '.build.build_command')

JIRA_SITE=$(y '.jira.site_url' | sed 's|https://||')
JIRA_EMAIL=$(y '.jira.email')
JIRA_TOKEN="${JIRA_API_TOKEN:-$(y '.jira.api_token')}"
JIRA_PROJECT=$(y '.jira.project_key')
JIRA_BOARD=$(y '.jira.board_id')
JIRA_ACCOUNT=$(y '.jira.account_id')
JIRA_CLOUD=$(y '.jira.cloud_id')

GIT_PROVIDER=$(y '.git.provider')
GIT_PASSWORD="${GIT_APP_PASSWORD:-$(y '.git.app_password')}"
GIT_AUTHOR=$(y '.git.author_name')
GIT_EMAIL=$(y '.git.author_email')

FIGMA_TOKEN="${FIGMA_TOKEN:-$(y '.figma.access_token')}"

CRON_SCHEDULE=$(y '.schedule.cron // "*/10 * * * *"')
MAX_RETRIES=$(y '.schedule.max_retries // 3')

# Validate required fields
MISSING=""
if ! $LOCAL_MODE; then
  [ -z "$VPS_HOST" ] && MISSING="$MISSING vps.host"
  [ -z "$VPS_USER" ] && MISSING="$MISSING vps.user"
fi
[ -z "$PROJECT_NAME" ] && MISSING="$MISSING project.name"
if ! $LOCAL_MODE; then
  [ -z "$PROJECT_REPO" ] && MISSING="$MISSING project.repo_url"
elif [ -z "$PROJECT_REPO" ] && [ -z "$PROJECT_LOCAL_DIR" ]; then
  MISSING="$MISSING project.repo_url(or project.local_dir)"
fi
[ -z "$JIRA_EMAIL" ] && MISSING="$MISSING jira.email"
[ -z "$JIRA_TOKEN" ] && MISSING="$MISSING jira.api_token"
[ -z "$JIRA_PROJECT" ] && MISSING="$MISSING jira.project_key"
[ -z "$GIT_AUTHOR" ] && MISSING="$MISSING git.author_name"
[ -z "$GIT_EMAIL" ] && MISSING="$MISSING git.author_email"

if [ -n "$MISSING" ]; then
  fail "Missing required fields:$MISSING"
  echo "  Edit $CONFIG_FILE and fill in all required values."
  exit 1
fi

# ── Project dir (differs between local and VPS) ──
if $LOCAL_MODE; then
  if [ -n "$PROJECT_LOCAL_DIR" ]; then
    PROJECT_DIR="$(eval echo "$PROJECT_LOCAL_DIR")"
  else
    PROJECT_DIR="$HOME/projects/$PROJECT_NAME"
  fi
else
  PROJECT_DIR="\$HOME/projects/$PROJECT_NAME"
fi

# ============================================================================
# VPS MODE
# ============================================================================
if ! $LOCAL_MODE; then

  # ── SSH Helper ──
  SSH_OPTS="-o StrictHostKeyChecking=no -o ConnectTimeout=10 -p $VPS_PORT"

  if [ -n "${VPS_PASSWORD:-}" ]; then
    if ! command -v sshpass &>/dev/null; then
      warn "sshpass not installed. Install: brew install hudochenkov/sshpass/sshpass"
      warn "Or use SSH key auth instead (recommended)."
      exit 1
    fi
    SSH_CMD="sshpass -p '$VPS_PASSWORD' ssh $SSH_OPTS $VPS_USER@$VPS_HOST"
    SCP_CMD="sshpass -p '$VPS_PASSWORD' scp -P $VPS_PORT -o StrictHostKeyChecking=no"
  else
    SSH_CMD="ssh $SSH_OPTS $VPS_USER@$VPS_HOST"
    SCP_CMD="scp -P $VPS_PORT -o StrictHostKeyChecking=no"
  fi

  run_ssh() { eval "$SSH_CMD" "'$1'"; }
  run_ssh_raw() { eval "$SSH_CMD" "$1"; }

  echo ""
  echo "=========================================="
  echo "  Auto-Workflow Installer — VPS mode"
  echo "=========================================="
  echo ""
  echo "  VPS:     $VPS_USER@$VPS_HOST:$VPS_PORT"
  echo "  Project: $PROJECT_NAME ($PROJECT_TYPE)"
  echo "  Repo:    $PROJECT_REPO"
  echo "  Jira:    $JIRA_PROJECT @ $JIRA_SITE"
  echo ""

  # ── Step 1: Test SSH ──
  step 1 "Testing SSH connection"

  if run_ssh "echo ok" &>/dev/null; then
    ok "SSH connection to $VPS_HOST"
    VPS_OS=$(run_ssh "cat /etc/os-release 2>/dev/null | grep '^ID=' | cut -d= -f2 || echo unknown")
    info "VPS OS: $VPS_OS"
  else
    fail "Cannot connect to $VPS_HOST"
    echo "  Check: ssh -p $VPS_PORT $VPS_USER@$VPS_HOST"
    exit 1
  fi

  if $VERIFY_ONLY; then
    step "V" "Verification only"
    run_ssh "
      echo '=== Verification ==='
      check() { command -v \$1 &>/dev/null && echo \"[OK] \$1\" || echo \"[FAIL] \$1\"; }
      check git; check jq; check curl; check ffmpeg; check python3; check node; check yq; check claude
      test -f \$HOME/.local/bin/uv && echo '[OK] uv' || echo '[FAIL] uv'
      test -f \$HOME/.local/bin/mcp-atlassian && echo '[OK] mcp-atlassian' || echo '[FAIL] mcp-atlassian'
      test -f \$HOME/mcp-servers/mcp/bitbucket-mcp/dist/index.js && echo '[OK] bitbucket-mcp' || echo '[FAIL] bitbucket-mcp'
      test -d \$HOME/mcp-servers/jira-attachment && echo '[OK] jira-attachment' || echo '[FAIL] jira-attachment'
      test -d \$HOME/mcp-servers/video-to-image && echo '[OK] video-to-image' || echo '[FAIL] video-to-image'
      test -f \$HOME/.claude/scripts/auto-workflow.sh && echo '[OK] auto-workflow.sh' || echo '[FAIL] auto-workflow.sh'
      test -f \$HOME/.claude/workflow-config.yaml && echo '[OK] workflow-config.yaml' || echo '[FAIL] workflow-config.yaml'
      test -f \$HOME/w && echo '[OK] ~/w helper' || echo '[FAIL] ~/w helper'
      crontab -l 2>/dev/null | grep -q auto-workflow && echo '[OK] cron entry' || echo '[FAIL] cron entry'
      test -d $PROJECT_DIR && echo '[OK] project dir' || echo '[FAIL] project dir'
    "
    exit 0
  fi

  # ── Step 2: Install Dependencies ──
  step 2 "Installing dependencies on VPS"

  run_ssh "
    set -e
    export DEBIAN_FRONTEND=noninteractive

    # System deps
    if command -v apt &>/dev/null; then
      sudo apt update -y
      sudo apt install -y git curl wget unzip zip jq htop build-essential \
        ca-certificates gnupg python3 python3-pip python3-venv ffmpeg
    elif command -v dnf &>/dev/null; then
      sudo dnf install -y git curl wget unzip zip jq htop gcc gcc-c++ make \
        ca-certificates python3 python3-pip ffmpeg
    fi

    # Node.js 20
    if ! command -v node &>/dev/null; then
      curl -fsSL https://deb.nodesource.com/setup_20.x | sudo -E bash -
      sudo apt install -y nodejs 2>/dev/null || sudo dnf install -y nodejs 2>/dev/null
    fi

    # yq
    if ! command -v yq &>/dev/null; then
      ARCH=\$(uname -m)
      case \"\$ARCH\" in
        x86_64)  YQ_ARCH=amd64 ;;
        aarch64) YQ_ARCH=arm64 ;;
        *)       YQ_ARCH=amd64 ;;
      esac
      sudo wget -qO /usr/local/bin/yq https://github.com/mikefarah/yq/releases/latest/download/yq_linux_\${YQ_ARCH}
      sudo chmod +x /usr/local/bin/yq
    fi

    # uv (Python package manager)
    if ! command -v uv &>/dev/null && [ ! -f \$HOME/.local/bin/uv ]; then
      curl -LsSf https://astral.sh/uv/install.sh | sh
    fi
    export PATH=\$HOME/.local/bin:\$PATH

    # Claude Code
    if ! command -v claude &>/dev/null; then
      sudo npm install -g @anthropic-ai/claude-code
    fi

    echo 'DEPS_DONE'
  "
  ok "Dependencies installed"

  # ── Step 2.5: Project-Specific SDKs ──
  if [ "$PROJECT_TYPE" = "android" ]; then
    step "2.5" "Installing Android SDK"
    run_ssh "
      set -e
      export DEBIAN_FRONTEND=noninteractive

      # Java 17
      if ! command -v javac &>/dev/null; then
        sudo apt install -y openjdk-17-jdk 2>/dev/null || sudo dnf install -y java-17-openjdk-devel 2>/dev/null
      fi

      # Android SDK
      if [ ! -d \$HOME/android-sdk/cmdline-tools/latest ]; then
        mkdir -p \$HOME/android-sdk/cmdline-tools
        cd /tmp
        wget -q https://dl.google.com/android/repository/commandlinetools-linux-11076708_latest.zip -O cmdline-tools.zip
        unzip -q -o cmdline-tools.zip
        rm -rf \$HOME/android-sdk/cmdline-tools/latest
        mv cmdline-tools \$HOME/android-sdk/cmdline-tools/latest
        rm -f cmdline-tools.zip
        export JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64
        yes | \$HOME/android-sdk/cmdline-tools/latest/bin/sdkmanager --licenses > /dev/null 2>&1
        \$HOME/android-sdk/cmdline-tools/latest/bin/sdkmanager 'platform-tools' 'platforms;android-34' 'build-tools;34.0.0'
      fi
      echo 'ANDROID_DONE'
    "
    ok "Android SDK installed"
  fi

  # ── Step 3: Install MCP Servers ──
  step 3 "Installing MCP servers"

  run_ssh "
    set -e
    export PATH=\$HOME/.local/bin:\$PATH

    # Atlassian MCP
    uv tool install mcp-atlassian 2>/dev/null || true

    MCP_DIR=\$HOME/mcp-servers
    mkdir -p \$MCP_DIR

    # Bitbucket + Figma MCP
    if [ ! -d \$MCP_DIR/mcp ]; then
      cd \$MCP_DIR
      git clone https://github.com/tomdwipo/mcp.git
      cd mcp/bitbucket-mcp && npm install && cd ..
      cd figma-mcp && npm install && cd ..
    fi

    # Jira Attachment MCP
    if [ ! -d \$MCP_DIR/jira-attachment ]; then
      cd \$MCP_DIR
      git clone https://github.com/tomdwipo/jira-attachment.git
      cd jira-attachment && uv sync && cd ..
    fi

    # Video-to-Image MCP
    if [ ! -d \$MCP_DIR/video-to-image ]; then
      cd \$MCP_DIR
      git clone https://github.com/tomdwipo/video-to-image.git
      cd video-to-image && uv sync && cd ..
    fi

    echo 'MCP_DONE'
  "
  ok "MCP servers installed"

  # ── Step 4: Clone Project Repo ──
  step 4 "Cloning project repo"

  run_ssh "
    if [ -d $PROJECT_DIR ]; then
      echo 'ALREADY_CLONED'
    else
      mkdir -p \$HOME/projects
      cd \$HOME/projects
      git clone $PROJECT_REPO $PROJECT_NAME
      echo 'CLONED'
    fi
  "
  ok "Project repo ready at $PROJECT_DIR"

  # ── Step 5: Generate & Deploy workflow-config.yaml ──
  step 5 "Deploying workflow config"

  # Read environment vars from YAML
  ENV_BLOCK=""
  ENV_KEYS=$(yq '.environment | keys | .[]' "$CONFIG_FILE" 2>/dev/null || true)
  for key in $ENV_KEYS; do
    val=$(yq ".environment.\"$key\"" "$CONFIG_FILE")
    ENV_BLOCK="$ENV_BLOCK  $key: \"$val\"\n"
  done

  # Read extra_path from YAML
  PATH_BLOCK=""
  PATH_ITEMS=$(yq '.extra_path[]' "$CONFIG_FILE" 2>/dev/null || true)
  for item in $PATH_ITEMS; do
    PATH_BLOCK="$PATH_BLOCK  - \"$item\"\n"
  done

  # Determine MCP tool prefix based on provider
  if [ "$GIT_PROVIDER" = "github" ]; then
    GIT_CREATE_PR="mcp__github__create_pull_request"
    GIT_PUSH="git push origin HEAD"
  else
    GIT_CREATE_PR="mcp__bitbucket__create_pr"
    GIT_PUSH="git push origin HEAD"
  fi

  # Build the config file
  CONFIG_CONTENT="# Auto-generated by install.sh from $(basename "$CONFIG_FILE")
# $(date '+%Y-%m-%d %H:%M:%S')

project:
  name: \"$PROJECT_NAME\"
  dir: \"$PROJECT_DIR\"
  type: \"$PROJECT_TYPE\"
  base_branch: \"$PROJECT_BASE\"

issue_tracker:
  provider: \"jira\"
  site: \"$JIRA_SITE\"
  project_key: \"$JIRA_PROJECT\"
  board_id: \"$JIRA_BOARD\"
  assignee: \"$JIRA_EMAIL\"
  account_id: \"$JIRA_ACCOUNT\"
  cloud_id: \"$JIRA_CLOUD\"
  statuses:
    in_progress: \"In Progress\"
    code_review: \"Code Review\"
    selected: \"Selected for Development\"

git:
  provider: \"$GIT_PROVIDER\"
  author_name: \"$GIT_AUTHOR\"
  author_email: \"$GIT_EMAIL\"
  create_pr_tool: \"$GIT_CREATE_PR\"

build:
  test_command: \"$BUILD_TEST\"
  lint_command: \"${BUILD_LINT:-}\"
  build_command: \"${BUILD_BUILD:-}\"

context:
  read_readme: true
  search_patterns: true
  download_images: true
  download_videos: true
  extract_frames: true
  frames_interval: 1

environment:
$(echo -e "$ENV_BLOCK")
extra_path:
$(echo -e "$PATH_BLOCK")
schedule:
  cron: \"$CRON_SCHEDULE\"
  max_retries: $MAX_RETRIES

allowed_tools:
  - \"Bash\"
  - \"Read\"
  - \"Write\"
  - \"Edit\"
  - \"Glob\"
  - \"Grep\"
  - \"mcp__atlassian__*\"
  - \"mcp__${GIT_PROVIDER}__*\"
  - \"mcp__figma__*\"
  - \"mcp__jira-attachment__*\"
  - \"mcp__video-to-image__*\"
"

  # Upload config
  echo "$CONFIG_CONTENT" | eval "$SSH_CMD" "cat > /tmp/_workflow-config.yaml"
  run_ssh "mkdir -p \$HOME/.claude && mv /tmp/_workflow-config.yaml \$HOME/.claude/workflow-config.yaml"
  ok "workflow-config.yaml deployed"

  # ── Step 6: Generate & Deploy .mcp.json ──
  step 6 "Deploying MCP config"

  VPS_HOME=$(run_ssh "echo \$HOME")

  # Read template, replace placeholders
  MCP_CONTENT=$(cat "$SCRIPT_DIR/workflow/templates/mcp.json.template" \
    | sed "s|__HOME__|$VPS_HOME|g" \
    | sed "s|__JIRA_SITE__|$JIRA_SITE|g" \
    | sed "s|__JIRA_EMAIL__|$JIRA_EMAIL|g" \
    | sed "s|__JIRA_API_TOKEN__|$JIRA_TOKEN|g" \
    | sed "s|__JIRA_CLOUD_ID__|$JIRA_CLOUD|g" \
    | sed "s|__GIT_APP_PASSWORD__|$GIT_PASSWORD|g" \
    | sed "s|__GIT_EMAIL__|$GIT_EMAIL|g" \
    | sed "s|__FIGMA_TOKEN__|${FIGMA_TOKEN:-}|g")

  echo "$MCP_CONTENT" | eval "$SSH_CMD" "cat > /tmp/_mcp.json"
  run_ssh "mv /tmp/_mcp.json $PROJECT_DIR/.mcp.json"
  ok ".mcp.json deployed to $PROJECT_DIR"

  # ── Step 7: Deploy Workflow Scripts ──
  step 7 "Deploying workflow scripts"

  run_ssh "mkdir -p \$HOME/.claude/scripts"

  for script in auto-workflow.sh parse-config.sh block-dangerous-commands.sh log-workflow-event.sh; do
    eval "$SCP_CMD" "$SCRIPT_DIR/workflow/scripts/$script" "$VPS_USER@$VPS_HOST:\$HOME/.claude/scripts/$script" 2>/dev/null || \
    cat "$SCRIPT_DIR/workflow/scripts/$script" | eval "$SSH_CMD" "cat > \$HOME/.claude/scripts/$script"
  done

  # Deploy ~/w and ~/check-workflow.sh
  cat "$SCRIPT_DIR/workflow/scripts/w" | eval "$SSH_CMD" "cat > \$HOME/w && chmod +x \$HOME/w"
  cat "$SCRIPT_DIR/workflow/scripts/check-workflow.sh" | eval "$SSH_CMD" "cat > \$HOME/check-workflow.sh && chmod +x \$HOME/check-workflow.sh"

  run_ssh "chmod +x \$HOME/.claude/scripts/*.sh"
  ok "Workflow scripts deployed"

  # ── Step 8: Set Up Safety Hooks ──
  step 8 "Setting up safety hooks"

  HOOKS_CONTENT=$(cat "$SCRIPT_DIR/workflow/templates/hooks.json.template")
  echo "$HOOKS_CONTENT" | eval "$SSH_CMD" "mkdir -p $PROJECT_DIR/.claude && cat > $PROJECT_DIR/.claude/settings.json"
  ok "Safety hooks deployed to $PROJECT_DIR/.claude/settings.json"

  # ── Step 9: Set Up Cron ──
  step 9 "Setting up cron scheduler"

  # Build PATH for cron
  CRON_PATH="/usr/local/bin:/usr/bin:/bin:\$HOME/.local/bin"
  CRON_ENV="PATH=$CRON_PATH"

  if [ "$PROJECT_TYPE" = "android" ]; then
    CRON_ENV="JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64 ANDROID_HOME=\$HOME/android-sdk ANDROID_SDK_ROOT=\$HOME/android-sdk $CRON_ENV:\$HOME/android-sdk/cmdline-tools/latest/bin:\$HOME/android-sdk/platform-tools:/usr/lib/jvm/java-17-openjdk-amd64/bin"
  fi

  run_ssh "
    CRON_CMD='$CRON_SCHEDULE $CRON_ENV /bin/bash \$HOME/.claude/scripts/auto-workflow.sh >> /tmp/auto-workflow/cron.log 2>&1'
    (crontab -l 2>/dev/null | grep -v auto-workflow; echo \"\$CRON_CMD\") | crontab -
    mkdir -p /tmp/auto-workflow
  "
  ok "Cron installed: $CRON_SCHEDULE"

  # ── Step 10: Verification ──
  step 10 "Running verification"

  echo ""
  run_ssh "
    PASS=0; TOTAL=0
    check() {
      TOTAL=\$((TOTAL + 1))
      if eval \"\$2\" &>/dev/null; then
        echo \"  [OK] \$1\"
        PASS=\$((PASS + 1))
      else
        echo \"  [FAIL] \$1\"
      fi
    }
    check 'git'                 'command -v git'
    check 'jq'                  'command -v jq'
    check 'curl'                'command -v curl'
    check 'ffmpeg'              'command -v ffmpeg'
    check 'python3'             'command -v python3'
    check 'node'                'command -v node'
    check 'yq'                  'command -v yq'
    check 'uv'                  'command -v uv || test -f \$HOME/.local/bin/uv'
    check 'claude'              'command -v claude'
    check 'mcp-atlassian'       'command -v mcp-atlassian || test -f \$HOME/.local/bin/mcp-atlassian'
    check 'bitbucket-mcp'       'test -f \$HOME/mcp-servers/mcp/bitbucket-mcp/dist/index.js'
    check 'figma-mcp'           'test -f \$HOME/mcp-servers/mcp/figma-mcp/dist/index.js'
    check 'jira-attachment'     'test -d \$HOME/mcp-servers/jira-attachment'
    check 'video-to-image'      'test -d \$HOME/mcp-servers/video-to-image'
    check 'auto-workflow.sh'    'test -f \$HOME/.claude/scripts/auto-workflow.sh'
    check 'parse-config.sh'     'test -f \$HOME/.claude/scripts/parse-config.sh'
    check '~/w helper'          'test -f \$HOME/w'
    check 'workflow-config'     'test -f \$HOME/.claude/workflow-config.yaml'
    check 'project dir'         'test -d $PROJECT_DIR'
    check '.mcp.json'           'test -f $PROJECT_DIR/.mcp.json'
    check 'safety hooks'        'test -f $PROJECT_DIR/.claude/settings.json'
    check 'cron entry'          'crontab -l 2>/dev/null | grep -q auto-workflow'
    echo ''
    if [ \$PASS -eq \$TOTAL ]; then
      echo \"  All \$TOTAL checks passed!\"
    else
      echo \"  \$PASS/\$TOTAL checks passed.\"
    fi
  "

  echo ""
  echo "=========================================="
  echo "  Setup Complete!"
  echo "=========================================="
  echo ""
  echo "  Next steps:"
  echo "    1. Authenticate Claude Code on VPS:"
  echo "       ssh -p $VPS_PORT $VPS_USER@$VPS_HOST"
  echo "       claude    # Follow prompts, then Ctrl+C"
  echo ""
  echo "    2. Enable the workflow:"
  echo "       ssh -p $VPS_PORT $VPS_USER@$VPS_HOST 'bash ~/w on'"
  echo ""
  echo "    3. Test it:"
  echo "       ssh -p $VPS_PORT $VPS_USER@$VPS_HOST 'bash ~/w run'"
  echo "       ssh -p $VPS_PORT $VPS_USER@$VPS_HOST 'bash ~/w log 20'"
  echo ""
  echo "  iOS App (optional):"
  echo "    Open app/VPSController/VPSController.xcodeproj in Xcode"
  echo "    Enter VPS host/user in Settings, it auto-detects everything else"
  echo ""
  exit 0
fi

# ============================================================================
# LOCAL MAC MODE
# ============================================================================

PLIST_LABEL="com.tomdwipo.auto-workflow"
PLIST_PATH="$HOME/Library/LaunchAgents/$PLIST_LABEL.plist"
LOG_DIR="/tmp/auto-workflow"
LOG_FILE="$LOG_DIR/cron.log"

echo ""
echo "=========================================="
echo "  Auto-Workflow Installer — Local Mac mode"
echo "=========================================="
echo ""
echo "  Host:    $(hostname) ($(sw_vers -productName 2>/dev/null || echo macOS) $(sw_vers -productVersion 2>/dev/null || echo ''))"
echo "  Project: $PROJECT_NAME ($PROJECT_TYPE)"
echo "  Dir:     $PROJECT_DIR"
echo "  Jira:    $JIRA_PROJECT @ $JIRA_SITE"
echo ""

# ── Step 1: OS sanity ──
step 1 "Checking macOS"
if [ "$(uname -s)" != "Darwin" ]; then
  fail "--local mode requires macOS. Detected: $(uname -s). Use VPS mode instead."
  exit 1
fi
if ! command -v brew &>/dev/null; then
  fail "Homebrew required. Install: https://brew.sh"
  exit 1
fi
ok "macOS + Homebrew present"

# ── Local verify-only short-circuit ──
if $VERIFY_ONLY; then
  step "V" "Verification only (local)"
  PASS=0; TOTAL=0
  check_local() {
    TOTAL=$((TOTAL + 1))
    if eval "$2" &>/dev/null; then
      echo "  [OK] $1"; PASS=$((PASS + 1))
    else
      echo "  [FAIL] $1"
    fi
  }
  check_local 'git'                 'command -v git'
  check_local 'jq'                  'command -v jq'
  check_local 'curl'                'command -v curl'
  check_local 'ffmpeg'              'command -v ffmpeg'
  check_local 'python3'             'command -v python3'
  check_local 'node'                'command -v node'
  check_local 'yq'                  'command -v yq'
  check_local 'uv'                  'command -v uv || test -f $HOME/.local/bin/uv'
  check_local 'claude'              'command -v claude'
  check_local 'mcp-atlassian'       'command -v mcp-atlassian || test -f $HOME/.local/bin/mcp-atlassian'
  check_local 'bitbucket-mcp'       'test -f $HOME/mcp-servers/mcp/bitbucket-mcp/dist/index.js'
  check_local 'figma-mcp'           'test -f $HOME/mcp-servers/mcp/figma-mcp/dist/index.js'
  check_local 'jira-attachment'     'test -d $HOME/mcp-servers/jira-attachment'
  check_local 'video-to-image'      'test -d $HOME/mcp-servers/video-to-image'
  check_local 'auto-workflow.sh'    'test -f $HOME/.claude/scripts/auto-workflow.sh'
  check_local 'parse-config.sh'     'test -f $HOME/.claude/scripts/parse-config.sh'
  check_local '~/w helper'          'test -f $HOME/w'
  check_local 'workflow-config'     'test -f $HOME/.claude/workflow-config.yaml'
  check_local 'project dir'         "test -d $PROJECT_DIR"
  check_local '.mcp.json'           "test -f $PROJECT_DIR/.mcp.json"
  check_local 'safety hooks'        "test -f $PROJECT_DIR/.claude/settings.json"
  check_local 'launchd plist'       "test -f $PLIST_PATH"
  check_local 'launchd loaded'      "launchctl list 2>/dev/null | grep -q '$PLIST_LABEL'"
  echo ""
  if [ $PASS -eq $TOTAL ]; then
    echo "  All $TOTAL checks passed!"
  else
    echo "  $PASS/$TOTAL checks passed."
  fi
  exit 0
fi

# ── Step 2: Install dependencies via Homebrew ──
step 2 "Installing dependencies via Homebrew"

for pkg in jq ffmpeg python3 node uv; do
  if ! command -v "$pkg" &>/dev/null && ! [ -f "$HOME/.local/bin/$pkg" ]; then
    info "Installing $pkg"
    brew install "$pkg" || warn "brew install $pkg failed — continuing"
  fi
done

# Claude Code via npm (Homebrew formula can lag)
if ! command -v claude &>/dev/null; then
  info "Installing Claude Code (@anthropic-ai/claude-code)"
  npm install -g @anthropic-ai/claude-code || {
    warn "npm install failed — you may need: sudo npm install -g @anthropic-ai/claude-code"
  }
fi

ok "Dependencies ready"

# ── Step 3: Install MCP servers locally ──
step 3 "Installing MCP servers into ~/mcp-servers/"

MCP_DIR="$HOME/mcp-servers"
mkdir -p "$MCP_DIR"
export PATH="$HOME/.local/bin:$PATH"

# Atlassian MCP
uv tool install mcp-atlassian 2>/dev/null || true

# Bitbucket + Figma MCP
if [ ! -d "$MCP_DIR/mcp" ]; then
  (cd "$MCP_DIR" && git clone https://github.com/tomdwipo/mcp.git)
  (cd "$MCP_DIR/mcp/bitbucket-mcp" && npm install)
  (cd "$MCP_DIR/mcp/figma-mcp" && npm install)
fi

# Jira Attachment MCP
if [ ! -d "$MCP_DIR/jira-attachment" ]; then
  (cd "$MCP_DIR" && git clone https://github.com/tomdwipo/jira-attachment.git)
  (cd "$MCP_DIR/jira-attachment" && uv sync)
fi

# Video-to-Image MCP
if [ ! -d "$MCP_DIR/video-to-image" ]; then
  (cd "$MCP_DIR" && git clone https://github.com/tomdwipo/video-to-image.git)
  (cd "$MCP_DIR/video-to-image" && uv sync)
fi
ok "MCP servers installed"

# ── Step 4: Clone project repo (unless user pointed to an existing clone) ──
step 4 "Ensuring project repo is present"

if [ -d "$PROJECT_DIR/.git" ]; then
  ok "Using existing clone at $PROJECT_DIR"
elif [ -n "$PROJECT_REPO" ]; then
  mkdir -p "$(dirname "$PROJECT_DIR")"
  git clone "$PROJECT_REPO" "$PROJECT_DIR"
  ok "Cloned $PROJECT_REPO → $PROJECT_DIR"
else
  fail "project.local_dir ($PROJECT_DIR) is not a git repo and project.repo_url is empty."
  exit 1
fi

# ── Step 5: Generate ~/.claude/workflow-config.yaml ──
step 5 "Writing ~/.claude/workflow-config.yaml"

# Read environment vars from YAML
ENV_BLOCK=""
ENV_KEYS=$(yq '.environment | keys | .[]' "$CONFIG_FILE" 2>/dev/null || true)
for key in $ENV_KEYS; do
  val=$(yq ".environment.\"$key\"" "$CONFIG_FILE")
  ENV_BLOCK="$ENV_BLOCK  $key: \"$val\"\n"
done

# Read extra_path from YAML
PATH_BLOCK=""
PATH_ITEMS=$(yq '.extra_path[]' "$CONFIG_FILE" 2>/dev/null || true)
for item in $PATH_ITEMS; do
  PATH_BLOCK="$PATH_BLOCK  - \"$item\"\n"
done

if [ "$GIT_PROVIDER" = "github" ]; then
  GIT_CREATE_PR="mcp__github__create_pull_request"
else
  GIT_CREATE_PR="mcp__bitbucket__create_pr"
fi

mkdir -p "$HOME/.claude"
CONFIG_CONTENT="# Auto-generated by install.sh (--local) from $(basename "$CONFIG_FILE")
# $(date '+%Y-%m-%d %H:%M:%S')

project:
  name: \"$PROJECT_NAME\"
  dir: \"$PROJECT_DIR\"
  type: \"$PROJECT_TYPE\"
  base_branch: \"$PROJECT_BASE\"

issue_tracker:
  provider: \"jira\"
  site: \"$JIRA_SITE\"
  project_key: \"$JIRA_PROJECT\"
  board_id: \"$JIRA_BOARD\"
  assignee: \"$JIRA_EMAIL\"
  account_id: \"$JIRA_ACCOUNT\"
  cloud_id: \"$JIRA_CLOUD\"
  statuses:
    in_progress: \"In Progress\"
    code_review: \"Code Review\"
    selected: \"Selected for Development\"

git:
  provider: \"$GIT_PROVIDER\"
  author_name: \"$GIT_AUTHOR\"
  author_email: \"$GIT_EMAIL\"
  create_pr_tool: \"$GIT_CREATE_PR\"

build:
  test_command: \"$BUILD_TEST\"
  lint_command: \"${BUILD_LINT:-}\"
  build_command: \"${BUILD_BUILD:-}\"

context:
  read_readme: true
  search_patterns: true
  download_images: true
  download_videos: true
  extract_frames: true
  frames_interval: 1

environment:
$(echo -e "$ENV_BLOCK")
extra_path:
$(echo -e "$PATH_BLOCK")
schedule:
  cron: \"$CRON_SCHEDULE\"
  max_retries: $MAX_RETRIES

allowed_tools:
  - \"Bash\"
  - \"Read\"
  - \"Write\"
  - \"Edit\"
  - \"Glob\"
  - \"Grep\"
  - \"mcp__atlassian__*\"
  - \"mcp__${GIT_PROVIDER}__*\"
  - \"mcp__figma__*\"
  - \"mcp__jira-attachment__*\"
  - \"mcp__video-to-image__*\"
"
printf "%s" "$CONFIG_CONTENT" > "$HOME/.claude/workflow-config.yaml"
ok "$HOME/.claude/workflow-config.yaml"

# ── Step 6: Generate .mcp.json in project dir ──
step 6 "Writing .mcp.json to $PROJECT_DIR"

MCP_CONTENT=$(cat "$SCRIPT_DIR/workflow/templates/mcp.json.template" \
  | sed "s|__HOME__|$HOME|g" \
  | sed "s|__JIRA_SITE__|$JIRA_SITE|g" \
  | sed "s|__JIRA_EMAIL__|$JIRA_EMAIL|g" \
  | sed "s|__JIRA_API_TOKEN__|$JIRA_TOKEN|g" \
  | sed "s|__JIRA_CLOUD_ID__|$JIRA_CLOUD|g" \
  | sed "s|__GIT_APP_PASSWORD__|$GIT_PASSWORD|g" \
  | sed "s|__GIT_EMAIL__|$GIT_EMAIL|g" \
  | sed "s|__FIGMA_TOKEN__|${FIGMA_TOKEN:-}|g")
printf "%s\n" "$MCP_CONTENT" > "$PROJECT_DIR/.mcp.json"
chmod 600 "$PROJECT_DIR/.mcp.json"
ok ".mcp.json deployed (chmod 600)"

# ── Step 7: Deploy workflow scripts to ~/.claude/scripts/ ──
step 7 "Deploying scripts to ~/.claude/scripts/"

mkdir -p "$HOME/.claude/scripts"
for script in auto-workflow.sh parse-config.sh block-dangerous-commands.sh log-workflow-event.sh; do
  cp "$SCRIPT_DIR/workflow/scripts/$script" "$HOME/.claude/scripts/$script"
  chmod +x "$HOME/.claude/scripts/$script"
done
cp "$SCRIPT_DIR/workflow/scripts/w" "$HOME/w" && chmod +x "$HOME/w"
cp "$SCRIPT_DIR/workflow/scripts/check-workflow.sh" "$HOME/check-workflow.sh" && chmod +x "$HOME/check-workflow.sh"
ok "Scripts deployed"

# ── Step 8: Safety hooks ──
step 8 "Writing safety hooks into $PROJECT_DIR/.claude/settings.json"
mkdir -p "$PROJECT_DIR/.claude"
cp "$SCRIPT_DIR/workflow/templates/hooks.json.template" "$PROJECT_DIR/.claude/settings.json"
ok "Safety hooks in place"

# ── Step 9: launchd agent ──
step 9 "Installing launchd agent"

# Convert "*/N * * * *" → N*60 seconds. Anything else falls back to 600s.
INTERVAL_SEC=600
if [[ "$CRON_SCHEDULE" =~ ^\*/([0-9]+)" "\*" "\*" "\*" "\*$ ]]; then
  INTERVAL_SEC=$(( ${BASH_REMATCH[1]} * 60 ))
else
  warn "cron '$CRON_SCHEDULE' is not */N * * * * — falling back to every 600s (10 min). Edit $PLIST_PATH to customize."
fi

mkdir -p "$HOME/Library/LaunchAgents" "$LOG_DIR"

SCRIPT_CMD="bash \"$HOME/.claude/scripts/auto-workflow.sh\""
sed \
  -e "s|__SCRIPT__|$SCRIPT_CMD|g" \
  -e "s|__INTERVAL__|$INTERVAL_SEC|g" \
  -e "s|__LOG__|$LOG_FILE|g" \
  -e "s|__HOME__|$HOME|g" \
  "$SCRIPT_DIR/workflow/templates/auto-workflow.plist.template" > "$PLIST_PATH"

# Reload: unload if previously loaded, then load
launchctl unload "$PLIST_PATH" 2>/dev/null || true
launchctl load "$PLIST_PATH"
ok "launchd agent loaded (every ${INTERVAL_SEC}s) → $PLIST_PATH"

# ── Step 10: Verification ──
step 10 "Running verification"
echo ""
PASS=0; TOTAL=0
check_final() {
  TOTAL=$((TOTAL + 1))
  if eval "$2" &>/dev/null; then
    echo "  [OK] $1"; PASS=$((PASS + 1))
  else
    echo "  [FAIL] $1"
  fi
}
check_final 'git'                 'command -v git'
check_final 'jq'                  'command -v jq'
check_final 'curl'                'command -v curl'
check_final 'ffmpeg'              'command -v ffmpeg'
check_final 'python3'             'command -v python3'
check_final 'node'                'command -v node'
check_final 'yq'                  'command -v yq'
check_final 'uv'                  'command -v uv || test -f $HOME/.local/bin/uv'
check_final 'claude'              'command -v claude'
check_final 'mcp-atlassian'       'command -v mcp-atlassian || test -f $HOME/.local/bin/mcp-atlassian'
check_final 'bitbucket-mcp'       'test -f $HOME/mcp-servers/mcp/bitbucket-mcp/dist/index.js'
check_final 'figma-mcp'           'test -f $HOME/mcp-servers/mcp/figma-mcp/dist/index.js'
check_final 'jira-attachment'     'test -d $HOME/mcp-servers/jira-attachment'
check_final 'video-to-image'      'test -d $HOME/mcp-servers/video-to-image'
check_final 'auto-workflow.sh'    'test -f $HOME/.claude/scripts/auto-workflow.sh'
check_final 'parse-config.sh'     'test -f $HOME/.claude/scripts/parse-config.sh'
check_final '~/w helper'          'test -f $HOME/w'
check_final 'workflow-config'     'test -f $HOME/.claude/workflow-config.yaml'
check_final 'project dir'         "test -d $PROJECT_DIR"
check_final '.mcp.json'           "test -f $PROJECT_DIR/.mcp.json"
check_final 'safety hooks'        "test -f $PROJECT_DIR/.claude/settings.json"
check_final 'launchd plist'       "test -f $PLIST_PATH"
check_final 'launchd loaded'      "launchctl list 2>/dev/null | grep -q '$PLIST_LABEL'"
echo ""
if [ $PASS -eq $TOTAL ]; then
  echo "  All $TOTAL checks passed!"
else
  echo "  $PASS/$TOTAL checks passed."
fi

echo ""
echo "=========================================="
echo "  Local Setup Complete!"
echo "=========================================="
echo ""
echo "  Next steps:"
echo "    1. Authenticate Claude Code (one-time):"
echo "       claude    # Follow prompts, then Ctrl+C"
echo ""
echo "    2. Enable the workflow:"
echo "       bash ~/w on"
echo ""
echo "    3. Test it:"
echo "       bash ~/w run"
echo "       bash ~/w log 20"
echo ""
echo "  Scheduler controls:"
echo "    launchctl unload  $PLIST_PATH   # pause"
echo "    launchctl load    $PLIST_PATH   # resume"
echo "    launchctl list | grep $PLIST_LABEL"
echo ""
echo "  Re-run verification:"
echo "    ./install.sh $CONFIG_FILE --local --verify"
echo ""
