-- Shared Plex rendering for status split and picker: directories with one row per process.
local M = {}
local api = vim.api
local attention = require("plex.notify")
local blend = require("color").blend_int
local truncate = require("ui.text").truncate

local shells = { shell = true, sh = true, bash = true, zsh = true, fish = true, nu = true }
local agents = { claude = true, codex = true, gemini = true, opencode = true, aider = true }

local FOLDER_ICON = ""
local WORKTREE_ICON = "󰙅" -- nf-md-file_tree: PlexTree worktree tabs

local groups = {}
-- Pulse group -> base colour: working orange, needs input hot pink. Done is solid purple.
local pulse = { frame = 0, bg = 0, colors = {} }
local timer

-- Shared groups are recoloured per frame, so views never rewrite text to animate.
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
        PlexWorking = hl("MiniIconsOrange").fg or 0xFFAF00,
        PlexNeedsInput = 0xFF4FA3, -- hot pink
    }
    api.nvim_set_hl(0, "PlexWorktree", { link = "MiniIconsGreen", default = true })
    api.nvim_set_hl(0, "PlexDone", { fg = hl("MiniIconsPurple").fg or 0xB875FF })
    set_pulse()
end

--- @return string icon, string hl_group, boolean pulsing
local function process(pane)
    local command = pane.command or "shell"
    local agent = agents[command]
    local state = attention.from_pane(pane).status
    -- Non-agent foreground commands (npm run test, …) count as working; lazygit just sits open.
    local working = state == "working"
        or (state == "idle" and not agent and not shells[command] and command ~= "lazygit")
    local icon = agent and "󰛄" or command == "lazygit" and "" or ""
    local group = "Comment"
    if state == "needs_input" or state == "failed" then
        group = "PlexNeedsInput"
    elseif state == "done" then
        group = "PlexDone"
    elseif working then
        group = "PlexWorking"
    end
    return icon, group, pulse.colors[group] ~= nil
end

local function label(pane)
    local command = pane.command or "shell"
    if agents[command] or not pane.raw_command then
        return command
    end
    -- Keep arguments ("npm run test") but drop the executable's path.
    return command .. (pane.raw_command:match("^%S+(.*)$") or "")
end

--- @param width integer display cells available
--- @return table[] rows vlines, table<integer, table> panes row index -> pane
function M.rows(width)
    local rows, by_row = {}, {}
    for _, group in ipairs(groups) do
        -- Match section headers (" <icon>  <title>"): icon at col 1, name at col 4.
        local header = group.worktree and WORKTREE_ICON or FOLDER_ICON
        rows[#rows + 1] = {
            { " " .. header .. "  ", group.worktree and "PlexWorktree" or "Comment" },
            { truncate(group.directory, width - 4), "Comment" },
        }
        for _, pane in ipairs(group.tabs) do
            local icon, hl = process(pane)
            local tag = pane.tab_tag and truncate(" #" .. pane.tab_tag, math.floor(width / 3)) or ""
            -- Processes sit under the directory name: icon at col 4, name at col 7.
            local name = truncate(label(pane), width - 7 - vim.fn.strdisplaywidth(tag))
            rows[#rows + 1] = { { "    " .. icon .. "  ", hl }, { name }, { tag, "Comment" } }
            by_row[#rows] = pane
        end
    end
    return rows, by_row
end

local function update(tabs)
    groups = {}
    local by_directory, active = {}, false
    for _, pane in ipairs(tabs) do
        local key = pane.worktree and pane.worktree.path or pane.cwd or pane.directory
        if not by_directory[key] then
            by_directory[key] = { directory = pane.directory, worktree = pane.worktree, tabs = {} }
            groups[#groups + 1] = by_directory[key]
        end
        table.insert(by_directory[key].tabs, pane)
        active = active or select(3, process(pane))
    end
    -- Only animate while something is pulsing.
    if active and not timer:is_active() then
        timer:start(0, 50, vim.schedule_wrap(function()
            pulse.frame = pulse.frame + 1
            set_pulse()
        end))
    elseif not active then
        timer:stop()
    end
    api.nvim_exec_autocmds("User", { pattern = "PlexChanged" })
end

function M.setup()
    M.highlights()
    local augroup = api.nvim_create_augroup("user.plex.ui", { clear = true })
    api.nvim_create_autocmd("ColorScheme", { group = augroup, callback = M.highlights })
    if not require("plex").enabled() then
        return
    end
    timer = assert(vim.uv.new_timer())
    local unsubscribe = require("plex").subscribe_tabs(update)
    api.nvim_create_autocmd("VimLeavePre", { group = augroup, once = true, callback = function()
        timer:stop()
        timer:close()
        unsubscribe()
    end })
end

return M
