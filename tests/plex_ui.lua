-- Run from config root: nvim --headless -u NONE -i NONE -l tests/plex_ui.lua
vim.opt.runtimepath:prepend(".")
local api = vim.api

local function equal(expected, actual)
    assert(vim.deep_equal(expected, actual), vim.inspect({ expected = expected, actual = actual }))
end

-- Outside Zellij, Plex stays inert.
vim.env.ZELLIJ, vim.env.ZELLIJ_SESSION_NAME = nil, nil
local plex = require("plex")
assert(not plex.enabled())
plex.setup()
equal(0, vim.fn.exists(":PlexNew"))
package.loaded["plex"] = nil

-- Stub Plex so tests drive tab updates directly.
local publish, opened
package.loaded["plex"] = {
    enabled = function() return true end,
    subscribe_tabs = function(callback)
        publish = callback
        return function() end
    end,
    open_tab = function(tab) opened = tab end,
    tag_tab = function() end,
}
package.loaded["navigation.goto"] = { list = function() return {} end }
package.loaded["mini.icons"] = { get = function() return "f", "Comment" end }

local function tab(id, cwd, command, fields)
    return vim.tbl_extend("force", {
        pane_id = id,
        tab_id = id,
        cwd = cwd,
        directory = vim.fn.fnamemodify(cwd, ":t"),
        command = command,
        raw_command = command,
    }, fields or {})
end

local ui = require("plex.ui")
ui.setup()
local changes = 0
api.nvim_create_autocmd("User", { pattern = "PlexChanged", callback = function() changes = changes + 1 end })
publish({
    tab(1, "/work/nvim", "claude", { raw_command = "/usr/bin/claude --resume", attention = { status = "Working" } }),
    tab(2, "/work/nvim", "npm", { raw_command = "/usr/bin/npm run test" }),
    tab(3, "/work/other", "zsh", { tab_tag = "logs" }),
})
equal(1, changes)
-- Wide characters are measured by display width when truncating.
equal("\u{4e2d}\u{6587}…", require("ui.text").truncate("\u{4e2d}\u{6587}\u{5b57}\u{7b26}", 6))

local function text(row)
    return table.concat(vim.tbl_map(function(chunk) return chunk[1] end, row))
end
local rows, panes = ui.rows(32)
equal({ " \u{f07b}  nvim", "    󰛄  claude", "    \u{f489}  npm run test", " \u{f07b}  other", "    \u{f489}  zsh #logs" },
    vim.tbl_map(text, rows))
equal({ [2] = 1, [3] = 2, [5] = 3 }, vim.tbl_map(function(pane) return pane.pane_id end, panes))
equal("PlexWorking", rows[2][1][2])
equal("PlexWorking", rows[3][1][2]) -- non-agent foreground command
equal("Comment", rows[5][1][2])
local long = ui.rows(10)
assert(vim.fn.strdisplaywidth(text(long[3])) <= 10, text(long[3]))

-- Needs input pulses hot pink, done is solid purple; idle agents and shells stay Comment.
publish({
    tab(5, "/work/a", "claude", { attention = { status = "NeedsYou" } }),
    tab(6, "/work/a", "codex", { attention = { status = "Done" } }),
    tab(7, "/work/a", "claude"),
})
equal({ "PlexNeedsInput", "PlexDone", "Comment" }, vim.tbl_map(function(row) return row[1][2] end,
    vim.list_slice((ui.rows(32)), 2, 4)))
-- Done alone does not animate.
publish({ tab(6, "/work/a", "codex", { attention = { status = "Done" } }) })
local done_fg = api.nvim_get_hl(0, { name = "PlexDone" }).fg
local working_before = api.nvim_get_hl(0, { name = "PlexWorking" }).fg
vim.wait(200)
equal(done_fg, api.nvim_get_hl(0, { name = "PlexDone" }).fg)
equal(working_before, api.nvim_get_hl(0, { name = "PlexWorking" }).fg)
publish({
    tab(1, "/work/nvim", "claude", { raw_command = "/usr/bin/claude --resume", attention = { status = "Working" } }),
    tab(2, "/work/nvim", "npm", { raw_command = "/usr/bin/npm run test" }),
    tab(3, "/work/other", "zsh", { tab_tag = "logs" }),
})

