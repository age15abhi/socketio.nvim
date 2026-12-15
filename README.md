# socketio.nvim

`socketio.nvim` is a simple Socket.IO client plugin for Neovim. It works across all projects with zero per-project setup.

You can send Socket.IO events from a `.sio` request file with `Enter` (`<CR>`) or open the interactive dashboard with `:SocketIO`. A Node.js bridge (`bridge/index.js`) uses `socket.io-client` for full Socket.IO support.

![socketio.nvim demo](doc/media/demo.gif)

Watch the high-definition video at [doc/media/demo.webm](doc/media/demo.webm), open the live [Documentation Website](https://age15abhi.github.io/socketio.nvim/), or read [Full Documentation](doc/README.md).

## Documentation Guides

- [Documentation Index](doc/README.md)
- [Installation Guide](doc/installation.md)
- [Quick Start](doc/quick-start.md)
- [Request Files (`.sio` and `.socketio`)](doc/sio-files.md)
- [User Interface and Commands](doc/ui-and-commands.md)
- [Profiles, Settings, and Lua API](doc/profiles-and-api.md)

## Quick Start

Install the plugin once with `lazy.nvim`. No `setup()` call is necessary.

```lua
{
  "age15abhi/socketio.nvim",
  build = "cd bridge && npm install",
}
```

## Install with an AI Agent

Select the prompt for your platform and paste it into your AI agent. Each prompt installs `socketio.nvim` and confirms the setup without manual steps.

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

1. Open Neovim in a project folder and type `:SocketIONew`.
2. Update `events.sio` or use the generated example blocks below:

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

3. Put the cursor on a block and press `Enter` (`<CR>`), or press `Ctrl+a` (`<C-a>`) for acknowledgement.

The plugin connects on its own, keeps the socket open across operations, and shows `OUT`, `ACK`, and `IN` responses in a live side split. Look at [Quick Start](doc/quick-start.md) for the visual walkthrough.

## System Requirements

- Neovim version 0.10 or newer
- Node.js version 18 or newer
- The `npm` package tool (`:SocketIOInstall` or `cd bridge && npm install`)

## Optional `setup()` Options

All defaults work without a `setup()` call. Pass only the keys that you want to change.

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

Type `:checkhealth socketio` inside Neovim to confirm that Neovim, Node.js, `npm`, the bridge script, `socket.io-client`, and the bridge handshake pass. See [Installation Guide](doc/installation.md) for details.

## Request Files (`.sio` and `.socketio`)

Use `###` lines to divide request blocks. File-level `@var = value` variables and block headers accept `${ENV_VAR}` and `{{var}}` values. Supported headers are `Url:`, `Namespace:`, `Profile:`, `Token:`, `Auth:`, `Headers:`, `Query:`, `Ack:`, and `Timeout:`. Dynamic tokens include `{{$timestamp}}`, `{{$unix}}`, `{{$iso}}`, `{{$randomInt}}`, and `{{$uuid}}`.

Accepted directives include `EMIT <event>`, `ACK <event>`, `LISTEN <event>`, `UNLISTEN <event>`, `CONNECT [profile|url]`, and `DISCONNECT`. In `.sio` buffers, `Enter` (`<CR>`) or `Ctrl+s` (`<C-s>`) sends the block under cursor, `Ctrl+a` (`<C-a>`) requests acknowledgement, and `]]` or `[[` moves between blocks. Inside the response split, `q` closes, `x` clears, `y` copies, `P` pauses updates, and `u` opens the dashboard. See [Request Files](doc/sio-files.md) for the complete reference.

## Configuration Details

CamelCase option keys such as `extraHeaders`, `onAny`, `ackTimeout`, `logLimit`, `historyLimit`, `defaultProfile`, `autoInstall`, `splitPosition`, and `reconnectionAttempts` work alongside snake_case keys. Profile options override global options, and `DirChanged` reloads the nearest `.socketio.json` when the folder changes.

Emit history saves to `stdpath("data")/socketio_nvim/history.json` up to `history_limit`. Set `history_file = false` to stop history storage, or give a custom path.

## Commands

| Command | Function |
| --- | --- |
| `:SocketIO[!] [profile\|url]` | In `.sio` files, send block at cursor, with target, open UI and connect, or toggle UI |
| `:SocketIORun[!]` | Send the `.sio` block under the cursor (`!` requests acknowledgement) |
| `:SocketIONew [path]` | Make or open a `.sio` request file (defaults to `events.sio`) |
| `:SocketIOConnect [profile\|url]` | Connect with a saved profile name, URL, or default profile |
| `:SocketIODisconnect` | Disconnect and stop the bridge process |
| `:SocketIOEmit[!] <event> [json_payload]` | Emit an event from command mode (`!` waits for an acknowledgement) |
| `:SocketIOEmitAck <event> [json_payload]` | Emit an event and wait for an acknowledgement |
| `:SocketIOEmitSelection[!] <event>` | Emit selected lines as the JSON payload |
| `:SocketIOListen <event>` | Subscribe to a named server event |
| `:SocketIOUnlisten <event>` | Remove a named event listener |
| `:SocketIOOnAny [on\|off\|toggle]` | Turn the `onAny` wildcard listener on or off |
| `:SocketIOClear [logs\|history\|all]` | Clear the event log, emit history, or the two together |
| `:SocketIOStatus` | Display connection, bridge, listener, and history status |
| `:SocketIOInstall` | Install bridge npm dependencies (`npm install`) |
| `:SocketIOOpen` | Open the interactive UI |
| `:SocketIOClose` | Close the UI |
| `:SocketIOToggle` | Toggle the interactive UI |
| `:SocketIOProfiles` | Display saved profiles, the default profile, and saved event templates |
| `:SocketIOReloadProfiles` | Reload profiles from `~/.socketio.json` and the nearest `.socketio.json` |

`:SocketIOEmit`, `:SocketIOEmitAck`, and `:SocketIOEmitSelection` complete saved event names. `:SocketIOConnect` completes profile names, and `:SocketIOOnAny` and `:SocketIOClear` complete keyword arguments.

## Interactive UI Keymaps

The dashboard displays a header, event pane, JSON payload pane, event log pane, and footer. It adapts to narrow or short terminals and closes all panes when one main pane closes. Press `Tab` and `Shift+Tab` (`<S-Tab>`) in normal mode to cycle between panes.

Event and payload panes:

- `Enter` (`<CR>`) or `Ctrl+s` (`<C-s>`): emit the current event with the active ACK flag
- `Ctrl+a` (`<C-a>`): emit the current event and wait for an acknowledgement
- `A`: toggle ACK mode (`[ACK]` shows in the emitter titles)
- `=`: format the JSON payload
- `q`: close the UI, or `?` to open built-in help

Loaded templates, saved events, and history payloads appear formatted in the editor and compress before socket emission.

Log pane:

- `f`: filter log entries by event name (submit empty input to clear)
- `o`: toggle the `onAny` wildcard listener
- `l` or `L`: add or remove a named event listener
- `x`: clear the event log
- `y`: copy the payload or message under the cursor
- `Enter` (`<CR>`): emit the event from the log entry under the cursor again
- `P`: pause or resume live log updates (`[PAUSED]` shows in the header)
- `p`: switch profile from saved profiles
- `e`: load a saved event template into the emitter
- `h` or `H`: select a previous event from history, or emit the last event at once
- `c` or `d`: connect to a target, or disconnect the active socket
- `q` or `?`: close the UI, or open help

See [User Interface and Commands](doc/ui-and-commands.md) for full details.

## Profiles (`.socketio.json`)

The plugin loads `~/.socketio.json` first and then the nearest `.socketio.json` in project or parent folders. Project values override user values. String values expand `${ENV_VAR}` placeholders and substitute an empty string when a variable is absent.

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
      "description": "Echo test"
    },
    "ping": "ping"
  }
}
```

The `events` section accepts an object map or an array of objects with a `"name"` field. Use `"payloadRaw"` for a raw JSON payload string, and `"ack": true` to request an acknowledgement.

Payload rules:

- Leave the payload empty to send zero arguments.
- Write a top-level JSON array such as `[1, 2]` to spread items into multiple Socket.IO arguments.
- Wrap an array inside another array such as `[[1, 2]]` to send one array argument.
- Acknowledgements obey `ack_timeout` (5000 ms by default) and print round-trip milliseconds in log entries.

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

See [Profiles, Settings, and Lua API](doc/profiles-and-api.md), `:help socketio`, or `?` inside the UI for the full reference.
