--- @type PackSpec
local M = {
    config = function()
        require("obsidian").setup({
            legacy_commands = false, -- only the `:Obsidian <subcommand>` form
            workspaces = {
                { name = "vault", path = "~/vault" },
                { name = "nvim", path = "~/.config/nvim/docs" },
            },
            -- render markdown should render, not obsidian
            ui = { enabled = false },
        })
    end,
}

return M
