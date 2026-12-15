# Profiles, Settings, and Lua API

You can keep global defaults minimal and override settings per user or per project with `.socketio.json`.

## Global Options (`setup`)

All defaults work without a `setup()` call. Pass only the keys that you want to change.

```lua
require("socketio").setup({
  url = "http://localhost:3000",
  namespace = "/",
  path = "/socket.io",
  auth = {},
  extra_headers = {},
  query = {},
  transports = { "websocket" },
  reconnection = true,
  timeout = 10000,
  ack_timeout = 5000,
  on_any = true,
  listeners = {},
  log_limit = 1000,
  history_limit = 100,
  -- history_file = false,
  profiles = {
    project_file = ".socketio.json",
    user_file = "~/.socketio.json",
    search_parents = true,
  },
  bridge = {
    node = "node",
    startup_timeout = 5000,
    shutdown_timeout = 1500,
    auto_install = "prompt",
  },
  ui = {
    border = "rounded",
    emitter_ratio = 0.42,
    split_position = "auto",
  },
})
```

### CamelCase Option Aliases

You can pass camelCase keys such as `extraHeaders`, `onAny`, `ackTimeout`, `logLimit`, `historyLimit`, `defaultProfile`, `autoInstall`, `splitPosition`, and `reconnectionAttempts`. Internal normalization converts camelCase keys to snake_case.

## Profiles (`.socketio.json`)

The plugin reads `~/.socketio.json` first and then searches the current directory and parent folders for `.socketio.json`. Project values override user values.

String values in `.socketio.json` expand `${ENV_VAR}` tokens at load time. When an environment variable is absent, the plugin notifies you and puts an empty string.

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
      "ackTimeout": 5000,
      "listeners": ["server:hello"]
    },
    "staging": {
      "url": "${SOCKETIO_URL}",
      "namespace": "/admin",
      "auth": { "token": "${SOCKETIO_STAGING_TOKEN}" }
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

### Saved Events Format

The `events` key accepts an object map or a JSON array of objects with a `"name"` field. Use `"payloadRaw"` for a raw JSON string, and `"ack": true` to request acknowledgements.

### Automatic Profile Reload

When Neovim triggers `DirChanged`, the plugin reloads profiles from the new project directory. Enter `:SocketIOReloadProfiles` to reload files manually after edits.

Note: When you switch profiles, the plugin resets active event listeners and `onAny` to values from the selected profile or configuration.

## Emit History Persistence

The plugin stores emit history in `stdpath("data")/socketio_nvim/history.json` by default up to `history_limit` entries. Set `history_file = false` to turn off persistence, or give a file path string.

## Statusline Integration

Call `require("socketio").statusline(opts)` in your statusline setup to display live Socket.IO status. It returns a concise status string that fits statusline plugins such as `lualine.nvim`.

```lua
-- Example lualine component
function()
  return require("socketio").statusline()
end
```

## Lua API Reference

All public functions live on `require("socketio")`.

| Function | Description |
| --- | --- |
| `setup(opts)` | Merge user options and prepare commands |
| `connect(target)` | Connect with a profile name, URL, or options table |
| `disconnect()` | Disconnect the socket and stop the bridge |
| `emit(event, payload, opts)` | Emit `<event>` and return request ID or `nil, error` |
| `emit_with_ack(event, payload, opts)` | Emit `<event>` with `ack = true` |
| `emit_from_range(event, line1, line2, opts)` | Emit text across buffer lines `line1..line2` as JSON |
| `listen(event)` | Add a named listener for `<event>` |
| `unlisten(event)` | Remove a named listener for `<event>` |
| `set_on_any(enabled)` | Turn wildcard `onAny` listener on (`true`) or off (`false`) |
| `toggle_on_any()` | Flip `onAny` state |
| `open()` / `close()` / `toggle()` | Control the interactive dashboard |
| `is_open()` / `is_ui_open()` | Return `true` when dashboard panes are open |
| `is_connected()` | Return `true` when the socket has an active connection |
| `status()` | Return the current connection status string |
| `get_state()` | Return a snapshot table of connection and UI state |
| `get_logs(opts)` | Return recent log entries |
| `status_text()` | Return human-readable summary text |
| `statusline(opts)` | Return short status string for statuslines |
| `reload_profiles(opts)` | Reload profile JSON files silently |
| `reload_profiles_and_notify(opts)` | Reload profiles and show a Neovim notification |
| `show_profiles()` | Display loaded profiles and saved events |
| `install_bridge()` | Start `npm install` inside the `bridge` folder |
