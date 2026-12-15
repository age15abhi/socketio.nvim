# socketio.nvim

Simple, universal Socket.IO client for Neovim—works across every project with zero per-project setup.

Test Socket.IO events Kulala-style from a single `.sio` file (`<CR>` on any block) or open the live multi-pane UI via `:SocketIO`. A thin Node.js bridge (`bridge/index.js`) uses `socket.io-client` for full Socket.IO compatibility.

## Quick Start (30 Seconds)

Install once in `lazy.nvim` (no `setup()` required):

```lua
{
  "age15abhi/socketio.nvim",
  build = "cd bridge && npm install",
}
```

## Install with an AI Agent (Zero Effort)

Pick the prompt for your operating system and paste it into your AI coding agent (Claude Code, Codex, Gemini, Cursor, etc.). Each prompt installs and verifies `socketio.nvim` in seconds.

### Windows Prompt

```text
Install https://github.com/age15abhi/socketio.nvim in my Windows Neovim setup and verify it works end to end.

Follow these steps:
1. Check prerequisites in PowerShell (`nvim --version` >= 0.10, `node --version` >= 18, `npm.cmd --version` or `npm --version`). Note that PowerShell 5.1 uses `;` instead of `&&`. If anything is missing, tell me what to install (`winget install Neovim.Neovim` / `winget install OpenJS.NodeJS.LTS`) and stop.
2. Inspect `%LOCALAPPDATA%\nvim` to see my plugin manager (`lazy.nvim`, `vim-plug`, `packer`, or built-in `pack`) and existing `<leader>` keymaps.
3. Add `"age15abhi/socketio.nvim"` matching my config pattern with `build = "cd bridge && npm install"` and `lazy = false` (no `setup()` call needed).
4. Add non-conflicting `<leader>` shortcuts for `:SocketIOToggle`, `:SocketIONew`, `:SocketIORun`, `:SocketIOConnect`, `:SocketIODisconnect`, and `:SocketIOProfiles` (for example `<leader>io`, `<leader>in`, `<leader>ir`, `<leader>ic`, `<leader>id`, `<leader>ip` if unused).
5. Install headlessly: for `lazy.nvim` run `nvim --headless "+Lazy! sync" +qa`; for manual `pack`, clone into `%LOCALAPPDATA%\nvim-data\site\pack\plugins\start\socketio.nvim` and run `npm.cmd install` in `bridge`.
6. Verify headlessly with `nvim --headless -c "checkhealth socketio" -c "%print" -c "qa!"` (all 6 checks OK) and verify `:SocketIO` exists and `.sio` resolves to filetype `socketio`.
7. Report the edited config path, added keymaps, and how to run `:SocketIONew` and press `<CR>` to test events.
```

### Linux Prompt

```text
Install https://github.com/age15abhi/socketio.nvim in my Linux Neovim setup and verify it works end to end.

Follow these steps:
1. Check prerequisites (`nvim --version` >= 0.10, `node --version` >= 18, and `npm --version`, including nvm/fnm/volta paths if used). If anything is missing, tell me what to install and stop.
2. Inspect `${XDG_CONFIG_HOME:-~/.config}/nvim` to see my plugin manager (`lazy.nvim`, `vim-plug`, `packer`, or built-in `pack`) and existing `<leader>` keymaps.
3. Add `"age15abhi/socketio.nvim"` matching my config pattern with `build = "cd bridge && npm install"` and `lazy = false` (no `setup()` call needed).
4. Add non-conflicting `<leader>` shortcuts for `:SocketIOToggle`, `:SocketIONew`, `:SocketIORun`, `:SocketIOConnect`, `:SocketIODisconnect`, and `:SocketIOProfiles` (for example `<leader>io`, `<leader>in`, `<leader>ir`, `<leader>ic`, `<leader>id`, `<leader>ip` if unused).
5. Install headlessly: for `lazy.nvim` run `nvim --headless "+Lazy! sync" +qa`; for manual `pack`, clone into `${XDG_DATA_HOME:-~/.local/share}/nvim/site/pack/plugins/start/socketio.nvim` and run `(cd bridge && npm install)`.
6. Verify headlessly with `nvim --headless -c "checkhealth socketio" -c "%print" -c "qa!"` (all 6 checks OK) and verify `:SocketIO` exists and `.sio` resolves to filetype `socketio`.
7. Report the edited config path, added keymaps, and how to run `:SocketIONew` and press `<CR>` to test events.
```

