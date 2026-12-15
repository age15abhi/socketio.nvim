# Request Files (`.sio` and `.socketio`)

Files that end with `.sio` or `.socketio` get the `socketio` filetype. You can store multiple Socket.IO requests, connection headers, and comments in one file.

## File Structure and Dividers

Put `###` on a line to divide one request block from the next block. You can write an optional title after `###`.

```text
@url = http://localhost:3000
@token = ${SOCKETIO_TOKEN}

### Auth check
CONNECT

### Emit a chat message
EMIT chat:message
Token: {{token}}
Timeout: 3000
{
  "user": "alice",
  "text": "Hello"
}
```

If a file contains only one request block, the `###` divider line is optional. Lines that start with `#` or `//` outside JSON bodies are comments.

Note: Strict JSON forbids `#` comments inside a multi-line JSON body.

## File Variables and Interpolation

Define file-level variables at the top of the file with `@name = value`. Use variables anywhere in URLs, headers, event names, or payloads with `{{name}}`.

```text
@host = http://localhost:3000
@room = lobby
@token = ${API_TOKEN}
```

Read environment variables with `${ENV_VAR}` syntax. If an environment variable is missing, the plugin warns you and substitutes an empty string.

### Dynamic Tokens

The parser expands dynamic tokens on each block operation:

| Token | Output |
| --- | --- |
| `{{$timestamp}}` | Current Unix time in milliseconds |
| `{{$unix}}` | Current Unix time in seconds |
| `{{$iso}}` | Current UTC time in ISO 8601 format |
| `{{$randomInt}}` | Random integer between `0` and `999999` |
| `{{$uuid}}` | Random UUID v4 string |

## Supported Directives

Start each request block with one directive line. Only the first directive in a block is active.

| Directive | Function |
| --- | --- |
| `EMIT <event>` | Connect if disconnected and emit `<event>` |
| `ACK <event>` | Connect if disconnected, emit `<event>`, and wait for an acknowledgement |
| `LISTEN <event>` | Subscribe to server event `<event>` |
| `UNLISTEN <event>` | Remove subscription for `<event>` |
| `CONNECT [profile\|url]` | Open a connection to a target URL or saved profile |
| `DISCONNECT` | Close the socket connection and stop the bridge process |

## Block Headers

Put optional `Key: value` lines directly below the directive line and above the JSON body. Block headers override `@variable` lines and global defaults for that block.

| Header | Value Format | Function |
| --- | --- | --- |
| `Url:` | String | Target Socket.IO server URL |
| `Namespace:` | String | Socket.IO namespace path |
| `Path:` | String | Socket.IO engine endpoint path |
| `Profile:` | String | Profile name from `.socketio.json` |
| `Token:` | String | Convenience token set as `auth.token` |
| `Auth:` | JSON object | Handshake `auth` payload |
| `Headers:` | JSON object | Custom HTTP handshake headers (`extra_headers`) |
| `Query:` | JSON object | Query parameters for the handshake URL |
| `Transports:` | Comma list or JSON array | Transport list, for example `websocket` |
| `Reconnection:` | `true` or `false` | Automatic reconnect option |
| `Ack:` | `true` or `false` | Acknowledgement flag for `EMIT` blocks |
| `Timeout:` | Number (ms) | Connection timeout or acknowledgement timeout |
| `AckTimeout:` | Number (ms) | Override for acknowledgement wait timeout |

## JSON Payload Rules

Write a valid JSON value after the directive and optional headers. The plugin validates the JSON strictly before emission.

- Leave the body empty to emit zero arguments.
- Write a JSON object, string, number, boolean, or `null` to send one payload argument.
- Write a top-level JSON array such as `[1, 2]` to spread items into multiple Socket.IO arguments.
- Wrap an array inside an outer array such as `[[1, 2]]` when the server expects one array argument.

## Connection Reuse

When the cursor triggers a block whose target matches the active connection, the plugin reuses the open socket. If you change `Url:`, `Namespace:`, `Profile:`, `Token:`, `Auth:`, or `Headers:`, the plugin reconnects to the new target.

## Buffer and Split Keymaps

### In the `.sio` Buffer

| Keymap | Action |
| --- | --- |
| `Enter` (`<CR>`) or `Ctrl+s` (`<C-s>`) | Send the request block under the cursor |
| `Ctrl+a` (`<C-a>`) | Send the block under the cursor and wait for an acknowledgement |
| `]]` | Move the cursor to the next `###` request block |
| `[[` | Move the cursor to the previous `###` request block |

### In the Live Response Split

| Keymap | Action |
| --- | --- |
| `q` | Close the live response split window |
| `x` | Clear all entries in the response log |
| `y` | Copy the payload or line under the cursor to the clipboard |
| `P` | Pause or resume live scroll and updates in the split |
| `u` | Open the full interactive user interface |

Note: You can set `ui.split_position` to `"auto"`, `"right"`, or `"bottom"` to control split placement.
