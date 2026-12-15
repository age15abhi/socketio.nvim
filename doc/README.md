# Documentation Index

`socketio.nvim` is a Socket.IO client plugin for Neovim. You can send Socket.IO events, wait for acknowledgements, and read live server responses inside your editor.

## Demo Video and Preview

![socketio.nvim demo](media/demo.gif)

Watch the high-definition video file at [demo.webm](media/demo.webm). The animation shows these steps in sequence:

1. Do a check of the installation with `:checkhealth socketio`.
2. Make a starter `.sio` request file with `:SocketIONew`.
3. Send an event with `Enter` (`<CR>`) and read the live response split.
4. Send an acknowledgement request and view round-trip time in milliseconds.
5. Open the full user interface and filter or send events.

## Documentation Guides

| Guide | Contents |
| --- | --- |
| [Installation Guide](installation.md) | System requirements, package managers, agent setup prompts, and health reports |
| [Quick Start](quick-start.md) | First steps to send events and read server responses in one minute |
| [Request Files](sio-files.md) | Syntax, variables, dynamic tokens, headers, and buffer keymaps for `.sio` files |
| [User Interface and Commands](ui-and-commands.md) | Panes, keymaps, filters, history replay, and all 19 Ex commands |
| [Profiles, Settings, and Lua API](profiles-and-api.md) | Global options, `.socketio.json` profiles, statusline support, and Lua functions |

## Built-in Neovim Help

This directory also holds the Vim help manual in [socketio.txt](socketio.txt). Type `:help socketio` inside Neovim to open the built-in reference.
