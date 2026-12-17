-- Rows shared by the tab menu and the status split: one per tab, its panes beneath.
local M = {}
local api = vim.api
local blend = require("color").blend_int
local truncate = require("ui.text").truncate

local TAB_ICON = "󰓩" -- nf-md-tab
local WORKTREE_ICON = "󰙅" -- nf-md-file_tree
local AGENT_ICON = "󰛄" -- nf-md-asterisk
local GIT_ICON = "\u{e65d}" -- nf-seti-git
local SHELL_ICON = "\u{f489}" -- nf-oct-terminal

-- OSC 7501 state -> label and highlight group.
local statuses = {
    working = { "working", "ZellijWorking" },
    blocked = { "needs input", "ZellijNeedsInput" },
    error = { "failed", "ZellijNeedsInput" },
    done = { "done", "ZellijDone" },
    idle = { "idle", "Comment" },
}

-- Pulse group -> base colour: working orange, blocked hot pink. Done is solid purple.
local pulse = { frame = 0, bg = 0, colors = {} }
local timer

-- Groups are recoloured per frame, so views never rewrite text to animate.
local function set_pulse()
    local breath = (math.sin(pulse.frame * math.pi / 20) + 1) / 2 -- two-second cycle at 50 ms
    for group, color in pairs(pulse.colors) do
        api.nvim_set_hl(0, group, { fg = blend(color, pulse.bg, 0.25 + 0.75 * breath) })
    end
end

function M.highlights()
    local function hl(name)
        return api.nvim_get_hl(0, { name = name, link = false })
    end
    pulse.bg = hl("Normal").bg or 0x000000
    pulse.colors = {
        ZellijWorking = hl("MiniIconsOrange").fg or 0xFFAF00,
        ZellijNeedsInput = 0xFF4FA3, -- hot pink
    }
    api.nvim_set_hl(0, "ZellijWorktree", { link = "MiniIconsGreen", default = true })
    api.nvim_set_hl(0, "ZellijDone", { fg = hl("MiniIconsPurple").fg or 0xB875FF })
    set_pulse()
end

local function tab_row(tab, width)
    return {
        { " " .. (tab.worktree and WORKTREE_ICON or TAB_ICON) .. "  ", tab.worktree and "ZellijWorktree" or "Comment" },
        { truncate(tab.name, width - 4), "Title" },
    }
end

local function pane_row(pane, width, detail)
    local label, group = unpack(statuses[pane.status] or { nil, "Comment" })
    if pane.exited then
        label = "exited"
    end
    local icon = pane.agent and AGENT_ICON or pane.command == "lazygit" and GIT_ICON or SHELL_ICON
    local row = { { "    " .. icon .. "  ", group }, { truncate(pane.command, width - 7) } }
    local used = 7 + api.nvim_strwidth(row[2][1])
    local function append(text, hl)
        if text and width - used > 4 then
            text = truncate(text, width - used - 2)
            used = used + 2 + api.nvim_strwidth(text)
            row[#row + 1] = { "  " .. text, hl }
        end
    end
    append(label, group)
    if detail and pane.agent then
        append(pane.message or pane.title, "Comment")
    end
    return row
end

--- @param tabs zellij.Tab[]
--- @param width integer display cells available
--- @param detail? boolean follow an agent's status with its message
--- @return { row: table[], tab: zellij.Tab, pane?: zellij.Pane }[]
function M.rows(tabs, width, detail)
    local rows = {}
    for _, tab in ipairs(tabs) do
        rows[#rows + 1] = { row = tab_row(tab, width), tab = tab }
        for _, pane in ipairs(tab.panes) do
            rows[#rows + 1] = { row = pane_row(pane, width, detail), tab = tab, pane = pane }
        end
    end
    return rows
end

-- Only animate while something on screen is pulsing.
local function animate()
    local state = require("zellij.state")
    local active = state.watching() and vim.iter(state.tabs()):any(function(tab)
        return vim.iter(tab.panes):any(function(pane)
            return pane.status and pulse.colors[statuses[pane.status] and statuses[pane.status][2]] ~= nil
        end)
    end)
    if active and not timer:is_active() then
        timer:start(0, 50, vim.schedule_wrap(function()
            pulse.frame = pulse.frame + 1
            set_pulse()
        end))
    elseif not active then
        timer:stop()
    end
end

function M.setup()
    M.highlights()
    timer = timer or assert(vim.uv.new_timer())
    local group = api.nvim_create_augroup("user.zellij.ui", { clear = true })
    api.nvim_create_autocmd("ColorScheme", { group = group, callback = M.highlights })
    api.nvim_create_autocmd("User", { group = group, pattern = "ZellijChanged", callback = animate })
end

return M
