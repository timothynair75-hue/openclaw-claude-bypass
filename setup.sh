#!/bin/bash
# OpenClaw — Claude CLI Bypass Setup Script
# Automates steps 1-12 of the setup guide.
# PREREQUISITE: run `claude auth login` as root BEFORE this script.

set -e

echo "=== OpenClaw Claude CLI Bypass Setup ==="
echo ""

# Verify prerequisites
if [ ! -f /root/.claude/.credentials.json ]; then
  echo "ERROR: /root/.claude/.credentials.json not found."
  echo "Run 'claude auth login' as root first, then re-run this script."
  exit 1
fi

SUB_TYPE=$(python3 -c "import json; d=json.load(open('/root/.claude/.credentials.json')); print(d.get('claudeAiOauth', {}).get('subscriptionType', 'unknown'))")
if [ "$SUB_TYPE" != "max" ] && [ "$SUB_TYPE" != "pro" ]; then
  echo "WARNING: subscriptionType is '$SUB_TYPE' (expected 'max' or 'pro'). Proceeding anyway..."
fi

echo "[1/12] Installing Claude Code CLI..."
npm install -g @anthropic-ai/claude-code

echo "[2/12] Preparing ubuntu user..."
mkdir -p /home/ubuntu/.claude
cp /root/.claude/.credentials.json /home/ubuntu/.claude/.credentials.json
chown -R ubuntu:ubuntu /home/ubuntu/.claude
mkdir -p /home/ubuntu/.claude/projects

echo "[3/12] Configuring sudo without password for claude..."
if ! grep -q "ubuntu.*NOPASSWD.*claude" /etc/sudoers; then
  echo "root ALL=(ubuntu) NOPASSWD: /usr/bin/claude" >> /etc/sudoers
fi

echo "[4/12] Creating claude-as-ubuntu wrapper..."
cat > /usr/local/bin/claude-as-ubuntu << 'WRAPPER'
#!/bin/bash
cd /home/ubuntu/.openclaw/workspace
# Sync sessions root -> ubuntu
if [ -d /root/.claude/projects ]; then
  cp -r /root/.claude/projects/. /home/ubuntu/.claude/projects/ 2>/dev/null
  chown -R ubuntu:ubuntu /home/ubuntu/.claude/projects/ 2>/dev/null
fi
exec sudo -u ubuntu HOME=/home/ubuntu /usr/bin/claude --dangerously-skip-permissions "$@"
WRAPPER
chmod +x /usr/local/bin/claude-as-ubuntu

