-- Throwaway worktrees for agents: current HEAD + staged changes, diffed back as a patch.
local git = require("vcs.git_common")
local ids = require("ids")

local M = {}

local CACHE = ".agent-cache"
-- Subject of the commit holding the staged changes a worktree starts from.
local STAGED = "chore: in-progress changes"

--- @class vcs.Worktree
--- @field id string
--- @field root string main repo root
--- @field path string worktree checkout

local function patches_dir(root)
    return vim.fs.joinpath(root, CACHE, "patches")
end

--- Recognise a worktree from any path inside it (e.g. a pane's cwd).
--- @return vcs.Worktree|nil
function M.parse(path)
    local root, id = (path or ""):match("^(.-)/%.agent%-cache/worktrees/([^/]+)")
    if root and root ~= "" then
        return { id = id, root = root, path = vim.fs.joinpath(root, CACHE, "worktrees", id) }
    end
end

--- @param opts? { env?: table<string, string>, stdin?: string }
local function run(cmd, cwd, raw, opts)
    local result = vim.system(cmd, vim.tbl_extend("force", { cwd = cwd, text = true }, opts or {})):wait()
    if result.code ~= 0 then
        return nil, vim.trim(result.stderr ~= "" and result.stderr or result.stdout or "")
    end
    return raw and (result.stdout or "") or vim.trim(result.stdout or "")
end

--- Where the agent's commits start: the fork point with the main repo's HEAD, past our
--- staged-changes commit when there is one.
--- @return string|nil sha, string|nil err
function M.base(wt)
    local main, err = run({ "git", "rev-parse", "HEAD" }, wt.root)
    if not main then
        return nil, err
    end
    local fork, fork_err = run({ "git", "merge-base", "HEAD", main }, wt.path)
    if not fork then
        return nil, fork_err
    end
    local first = run({ "git", "rev-list", "--reverse", "--first-parent", "--format=%s", fork .. "..HEAD" }, wt.path) or ""
    local sha, subject = first:match("^commit (%x+)\n([^\n]*)")
    return subject == STAGED and sha or fork
end

--- The agent's latest commit, once it has committed anything past the base.
--- @return string|nil head, string|nil base_or_err
function M.commit(wt)
    local base, err = M.base(wt)
    if not base then
        return nil, err
    end
    local head, head_err = run({ "git", "rev-parse", "HEAD" }, wt.path)
    if not head then
        return nil, head_err
    end
    if head == base then
        return nil, "Claude has not committed in worktree " .. wt.id .. " yet"
    end
    return head, base
end

--- Snapshot the main repo's files on disk, for the paths the agent changed, as a dangling
--- commit. Works in a scratch index, so the real index and branches are left alone.
--- @return string|nil sha, string[]|string paths_or_err
function M.snapshot(wt)
    local head, base = M.commit(wt)
    if not head then
        return nil, base
    end
    local names, names_err = run({ "git", "diff", "--name-only", "--no-renames", "-z", base, head }, wt.path, true)
    if not names then
        return nil, names_err
    end
    if names == "" then
        return nil, "no changes in worktree"
    end
    local index = vim.fn.tempname()
    local env = { GIT_INDEX_FILE = index }
    local function build()
        local _, err = run({ "git", "read-tree", "HEAD" }, wt.root, false, { env = env })
        if err then
            return nil, err
        end
        -- Paths are repo-relative; ones missing on disk are dropped from the index.
        _, err = run({ "git", "update-index", "--add", "--remove", "--replace", "-z", "--stdin" }, wt.root, false,
            { env = env, stdin = names })
        if err then
            return nil, err
        end
        local tree, tree_err = run({ "git", "write-tree" }, wt.root, false, { env = env })
        if not tree then
            return nil, tree_err
        end
        return run({ "git", "commit-tree", tree, "-p", "HEAD", "-m", "working tree" }, wt.root)
    end
    local sha, err = build()
    vim.fn.delete(index)
    if not sha then
        return nil, err
    end
    return sha, vim.split(names, "\0", { plain = true, trimempty = true })
end

--- Create a detached worktree at HEAD and commit the staged changes into it, so the
--- agent's work is everything it commits after that. Nothing staged is fine.
--- @return vcs.Worktree|nil, string|nil
function M.create()
    local ok_root, root = git.git_absolute_root_path()
    if not ok_root then
        return nil, root
    end
    -- Inside a worktree already: branch off the main repo, not the worktree.
    root = (M.parse(root) or { root = root }).root

    local id = ids.uuidv4():sub(1, 8):lower()
    local wt = { id = id, root = root, path = vim.fs.joinpath(root, CACHE, "worktrees", id) }
    vim.fn.mkdir(vim.fs.dirname(wt.path), "p")

    local ok_add, add_err = git.git_worktree_add(wt.path, { running_dir = root })
    if not ok_add then
        return nil, add_err
    end

    local function fail(err)
        git.git_worktree_remove(wt.path, { running_dir = root, force = true })
        return nil, err
    end

    local base = vim.fs.joinpath(patches_dir(root), id .. ".base.patch")
    local has_base, base_out = git.git_staged_diff_to_patch(base, { running_dir = root })
    if not has_base and #base_out > 0 then
        return fail(base_out)
    end
    if has_base then
        local steps = {
            function() return git.git_apply(base, { running_dir = wt.path }) end,
            function() return git.git_add_all({ running_dir = wt.path }) end,
            function()
                return git.git_commit(STAGED, { running_dir = wt.path, no_verify = true })
            end,
        }
        for _, step in ipairs(steps) do
            local ok, err = step()
            if not ok then
                return fail(err)
            end
        end
    end
    return wt
end

--- Write the agent's commits (base..HEAD) to a patch. Uncommitted work is left out.
--- @return string|nil patch path, string|nil err
function M.patch(wt)
    local head, base = M.commit(wt)
    if not head then
        return nil, base
    end
    local diff, diff_err = run({ "git", "diff", "--binary", base, head }, wt.path, true)
    if not diff then
        return nil, diff_err
    end
    if diff == "" then
        return nil, "no changes in worktree"
    end
    local patch = vim.fs.joinpath(patches_dir(wt.root), wt.id .. ".patch")
    vim.fn.mkdir(patches_dir(wt.root), "p")
    local file = assert(io.open(patch, "wb"))
    file:write(diff)
    file:close()
    return patch
end

--- Patch the worktree's changes onto the main repo with a 3-way merge.
--- @return boolean ok, string message
function M.apply(wt)
    local patch, err = M.patch(wt)
    if not patch then
        return false, err
    end
    local ok, out = git.git_apply(patch, { running_dir = wt.root })
    return ok, vim.trim(out) ~= "" and vim.trim(out) or "applied " .. vim.fn.fnamemodify(patch, ":t")
end

--- Remove the worktree, discarding anything not applied. Patches are kept.
--- @return boolean ok, string|nil err
function M.remove(wt)
    local ok, err = git.git_worktree_remove(wt.path, { running_dir = wt.root, force = true })
    return ok, not ok and err or nil
end

return M
