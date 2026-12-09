-- Run from config root: nvim --headless -u NONE -i NONE -l tests/plex_tree.lua
vim.opt.runtimepath:prepend(".")

local function equal(expected, actual)
    assert(vim.deep_equal(expected, actual), vim.inspect({ expected = expected, actual = actual }))
end

local function sh(cmd, cwd)
    local result = vim.system(cmd, { cwd = cwd, text = true }):wait()
    assert(result.code == 0, table.concat(cmd, " ") .. ": " .. (result.stderr or ""))
    return vim.trim(result.stdout or "")
end

local function read(path)
    return table.concat(vim.fn.readfile(path), "\n")
end

-- Scratch repo with a committed file and a staged edit.
local repo = vim.uv.fs_realpath(vim.fs.dirname(vim.fn.tempname())) .. "/plex-tree-" .. vim.uv.hrtime()
vim.fn.mkdir(repo, "p")
sh({ "git", "init", "-q" }, repo)
sh({ "git", "config", "user.email", "t@t" }, repo)
sh({ "git", "config", "user.name", "t" }, repo)
vim.fn.writefile({ "local a = 1", "local b = 2", "local c = 3" }, repo .. "/main.lua")
sh({ "git", "add", "." }, repo)
sh({ "git", "commit", "-qm", "init" }, repo)
vim.fn.writefile({ "local a = 10", "local b = 2", "local c = 3" }, repo .. "/main.lua")
sh({ "git", "add", "main.lua" }, repo)
vim.fn.chdir(repo)

local git_worktree = require("vcs.git_worktree")
equal(nil, git_worktree.parse("/work/nvim"))
equal({ id = "ab12cd34", root = "/work/nvim", path = "/work/nvim/.agent-cache/worktrees/ab12cd34" },
    git_worktree.parse("/work/nvim/.agent-cache/worktrees/ab12cd34/lua/plex"))

-- Stub zellij to capture the tab PlexTree opens.
local opened
package.loaded["plex.zellij"] = {
    new_command_tab = function(cwd, name, command, callback)
        opened = { cwd = cwd, name = name, command = command }
        callback()
    end,
    close_tab = function(_, callback) callback() end,
}
local tree = require("plex.tree")
vim.cmd.edit(repo .. "/main.lua")
vim.bo.filetype = "lua"
tree.run(0, 2, 3)
assert(opened, "no tab opened")
local wt = git_worktree.parse(opened.cwd)
assert(wt and wt.root == repo, vim.inspect(opened))
equal("claude", opened.command[1])
assert(opened.command[2]:find("@main.lua (lines 2-3)", 1, true), opened.command[2])
assert(opened.command[2]:find("```lua\nlocal b = 2\nlocal c = 3\n```", 1, true), opened.command[2])
assert(opened.name:find("^tree:main%.lua@"), opened.name)
-- The selection is under a skeleton until the work is applied.
local drawn = assert(tree.skeleton(wt), "no skeleton drawn")
assert(drawn.active())

-- Staged change is the worktree's HEAD commit; its working tree is clean.
equal("chore: in-progress changes", sh({ "git", "log", "-1", "--pretty=%s" }, wt.path))
equal("local a = 10", vim.fn.readfile(wt.path .. "/main.lua")[1])
equal("", sh({ "git", "status", "--porcelain" }, wt.path))

-- Before Claude commits there is nothing to diff.
local gitsigns_rev
package.loaded["gitsigns"] = { diff = function(rev) gitsigns_rev = rev end }
assert(opened.command[2]:find("create a single commit", 1, true), opened.command[2])
equal({ nil, "Claude has not committed in worktree " .. wt.id .. " yet" }, { git_worktree.commit(wt) })
tree.diff(wt)
equal(nil, gitsigns_rev)
-- Applying before Claude commits keeps the skeleton up.
tree.apply(wt)
assert(drawn.active(), "skeleton cleared before anything was applied")

-- Agent edits (plus a new file), committed as the prompt asks.
vim.fn.writefile({ "local a = 10", "local b = 20", "local c = 3" }, wt.path .. "/main.lua")
vim.fn.writefile({ "return {}" }, wt.path .. "/new.lua")
sh({ "git", "add", "-A" }, wt.path)
sh({ "git", "commit", "-qm", "fill in b" }, wt.path)
local sha = sh({ "git", "rev-parse", "HEAD" }, wt.path)
local staged_commit = sh({ "git", "rev-parse", "HEAD~1" }, wt.path)
equal({ sha, staged_commit }, { git_worktree.commit(wt) })
-- Uncommitted leftovers stay out of the patch.
vim.fn.writefile({ "scratch" }, wt.path .. "/scratch.txt")
-- Committing the staged change on main keeps the fork point (and base) where it was.
sh({ "git", "commit", "-qm", "staged on main" }, repo)
equal(staged_commit, git_worktree.base(wt))

-- <C-d>: gitsigns compares Claude's commit with the main working tree, from a main-repo buffer.
tree.diff(wt)
equal(sha, gitsigns_rev)
gitsigns_rev = nil
vim.cmd.edit(wt.path .. "/main.lua") -- a worktree buffer would diff the wrong repo
tree.diff(wt)
equal(nil, gitsigns_rev)
vim.cmd.edit(repo .. "/main.lua")

-- <C-a>: committed work still comes back as a 3-way applied patch (diffed from the base).
tree.apply(wt)
assert(not drawn.active() and not tree.skeleton(wt), "apply left the skeleton up")
equal("local a = 10\nlocal b = 20\nlocal c = 3", read(repo .. "/main.lua"))
equal("return {}", read(repo .. "/new.lua"))
equal(nil, vim.uv.fs_stat(repo .. "/scratch.txt"))

-- No agent commits: apply says so instead of failing quietly.
sh({ "git", "reset", "-q", "--hard", staged_commit }, wt.path)
local ok_empty, empty = git_worktree.apply(wt)
equal({ false, "Claude has not committed in worktree " .. wt.id .. " yet" }, { ok_empty, empty })

-- Remove (confirmed) closes tabs then deletes the worktree, clearing its skeleton.
vim.fn.confirm = function() return 1 end
tree.run(0, 1, 1)
local second = assert(git_worktree.parse(opened.cwd))
local second_skeleton = assert(tree.skeleton(second))
tree.remove(second, { 8 })
assert(not second_skeleton.active(), "remove left the skeleton up")
tree.remove(wt, { 7 })
equal(nil, vim.uv.fs_stat(wt.path))

-- Nothing staged: worktree is just HEAD.
sh({ "git", "reset", "-q", "--hard" }, repo)
local bare = assert(git_worktree.create())
equal("staged on main", sh({ "git", "log", "-1", "--pretty=%s" }, bare.path))
equal(sh({ "git", "rev-parse", "HEAD" }, repo), git_worktree.base(bare))
assert(git_worktree.remove(bare))

vim.fn.delete(repo, "rf")
print("PlexTree tests passed")
