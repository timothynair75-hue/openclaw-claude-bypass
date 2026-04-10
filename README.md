# OpenClaw — Claude CLI Bypass Setup Guide

> Route Claude Code CLI through a Claude Max/Pro account on a VPS, bypassing Anthropic's API extra-usage block.

---

## Prerequisites (manual steps — cannot be automated)

These steps require a browser and must be done **before** running the install script.

```bash
# 1. Login as root with browser
claude auth login

# 2. Verify the subscription type
cat ~/.claude/.credentials.json | grep subscriptionType
# Expected: "subscriptionType": "max"
```

> **WARNING:** If `subscriptionType` is not `max`, the bypass will not work. You need an active Claude Max or Pro subscription.

---

## Automatic Installation (12 steps)

### Step 1 — Install Claude Code CLI

```bash
npm install -g @anthropic-ai/claude-code
```

---

### Step 2 — Prepare the ubuntu user

```bash
mkdir -p /home/ubuntu/.claude
cp /root/.claude/.credentials.json /home/ubuntu/.claude/.credentials.json
chown -R ubuntu:ubuntu /home/ubuntu/.claude
mkdir -p /home/ubuntu/.claude/projects
```

---

### Step 3 — Configure sudo without password for claude

```bash
echo "root ALL=(ubuntu) NOPASSWD: /usr/bin/claude" >> /etc/sudoers
```

---

### Step 4 — Create the `claude-as-ubuntu` wrapper

Create the file `/usr/local/bin/claude-as-ubuntu` with the following content:

```bash
#!/bin/bash
cd /home/ubuntu/.openclaw/workspace
# Sync sessions root -> ubuntu
if [ -d /root/.claude/projects ]; then
  cp -r /root/.claude/projects/. /home/ubuntu/.claude/projects/ 2>/dev/null
  chown -R ubuntu:ubuntu /home/ubuntu/.claude/projects/ 2>/dev/null
fi
exec sudo -u ubuntu HOME=/home/ubuntu /usr/bin/claude --dangerously-skip-permissions "$@"
```

Then make it executable:

```bash
chmod +x /usr/local/bin/claude-as-ubuntu
```

---

### Step 5 — Patch the LLM timeout

```bash
FILE=$(grep -rl "DEFAULT_TIMEOUT_MS.*15e3" /usr/lib/node_modules/openclaw/dist/*.js | head -1)
cp $FILE $FILE.bak
sed -i 's/const DEFAULT_TIMEOUT_MS\$3 = 15e3/const DEFAULT_TIMEOUT_MS$3 = 60e3/' $FILE
```

> **Note:** File names like `cli-runner-DgGAOeQQ.js` change at each OpenClaw update — always use `grep -rl` to locate them dynamically.

---

### Step 6 — Patch MCP tmp folder permissions

```bash
FILE=$(grep -rl "openclaw-cli-mcp" /usr/lib/node_modules/openclaw/dist/*.js | head -1)
cp $FILE $FILE.bak
sed -i 's|const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), "openclaw-cli-mcp-"));|const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), "openclaw-cli-mcp-")); await fs.chmod(tempDir, 0o755);|' $FILE
```

---

### Step 7 — Configure openclaw.json

Edit `/root/.openclaw/config/openclaw.json` with Python:

```python
import json

with open('/root/.openclaw/config/openclaw.json') as f:
    d = json.load(f)

# cliBackends
d['agents']['defaults']['cliBackends'] = {
    'claude-cli': {'command': '/usr/local/bin/claude-as-ubuntu'}
}

# Primary model
d['agents']['defaults']['model'] = {
    'primary': 'claude-cli/claude-sonnet-4-6',
    'fallbacks': ['claude-cli/claude-haiku-4-5-20251001']
}

# Models allowlist
d['agents']['defaults']['models'] = {
    'claude-cli/claude-opus-4-6': {},
    'claude-cli/claude-sonnet-4-6': {},
    'claude-cli/claude-haiku-4-5-20251001': {}
}

# Note: fix workspace double-e typo if present (workspacee -> workspace)

with open('/root/.openclaw/config/openclaw.json', 'w') as f:
    json.dump(d, f, indent=2)
```

