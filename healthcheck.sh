#!/usr/bin/env bash
set -uo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
RESET='\033[0m'

AGENT_API_URL="http://0.0.0.0:11435/v1"
OPENCLAW_GATEWAY_PORT=18790
REPO_ROOT="$(cd "$(dirname "$0")" && pwd)"
ARTIFACT_PORT_FILE="${REPO_ROOT}/artifacts/.port"
ARTIFACT_PID_FILE="${REPO_ROOT}/artifacts/.pid"

pass=0
fail=0
warn=0

print_header() {
  echo ""
  echo -e "${BOLD}${CYAN}═══════════════════════════════════════════════${RESET}"
  echo -e "${BOLD}${CYAN}  Christian's Showpass Assistant — Health Check ${RESET}"
  echo -e "${BOLD}${CYAN}═══════════════════════════════════════════════${RESET}"
  echo -e "  $(date '+%Y-%m-%d %H:%M:%S')"
  echo ""
}

ok()   { echo -e "  ${GREEN}✔${RESET} $1"; ((pass++)); }
fail() { echo -e "  ${RED}✘${RESET} $1"; ((fail++)); }
warn() { echo -e "  ${YELLOW}⚠${RESET} $1"; ((warn++)); }

section() {
  echo ""
  echo -e "${BOLD}── $1 ──${RESET}"
}

# ─── 1. Cursor Agent API ─────────────────────────────────────────────

check_agent_api() {
  section "Cursor Agent API (port 11435)"

  if ! curl -sf --max-time 5 "${AGENT_API_URL}/models" >/dev/null 2>&1; then
    fail "Agent API is unreachable at ${AGENT_API_URL}"
    echo -e "     Cursor IDE must be running with the agent API server enabled."
    return
  fi
  ok "Agent API is responding at ${AGENT_API_URL}"

  model_count=$(curl -sf --max-time 10 "${AGENT_API_URL}/models" 2>/dev/null \
    | python3 -c "import sys,json; print(len(json.load(sys.stdin).get('data',[])))" 2>/dev/null || echo "0")
  if [ "$model_count" -gt 0 ] 2>/dev/null; then
    ok "Agent API reports ${model_count} model(s) available"
  else
    warn "Agent API responded but reported 0 models"
  fi
}

# ─── 2. OpenClaw Status ──────────────────────────────────────────────

check_openclaw_cli() {
  section "OpenClaw CLI"

  if ! command -v openclaw &>/dev/null; then
    fail "openclaw CLI not found in PATH"
    echo -e "     Install with: brew install openclaw"
    return
  fi
  ok "openclaw CLI is installed ($(openclaw --version 2>/dev/null || echo 'unknown version'))"
}

check_openclaw_gateway() {
  section "OpenClaw Gateway (port ${OPENCLAW_GATEWAY_PORT})"

  if ! lsof -iTCP:"${OPENCLAW_GATEWAY_PORT}" -sTCP:LISTEN >/dev/null 2>&1; then
    fail "Nothing is listening on port ${OPENCLAW_GATEWAY_PORT}"
    echo -e "     Start OpenClaw with: openclaw start"
    return
  fi
  ok "Gateway port ${OPENCLAW_GATEWAY_PORT} is listening"

  health_output=$(openclaw health 2>&1 || true)
  if echo "$health_output" | grep -qi "healthy\|ok\|running"; then
    ok "openclaw health reports healthy"
  elif [ -n "$health_output" ]; then
    warn "openclaw health returned ambiguous output:"
    echo "     $health_output" | head -5
  else
    warn "openclaw health returned no output"
  fi
}

check_openclaw_status() {
  section "OpenClaw Channel Status"

  status_output=$(openclaw status 2>&1 || true)
  if [ -z "$status_output" ]; then
    warn "openclaw status returned no output (gateway may be down)"
    return
  fi

  if echo "$status_output" | grep -qi "slack.*connected\|slack.*ok\|slack.*running"; then
    ok "Slack channel appears connected"
  elif echo "$status_output" | grep -qi "slack"; then
    warn "Slack channel found but status unclear"
  else
    warn "No Slack channel info in status output"
  fi

  if echo "$status_output" | grep -qi "whatsapp.*connected\|whatsapp.*ok\|whatsapp.*running"; then
    ok "WhatsApp channel appears connected"
  elif echo "$status_output" | grep -qi "whatsapp"; then
    warn "WhatsApp channel found but status unclear"
  fi
}

check_openclaw_config() {
  section "OpenClaw Configuration"

  config="$HOME/.openclaw/openclaw.json"
  if [ ! -f "$config" ]; then
    fail "openclaw.json not found at ${config}"
    return
  fi
  ok "openclaw.json exists"

  provider_url=$(python3 -c "
import json
with open('$config') as f:
    cfg = json.load(f)
providers = cfg.get('models',{}).get('providers',{})
for p in providers.values():
    print(p.get('baseUrl',''))
    break
" 2>/dev/null || true)

  if [ -n "$provider_url" ]; then
    ok "Model provider configured: ${provider_url}"
  else
    warn "Could not read model provider from config"
  fi
}

# ─── 3. Artifact File Server ──────────────────────────────────────────

check_artifact_server() {
  section "Artifact File Server"

  if [ ! -f "$ARTIFACT_PID_FILE" ]; then
    fail "PID file not found at ${ARTIFACT_PID_FILE}"
    echo -e "     Start the server with: python3 server/serve.py &"
    return
  fi

  pid=$(cat "$ARTIFACT_PID_FILE")
  if ! kill -0 "$pid" 2>/dev/null; then
    fail "Artifact server process (PID ${pid}) is not running"
    echo -e "     Stale PID file. Restart with: python3 server/serve.py &"
    return
  fi
  ok "Artifact server process is running (PID ${pid})"

  if [ ! -f "$ARTIFACT_PORT_FILE" ]; then
    fail "Port file not found at ${ARTIFACT_PORT_FILE}"
    return
  fi

  port=$(cat "$ARTIFACT_PORT_FILE")
  if ! curl -sf --max-time 3 "http://127.0.0.1:${port}/" >/dev/null 2>&1; then
    fail "Artifact server is not responding on port ${port}"
    return
  fi
  ok "Artifact server is responding on http://localhost:${port}"

  file_count=$(find "${REPO_ROOT}/artifacts" -maxdepth 1 -name '*.html' 2>/dev/null | wc -l | tr -d ' ')
  if [ "$file_count" -gt 0 ]; then
    ok "${file_count} HTML artifact(s) available for serving"
  else
    warn "No HTML artifacts found in artifacts/ directory"
  fi
}

# ─── Summary ──────────────────────────────────────────────────────────

print_summary() {
  echo ""
  echo -e "${BOLD}── Summary ──${RESET}"
  echo -e "  ${GREEN}✔ ${pass} passed${RESET}  ${YELLOW}⚠ ${warn} warnings${RESET}  ${RED}✘ ${fail} failed${RESET}"
  echo ""

  if [ "$fail" -gt 0 ]; then
    echo -e "${RED}${BOLD}  Some checks failed. See above for details.${RESET}"
    echo ""
    exit 1
  elif [ "$warn" -gt 0 ]; then
    echo -e "${YELLOW}${BOLD}  All critical checks passed, but there are warnings.${RESET}"
    echo ""
    exit 0
  else
    echo -e "${GREEN}${BOLD}  All systems operational.${RESET}"
    echo ""
    exit 0
  fi
}

# ─── Main ─────────────────────────────────────────────────────────────

print_header
check_agent_api
check_openclaw_cli
check_openclaw_gateway
check_openclaw_status
check_openclaw_config
check_artifact_server
print_summary
