-- The session's tabs and panes. Zellij has no event stream, so `list-panes` is polled, but
-- only while something on screen is watching. Changes fire the `ZellijChanged` User event.
local cli = require("zellij.cli")
local git_worktree = require("vcs.git_worktree")

local M = {}

local POLL_MS = 1000
local agents = { claude = true, codex = true, gemini = true, opencode = true, aider = true }

--- @class zellij.Pane
--- @field id integer
--- @field command string
--- @field agent boolean
--- @field exited boolean
--- @field floating boolean
--- @field title? string
--- @field status? "working"|"blocked"|"done"|"error"|"idle" reported over OSC 7501
--- @field message? string text sent along with the status

--- @class zellij.Tab
--- @field id integer
--- @field name string
--- @field position integer
--- @field current boolean holds this nvim
--- @field worktree? vcs.Worktree set on worktree agent tabs
--- @field panes zellij.Pane[]

local tabs = {} --- @type zellij.Tab[]
local watchers = 0
local timer
local polling = false
-- Pane id -> last known cwd; Zellij forgets it once the command exits.
local cwds = {}

local function flatten(text)
    text = text and vim.trim((text:gsub("[%c%s]+", " ")))
    return text ~= "" and text or nil
end

local function to_pane(raw)
    local line = raw.pane_command or raw.terminal_command or ""
    local command = vim.fn.fnamemodify(line:match("%S+") or "shell", ":t"):gsub("^%-", "")
    local report = not raw.exited and raw.program_status and raw.program_status[1] or nil
    return {
        id = raw.id,
        command = command,
        agent = agents[command] or report ~= nil,
        exited = raw.exited == true,
        floating = raw.is_floating == true,
        title = flatten(raw.title),
        status = report and report.state:lower(),
        message = report and (flatten(report.msg) or flatten(report.title)),
    }
end

--- Group `list-panes` records by tab. Exposed for tests.
--- @return zellij.Tab[]
function M.parse(raw_panes)
    local home = tonumber(vim.env.ZELLIJ_PANE_ID)
    local by_id, result, first, seen = {}, {}, {}, {}
    for _, raw in ipairs(raw_panes) do
        if not raw.is_plugin then
            local tab = by_id[raw.tab_id]
            if not tab then
                tab = { id = raw.tab_id, name = raw.tab_name, position = raw.tab_position, current = false, panes = {} }
                by_id[raw.tab_id] = tab
                result[#result + 1] = tab
            end
            tab.current = tab.current or raw.id == home
            seen[raw.id] = raw.pane_cwd or cwds[raw.id]
            first[tab] = math.min(first[tab] or raw.id, raw.id)
            -- Suppressed panes are hidden behind another one (e.g. an open scrollback editor).
            if raw.is_selectable and not raw.is_suppressed then
                table.insert(tab.panes, to_pane(raw))
            end
        end
    end
    cwds = seen
    for _, tab in ipairs(result) do
        -- The pane a tab was opened with decides, so a shell that wanders into a worktree doesn't
        -- turn its tab into one. This nvim's tab never counts: removing it would kill nvim.
        tab.worktree = not tab.current and git_worktree.parse(cwds[first[tab]]) or nil
    end
    table.sort(result, function(a, b) return a.position < b.position end)
    return result
end

--- @return zellij.Tab[]
function M.tabs()
    return tabs
end

function M.watching()
    return watchers > 0
end

local function changed()
    vim.api.nvim_exec_autocmds("User", { pattern = "ZellijChanged" })
end

--- Re-read the session; callback(tabs) or callback(nil, message).
function M.refresh(callback)
    cli.panes(function(raw, err)
        if raw then
            local fresh = M.parse(raw)
            if not vim.deep_equal(fresh, tabs) then
                tabs = fresh
                changed()
            end
        end
        if callback then
            callback(raw and tabs, err)
        end
    end)
end

--- Keep the tabs fresh until the returned function is called.
--- @return fun() unwatch
function M.watch()
    watchers = watchers + 1
    if watchers == 1 then
        timer = assert(vim.uv.new_timer())
        timer:start(0, POLL_MS, vim.schedule_wrap(function()
            if polling or watchers == 0 then
                return
            end
            polling = true
            M.refresh(function() polling = false end)
        end))
    end
    local done = false
    return function()
        if done then
            return
        end
        done = true
        watchers = watchers - 1
        if watchers == 0 then
            timer:stop()
            timer:close()
            changed() -- lets the pulse stop
        end
    end
end

return M
