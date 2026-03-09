# Christian's Showpass Assistant

An AI-powered assistant that lives in Slack (and WhatsApp), built on top of [OpenClaw](https://openclaw.dev) and powered by Cursor's agent API. It handles PR reviews, answers questions, generates PDFs, and runs scheduled tasks for the Showpass team.

---

## Architecture Overview

```
┌─────────────────────┐
│  Slack / WhatsApp    │  Messaging channels
└────────┬────────────┘
         │
         ▼
┌─────────────────────┐
│  OpenClaw Gateway    │  Port 18790 (WebSocket, loopback)
│  (daemon)            │  Routes messages → agents, manages sessions
└────────┬────────────┘
         │
         ▼
┌─────────────────────┐
│  OpenClaw Agent      │  "main" agent with skills, workspace, memory
│  + Skills            │  (pdf-gen, pr-review-showpass, etc.)
│  + Cron jobs         │  Scheduled PR reviews (9am & 1pm Mon–Fri)
└────────┬────────────┘
         │
         ├──────────────────────┐
         ▼                      ▼
┌─────────────────────┐  ┌─────────────────────┐
│  Cursor Agent API    │  │  Artifact Server     │  Port 8192+ (HTTP)
│  (model provider)    │  │  (serve.py)          │  Serves PR review HTML
│  Port 11435          │  │                      │  from artifacts/
└─────────────────────┘  └─────────────────────┘
```

### How it works

1. A user sends a message in Slack (or WhatsApp).
2. The **OpenClaw Gateway** receives it via socket mode and routes it to the appropriate agent.
3. The **OpenClaw Agent** processes the message, calling the **Cursor Agent API** for LLM completions.
4. The agent can invoke **skills** (PR review, PDF generation, etc.) and **tools** during processing.
5. The response is sent back through the gateway to the originating channel.

---

## Infrastructure Dependencies

Everything runs on a single Mac (Christian's machine). Here's what needs to be installed and running, bottom-up:

### 1. Cursor IDE (with Agent CLI)

The foundation. Cursor provides the agent API server that OpenClaw uses as its model backend.

| Detail        | Value                                      |
|---------------|--------------------------------------------|
| **What**      | Cursor IDE with agent API server enabled   |
| **Port**      | `11435`                                    |
| **Endpoint**  | `http://0.0.0.0:11435/v1`                 |
| **Protocol**  | OpenAI-compatible completions API          |
| **Model**     | `sonnet-4.6` (Claude via Cursor)           |

**Setup:**
- Install [Cursor](https://cursor.com) IDE
- The agent API server starts automatically when Cursor is running
- Verify it's up: `curl http://0.0.0.0:11435/v1/models`

### 2. OpenClaw (CLI + Daemon)

The orchestration layer. Manages agents, channels, sessions, and the gateway.

| Detail        | Value                                      |
|---------------|--------------------------------------------|
| **What**      | OpenClaw CLI + gateway daemon              |
| **Install**   | `brew install openclaw`                    |
| **Config**    | `~/.openclaw/openclaw.json`                |
| **Gateway**   | Port `18790`, WebSocket, loopback-only     |
| **Auth**      | Token-based (configured in `openclaw.json`)|

**Setup:**
```bash
# Install
brew install openclaw

# First-time setup (interactive wizard)
openclaw onboard

# Start the daemon
openclaw start

# Verify
openclaw health
openclaw status
```

**Key config locations:**
```
~/.openclaw/
├── openclaw.json          # Main configuration
├── agents/
│   ├── main/              # Primary agent (handles messages)
│   └── frontier/          # Cron agent (scheduled PR reviews)
├── workspace/             # Agent workspace (AGENTS.md, SOUL.md, etc.)
├── skills/                # Custom skills
│   ├── pdf-gen/           # PDF generation (Jinja2 + WeasyPrint)
│   └── pr-review-showpass/# Showpass PR review skill
├── cron/jobs.json         # Scheduled jobs
└── logs/                  # gateway.log, gateway.err.log
```

### 3. Slack App (Showpass workspace)

The primary user-facing interface.

| Detail        | Value                                      |
|---------------|--------------------------------------------|
| **Mode**      | Socket mode (no public URL needed)         |
| **Account**   | `showpass`                                 |
| **Streaming** | Partial + native streaming enabled         |
| **Policy**    | Group allowlist, mention required in channels |

**Tokens needed** (configured in `openclaw.json` under `channels.slack.accounts.default`):
- `botToken` (`xoxb-...`)
- `appToken` (`xapp-...`)

### 4. WhatsApp (optional)

| Detail        | Value                                      |
|---------------|--------------------------------------------|
| **Enabled**   | Yes                                        |
| **DM Policy** | Pairing                                    |
| **Group**     | Allowlist                                  |

### 5. Artifact File Server

A lightweight Python HTTP server that serves static files from the `artifacts/` directory. The PR review skill generates HTML reports and drops them here; the server makes them accessible via `http://localhost:<port>/` so links can be shared in Slack.

| Detail        | Value                                      |
|---------------|--------------------------------------------|
| **What**      | Static file server (`server/serve.py`)     |
| **Bind**      | `127.0.0.1`                                |
| **Port range**| `8192`–`8202` (auto-selects first free)    |
| **Serves**    | `artifacts/` directory                     |
| **Port file** | `artifacts/.port` (written on startup)     |
| **PID file**  | `artifacts/.pid` (written on startup)      |

**Setup:**
```bash
# Start the server (from repo root)
python3 server/serve.py &

# Or with output redirected to logs
python3 server/serve.py > server/logs/stdout.log 2> server/logs/stderr.log &

# Check which port it's running on
cat artifacts/.port
```

**How it works:**
1. On startup, scans ports 8192–8202 and binds to the first available one.
2. Writes the chosen port to `artifacts/.port` and its PID to `artifacts/.pid`.
3. Serves all files in `artifacts/` over HTTP (e.g. `http://localhost:8192/review-5028.html`).
4. Cleans up `.port` and `.pid` files on shutdown (SIGTERM/SIGINT).

### 6. Supporting tools

| Tool         | Required | Purpose                              | Install                |
|--------------|----------|--------------------------------------|------------------------|
| Node.js      | Yes      | OpenClaw runtime                     | `brew install node`    |
| Python 3     | Yes      | Skills (pdf-gen, health check)       | `brew install python`  |
| `gh` CLI     | Yes      | GitHub operations (PR review, etc.)  | `brew install gh`      |
| WeasyPrint   | Optional | PDF generation skill                 | `pip install weasyprint`|

---

## Scheduled Jobs (Cron)

OpenClaw runs these automatically when the daemon is up:

| Job                     | Schedule              | Agent      | Action                      |
|-------------------------|-----------------------|------------|-----------------------------|
| `pr-review-morning`     | 9:00 AM Mon–Fri      | `frontier` | Review Showpass PRs         |
| `pr-review-afternoon`   | 1:00 PM Mon–Fri      | `frontier` | Review Showpass PRs         |

Results are posted to the configured Slack channel.

---

## Health Check

A health check script is included to verify the full stack is operational.

```bash
./healthcheck.sh
```

**What it checks:**
1. **Cursor Agent API** — Is `http://0.0.0.0:11435/v1` responding? Are models available?
2. **OpenClaw CLI** — Is the `openclaw` command installed?
3. **OpenClaw Gateway** — Is port 18790 listening? Does `openclaw health` report healthy?
4. **Channel Status** — Are Slack/WhatsApp channels connected?
5. **Configuration** — Does `openclaw.json` exist with a valid model provider?
6. **Artifact Server** — Is `serve.py` running? Is the port reachable? Can it serve files?

**Exit codes:**
- `0` — All checks passed (or passed with warnings)
- `1` — One or more critical checks failed

---

## Startup Sequence

When booting the machine or restarting services, follow this order:

```
1. Start Cursor IDE          →  Agent API comes up on :11435
2. openclaw start            →  Gateway comes up on :18790, connects channels
3. python3 server/serve.py & →  Artifact server comes up on :8192+
4. ./healthcheck.sh          →  Verify everything is green
```

**To stop:**
```bash
openclaw stop

# Stop the artifact server
kill "$(cat artifacts/.pid)"
```

---

## Troubleshooting

| Symptom                          | Likely cause                        | Fix                                      |
|----------------------------------|-------------------------------------|------------------------------------------|
| Agent API unreachable            | Cursor IDE not running              | Open Cursor                              |
| Gateway not listening            | OpenClaw daemon not started         | `openclaw start`                         |
| Slack not connected              | Token expired or socket disconnected| Check tokens, `openclaw doctor`          |
| `openclaw` command not found     | Not installed or not in PATH        | `brew install openclaw`                  |
| Health check shows 0 models      | Cursor agent API issue              | Restart Cursor, check its settings       |
| Cron jobs not firing             | Daemon was restarted / not running  | `openclaw start`, check `cron/jobs.json` |
| Artifact server not running      | Process died or was never started   | `python3 server/serve.py &`              |
| Artifact server port unreachable | Port conflict or server crashed     | Check `artifacts/.port`, restart server  |
| Review links return 404          | HTML file missing from `artifacts/` | Re-run the PR review skill               |

**Useful diagnostic commands:**
```bash
openclaw health          # Quick health check
openclaw doctor          # Diagnose and fix issues
openclaw status          # Channel status + recent sessions
openclaw gateway probe   # Full gateway reachability test
openclaw logs            # Tail gateway logs
```
