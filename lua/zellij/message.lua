local api = vim.api

local M = {}

local function xml_escape(value)
    return (value:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"):gsub('"', "&quot;"))
end

local function file_path(buf)
    if vim.bo[buf].buftype == "" then
        local path = api.nvim_buf_get_name(buf)
        if path ~= "" then
            return xml_escape(path)
        end
    end
end

local function editor_context()
    local context = { "<editor_context>", "  <open_files>" }
    for _, buf in ipairs(api.nvim_list_bufs()) do
        if api.nvim_buf_is_loaded(buf) and vim.bo[buf].buflisted then
            local path = file_path(buf)
            if path then
                context[#context + 1] = "    <file>" .. path .. "</file>"
            end
        end
    end
    context[#context + 1] = "  </open_files>"

    local path = file_path(api.nvim_get_current_buf())
    local line, col = unpack(api.nvim_win_get_cursor(0))
    local file = path and (' file="%s"'):format(path) or ""
    context[#context + 1] = ('  <cursor%s line="%d" column="%d" />'):format(file, line, col + 1)
    context[#context + 1] = "</editor_context>"
    return table.concat(context, "\n")
end

--- Send every code comment to an agent's pane, then clear them.
--- @param pane { id: integer, name: string }
function M.send(pane)
    local comments = require("editor.comments")
    local text, count = comments.format()
    require("zellij.cli").send_message(pane.id, text .. "\n\n" .. editor_context(), function(_, err)
        if err then
            vim.notify(err, vim.log.levels.WARN, { title = "Zellij" })
            return
        end
        comments.clear()
        vim.notify(("Sent %d comments to %s"):format(count, pane.name), vim.log.levels.INFO, { title = "Zellij" })
    end)
end

return M