### macOS Prompt

```text
Install https://github.com/age15abhi/socketio.nvim in my macOS Neovim setup and verify it works end to end.

Follow these steps:
1. Check prerequisites (`nvim --version` >= 0.10, `node --version` >= 18, and `npm --version`, checking `/opt/homebrew/bin`, `/usr/local/bin`, or nvm/fnm if needed). If anything is missing, tell me what to install (`brew install neovim node`) and stop.
2. Inspect `~/.config/nvim` to see my plugin manager (`lazy.nvim`, `vim-plug`, `packer`, or built-in `pack`) and existing `<leader>` keymaps.
3. Add `"age15abhi/socketio.nvim"` matching my config pattern with `build = "cd bridge && npm install"` and `lazy = false` (no `setup()` call needed).
4. Add non-conflicting `<leader>` shortcuts for `:SocketIOToggle`, `:SocketIONew`, `:SocketIORun`, `:SocketIOConnect`, `:SocketIODisconnect`, and `:SocketIOProfiles` (for example `<leader>io`, `<leader>in`, `<leader>ir`, `<leader>ic`, `<leader>id`, `<leader>ip` if unused).
5. Install headlessly: for `lazy.nvim` run `nvim --headless "+Lazy! sync" +qa`; for manual `pack`, clone into `~/.local/share/nvim/site/pack/plugins/start/socketio.nvim` and run `(cd bridge && npm install)`.
6. Verify headlessly with `nvim --headless -c "checkhealth socketio" -c "%print" -c "qa!"` (all 6 checks OK) and verify `:SocketIO` exists and `.sio` resolves to filetype `socketio`.
7. Report the edited config path, added keymaps, and how to run `:SocketIONew` and press `<CR>` to test events.
```

Create any `events.sio` file (or run `:SocketIONew` in any project):

```text
@url = http://localhost:3000
@token = ${SOCKETIO_TOKEN}

### Send an event
EMIT echo
{
  "hello": "world"
}

### Send and wait for acknowledgement
ACK ping
{
  "ts": {{$timestamp}}
}
```

Put your cursor on any block and press `<CR>` (or `<C-a>` for ack). The plugin connects automatically, keeps the socket open between runs, and displays live `OUT`, `ACK`, and `IN` responses in a side split.

## Requirements

- Neovim 0.10+
- Node.js 18+
- npm (to install `socket.io-client` once: `cd bridge && npm install`, or run `:SocketIOInstall` / accept the prompt on first connect)

## Optional `setup()` Configuration

All defaults work out of the box without calling `setup()`. Customize only what you want:

```lua
{
  "age15abhi/socketio.nvim",
  build = "cd bridge && npm install",
  opts = {
    url = "http://localhost:3000",
    namespace = "/",
    path = "/socket.io",
    transports = { "websocket" },
    reconnection = true,
    timeout = 10000,
    ack_timeout = 5000,
    on_any = true,
    listeners = {},
    bridge = {
      auto_install = "prompt", -- true | false | "prompt"
    },
    ui = {
      split_position = "auto", -- "auto" | "right" | "bottom"
    },
    -- history_file = false, -- disable persisted emit history
    -- history_file = "~/path/to/socketio-history.json",
  },
}
```

Run `:checkhealth socketio` to verify Neovim, Node.js, npm, the bridge script, `socket.io-client`, and the bridge handshake.

