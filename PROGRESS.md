# socketio.nvim — Progress

## Goal

Deliver a production-ready `socketio.nvim` Neovim plugin with Lua core logic, a thin Node.js bridge using the official `socket.io-client`, full automated verification, and documentation.

## Architecture

- `plugin/socketio.lua` — plugin entry point; creates commands once.
- `lua/socketio/init.lua` — public API, session lifecycle, emit/ack/listen/disconnect, completions, commands, `VimLeavePre` cleanup.
- `lua/socketio/config.lua` — defaults, aliases, deep merge, bridge path resolution.
- `lua/socketio/profiles.lua` — user/project `.socketio.json` loading, `${ENV_VAR}` interpolation, profile validation, saved event templates.
- `lua/socketio/state.lua` — connection state, listener/onAny bookkeeping, log/history rendering/filtering, persistent emit history, and ACK latency titles.
- `lua/socketio/json.lua` — strict RFC JSON validation, streamed compacting, and pretty printing.
- `lua/socketio/ndjson.lua` — line-safe NDJSON encoding/decoding.
- `lua/socketio/bridge.lua` — `vim.system` bridge process management with streamed stdout/stderr handling.
- `lua/socketio/ui.lua` — adaptive floating multi-pane UI (wide/vertical/compact), ACK mode, payload formatting, keymaps, prompts, replay, pause, incremental log refresh, pickers, relayout, and yank/filter/clear/history.
- `SOCKETIO_README.md`, `doc/socketio.txt` — plugin documentation and Vim help.
- `lua/socketio/health.lua` — `:checkhealth socketio` checks and bridge smoke handshake.
- `bridge/index.js` — NDJSON protocol adapter over `socket.io-client`; one process per connection session.
- `tests/` — Lua unit harness/tests, Node bridge integration tests, headless Neovim E2E tests and test server.
- `scripts/test.sh` — complete verification runner (dependencies, syntax, all suites, checkhealth, orphan Node check).

## Cycles

### Cycle 1 — Scaffolding and protocol design

- Created plugin structure, bridge package, Lua modules, and tests directories.
- Fixed NDJSON framing, events/acks payload semantics, bridge lifecycle (shutdown, stdin EOF, signals), and error normalization.

### Cycle 2 — Core implementation

- Implemented config/profiles/state/json/ndjson/bridge/init/UI/health modules.
- Added profile aliases, env interpolation, saved event templates, UI rendering/highlights/extmarks, pickers, and commands.
- Fixed `complete_events` to return event names (not template keys), `_on_vim_leave` cleanup, `profiles.lua` non-table validation, and UI readonly buffer writes.

### Cycle 3 — Unit tests

- Added `tests/harness.lua` and `tests/unit_test.lua` covering config, JSON, NDJSON, profiles, state, and init validation/option resolution.
- Result: **24 passed, 0 failed**.

### Cycle 4 — Bridge integration tests

- Added `tests/bridge_integration.test.js` with real ephemeral Socket.IO servers and a cursor-based `BridgeClient`.
- Covered handshake, malformed input, lifecycle, auth/headers/query/namespaces, spread/array/empty payloads, ack success/timeout/disconnect, not-connected errors, and listener/onAny dedupe.
- Fixed bridge `require` path for sibling test layout and blank-payload `handleEmit` zero-args handling.
- Result: **14 passed, 0 failed**.

### Cycle 5 — Headless Neovim E2E tests

- Added `tests/e2e_server.js` and `tests/e2e_test.lua` covering commands, completions, profiles/env, UI panes/log rendering, keymaps, ack/timeout, inline validation, saved events, history, filtering, clear, onAny/listeners, help/pickers, relayout, profile switching, auth failure, disconnect, `VimLeavePre`, cleanup, and server shutdown.
- Fixed E2E setup (`stdin = true`, runtimepath after temp cwd), uppercase keymap lookup, header format, readonly buffer warnings, and write read-only behavior.
- Result: **19 steps passed**.

### Cycle 6 — Health, full runner, and documentation

- Added `tests/syntax_check.lua` and `scripts/test.sh` with Lua/JS syntax checks, dependency auto-install, unit/bridge/E2E suites, `:checkhealth socketio` parsing, and baseline-subtracted orphan Node process detection.
- Fixed `health.lua` executable resolution for Windows/Git Bash where `npm.cmd` must be selected instead of the extensionless `npm` shell script.
- Added plugin documentation (initially prepended to `README.md`, later moved to `SOCKETIO_README.md` in Cycle 7 with the original project `README.md` restored).
- Final `bash scripts/test.sh` run: exit 0, all checks passed, no orphan Node processes.

### Cycle 7 — Audit fixes, daily-use polish, and regression coverage

- Hardened JSON handling: strict RFC-compliant validation (`MAX_DEPTH = 512`, rejects malformed numbers/escapes/controls/trailing commas/comments), `json.validate`, `json.compact`/`compact_raw`, and streamed-payload re-validation.
- Fixed profile interpolation so empty objects remain `{}` instead of becoming arrays.
- Improved URL handling and validation: broader endpoint detection (localhost, IPv4, IPv6, host:port, `:port`, schemes), normalized listener lists, and `endpoint_label()` to avoid duplicated namespace paths.
- Added shared `config.resolve_executable()` for Windows/Git Bash `npm.cmd` resolution used by bridge and health checks.
- Added persistent emit history (`stdpath("data")/socketio_nvim/history.json`, configurable/disableable), validated reload, clear support, and ACK latency `(Nms)` rendering in logs.
- Added commands and API: `:SocketIOStatus`, `:SocketIOEmit[!]`, `:SocketIOEmitAck`, `:SocketIOEmitSelection[!]`, `:SocketIOOnAny [on|off|toggle]`, `:SocketIOClear [logs|history|all]`, `:SocketIOInstall`, `status_text()`, `install_bridge()`, `emit_from_range()`, and profile reload error/env notifications.
- Polished UI: ACK mode keymap (`A`) and `[ACK]` titles, JSON payload formatting (`=`), inline invalid-format errors, footer keyhint, wrapped header, adaptive wide/horizontal/vertical/compact layouts (50x12 borderless verified), safe `WinClosed` shutdown, focus guards, prompts for filter/connect/listen/unlisten, log replay (`<CR>`), pause (`P`), incremental log appends, and compact wire payload emission.
- Moved plugin docs to `SOCKETIO_README.md`, added `doc/socketio.txt` with generated `doc/tags`, restored the unrelated original `README.md`, and ignored `bridge/node_modules/`.
- Isolated `scripts/test.sh` with a temporary `XDG_DATA_HOME` (Windows path conversion via `cygpath`) and cleanup trap.
- Expanded tests: 30 unit tests, 14 bridge integration tests, and 20 E2E steps covering new features, compact layout, pause/replay, direct window close cleanup, and regression paths.
- Latest full `bash scripts/test.sh` run: exit 0, all checks passed, no orphan Node processes.

## Verification

Run from the repository root (Git Bash on Windows):

```bash
bash scripts/test.sh
```

Latest verified results:

- Lua syntax: 14 files checked, 0 failed
- JavaScript syntax: 3 files checked, 0 failed
- Unit tests: 30 passed, 0 failed
- Bridge integration: 14 passed, 0 failed
- Headless Neovim E2E: 20 steps passed
- `:checkhealth socketio`: all checks OK (Neovim, node, npm, bridge script, socket.io-client dependency, smoke handshake)
- Orphan Node process check: passed (pre-existing unrelated Node PIDs are captured in the baseline and ignored)
