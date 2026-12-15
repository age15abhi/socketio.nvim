# Quick Start

This guide shows two fast workflows to send Socket.IO events right from Neovim. The `.sio` file workflow works best for repeatable daily tests, and the interactive dashboard works best for live exploration.

## Workflow 1: Use a `.sio` Request File

You can keep Socket.IO requests in a simple text file inside your project folder. No global configuration or Lua edit is necessary.

### Step 1: Make a Starter File

1. Open Neovim in your project directory.
2. Type `:SocketIONew` and press `Enter`.

Neovim makes `events.sio` (or opens it when present) with these example blocks:

```text
# Socket.IO requests (put cursor on any block and press <CR>)
@url = http://localhost:3000
@namespace = /
# @token = ${SOCKETIO_TOKEN}

### Send an echo event
EMIT echo
{
  "hello": "world"
}

### Send an event and wait for acknowledgement
ACK ping
{
  "timestamp": {{$timestamp}}
}

### Subscribe to a server event
LISTEN server:hello
```

Note: The `@url` line must point to your Socket.IO server address before you send a block. In Neovim documentation, `<CR>` means the `Enter` key (`Return` on macOS).

### Step 2: Send an Event Block

1. Edit `@url` to match your server, for example `http://localhost:3000`.
2. Put the cursor on `EMIT echo` or inside its JSON body.
3. Press `Enter` (`<CR>`) or type `:SocketIORun`.

The plugin connects on its own, sends `echo` with `{ "hello": "world" }`, and opens a live side split. Server replies and push events appear in the split at once.

![Sending an EMIT block and seeing the live response split](media/step1-sio-run.png)

### Step 3: Wait for an Acknowledgement

1. Press `]]` to move the cursor down to the `ACK ping` block.
2. Press `Enter` (`<CR>`), or press `Ctrl+a` (`<C-a>`) on an `EMIT` block.

The plugin sends `ping` with a fresh timestamp and logs the acknowledgement payload and round-trip latency in milliseconds.

![Sending an ACK block and reading round-trip latency](media/step2-sio-ack.png)

Note: The socket stays connected across operations, so later `Enter` (`<CR>`) presses send events without a new handshake.

## Workflow 2: Use the Interactive UI Directly

You can connect to a server and send events without a `.sio` file.

1. Type `:SocketIO http://localhost:3000` (or `:SocketIO :3000` for localhost) and press `Enter`.
2. Press `Tab` to move to the `Event` pane and enter an event name.
3. Press `Tab` to move to the `Payload JSON` pane and enter a JSON object.
4. Press `Enter` (`<CR>`) to emit, or press `Ctrl+a` (`<C-a>`) to wait for an acknowledgement.
5. Watch the `Event Log` pane on the right for real-time responses and server events.

![Interactive floating UI with connected status, payload editor, and event log](media/step3-interactive-ui.png)

## Switch Between Views

You can start in a `.sio` file and switch to the full dashboard when you want.

- Press `u` inside the `.sio` live split to open the full interactive UI with the active connection.
- Press `q` inside the interactive UI to close the float windows without a disconnect.
