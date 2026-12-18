-- Worktree agents: hand a visual selection to Claude in a throwaway worktree tab.
local git_worktree = require("vcs.git_worktree")
local agent_line = require("zellij.agent_line")
local cli = require("zellij.cli")
local state = require("zellij.state")

local M = {}
-- Worktree id -> status line above the selection until its work is applied or discarded.
--- @type table<string, { line: zellij.AgentLine, seen?: boolean, started?: boolean }>
local agents = {}
local unwatch -- polling runs while any line is up

local function clear(wt)
    local agent = agents[wt.id]
    if agent then
        agent.line.stop()
        agents[wt.id] = nil
    end
    if unwatch and not next(agents) then
        unwatch()
        unwatch = nil
    end
end

local statuses = { working = "working", blocked = "needs input", error = "needs input", done = "completed" }

--- Follow each agent's tab; closing the tab drops its line.
local function sync()
    local panes = {}
    for _, tab in ipairs(state.tabs()) do
        if tab.worktree then
            panes[tab.worktree.id] = vim.iter(tab.panes):find(function(pane) return pane.agent end) or {}
        end
    end
    for id, agent in pairs(agents) do
        local pane = panes[id]
        if pane then
            agent.seen = true
            local status = statuses[pane.status]
            -- Idle means still starting up until the agent has reported work, finished after.
            if status then
                agent.started = true
            elseif agent.started and agent.line.status == "working" then
                status = "completed"
            end
            if status then
                agent.line.set_status(status)
            end
        elseif agent.seen then
            clear({ id = id })
        end
    end
end

vim.api.nvim_create_autocmd("User", {
    group = vim.api.nvim_create_augroup("user.zellij.tree", { clear = true }),
    pattern = "ZellijChanged",
    callback = sync,
})

local function notify(message, level)
    vim.notify(message, level or vim.log.levels.INFO, { title = "Worktree agent" })
end

local RULES = [[
- fill in the selected code to the best of your ability; use the surrounding code and codebase to inform it
- explore where you need to; if something is unknown, leave a comment where you are unsure and keep working
- choose the simplest approach that solves the problem; only modify what the request needs
- when the work is complete, stage everything and create a single commit with a short message describing it]]

--- @return string
function M.prompt(relpath, line1, line2, filetype, lines)
    local fence = "```"
    while table.concat(lines, "\n"):find(fence, 1, true) do
        fence = fence .. "`"
    end
    return table.concat({
        ("Fill in the selected code in @%s (lines %d-%d)."):format(relpath, line1, line2),
        "",
        ('<selection file="%s" lines="%d-%d">'):format(relpath, line1, line2),
        fence .. (filetype or ""),
        table.concat(lines, "\n"),
        fence,
        "</selection>",
        "",
        "<rules>",
        RULES,
        "</rules>",
    }, "\n")
end

--- Create a worktree (HEAD + staged changes) and open Claude on the selection in a new tab.
function M.run(bufnr, line1, line2)
    local file = vim.api.nvim_buf_get_name(bufnr)
    if vim.bo[bufnr].buftype ~= "" or file == "" then
        notify("Worktree agents need a file buffer", vim.log.levels.WARN)
        return
    end
    local wt, err = git_worktree.create()
    if not wt then
        notify("Worktree failed: " .. vim.trim(err or ""), vim.log.levels.ERROR)
        return
    end
    local real = vim.uv.fs_realpath(file) or file
    local relpath = vim.fs.relpath(vim.uv.fs_realpath(wt.root) or wt.root, real) or vim.fn.fnamemodify(file, ":.")
    local lines = vim.api.nvim_buf_get_lines(bufnr, line1 - 1, line2, false)
    local prompt = M.prompt(relpath, line1, line2, vim.bo[bufnr].filetype, lines)
    local name = ("%s@%s"):format(vim.fn.fnamemodify(relpath, ":t"), wt.id)
    agents[wt.id] = { line = agent_line.start(bufnr, { line1, line2 }) }
    unwatch = unwatch or state.watch()
    cli.new_tab(name, wt.path, { command = { "claude", prompt }, focus = false }, function(_, tab_err)
        if tab_err then
            clear(wt)
            notify(tab_err, vim.log.levels.ERROR)
        end
    end)
end

--- Patch the worktree's changes onto the main repo (3-way merge).
function M.apply(wt)
    -- Nothing to apply yet: keep the line up while Claude is still working.
    local head, err = git_worktree.commit(wt)
    if not head then
        notify(err, vim.log.levels.WARN)
        return
    end
    -- Clear before the reload, even on conflicts, so the line doesn't outlive the selection.
    clear(wt)
    local ok, message = git_worktree.apply(wt)
    notify(message, ok and vim.log.levels.INFO or vim.log.levels.ERROR)
    vim.cmd.checktime({ mods = { silent = true } })
end

--- Diff the main repo's files (left) against Claude's commit (right) in the gitsigns panel,
--- limited to the files Claude changed. Gitsigns only puts commits on the left, so that side
--- is a read-only snapshot of what's on disk.
function M.diff(wt)
    local sha, err = git_worktree.commit(wt)
    if not sha then
        notify(err, vim.log.levels.WARN)
        return
    end
    -- Gitsigns resolves the repo from the current buffer, falling back to cwd.
    local name = vim.bo.buftype == "" and vim.api.nvim_buf_get_name(0) or ""
    local here = vim.fs.root(name ~= "" and name or vim.fn.getcwd(), ".git")
    local real = function(path) return path and vim.uv.fs_realpath(path) or path end
    if real(here) ~= real(wt.root) then
        notify("Open a file in " .. vim.fn.fnamemodify(wt.root, ":~") .. " to diff worktree " .. wt.id, vim.log.levels.WARN)
        return
    end
    local snapshot, paths = git_worktree.snapshot(wt)
    if not snapshot then
        notify(paths, vim.log.levels.ERROR)
        return
    end
    local pathspecs = vim.tbl_map(function(path) return ":(top,literal)" .. path end, paths)
    require("gitsigns").diff(snapshot .. ".." .. sha, pathspecs)
end

--- Status line above a worktree's selection, if one is drawn.
--- @return zellij.AgentLine|nil
function M.line(wt)
    return agents[wt.id] and agents[wt.id].line
end

--- Close the worktree's tab, then remove it.
function M.remove(wt, tab_id)
    if vim.fn.confirm(("Remove worktree %s? Unapplied changes are lost."):format(wt.id), "&Yes\n&No", 2) ~= 1 then
        return
    end
    cli.close_tab(tab_id, function(_, close_err)
        if close_err then
            notify(close_err, vim.log.levels.WARN)
        end
        local ok, err = git_worktree.remove(wt)
        if ok then
            clear(wt)
        end
        notify(ok and ("Removed worktree " .. wt.id) or vim.trim(err or ""), ok and vim.log.levels.INFO or vim.log.levels.ERROR)
    end)
end

return M