-- Pulsing panes animate by recolouring their group; idle-only tabs stop the timer.
local function pulse_fg() return api.nvim_get_hl(0, { name = "PlexWorking" }).fg end
local first = pulse_fg()
assert(vim.wait(500, function() return pulse_fg() ~= first end), "pulse did not animate")
publish({ tab(3, "/work/other", "zsh") })
vim.wait(100)
local stopped = pulse_fg()
vim.wait(200)
equal(stopped, pulse_fg())
publish({
    tab(1, "/work/nvim", "claude", { raw_command = "/usr/bin/claude --resume", attention = { status = "Working" } }),
    tab(2, "/work/nvim", "npm", { raw_command = "/usr/bin/npm run test" }),
    tab(3, "/work/other", "zsh", { tab_tag = "logs" }),
})

-- Status split renders the plex section and pulses rows in place.
local status = require("ui.status")
status.toggle_split()
local function buffer_text()
    for _, buf in ipairs(api.nvim_list_bufs()) do
        local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
        local joined = table.concat(lines, "\n")
        if joined:find("plex", 1, true) and joined:find("goto", 1, true) then
            return joined, buf
        end
    end
end
local joined, status_buf = buffer_text()
assert(joined:find("plex\n├─", 1, true), joined)
assert(joined:find("│  \u{f07b}  nvim\n│     󰛄  claude", 1, true), joined)
assert(joined:find("│     \u{f489}  npm run test", 1, true), joined)
-- Pulsing recolours a highlight group; plex rows are not rewritten.
local function plex_lines() return api.nvim_buf_get_lines(status_buf, 5, 12, false) end
local before = plex_lines()
vim.wait(200)
equal(before, plex_lines())
publish({ tab(1, "/work/nvim", "claude") })
joined = buffer_text()
assert(not joined:find("npm run test", 1, true), joined)
status.toggle_split()

-- Picker: namu selecta list, rg fuzzy filter; directory rows open their first shown process.
vim.opt.runtimepath:append(vim.fn.stdpath("data") .. "/site/pack/core/opt/namu.nvim")
require("namu").setup({ colorscheme = { enable = false }, ui_select = { enable = false } })
publish({ tab(1, "/work/nvim", "claude"), tab(2, "/work/nvim", "npm", { raw_command = "npm run test" }), tab(3, "/work/other", "zsh") })
local function list()
    for _, w in ipairs(api.nvim_list_wins()) do
        local buf = api.nvim_win_get_buf(w)
        if api.nvim_win_get_config(w).relative ~= "" and api.nvim_buf_line_count(buf) > 1 or
            (api.nvim_win_get_config(w).relative ~= "" and vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1]:find("\u{f07b}", 1, true)) then
            return vim.tbl_map(vim.trim, api.nvim_buf_get_lines(buf, 0, -1, false))
        end
    end
end
-- Selecta watches prompt lines; set them directly rather than simulating typing.
local prompt
local function query(text)
    api.nvim_buf_set_lines(prompt, 0, -1, false, { text })
    vim.wait(100)
end
require("plex.picker").open()
prompt = api.nvim_get_current_buf()
vim.wait(100)
equal({ "\u{f07b}  nvim", "󰛄  claude", "\u{f489}  npm run test", "\u{f07b}  other", "\u{f489}  zsh" }, list())
query("oth")
equal({ "\u{f07b}  other", "\u{f489}  zsh" }, list())
query("npmt")
equal({ "\u{f07b}  nvim", "\u{f489}  npm run test" }, list())
query("NPM") -- smart case: uppercase query is case-sensitive
equal(nil, list())
query("npmt")
-- Cursor sits on the directory row; selecting it opens the first process shown beneath.
vim.fn.maparg("<CR>", "i", false, true).callback()
vim.wait(100)
equal(2, opened.pane_id)

print("Plex UI, status section and picker tests passed")
