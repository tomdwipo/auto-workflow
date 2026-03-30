# Workflow Scripts

These scripts run the Jira-to-PR pipeline on your VPS. They are deployed by `install.sh` to `~/.claude/scripts/` and `~/`.

## Scripts

| Script | Deployed To | Purpose |
|--------|-------------|---------|
| `auto-workflow.sh` | `~/.claude/scripts/` | Main orchestrator — polls Jira, gathers context, implements |
| `parse-config.sh` | `~/.claude/scripts/` | Reads `workflow-config.yaml` → exports `WF_*` env vars |
| `w` | `~/w` | Quick control helper (on/off/status/trigger/rerun) |
| `check-workflow.sh` | `~/check-workflow.sh` | Human-readable status |
| `block-dangerous-commands.sh` | `~/.claude/scripts/` | Safety hook — blocks force push, rm -rf, etc. |
| `log-workflow-event.sh` | `~/.claude/scripts/` | Event logger hook |

## Standalone Usage

If you prefer not to use `install.sh`, you can deploy manually:

```bash
# Copy scripts to VPS
scp scripts/* your-vps:~/.claude/scripts/
scp scripts/w your-vps:~/w
scp scripts/check-workflow.sh your-vps:~/check-workflow.sh

# Create config on VPS
scp templates/workflow-config.example.yaml your-vps:~/.claude/workflow-config.yaml
ssh your-vps "nano ~/.claude/workflow-config.yaml"  # Edit with your values

# Set up cron
ssh your-vps 'echo "*/10 * * * * /bin/bash ~/.claude/scripts/auto-workflow.sh >> /tmp/auto-workflow/cron.log 2>&1" | crontab -'
```

## Templates

- `workflow-config.example.yaml` — Full config template with all options
- `mcp.json.template` — MCP server config with placeholders
- `hooks.json.template` — Safety hooks for Claude Code

## Navigation

| Document | Description |
|----------|-------------|
| [../README.md](../README.md) | Project overview, quick start |
| [../docs/ARCHITECTURE.md](../docs/ARCHITECTURE.md) | Full pipeline architecture |
| [../docs/SETUP_GUIDE.md](../docs/SETUP_GUIDE.md) | Step-by-step setup guide |
| [../docs/examples/](../docs/examples/) | Config examples per language |
