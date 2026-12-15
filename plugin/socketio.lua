if vim.g.loaded_socketio_nvim == 1 then
  return
end
vim.g.loaded_socketio_nvim = 1

vim.filetype.add({
  extension = {
    sio = "socketio",
    socketio = "socketio",
  },
})

local sio = require("socketio")
sio.create_commands()
sio._create_autocmds()
