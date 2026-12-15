#!/usr/bin/env bash
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT"

TMP_XDG_DATA="$(mktemp -d "${TMPDIR:-/tmp}/socketio-nvim-data.XXXXXX")"
if command -v cygpath >/dev/null 2>&1; then
  TMP_XDG_DATA_PATH="$(cygpath -w "$TMP_XDG_DATA")"
else
  TMP_XDG_DATA_PATH="$TMP_XDG_DATA"
fi
export XDG_DATA_HOME="$TMP_XDG_DATA_PATH"
cleanup() { rm -rf "$TMP_XDG_DATA"; }
trap cleanup EXIT

FAILURES=0

step() { printf '\n==> %s\n' "$1"; }
pass() { printf 'PASS: %s\n' "$1"; }
fail() {
  printf 'FAIL: %s\n' "$1" >&2
  FAILURES=$((FAILURES + 1))
}

run_nvim_lua() {
  local script="$1"
  nvim --headless -u NONE --cmd "set rtp+=." \
    -c "lua local ok, result = xpcall(function() return dofile('$script') end, debug.traceback); if not ok then io.stderr:write(tostring(result) .. '\n'); vim.cmd('cquit 1') elseif result == false then vim.cmd('cquit 1') end" \
    -c "qa!"
}

list_node_pids() {
  if command -v powershell.exe >/dev/null 2>&1; then
    powershell.exe -NoProfile -NonInteractive -Command 'Get-Process -Name node -ErrorAction SilentlyContinue | ForEach-Object { $_.Id }' 2>/dev/null \
      | tr -d '\r' | grep -E '^[0-9]+$' | sort -n | uniq || true
  elif command -v ps >/dev/null 2>&1; then
    ps -eo pid=,comm= 2>/dev/null \
      | awk '$2 == "node" || $2 == "node.exe" || $2 ~ /(^|\/)node$/ { print $1 }' \
      | grep -E '^[0-9]+$' | sort -n | uniq || true
  fi
}

step "Checking required tools"
for cmd in nvim node npm; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    fail "required command not found: $cmd"
  fi
done
if [ "$FAILURES" -ne 0 ]; then
  printf '\nTest run aborted: missing required tools.\n' >&2
  exit 1
fi
pass "nvim, node, and npm are available"

step "Checking bridge dependencies"
if [ -f bridge/node_modules/socket.io-client/package.json ]; then
  pass "bridge dependencies are installed"
else
  if (cd bridge && npm install --no-audit --no-fund); then
    pass "bridge dependencies installed"
  else
    fail "bridge dependency installation failed"
    printf '\nTest run aborted: bridge dependencies are unavailable.\n' >&2
    exit 1
  fi
fi

step "Lua syntax check"
if run_nvim_lua tests/syntax_check.lua; then
  pass "Lua syntax"
else
  fail "Lua syntax"
fi

step "JavaScript syntax check"
js_checked=0
js_failed=0
while IFS= read -r file; do
  js_checked=$((js_checked + 1))
  if node --check "$file"; then
    printf '  OK    %s\n' "$file"
  else
    js_failed=$((js_failed + 1))
    fail "JavaScript syntax: $file"
  fi
done < <(find bridge tests -type f -name '*.js' -not -path '*/node_modules/*' | sort)
if [ "$js_failed" -eq 0 ]; then
  pass "JavaScript syntax ($js_checked files)"
fi

step "Snapshotting existing Node processes"
NODE_BASELINE="$(list_node_pids)"
if [ -n "$NODE_BASELINE" ]; then
  printf 'Baseline Node PIDs: %s\n' "$(printf '%s\n' "$NODE_BASELINE" | tr '\n' ' ')"
else
  printf 'Baseline Node PIDs: none\n'
fi

step "Lua unit tests"
if run_nvim_lua tests/unit_test.lua; then
  pass "Lua unit tests"
else
  fail "Lua unit tests"
fi

step "Bridge integration tests"
if node tests/bridge_integration.test.js; then
  pass "Bridge integration tests"
else
  fail "Bridge integration tests"
fi

step "Headless Neovim end-to-end tests"
if run_nvim_lua tests/e2e_test.lua; then
  pass "End-to-end tests"
else
  fail "End-to-end tests"
fi

step "checkhealth socketio"
HEALTH_OUTPUT=""
if HEALTH_OUTPUT="$(nvim --headless -u NONE --cmd "set rtp+=." \
  -c "checkhealth socketio" -c "%print" -c "qa!" 2>&1)"; then
  printf '%s\n' "$HEALTH_OUTPUT"
  health_ok=1
  if printf '%s\n' "$HEALTH_OUTPUT" | grep -Eq 'ERROR|WARNING|❌|⚠'; then
    fail "checkhealth reported errors or warnings"
    health_ok=0
  fi
  for needle in \
    "OK Neovim" \
    "OK node:" \
    "OK npm:" \
    "OK bridge script:" \
    "OK bridge dependency socket.io-client" \
    "OK bridge smoke handshake"; do
    if ! printf '%s\n' "$HEALTH_OUTPUT" | grep -Fq "$needle"; then
      fail "checkhealth missing expected check: $needle"
      health_ok=0
    fi
  done
  if [ "$health_ok" -eq 1 ]; then
    pass "checkhealth socketio"
  fi
else
  printf '%s\n' "$HEALTH_OUTPUT"
  fail "checkhealth socketio command failed"
fi

step "Orphan Node process check"
sleep 0.5
ORPHANS=""
for _ in 1 2 3 4 5 6 7; do
  ORPHANS=""
  while IFS= read -r pid; do
    [ -z "$pid" ] && continue
    if ! printf '%s\n' "$NODE_BASELINE" | grep -qx "$pid"; then
      ORPHANS="${ORPHANS:+$ORPHANS }$pid"
    fi
  done < <(list_node_pids)
  if [ -z "$ORPHANS" ]; then
    break
  fi
  sleep 0.5
done
if [ -n "$ORPHANS" ]; then
  fail "orphan Node process(es) remain: $ORPHANS"
else
  pass "no orphan Node processes"
fi

printf '\n'
if [ "$FAILURES" -eq 0 ]; then
  printf 'All test suites passed.\n'
  exit 0
fi
printf '%d check(s) failed.\n' "$FAILURES" >&2
exit 1