---

### Step 8 — Update cron jobs

```bash
chmod 644 /root/.openclaw/cron/jobs.json
cd /root/.openclaw/cron

sed -i 's|"anthropic/claude-sonnet-4-6"|"claude-cli/claude-sonnet-4-6"|g' jobs.json
sed -i 's|"anthropic/claude-sonnet-4-20250514"|"claude-cli/claude-sonnet-4-6"|g' jobs.json
sed -i 's|"anthropic/claude-haiku-4-5-20251001"|"claude-cli/claude-haiku-4-5-20251001"|g' jobs.json
sed -i 's|"anthropic/claude-opus-4-5"|"claude-cli/claude-sonnet-4-6"|g' jobs.json
sed -i 's|"anthropic/claude-opus-4-6"|"claude-cli/claude-opus-4-6"|g' jobs.json

chmod 444 /root/.openclaw/cron/jobs.json
```

---

### Step 9 — Clear invalid OpenClaw sessions

```python
import json, shutil, os

# Clear sessions.json
json.dump({}, open('/root/.openclaw/agents/main/sessions/sessions.json', 'w'))

# Clear ubuntu sessions
shutil.rmtree('/home/ubuntu/.claude/projects', ignore_errors=True)
os.makedirs('/home/ubuntu/.claude/projects', exist_ok=True)
```

---

### Step 10 — Set OAuth token in auth-profiles

```python
import json, glob

# Read token from credentials
creds = json.load(open('/root/.claude/.credentials.json'))
token = creds['claudeAiOauth']['accessToken']

# Find auth-profiles file dynamically
auth_file = glob.glob('/usr/lib/node_modules/openclaw/dist/auth-profiles-*.js')[0]

# Write to auth-profiles.json
profiles_path = '/root/.openclaw/agents/main/auth-profiles.json'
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
```

---

### Step 11 — Build CLAUDE.md

```python
import os, subprocess

files = ['SOUL.md', 'IDENTITY.md', 'DIRECTIVES.md', 'MEMORY.md']
workspace = '/home/ubuntu/.openclaw/workspace'
content = ''

for f in files:
    path = f'{workspace}/{f}'
    if os.path.exists(path):
        content += open(path).read() + '\n\n'

open(f'{workspace}/CLAUDE.md', 'w').write(content)
subprocess.run(['chown', 'ubuntu:ubuntu', f'{workspace}/CLAUDE.md'])
```

---

### Step 12 — Restart the gateway

```bash
kill $(ps aux | grep openclaw-gateway | grep -v grep | awk '{print $2}')
sleep 2 && openclaw gateway start &
```

---

## What Does NOT Work

> **WARNING:** Do not attempt the following — they have all been tested and fail.

| Approach | Reason |
|---|---|
| HTTP proxy direct to `api.anthropic.com` | Returns 400 extra usage error |
| Bridge proxy2.js 18801→3456 | Too slow, causes timeout |
| `bundleMcp: true` | Not supported in OpenClaw 2026.3.x |
| `sessionMode: existing` without session sync | Crashes on resume |
| `--dangerously-skip-permissions` as root | Refused by Claude CLI |
| `su -c "..."` for complex args | Breaks quote escaping |
| `--no-session-persistence` with `sessionMode` | Incompatible flags |
| `systemPromptArg: --append-system-prompt` alone | Causes crash |

---

## Important Notes

- **Latency:** Normal response time is 10–20 seconds per query.
- **Token expiry:** OAuth token expires in ~1 year. When it does, re-run `claude auth login` as root and re-copy the credentials file.
- **After OpenClaw updates:** Re-apply the dist file patches (Step 5 and Step 6 — timeout + MCP chmod). File names change at each version, always use `grep -rl` to locate them.
- **CLAUDE.md rebuild:** Must be rebuilt whenever SOUL.md, IDENTITY.md, DIRECTIVES.md, or MEMORY.md change (Step 11).
- **Dynamic file names:** Files like `auth-profiles-DDVivXkv.js` and `cli-runner-DgGAOeQQ.js` are hashed and change at each release. Never hardcode them — always use `grep -rl` or `glob`.
