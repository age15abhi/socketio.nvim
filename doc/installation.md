# Installation Guide

You can install `socketio.nvim` in Neovim on Windows, Linux, or macOS. After setup, the plugin works across all your projects without extra project configuration.

## System Requirements

Your system must have these tools installed before you start:

- Neovim version 0.10 or newer
- Node.js version 18 or newer
- The `npm` package tool on your system `PATH`

## Install with lazy.nvim

Add `socketio.nvim` to your `lazy.nvim` configuration to install the plugin and the Node.js bridge together.

### Minimal Setup

Put this specification in your `lazy.nvim` plugin directory:

```lua
{
  "age15abhi/socketio.nvim",
  build = "cd bridge && npm install",
  opts = {},
}
```

### Setup with Keymaps

You can add keymaps in the plugin specification for quick daily access. First make sure that your `<leader>i` keys (where `<leader>` is your Neovim leader key) have no conflict in your configuration.

```lua
{
  "age15abhi/socketio.nvim",
  build = "cd bridge && npm install",
  lazy = false,
  opts = {},
  keys = {
    { "<leader>io", "<cmd>SocketIOToggle<cr>", desc = "Socket.IO toggle UI" },
    { "<leader>in", "<cmd>SocketIONew<cr>", desc = "Socket.IO new request file" },
    { "<leader>ir", "<cmd>SocketIORun<cr>", desc = "Socket.IO send current block" },
    { "<leader>ic", "<cmd>SocketIOConnect<cr>", desc = "Socket.IO connect" },
    { "<leader>id", "<cmd>SocketIODisconnect<cr>", desc = "Socket.IO disconnect" },
    { "<leader>ip", "<cmd>SocketIOProfiles<cr>", desc = "Socket.IO show profiles" },
  },
}
```

### Sync the Plugin

1. Save your configuration file.
2. Start Neovim or enter `:Lazy sync` inside Neovim.
3. Wait for `lazy.nvim` to clone the repository and complete `cd bridge && npm install`.

## Install with vim-plug

1. Add this line between `plug#begin()` and `plug#end()` in your Neovim configuration:

```vim
Plug 'age15abhi/socketio.nvim', { 'do': 'cd bridge && npm install' }
```

2. Reload your Neovim configuration.
3. Enter `:PlugInstall` inside Neovim.

## Manual Package Install

You can install the plugin without a plugin manager through the native Neovim `pack` directory.

### Linux and macOS

1. Open a terminal and clone the repository:

```bash
git clone https://github.com/age15abhi/socketio.nvim.git \
  ~/.local/share/nvim/site/pack/plugins/start/socketio.nvim
```

2. Install the Node.js bridge packages:

```bash
cd ~/.local/share/nvim/site/pack/plugins/start/socketio.nvim/bridge
npm install
```

### Windows PowerShell

1. Open PowerShell and clone the repository:

```powershell
$dest = "$env:LOCALAPPDATA\nvim-data\site\pack\plugins\start\socketio.nvim"
git clone https://github.com/age15abhi/socketio.nvim.git $dest
```

2. Install the Node.js bridge packages:

```powershell
Set-Location "$dest\bridge"
npm install
```

## AI Agent Install Prompts

If you use an AI agent, give it the prompt for your platform. Look at the [root README](../README.md) for prompts for Windows, Linux, and macOS.

## Bridge Dependency Management

The plugin uses `socket.io-client` in the `bridge` folder to talk with Socket.IO servers. If the `node_modules` folder is absent when you connect, the plugin shows a prompt to install it.

1. If bridge packages are absent, enter `:SocketIOInstall` inside Neovim.
2. Wait for `npm install` to complete.

Note: You can set the `bridge.auto_install` option to `true`, `false`, or `"prompt"` in your plugin options.

## Health Report

Start the built-in health tool after setup to make sure that each component works.

1. Open Neovim.
2. Type `:checkhealth socketio` and press `Enter`.
3. Look at the report and make sure that all six items show `OK`.

![Health check output showing six passing checks](media/step0-health.png)

The health report examines these six items:

- Neovim version 0.10 or newer
- The `node` binary version 18 or newer
- Availability of `npm`
- Presence of the `bridge/index.js` script
- Installation of `socket.io-client` inside `bridge/node_modules`
- A live bridge process startup and `ping` / `pong` message exchange

## Problem Resolution

If `:checkhealth socketio` reports an error, do the steps below for your problem.

### Node.js Not Found

1. Install Node.js 18 or newer on your machine.
2. Add the Node.js folder to your `PATH`, or set `bridge.node` to the full file path in `setup()`.

### Bridge Dependencies Missing

1. Enter `:SocketIOInstall` inside Neovim.
2. If you are behind a proxy, open the `bridge` folder in a terminal and enter `npm install`.

### Bridge Startup Timeout

1. Make sure that no firewall blocks `node` child processes.
2. If your system starts Node.js slowly, increase `bridge.startup_timeout` in `setup()`.
