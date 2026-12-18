local status = require("ui.status")

local project_roots = {
    "~/gameDev",
}

local project_picker = {
    title = "Project Picker",
    format = "text",
    layout = { hidden = { "preview" } },
    show_empty = true,
    finder = function()
        local items = {}
        for _, root in ipairs(project_roots) do
            root = vim.fn.fnamemodify(vim.fs.normalize(root), ":p")
            for name, kind in vim.fs.dir(root) do
                local path = vim.fs.joinpath(root, name)
                if kind == "directory" or (kind == "link" and vim.fn.isdirectory(path) == 1) then
                    items[#items + 1] = { text = path }
                end
            end
        end
        return items
    end,
    confirm = function(picker, item)
        if not item then
            return
        end
        local path = item.text
        if vim.fn.isdirectory(path) ~= 1 then
            vim.notify("Project directory not found: " .. path, vim.log.levels.WARN)
            return
        end

        picker:close()
        local ok, err = pcall(vim.cmd.tcd, { args = { path } })
        if not ok then
            vim.notify(tostring(err), vim.log.levels.ERROR)
        end
    end,
}

local clipboard = function()
    local snacks = require("snacks")
    local hacked = require("hacked.clipboard")

    local custom_finder = function(opts)
        return vim.iter(hacked.list())
            :map(function(yank)
                local header = vim.split(yank.content, "\n")[1]
                return {
                    text = header,
                    value = yank.content,
                    preview = { text = yank.content, ft = yank.ft },
                }
            end)
            :totable()
    end

    local custom_picker_config = {
        layout = "telescope",
        finder = custom_finder,
        format = function(item)
            return { { item.text, "Title" } }
        end,
        preview = "preview", -- Use the default preview function
        actions = {},
        confirm = function(picker, item)
            picker:close()
            if item then
                vim.fn.setreg('"', item.value)
            end
        end,
    }

    snacks.picker.pick("custom_picker", custom_picker_config)
end

--- @type PackSpec
local M = {
    config = function()
        local snacks = require("snacks")
        snacks.setup({
            statuscolumn = {},
            picker = {
                ui_select = true,
                sources = { project_picker = project_picker },
                ignore = { "node_modules" },
                -- override the builtin vscode preset so every picker using it gets a rounded outer border
                layouts = {
                    vscode = {
                        hidden = { "preview" },
                        layout = {
                            backdrop = false,
                            row = 1,
                            width = 0.4,
                            min_width = 80,
                            height = 0.4,
                            border = "rounded",
                            box = "vertical",
                            title = "{title} {live} {flags}",
                            title_pos = "center",
                            { win = "input", height = 1, border = "bottom" },
                            { win = "list", border = "none" },
                            { win = "preview", title = "{preview}", border = "top" },
                        },
                    },
                },
                win = {
                    input = {
                        keys = {
                            ["<c-g>"] = { "grep_selection", mode = { "i", "n" } },
                            ["<m-p>"] = { "focus_preview", mode = { "i", "n" } },
                        },
                    },
                    list = {
                        keys = {
                            ["<m-p>"] = { "focus_preview", mode = { "i", "n" } },
                        },
                    },
                    preview = {
                        keys = {
                            ["<m-i>"] = { "focus_input", mode = { "i", "n" } },
                            ["<m-l>"] = { "focus_list", mode = { "i", "n" } },
                        },
                    },
                },
                actions = {
                    grep_selection = function(pick)
                        local picked = pick:selected({ fallback = false })
                        local items = #picked > 0 and picked or pick:items()
                        local glob = vim.iter(items)
                            :map(function(item)
                                return item.file
                            end)
                            :totable()
                        snacks.picker.grep({ glob = glob, layout = { preset = "sidebar" } })
                    end,
                },
            },
            input = {},
            image = {
                enabled = true,
                doc = {
                    enabled = true,
                    inline = true, -- Render images directly in the buffer at all times
                    float = true, -- Fallback floating window if inline isn't supported
                },
            },
        })

        vim.api.nvim_create_autocmd("User", {
            pattern = "MiniFilesActionRename",
            callback = function(event)
                Snacks.rename.on_rename_file(event.data.from, event.data.to)
            end,
        })

        vim.keymap.set("n", "<leader>ff", function()
            snacks.picker.files({ layout = { hidden = { "preview" } } })
        end)

        vim.keymap.set("n", "<leader>fp", function()
            snacks.picker.project_picker()
        end, { desc = "snacks: project picker" })

        vim.keymap.set("n", "<leader>fe", function()
            snacks.picker.diagnostics({ layout = { preset = "vscode" } })
        end)

        vim.keymap.set("n", "<leader>fg", function()
            snacks.picker.grep({ layout = { hidden = { "preview" } } })
        end)

        vim.keymap.set("n", "<leader>fs", function()
            snacks.picker.lsp_workspace_symbols()
        end)

        vim.keymap.set("n", "<leader>gS", function()
            if status.is_open() then
                status.toggle_split()
            end
            snacks.picker.git_stash({ layout = { preset = "sidebar" } })
        end)

        vim.keymap.set("n", "<leader>fn", function()
            snacks.picker.icons()
        end, { desc = "snacks: find icon" })

        vim.keymap.set("n", "<leader>gi", function()
            if status.is_open() then
                status.toggle_split()
            end
            snacks.picker.git_log_file({ layout = { preset = "sidebar" } })
        end, { desc = "snacks: file history" })

        vim.keymap.set("n", "gD", function()
            if status.is_open() then
                status.toggle_split()
            end
            snacks.picker.lsp_declarations({ layout = { preset = "sidebar" } })
        end, { desc = "snacks: declarations" })

        vim.keymap.set("n", "gr", function()
            snacks.picker.lsp_references({})
        end, { desc = "snacks: references" })

        vim.keymap.set("n", "gi", function()
            snacks.picker.lsp_implementations({
                layout = {
                    preset = "ivy",
                },
            })
        end, { desc = "snacks: implementation" })

        vim.keymap.set("n", "<leader>gD", function()
            if status.is_open() then
                status.toggle_split()
            end
            snacks.picker.git_diff({ layout = { preset = "sidebar" } })
        end, { desc = "snacks: git diff" })

        vim.keymap.set("n", "<leader>fq", function()
            snacks.picker.qflist()
        end)

        vim.keymap.set("n", "gd", function()
            --- @type table<string,table<integer,boolean>>
            local item_ln_set = {}
            snacks.picker.lsp_definitions({
                filter = {
                    filter = function(item, filter)
                        if item_ln_set[item.file] ~= nil and #item.pos > 0 and item_ln_set[item.file][item.pos[1]] then
                            return false
                        elseif item_ln_set[item.file] ~= nil and #item.pos > 0 then
                            item_ln_set[item.file][item.pos[1]] = true
                        else
                            item_ln_set[item.file] = { [item.pos[1]] = true }
                        end

                        if string.match(item.file, "react/index.d.ts") ~= nil then
                            return false
                        end

                        return filter(item)
                    end,
                },
            })
        end, { desc = "snacks: lsp_definitions" })

        vim.keymap.set("n", "<leader>fH", function()
            snacks.picker.highlights({ layout = { preset = "vscode" } })
        end)

        vim.keymap.set("n", "<leader>u", function()
            if status.is_open() then
                status.toggle_split()
            end
            snacks.picker.undo({ layout = { preset = "sidebar" } })
        end)

        vim.keymap.set("n", "<leader>fy", function()
            clipboard()
        end)
    end,
}

return M
