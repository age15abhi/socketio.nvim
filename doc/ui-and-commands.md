# User Interface and Commands

The plugin provides a multi-pane dashboard and 19 Neovim Ex commands. You can switch between the panes with keyboard shortcuts and watch Socket.IO traffic in real time.

## Dashboard Layout

The interactive user interface shows five areas inside Neovim float windows:

- Header bar: shows connection status, URL, socket ID, transport name, bridge state, listener count, wildcard state, active filter, and error messages.
- Event pane: editable single-line buffer for the event name.
- Payload JSON pane: editable JSON buffer with syntax highlights and strict JSON validation errors on edit.
- Event Log pane: read-only real-time stream of `SYS`, `OUT`, `IN`, `ACK`, and `ERR` entries.
- Footer bar: shows primary key hints for the active mode.

Note: On narrow or short terminals, the layout changes to vertical stack mode or compact borderless mode. If you close one main pane window, all dashboard panes close together.

![Interactive dashboard UI panes](media/step3-interactive-ui.png)

## Dashboard Keymaps

Note: Tables show regular keyboard labels first and Neovim key names in parentheses, such as `Enter` (`<CR>`) and `Ctrl+a` (`<C-a>`).

### All Panes

| Keymap | Mode | Action |
| --- | --- | --- |
| `Tab` (`<Tab>`) | `Normal` | Move focus to the next pane |
| `Shift+Tab` (`<S-Tab>`) | `Normal` | Move focus to the previous pane |
| `?` | `Normal` | Open the built-in keymap help popup |
| `q` | `Normal` | Close all dashboard windows |

### Event and Payload Panes

| Keymap | Mode | Action |
| --- | --- | --- |
| `Enter` (`<CR>`) or `Ctrl+s` (`<C-s>`) | `Normal`, `Insert` | Emit the event and JSON payload |
| `Ctrl+a` (`<C-a>`) | `Normal`, `Insert` | Emit the event and wait for an acknowledgement |
| `A` | Normal | Toggle ACK mode on or off (`[ACK]` in pane title) |
| `=` | Normal | Format the JSON payload |

Note: Saved events, history entries, and replayed log entries restore their original ACK flag when loaded. Payloads appear formatted in the editor and compress before socket emission.

### Event Log Pane

| Keymap | Action |
| --- | --- |
| `f` | Filter the log by event name (submit empty input to clear) |
| `o` | Toggle the `onAny` wildcard listener |
| `l` | Subscribe to a named server event |
| `L` | Remove a named server event listener |
| `x` | Clear all entries in the log pane |
| `y` | Copy the payload or text under the cursor |
| `Enter` (`<CR>`) | Emit the event and payload from the log entry under the cursor again |
| `P` | Pause or resume live log updates (`[PAUSED]` in header) |
| `p` | Pick and switch to a saved profile from `.socketio.json` |
| `e` | Pick a saved event template and load it into the emitter |
| `h` | Pick a previous event from emit history and emit it again |
| `H` | Emit the most recent event again at once |
| `c` | Connect to a typed profile name or URL |
| `d` | Disconnect from the server and stop the bridge |

## Ex Commands

All 19 commands accept completions where targets, event names, or keywords apply.

| Command | Function |
| --- | --- |
| `:SocketIO[!] [profile\|url]` | In `.sio` files, send block at cursor, with target, open UI and connect, or toggle UI |
| `:SocketIORun[!]` | Send the `.sio` block under the cursor (`!` forces acknowledgement) |
| `:SocketIONew [path]` | Make or open a `.sio` request file (defaults to `events.sio`) |
| `:SocketIOConnect [profile\|url]` | Connect with a saved profile name, a URL, or the default profile |
| `:SocketIODisconnect` | Close the socket connection and stop the bridge process |
| `:SocketIOEmit[!] <event> [json]` | Emit `<event>` with optional JSON payload (`!` requests acknowledgement) |
| `:SocketIOEmitAck <event> [json]` | Emit `<event>` and wait for an acknowledgement |
| `:SocketIOEmitSelection[!] <event>` | Emit selected range lines as JSON (`!` requests acknowledgement) |
| `:SocketIOListen <event>` | Subscribe to server event `<event>` |
| `:SocketIOUnlisten <event>` | Remove subscription for `<event>` |
| `:SocketIOOnAny [on\|off\|toggle]` | Turn the `onAny` wildcard listener on or off |
| `:SocketIOClear [logs\|history\|all]` | Clear the log list, emit history, or the two together |
| `:SocketIOStatus` | Print connection, bridge, listener, and history status |
| `:SocketIOInstall` | Install bridge npm packages inside the `bridge` directory |
| `:SocketIOOpen` | Open the interactive dashboard |
| `:SocketIOClose` | Close the interactive dashboard |
| `:SocketIOToggle` | Toggle the interactive dashboard open or closed |
| `:SocketIOProfiles` | Display loaded profiles, default profile, and saved event templates |
| `:SocketIOReloadProfiles` | Reload `~/.socketio.json` and the nearest `.socketio.json` |

### Command Completion Support

- `:SocketIOConnect` completes saved profile names.
- `:SocketIOEmit`, `:SocketIOEmitAck`, and `:SocketIOEmitSelection` complete saved event names.
- `:SocketIOOnAny` completes `on`, `off`, and `toggle`.
- `:SocketIOClear` completes `logs`, `history`, and `all`.
