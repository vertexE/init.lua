local M = {}

local api = vim.api
local floats = require("ui.floats")
local confirm = require("ui.confirm")
local truncate = require("ui.text").truncate
local parse_status = require("vcs.git_parse").parse_git_status
local pending = {}
local tray
local MIN_WIDTH = 40

local function notify(message, level)
    vim.notify(vim.trim(message), level, { title = "Git status" })
end

local function git(root, args, callback, stdin)
    local cmd = { "git", "--literal-pathspecs" }
    vim.list_extend(cmd, args)
    local ok, err = pcall(vim.system, cmd, { cwd = root, stdin = stdin }, vim.schedule_wrap(function(result)
        callback(result)
        local action = args[1]
        if action == "add" or action == "reset" or action == "restore" or action == "clean" or action == "commit" then
            api.nvim_exec_autocmds("User", { pattern = "GitStatusChanged", data = { root = root } })
        end
    end))
    if not ok then
        callback({ code = -1, stderr = tostring(err) })
    end
end

local function active(view)
    return view == tray and view.picker.active()
end

--- Widest a row may get before its directory is cut; the menu otherwise fits its longest row.
local function max_width()
    return math.max(MIN_WIDTH, vim.o.columns - 12)
end

--- @return NamuPickerItem[] items, string title
local function rows(view, status)
    local ahead, behind = (status.ab or ""):match("^%+(%d+) %-(%d+)$")
    local summary = (ahead and ("↑ " .. ahead .. " push  ↓ " .. behind .. " pull"))
        or (status.upstream and "Upstream unavailable")
        or "No upstream"
    local heading = status.message and "Git status" or (status.head or "Git status") .. "  " .. summary
    if view.branch then
        heading = "HEAD → " .. vim.fn.strtrans(view.branch)
    end
    local files = {}
    for path, file in pairs(status.files) do
        local display_path = path
        if file.index == "." and file.worktree == "?" and status.folders then
            for slash in path:gmatch("()/") do
                local folder = path:sub(1, slash)
                if status.folders[folder] then
                    display_path = folder
                    break
                end
            end
        end
        files[display_path] = file
    end
    local paths = vim.tbl_keys(files)
    table.sort(paths)
    local icons = require("mini.icons")
    local width = max_width()
    local items = {}
    for _, path in ipairs(paths) do
        local file = files[path]
        local dir, name = path:match("^(.*/)([^/]+/?)$")
        local icon, hl = icons.get(path:sub(-1) == "/" and "directory" or "file", path)
        local label = vim.fn.strtrans(name or path)
        -- Marks, icon and the gaps around them.
        local room = width - vim.fn.strdisplaywidth(label .. icon) - 7
        table.insert(items, { value = path, search = vim.fn.strtrans(path), row = {
            { file.index, file.index == "." and "Comment" or "DiffAdd" },
            { file.worktree, file.worktree == "." and "Comment" or "DiffChange" },
            { "  " .. icon .. " ", hl },
            { label },
            { dir and ("  " .. truncate(dir, math.max(1, room))) or "", "Comment" },
        } })
    end
    if #items == 0 then
        items[1] = { row = { { status.message or "No changes", "Comment" } } }
    end
    return items, " " .. truncate(heading, width - 2) .. " "
end

local function render(view, status)
    view.picker.set(rows(view, status))
end

