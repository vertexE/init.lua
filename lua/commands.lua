local stream = require("editor.stream")

vim.api.nvim_create_user_command("SpotifyLogin", function()
    require("spotify").setup()
    require("spotify").login()
end, { desc = "Authorize Spotify through browser and save refresh token in Keychain" })

vim.api.nvim_create_user_command("Symbols", "new | put=execute('digraphs')->split('\\n')[1:]", {})

vim.api.nvim_create_user_command("RibbonDiff", function()
    require("vcs.diff").open(false)
end, { desc = "Compare the current file against Git HEAD with ribbons" })

vim.api.nvim_create_user_command("RibbonMerge", function()
    require("vcs.diff").open(true)
end, { desc = "Open the current Git conflict with ribbons" })

vim.api.nvim_create_user_command("RibbonDiffBranch", function(opts)
    require("vcs.diff").open(false, nil, opts.args)
end, { nargs = 1, desc = "Compare the current file at HEAD and a Git branch with ribbons" })

vim.api.nvim_create_user_command("GitStatus", function(opts)
    require("vcs.git_tray").status_tray(opts.args ~= "" and opts.args or nil)
end, { nargs = "?", desc = "Open Git status or list changes between HEAD and a branch" })

vim.api.nvim_create_user_command("Present", function()
    require("present").start()
end, { desc = "Present the current markdown buffer as slides" })

vim.api.nvim_create_user_command("Todo", function()
    require("ui.todo").open()
end, {})

vim.api.nvim_create_user_command("Implement", function(opts)
    local winr = vim.api.nvim_get_current_win()
    stream.start_change_stream(winr, opts.args)
end, { nargs = "?" })

--- create user command for stream stop
vim.api.nvim_create_user_command("ImplementHalt", function()
    stream.stop_change_stream()
end, {})