## `.sio` / `.socketio` File Format

Blocks are separated by `###`. File-level `@var = value` variables and block headers (`Url:`, `Namespace:`, `Profile:`, `Token:`, `Auth:`, `Headers:`, `Query:`, `Ack:`, `Timeout:`) support `${ENV_VAR}` and `{{var}}` interpolation, plus dynamic tokens `{{$timestamp}}`, `{{$unix}}`, `{{$iso}}`, `{{$randomInt}}`, and `{{$uuid}}`.

Supported directives: `EMIT <event>`, `ACK <event>`, `LISTEN <event>`, `UNLISTEN <event>`, `CONNECT [profile|url]`, and `DISCONNECT`. Buffer keymaps in `filetype=socketio`: `<CR>` / `<C-s>` run block under cursor, `<C-a>` runs with ack, and `]]` / `[[` jump between blocks. In the live split: `q` closes, `x` clears, `y` yanks, `P` pauses, and `u` opens the full interactive UI.

## Configuration Details

CamelCase aliases are accepted for convenience (`extraHeaders`, `onAny`, `ackTimeout`, `logLimit`, `historyLimit`, `defaultProfile`, `autoInstall`, `splitPosition`, `reconnectionAttempts`, and related options). Profile-specific options override the global options, switching working directories (`DirChanged`) reloads the nearest `.socketio.json`, and `:SocketIOConnect` accepts a profile name, a URL, or a Lua options table via `require("socketio").connect({ ... })`.

Emit history is persisted by default in `stdpath("data")/socketio_nvim/history.json` (respecting `history_limit`). Set `history_file = false` to disable persistence, or set a path to override it. Profiles, saved events, and `defaultProfile` live in `.socketio.json`.

## Commands

| Command | Description |
| --- | --- |
| `:SocketIO[!] [profile\|url]` | Smart command: runs `.sio` block at cursor, opens UI + connects to target, or toggles UI |
| `:SocketIORun[!]` | Run the `.sio` block under the cursor (`!` forces acknowledgement) |
| `:SocketIONew [path]` | Create or open a starter `.sio` file (defaults to `events.sio`) |
| `:SocketIOConnect [profile\|url]` | Connect using a saved profile, a URL, or the default profile |
| `:SocketIODisconnect` | Disconnect and stop the bridge process |
| `:SocketIOEmit[!] <event> [json_payload]` | Emit an event from the command line (`!` waits for an acknowledgement) |
| `:SocketIOEmitAck <event> [json_payload]` | Emit an event and wait for an acknowledgement |
| `:SocketIOEmitSelection[!] <event>` | Emit selected lines as the JSON payload (visual/range command) |
| `:SocketIOListen <event>` | Subscribe to a named event |
| `:SocketIOUnlisten <event>` | Remove a named event listener |
| `:SocketIOOnAny [on\|off\|toggle]` | Enable, disable, or toggle the `onAny` wildcard listener |
| `:SocketIOClear [logs\|history\|all]` | Clear the event log, emit history, or both |
| `:SocketIOStatus` | Show current connection, bridge, listener, and history status |
| `:SocketIOInstall` | Install the bridge npm dependencies (`npm install`) |
| `:SocketIOOpen` | Open the interactive UI |
| `:SocketIOClose` | Close the UI |
| `:SocketIOToggle` | Toggle the interactive UI |
| `:SocketIOProfiles` | Show saved profiles, the default profile, and saved events |
| `:SocketIOReloadProfiles` | Reload profiles from `~/.socketio.json` and nearest `.socketio.json` |

`:SocketIOEmit`, `:SocketIOEmitAck`, and `:SocketIOEmitSelection` complete saved event names for the first argument; `:SocketIOConnect` completes profile names, and `:SocketIOOnAny` / `:SocketIOClear` complete their option values.

## Interactive UI Keymaps