echo "[5/12] Patching LLM timeout (15s -> 60s)..."
TIMEOUT_FILE=$(grep -rl "DEFAULT_TIMEOUT_MS.*15e3" /usr/lib/node_modules/openclaw/dist/*.js 2>/dev/null | head -1)
if [ -n "$TIMEOUT_FILE" ]; then
  cp "$TIMEOUT_FILE" "$TIMEOUT_FILE.bak"
  sed -i 's/const DEFAULT_TIMEOUT_MS\$3 = 15e3/const DEFAULT_TIMEOUT_MS$3 = 60e3/' "$TIMEOUT_FILE"
  echo "  Patched: $TIMEOUT_FILE"
else
  echo "  WARNING: timeout pattern not found — already patched or file structure changed."
fi

echo "[6/12] Patching MCP tmp folder permissions..."
MCP_FILE=$(grep -rl "openclaw-cli-mcp" /usr/lib/node_modules/openclaw/dist/*.js 2>/dev/null | head -1)
if [ -n "$MCP_FILE" ]; then
  cp "$MCP_FILE" "$MCP_FILE.bak"
  sed -i 's|const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), "openclaw-cli-mcp-"));|const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), "openclaw-cli-mcp-")); await fs.chmod(tempDir, 0o755);|' "$MCP_FILE"
  echo "  Patched: $MCP_FILE"
else
  echo "  WARNING: openclaw-cli-mcp pattern not found — already patched or file structure changed."
fi

echo "[7/12] Configuring openclaw.json..."
python3 << 'PYEOF'
import json, sys

config_path = '/root/.openclaw/config/openclaw.json'
try:
    with open(config_path) as f:
        d = json.load(f)
except FileNotFoundError:
    print(f"  ERROR: {config_path} not found. Skipping.")
    sys.exit(0)

d.setdefault('agents', {}).setdefault('defaults', {})

d['agents']['defaults']['cliBackends'] = {
    'claude-cli': {'command': '/usr/local/bin/claude-as-ubuntu'}
}
d['agents']['defaults']['model'] = {
    'primary': 'claude-cli/claude-sonnet-4-6',
    'fallbacks': ['claude-cli/claude-haiku-4-5-20251001']
}
d['agents']['defaults']['models'] = {
    'claude-cli/claude-opus-4-6': {},
    'claude-cli/claude-sonnet-4-6': {},
    'claude-cli/claude-haiku-4-5-20251001': {}
}

with open(config_path, 'w') as f:
    json.dump(d, f, indent=2)

print(f"  Updated: {config_path}")
PYEOF

echo "[8/12] Updating cron jobs model references..."
JOBS_FILE='/root/.openclaw/cron/jobs.json'
if [ -f "$JOBS_FILE" ]; then
  chmod 644 "$JOBS_FILE"
  sed -i 's|"anthropic/claude-sonnet-4-6"|"claude-cli/claude-sonnet-4-6"|g' "$JOBS_FILE"
  sed -i 's|"anthropic/claude-sonnet-4-20250514"|"claude-cli/claude-sonnet-4-6"|g' "$JOBS_FILE"
  sed -i 's|"anthropic/claude-haiku-4-5-20251001"|"claude-cli/claude-haiku-4-5-20251001"|g' "$JOBS_FILE"
  sed -i 's|"anthropic/claude-opus-4-5"|"claude-cli/claude-sonnet-4-6"|g' "$JOBS_FILE"
  sed -i 's|"anthropic/claude-opus-4-6"|"claude-cli/claude-opus-4-6"|g' "$JOBS_FILE"
  chmod 444 "$JOBS_FILE"
  echo "  Updated: $JOBS_FILE"
else
  echo "  WARNING: $JOBS_FILE not found. Skipping."
fi

echo "[9/12] Clearing invalid OpenClaw sessions..."
python3 << 'PYEOF'
import json, shutil, os

sessions_file = '/root/.openclaw/agents/main/sessions/sessions.json'
if os.path.exists(sessions_file):
    json.dump({}, open(sessions_file, 'w'))
    print(f"  Cleared: {sessions_file}")

ubuntu_projects = '/home/ubuntu/.claude/projects'
shutil.rmtree(ubuntu_projects, ignore_errors=True)
os.makedirs(ubuntu_projects, exist_ok=True)
print(f"  Reset: {ubuntu_projects}")
PYEOF

echo "[10/12] Setting OAuth token in auth-profiles..."
python3 << 'PYEOF'
import json, glob, sys

try:
    creds = json.load(open('/root/.claude/.credentials.json'))
    token = creds['claudeAiOauth']['accessToken']
except (KeyError, FileNotFoundError) as e:
    print(f"  ERROR reading credentials: {e}")
    sys.exit(0)

profiles_path = '/root/.openclaw/agents/main/auth-profiles.json'
if not os.path.exists(profiles_path) if __import__('os').path else True:
    try:
        d = json.load(open(profiles_path))
    except FileNotFoundError:
        d = {}

import os
if not os.path.exists(profiles_path):
    print(f"  WARNING: {profiles_path} not found. Skipping.")
    sys.exit(0)

d = json.load(open(profiles_path))
d['profiles'] = {
    'anthropic:claudeia': {
        'type': 'token',
        'provider': 'anthropic',
        'token': token
    }
}
d['lastGood'] = {'anthropic': 'anthropic:claudeia'}
d['usageStats'] = {}

json.dump(d, open(profiles_path, 'w'), indent=2)
print(f"  Updated: {profiles_path}")
PYEOF

echo "[11/12] Building CLAUDE.md..."
python3 << 'PYEOF'
import os, subprocess

files = ['SOUL.md', 'IDENTITY.md', 'DIRECTIVES.md', 'MEMORY.md']
workspace = '/home/ubuntu/.openclaw/workspace'
content = ''

for f in files:
    path = f'{workspace}/{f}'
    if os.path.exists(path):
        content += open(path).read() + '\n\n'

if content:
    claude_md = f'{workspace}/CLAUDE.md'
    open(claude_md, 'w').write(content)
    subprocess.run(['chown', 'ubuntu:ubuntu', claude_md])
    print(f"  Built: {claude_md}")
else:
    print("  WARNING: No source files found (SOUL.md, IDENTITY.md, DIRECTIVES.md, MEMORY.md). CLAUDE.md not created.")
PYEOF

echo "[12/12] Restarting the OpenClaw gateway..."
GATEWAY_PID=$(ps aux | grep openclaw-gateway | grep -v grep | awk '{print $2}' || true)
if [ -n "$GATEWAY_PID" ]; then
  kill $GATEWAY_PID
  echo "  Killed gateway PID: $GATEWAY_PID"
fi
sleep 2
openclaw gateway start &
echo "  Gateway restarted (PID: $!)"

echo ""
echo "=== Setup complete ==="
echo "Normal response latency: 10-20 seconds."
echo "OAuth token expires in ~1 year — re-run 'claude auth login' when it does."
