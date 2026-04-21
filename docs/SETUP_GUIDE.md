# Setup Guide

Two deployment modes — pick one.

| Mode | Command | Scheduler | Where creds live |
|---|---|---|---|
| **Local Mac** | `./install.sh my-setup.yaml --local` | launchd | Your Mac only |
| **Remote VPS** | `./install.sh my-setup.yaml` | cron | The VPS |

## Prerequisites

**Local Mac mode:**
- macOS with Homebrew installed (`brew` available)
- Jira Cloud account with API token
- Bitbucket or GitHub with app password / PAT
- Claude Code Pro or Team subscription

**Remote VPS mode:**
- A VPS (Ubuntu 22+ recommended) with SSH access
- A Mac (for running `install.sh` and optionally the iOS app)
- Jira Cloud account with API token
- Bitbucket or GitHub with app password / PAT
- Claude Code Pro or Team subscription

## Step 1: Get Your Credentials

### Jira API Token
1. Go to https://id.atlassian.com/manage-profile/security/api-tokens
2. Create a new API token
3. Note your Jira site URL (e.g., `mysite.atlassian.net`)

### Jira Cloud ID
```bash
curl https://YOUR_SITE.atlassian.net/_edge/tenant_info | jq .cloudId
```

### Jira Account ID
```bash
curl -u "your@email.com:YOUR_API_TOKEN" \
  "https://YOUR_SITE.atlassian.net/rest/api/3/myself" | jq .accountId
```

### Jira Board ID
Go to your Jira board — the URL contains `board/123`. That's your board ID.

### Bitbucket App Password
1. Bitbucket → Settings → App passwords
2. Create with: Repositories (read/write), Pull Requests (read/write)

### GitHub PAT
1. GitHub → Settings → Developer settings → Personal access tokens
2. Create with: repo scope

### Figma Token (Optional)
1. Figma → Settings → Personal access tokens
2. Create a new token

## Step 2: Fill Your Config

```bash
cp setup-template.yaml my-setup.yaml
```

Edit `my-setup.yaml` with all your credentials. See `docs/examples/` for project-type-specific examples.

## Step 3: Run Installer

**Local Mac mode:**
```bash
./install.sh my-setup.yaml --local
```

**Remote VPS mode:**
```bash
./install.sh my-setup.yaml
```

Or pass secrets via environment:
```bash
JIRA_API_TOKEN=xxx GIT_APP_PASSWORD=yyy ./install.sh my-setup.yaml [--local]
```

## Step 4: Authenticate Claude Code

**Local Mac mode** — run once on your Mac:
```bash
claude
# Follow the browser auth prompts, then Ctrl+C
```

**Remote VPS mode** — SSH in and run on the VPS:
```bash
ssh your-vps
claude
# Follow the browser auth prompts, then Ctrl+C
```

## Step 5: Enable & Test

**Local Mac mode:**
```bash
bash ~/w on        # Enable workflow
bash ~/w run      # Trigger manually
bash ~/w log 20   # Check logs
```

Pause / resume the launchd scheduler:
```bash
launchctl unload  ~/Library/LaunchAgents/com.tomdwipo.auto-workflow.plist
launchctl load    ~/Library/LaunchAgents/com.tomdwipo.auto-workflow.plist
```

**Remote VPS mode:**
```bash
ssh your-vps "bash ~/w on"      # Enable workflow
ssh your-vps "bash ~/w run"     # Trigger manually
ssh your-vps "bash ~/w log 20"  # Check logs
```

## Step 6: iOS App (Optional)

1. Open `app/VPSController/VPSController.xcodeproj` in Xcode
2. Select your development team
3. Build and run on your iPhone
4. In Settings, enter your VPS host and SSH credentials
5. Tap "Auto-detect from VPS Config" — it pulls all project settings automatically

## Verify Installation

```bash
./install.sh my-setup.yaml --verify            # VPS
./install.sh my-setup.yaml --local --verify    # Local Mac
```

Both run a 20+ point non-destructive health check.

## Troubleshooting

### SSH Connection Fails (VPS mode)
- Check: `ssh -p PORT user@host` works manually
- Ensure your SSH key is at `~/.ssh/id_ed25519`
- Or set `VPS_PASSWORD` env var

### Claude Code Auth Fails
- Run `claude` interactively on the machine the workflow runs on (your Mac for `--local`, the VPS for VPS mode)
- Follow the browser authentication flow
- Team plans need team admin approval first

### Tests Fail
- Check build commands in `~/.claude/workflow-config.yaml`
- For Android: ensure Java 17 + Android SDK are installed
- Check environment variables and PATH

### Scheduler Not Running
**VPS (cron):**
```bash
ssh your-vps "crontab -l | grep auto-workflow"
ssh your-vps "bash ~/w log 30"
```

**Local Mac (launchd):**
```bash
launchctl list | grep com.tomdwipo.auto-workflow
bash ~/w log 30
# Inspect the plist if needed:
cat ~/Library/LaunchAgents/com.tomdwipo.auto-workflow.plist
```

Note on non-`*/N * * * *` cron expressions: in `--local` mode the installer only understands `*/N * * * *` and falls back to every 10 minutes (600s) otherwise. Hand-edit the plist's `StartCalendarInterval` for more complex schedules, then `launchctl unload && launchctl load`.

## Navigation

| Document | Description |
|----------|-------------|
| [../README.md](../README.md) | Project overview, quick start |
| [ARCHITECTURE.md](ARCHITECTURE.md) | Full pipeline architecture |
| [../workflow/README.md](../workflow/README.md) | Script details, standalone deployment |
| [examples/](examples/) | Config examples per language |