local function read_status(root, callback)
    local args = { "--no-optional-locks", "status", "--porcelain=v2", "-z", "--branch", "--ahead-behind", "-unormal" }
    git(root, args, function(result)
        if result.code ~= 0 then
            callback(nil, result.stderr)
            return
        end
        local status = parse_status(result.stdout)
        local folders = {}
        for path, file in pairs(status.files) do
            if file.worktree == "?" and path:sub(-1) == "/" then
                folders[path] = true
            end
        end
        if next(folders) == nil then
            callback(status)
            return
        end

        -- Keep exact file markers for optimistic staging and reconciliation.
        args[#args] = "-uall"
        git(root, args, function(expanded)
            if expanded.code ~= 0 then
                callback(nil, expanded.stderr)
                return
            end
            local detailed = parse_status(expanded.stdout)
            detailed.folders = folders
            callback(detailed)
        end)
    end)
end

local function read_branch(view, callback)
    local ok, revision = pcall(require("vcs.diff.source").branch_ref, view.root, view.branch)
    if not ok then
        callback(nil, revision)
        return
    end
    git(view.root, { "rev-parse", "--verify", "HEAD" }, function(head)
        if head.code ~= 0 then
            callback(nil, head.stderr)
            return
        end
        local oid = vim.trim(head.stdout)
        git(view.root, { "diff", "--name-status", "-z", "--no-renames", oid, revision, "--" }, function(result)
            if result.code ~= 0 then
                callback(nil, result.stderr)
                return
            end
            local files = {}
            for status, path in result.stdout:gmatch("([^%z]+)%z([^%z]+)%z") do
                files[path] = { index = ".", worktree = status }
            end
            callback({ files = files, head = oid, revision = revision })
        end)
    end)
end

local function refresh(view)
    if view.reading or (not view.branch and pending[view.root]) then
        return
    end
    view.reading = true
    local function loaded(status, err)
        view.reading = false
        if not active(view) then
            return
        end
        view.status = status
        render(view, status or { files = {}, message = "Status unavailable" })
        if err then
            notify(err, vim.log.levels.ERROR)
        end
    end
    if view.branch then
        read_branch(view, loaded)
    else
        read_status(view.root, loaded)
    end
end

local function expected_files(status, paths, stage)
    local expected = vim.deepcopy(status)
    local touched = {}
    local function set(path, index, worktree, original)
        touched[path] = true
        expected.files[path] = (index ~= "." or worktree ~= ".")
            and { index = index, worktree = worktree, original = original }
            or nil
    end
    for _, path in ipairs(paths) do
        local file = status.files[path]
        local index, worktree = file.index, file.worktree
        touched[path] = true
        if file.original then
            touched[file.original] = true
        end
        if stage then
            if file.original and worktree == "D" then
                set(path, ".", ".")
                if index == "R" then
                    set(file.original, "D", ".")
                end
            elseif worktree == "D" or file.worktree_mode == "000000" and worktree ~= "?" then
                set(path, file.head_mode == "000000" and "." or "D", ".")
            elseif file.original and index ~= "." then
                set(path, index, ".", file.original)
            elseif not file.submodule or file.submodule:sub(2, 2) == "C" then
                local type_changed = file.worktree_mode and worktree ~= "?"
                    and file.head_mode:sub(1, 2) ~= file.worktree_mode:sub(1, 2)
                local mark = file.head_mode == "000000" and "A" or type_changed and "T" or "M"
                local submodule_dirty = file.submodule and file.submodule:sub(3) ~= ".."
                set(path, mark, submodule_dirty and "M" or ".")
            end
        elseif file.original then
            set(path, ".", "?")
            if index == "R" then
                set(file.original, ".", "D")
            end
        else
            local mark = index == "A" and "?" or worktree == "?" and "M" or index
            set(path, ".", mark)
        end
    end
    return expected, touched
end

--- @param selected string[] selected row paths
local function toggle(view, selected)
    if not view.status or view.reading or pending[view.root] then
        return
    end
    local files = {}
    for _, path in ipairs(selected) do
        if path:sub(-1) == "/" then
            for child, file in pairs(view.status.files) do
                if vim.startswith(child, path) and file.index == "." and file.worktree == "?" then
                    files[child] = file
                end
            end
        else
            files[path] = view.status.files[path]
        end
    end
    if next(files) == nil then
        return
    end
    local stage = false
    for _, file in pairs(files) do
        stage = stage or file.worktree ~= "." or file.conflict
    end
    local paths, pathspecs = {}, {}
    for path, file in pairs(files) do
        if not stage or file.worktree ~= "." or file.conflict then
            table.insert(paths, path)
            pathspecs[path] = true
            if file.original and (file.index == "." or not stage) then
                pathspecs[file.original] = true
            end
        end
    end
    local expected, touched = expected_files(view.status, paths, stage)
    pending[view.root] = true
    render(view, expected)
    local args = stage and { "add", "-A" } or { "reset", "-q" }
    vim.list_extend(args, { "--pathspec-from-file=-", "--pathspec-file-nul" })
    git(view.root, args, function(result)
        read_status(view.root, function(status, err)
            pending[view.root] = nil
            if tray and not tray.branch and tray.root == view.root and active(tray) then
                tray.status = status
                render(tray, status or { files = {}, message = "Status unavailable" })
            end
            if result.code ~= 0 then
                notify(result.stderr, vim.log.levels.ERROR)
            end
            if err then
                notify(err, vim.log.levels.ERROR)
            elseif result.code == 0 then
                for path in pairs(touched) do
                    local actual = status.files[path] or {}
                    local predicted = expected.files[path] or {}
                    if actual.index ~= predicted.index
                        or actual.worktree ~= predicted.worktree
                        or actual.original ~= predicted.original
                    then
                        local message = "Git status differed from staging preview for " .. vim.fn.strtrans(path)
                        notify(message, vim.log.levels.WARN)
                        break
                    end
                end
            end
        end)
    end, table.concat(vim.tbl_keys(pathspecs), "\0") .. "\0")
end

local function discard(view, path)
    if not path or not view.status or view.reading or pending[view.root] then
        return
    end
    local folder = path:sub(-1) == "/"
    local file = view.status.files[path]
    local untracked = folder or (file.index == "." and file.worktree == "?")
    if file and file.submodule then
        notify("Discard submodule changes from inside the submodule", vim.log.levels.WARN)
        return
    end
    local original = file and (file.index == "R" or file.worktree == "R") and file.original
    local label = vim.fn.strtrans(path)
    if original then
        label = vim.fn.strtrans(original) .. " → " .. label
    end
    local action = untracked and "Delete untracked " or "Discard staged and unstaged changes for "
    confirm.open(action .. label .. "?", function(accepted)
        if not accepted or not active(view) or view.reading or pending[view.root] then
            return
        end
        pending[view.root] = true
        local function finish(result)
            pending[view.root] = nil
            if tray and tray.root == view.root and active(tray) then
                refresh(tray)
            end
            if result.code ~= 0 then
                notify(result.stderr, vim.log.levels.ERROR)
            end
        end
        read_status(view.root, function(status, err)
            if not status then
                finish({ code = 1, stderr = err })
                return
            end
            local unchanged = folder and status.folders and status.folders[path]
                or (not folder and vim.deep_equal(file, status.files[path]))
            if not unchanged then
                finish({ code = 1, stderr = "Git status changed. Review the refreshed row before discarding." })
                return
            end
            if untracked then
                git(view.root, { "clean", "-fd", "--", path }, finish)
                return
            end
            local disk = vim.uv.fs_lstat(view.root .. "/" .. path)
            local original_disk = original and vim.uv.fs_lstat(view.root .. "/" .. original)
            if (disk and disk.type == "directory")
                or (original and (status.files[original] or original_disk))
            then
                finish({ code = 1, stderr = "Discard would overwrite a separate file or directory." })
                return
            end
            local function restore(source)
                local args = { "restore", "--source=" .. source, "--staged", "--worktree", "--", path }
                if original then
                    table.insert(args, original)
                end
                git(view.root, args, finish)
            end
            if status.oid == "(initial)" then
                git(view.root, { "hash-object", "-t", "tree", "--stdin" }, function(result)
                    if result.code == 0 then
                        restore(vim.trim(result.stdout))
                    else
                        finish(result)
                    end
                end, "")
            else
                restore("HEAD")
            end
        end)
    end)
end

local function commit(view)
    if view.reading or pending[view.root] then
        return
    end
    vim.ui.input({ prompt = "Commit message: " }, function(message)
        if not message or vim.trim(message) == "" or not active(view) or view.reading or pending[view.root] then
            return
        end
        pending[view.root] = true
        git(view.root, { "commit", "-m", message }, function(result)
            pending[view.root] = nil
            if tray and tray.root == view.root and active(tray) then
                refresh(tray)
            end
            if result.code == 0 then
                notify("Committed staged changes", vim.log.levels.INFO)
            else
                local output = result.stderr and result.stderr ~= "" and result.stderr or result.stdout
                notify(output or "git commit failed", vim.log.levels.ERROR)
            end
        end)
    end)
end

M.status_tray = function(branch)
    if tray and tray.branch == branch and active(tray)
        and api.nvim_win_get_tabpage(tray.picker.win()) == api.nvim_get_current_tabpage()
    then
        api.nvim_set_current_win(tray.picker.win())
        return
    end
    local result = vim.system({ "git", "rev-parse", "--show-toplevel" }):wait()
    if result.code ~= 0 then
        notify(result.stderr, vim.log.levels.ERROR)
        return
    end
    if tray and tray.picker.active() then
        if api.nvim_get_current_win() == tray.picker.win() and api.nvim_win_is_valid(tray.origin) then
            api.nvim_set_current_win(tray.origin)
        end
        tray.picker.close()
    end
    local origin = api.nvim_get_current_win()
    local tab = api.nvim_get_current_tabpage()
    local view = { origin = origin, root = result.stdout:gsub("\n$", ""), branch = branch }

    local function focus_editor()
        if api.nvim_win_is_valid(origin) and api.nvim_win_get_tabpage(origin) == tab
            and not floats.is_floating_win(origin)
        then
            api.nvim_set_current_win(origin)
            return
        end
        for _, candidate in ipairs(api.nvim_tabpage_list_wins(tab)) do
            if not floats.is_floating_win(candidate) then
                api.nvim_set_current_win(candidate)
                return
            end
        end
    end
    -- The diff opens in its own tab; leave the menu focused in this one for the way back.
    local function remember_tray_focus()
        if active(view) and tab ~= api.nvim_get_current_tabpage() then
            api.nvim_tabpage_set_win(tab, view.picker.win())
        end
    end
    local function edit(path)
        focus_editor()
        if api.nvim_buf_get_name(0) ~= path then
            vim.cmd.edit({ args = { path }, magic = { file = false, bar = false }, mods = { hide = true } })
        end
    end
    local function open_selected(selected, diff)
        if not selected then
            return
        end
        vim.cmd.stopinsert()
        if branch and diff then
            view.picker.hold(function()
                focus_editor()
                require("vcs.diff").open(false, {
                    root = view.root,
                    path = selected,
                    head = view.status.head,
                    revision = view.status.revision,
                }, branch)
                remember_tray_focus()
            end)
            return
        end
        local path = view.root .. "/" .. selected
        local file = view.status and view.status.files[selected]
        local deleted = file and (file.index == "D" or file.worktree == "D")
        if not vim.uv.fs_lstat(path) and not (diff and deleted) then
            notify("File no longer exists: " .. vim.fn.strtrans(selected), vim.log.levels.WARN)
            return
        end
        if not diff or selected:sub(-1) == "/" then
            view.picker.close()
            edit(path)
            return
        end
        view.picker.hold(function()
            edit(path)
            if vim.bo.buftype == "" then
                require("vcs.diff").open(nil, { root = view.root, path = selected })
                remember_tray_focus()
            else
                view.picker.close()
            end
        end)
    end

    local actions = {
        diff = {
            keys = { "<CR>" },
            modes = { "n", "i" }, -- filter, then Enter
            desc = "Open Ribbon Diff",
            handler = function(path) open_selected(path, true) end,
        },
        edit = { keys = { ",e" }, desc = "Edit file", handler = function(path) open_selected(path, false) end },
        refresh = { keys = { ",r" }, desc = "Refresh Git status", handler = function() refresh(view) end },
    }
    if not branch then
        actions.stage = {
            keys = { "<Tab>" },
            desc = "Stage or unstage",
            handler = function(_, _, paths) toggle(view, paths) end,
        }
        actions.discard = {
            keys = { "dd" },
            desc = "Discard changes",
            handler = function(path)
                view.picker.hold(function() discard(view, path) end)
            end,
        }
        actions.commit = {
            keys = { ",c" },
            desc = "Commit staged changes",
            handler = function()
                view.picker.hold(function() commit(view) end)
            end,
        }
    end
    local items, title = rows(view, {
        files = {}, message = not branch and pending[view.root] and "Updating index…" or "Loading…",
    })
    view.picker = require("ui.namu_picker").pick(items, {
        title = title,
        title_prefix = "\u{e725} ", -- nf-dev-git_branch
        width = MIN_WIDTH,
        max_width = max_width(),
        normal_mode = true,
        actions = actions,
    })
    tray = view
    refresh(view)
end

return M
