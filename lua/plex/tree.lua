-- PlexTree: hand a visual selection to Claude in a throwaway worktree tab.
local git_worktree = require("vcs.git_worktree")
local skeleton = require("ui.skeleton")
local zellij = require("plex.zellij")

local M = {}
-- Worktree id -> skeleton drawn over the selection until its work is applied or discarded.
--- @type table<string, ui.Skeleton>
local skeletons = {}

local function clear(wt)
    local s = skeletons[wt.id]
    if s then
        s.stop()
        skeletons[wt.id] = nil
    end
end

local function notify(message, level)
    vim.notify(message, level or vim.log.levels.INFO, { title = "PlexTree" })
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
        notify("PlexTree needs a file buffer", vim.log.levels.WARN)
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
    local name = ("tree:%s@%s"):format(vim.fn.fnamemodify(relpath, ":t"), wt.id)
    skeletons[wt.id] = skeleton.start(bufnr, { line1, line2 }, { label = wt.id })
    zellij.new_command_tab(wt.path, name, { "claude", prompt }, function(tab_err)
        if tab_err then
            clear(wt)
            notify(tab_err.message, vim.log.levels.ERROR)
        end
    end)
end

--- Patch the worktree's changes onto the main repo (3-way merge).
function M.apply(wt)
    -- Nothing to apply yet: keep the skeleton up while Claude is still working.
    local head, err = git_worktree.commit(wt)
    if not head then
        notify(err, vim.log.levels.WARN)
        return
    end
    -- Clear before the reload, even on conflicts, so the markers aren't hidden under pills.
    clear(wt)
    local ok, message = git_worktree.apply(wt)
    notify(message, ok and vim.log.levels.INFO or vim.log.levels.ERROR)
    vim.cmd.checktime({ mods = { silent = true } })
end

--- Diff Claude's commit against the main repo's working tree (gitsigns panel).
--- Working-tree files stay editable, so hunks can be pulled in with :diffget.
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
    require("gitsigns").diff(sha)
end

--- Skeleton for a worktree's selection, if one is drawn.
--- @return ui.Skeleton|nil
function M.skeleton(wt)
    return skeletons[wt.id]
end

--- Close the worktree's tabs, then remove it.
function M.remove(wt, tab_ids)
    if vim.fn.confirm(("Remove worktree %s? Unapplied changes are lost."):format(wt.id), "&Yes\n&No", 2) ~= 1 then
        return
    end
    local pending = #tab_ids
    local function finish()
        local ok, err = git_worktree.remove(wt)
        if ok then
            clear(wt)
        end
        notify(ok and ("Removed worktree " .. wt.id) or vim.trim(err or ""), ok and vim.log.levels.INFO or vim.log.levels.ERROR)
    end
    if pending == 0 then
        return finish()
    end
    for _, id in ipairs(tab_ids) do
        zellij.close_tab(id, function(err)
            if err then
                notify(err.message, vim.log.levels.WARN)
            end
            pending = pending - 1
            if pending == 0 then
                finish()
            end
        end)
    end
end

return M
