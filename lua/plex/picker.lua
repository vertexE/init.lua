-- Centered float listing Plex directories and processes; picking one focuses its Zellij tab.
local M = {}
local api = vim.api
local plex = require("plex")
local ui = require("plex.ui")

local keys = "neiotsra"
local WIDTH = 48
local namespace = api.nvim_create_namespace("user.plex.picker")
-- panes: buffer row -> pane; rows: process rows in order (directory headers excluded).
local state = { bufnr = -1, winr = -1, panes = {}, rows = {} }

local function active()
    return api.nvim_win_is_valid(state.winr) and api.nvim_buf_is_valid(state.bufnr)
end

local function close()
    if api.nvim_win_is_valid(state.winr) then
        api.nvim_win_close(state.winr, true)
    end
end

local function draw()
    if not active() then
        return
    end
    local current = state.panes[api.nvim_win_get_cursor(state.winr)[1]]
    current = current and current.pane_id
    local rows, panes = ui.rows(WIDTH - 6)
    if #rows == 0 then
        rows = { { { " No Plex tabs", "Comment" } } }
    end
    state.panes, state.rows = panes, vim.tbl_keys(panes)
    table.sort(state.rows)
    vim.bo[state.bufnr].modifiable = true
    api.nvim_buf_clear_namespace(state.bufnr, namespace, 0, -1)
    require("ui.extmarks").write_vlines_as_content(state.bufnr, namespace, rows)
    vim.bo[state.bufnr].modifiable = false
    local cursor
    for i, row in ipairs(state.rows) do
        if i <= #keys then
            api.nvim_buf_set_extmark(state.bufnr, namespace, row - 1, 0, {
                virt_text = { { "󱁐 " .. keys:sub(i, i), "Comment" } },
                virt_text_pos = "right_align",
            })
        end
        if panes[row].pane_id == current then
            cursor = row
        end
    end
    api.nvim_win_set_config(state.winr, {
        relative = "editor",
        width = WIDTH,
        height = math.min(#rows, math.max(1, vim.o.lines - 4)),
        row = math.floor((vim.o.lines - #rows) / 2),
        col = math.floor((vim.o.columns - WIDTH) / 2),
    })
    api.nvim_win_set_cursor(state.winr, { cursor or state.rows[1] or 1, 0 })
end

-- Keep the cursor on process rows, skipping directory headers.
local function move(delta)
    local rows = state.rows
    if #rows == 0 then
        return
    end
    local line = api.nvim_win_get_cursor(state.winr)[1]
    local index = 1
    for i, row in ipairs(rows) do
        if row == line then
            index = i
        end
    end
    api.nvim_win_set_cursor(state.winr, { rows[(index - 1 + delta) % #rows + 1], 0 })
end

local function choose(pane)
    if pane then
        close()
        plex.open_tab(pane)
    end
end

local function selected()
    return state.panes[api.nvim_win_get_cursor(state.winr)[1]]
end

function M.open()
    if active() then
        api.nvim_set_current_win(state.winr)
        return
    end
    local floats = require("ui.floats")
    state.bufnr, state.winr = floats.open({
        title = " plex ",
        width = WIDTH,
        height = 1,
        close_on_q = false,
        bo = { buflisted = false, bufhidden = "wipe" },
        wo = { wrap = false },
    })
    floats.highlight_selection(state.winr)
    -- highlight_selection sets winhighlight to CursorLine only; keep the menu colours too.
    vim.wo[state.winr].winhighlight = "Normal:MenuNormal,NormalFloat:MenuNormal,FloatBorder:MenuBorder,"
        .. vim.wo[state.winr].winhighlight
    local function map(lhs, callback)
        vim.keymap.set("n", lhs, callback, { buffer = state.bufnr, silent = true, nowait = true })
    end
    map("j", function() move(1) end)
    map("k", function() move(-1) end)
    map("<CR>", function() choose(selected()) end)
    for i = 1, #keys do
        map("<leader>" .. keys:sub(i, i), function() choose(state.panes[state.rows[i]]) end)
    end
    map(",t", function()
        local pane = selected()
        if pane then
            close()
            plex.tag_tab(pane)
        end
    end)
    for _, lhs in ipairs({ "<Esc>", "<C-t>", "q" }) do
        map(lhs, close)
    end
    local group = api.nvim_create_augroup("user.plex.picker", { clear = true })
    api.nvim_create_autocmd("User", { group = group, pattern = "PlexChanged", callback = draw })
    api.nvim_create_autocmd("VimResized", { group = group, callback = draw })
    api.nvim_create_autocmd("WinLeave", { group = group, buffer = state.bufnr, once = true, callback = function()
        vim.schedule(close)
    end })
    api.nvim_create_autocmd("BufWipeout", { group = group, buffer = state.bufnr, once = true, callback = function()
        api.nvim_clear_autocmds({ group = group })
    end })
    draw()
end

return M
