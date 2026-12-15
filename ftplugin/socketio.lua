if vim.b.did_ftplugin then
  return
end
vim.b.did_ftplugin = 1

require("socketio.sio_file").attach_buffer(0)

vim.b.undo_ftplugin = "setl commentstring<"