The UI has a header, an event pane, a JSON payload pane, a log pane, and a key-hint footer. It adapts to narrow or short terminals (including a compact borderless layout), wraps error text in the header, and closes all panes when any main pane window is closed. Use `<Tab>` and `<S-Tab>` in normal mode to cycle focus between the event, payload, and log panes.

Event / payload panes:

- `<CR>` or `<C-s>`: emit the current event (honors ACK mode)
- `<C-a>`: emit the current event and wait for an acknowledgement
- `A`: toggle ACK mode; saved/history/log entries restore their ACK flag, and `[ACK]` appears in the emitter pane titles
- `=`: pretty-format the JSON payload
- `q`: close the UI; `?`: open help

Loaded templates, saved events, and history payloads are shown pretty-printed; payloads are compacted before emission so the wire payload is unchanged.

Log pane:

- `f`: filter log by event name (empty input clears the filter)
- `o`: toggle the `onAny` wildcard listener
- `l` / `L`: listen / unlisten for a named event
- `x`: clear the log
- `y`: yank the payload or message under the cursor
- `<CR>`: replay the event on the log entry under the cursor
- `P`: pause or resume live log updates (`[PAUSED]` in the header)
- `p`: switch profile from saved profiles
- `e`: load a saved event template into the emitter
- `h`: pick a previous event and re-emit it; `H`: immediately re-emit the last event
- `c`: connect (prompt for a profile name or URL); `d`: disconnect
- `?`: show help; `q`: close the UI

## Profiles (`.socketio.json`)

Profiles are loaded from `~/.socketio.json` and the nearest `.socketio.json` in the current directory or its parents (project settings override user settings). String values support `${ENV_VAR}` interpolation; missing variables are reported and substituted with an empty string. Switching profiles resets runtime listeners and `onAny` to the resolved profile/config values.

```json
{
  "defaultProfile": "local",
  "profiles": {
    "local": {
      "url": "http://localhost:3000",
      "namespace": "/",
      "path": "/socket.io",
      "auth": { "token": "${SOCKETIO_TOKEN}" },
      "extraHeaders": { "x-client": "nvim" },
      "query": { "client": "socketio-nvim" },
      "transports": ["websocket"],
      "reconnection": true,
      "ackTimeout": 5000
    },
    "staging": {
      "url": "${SOCKETIO_URL}",
      "namespace": "/admin",
      "auth": { "token": "${SOCKETIO_STAGING_TOKEN}" },
      "listeners": ["server:hello", "notifications"]
    }
  },
  "events": {
    "echo": {
      "event": "echo",
      "payload": { "hello": "world" },
      "ack": false,
      "description": "Send a test echo"
    },
    "ping": "ping"
  }
}
```

`events` can be an object map (shown above) or a list of objects with a `"name"` field. Use `"payloadRaw"` to provide a raw JSON payload string, and `"ack": true` to make the saved event wait for an acknowledgement.

Payload notes:

- An empty or omitted payload sends zero arguments.
- A top-level JSON array is spread into multiple Socket.IO arguments (for example `[1, 2]` sends two arguments). To send a single array argument, wrap it in another array: `[[1, 2]]`.
- Acknowledgements use `ack_timeout` (default 5000 ms) and report `ack_timeout` when the server does not respond in time. ACK log entries include the round-trip latency in milliseconds (for example `(12ms)`).

## Lua API

```lua
local sio = require("socketio")

sio.setup({ url = "http://localhost:3000" })
sio.connect("local")                         -- profile name, URL, or options table
sio.emit("echo", '{"hello":"world"}')        -- returns request id, or nil + error
sio.emit_with_ack("ping", nil, { timeout = 2000 })
sio.listen("server:event")
sio.unlisten("server:event")
sio.set_on_any(true)
local logs = sio.get_logs()
print(sio.status_text())
print(sio.statusline())
sio.install_bridge()
sio.disconnect()
```

See `:help socketio` (and the in-UI `?` help) for a quick reference while connected.
