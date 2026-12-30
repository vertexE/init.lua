--- Git status tray: unstaged and staged files side by side, the selected file's hunks,
--- and a unified preview of the selected hunk, in one frame (see vcs.git_tray_ui).
local M = {}

local api = vim.api
local ui = require("vcs.git_tray_ui")
local hunks = require("vcs.git_hunks")
local confirm = require("ui.confirm")
local text = require("ui.text")
local EMPTY_TREE = require("vcs.git_common").EMPTY_TREE
local parse_status = require("vcs.git_parse").parse_git_status
local pending = {}
local tray
local MAX_TEXT_BYTES = 256 * 1024

local function notify(message, level)
    vim.notify(vim.trim(message or ""), level, { title = "Git status" })
end

local MUTATING = { add = true, reset = true, restore = true, clean = true, commit = true, apply = true }

local function git(root, args, callback, stdin)
    local cmd = { "git", "--literal-pathspecs" }
    vim.list_extend(cmd, args)
    local ok, err = pcall(vim.system, cmd, { cwd = root, stdin = stdin }, vim.schedule_wrap(function(result)
        callback(result)
        if MUTATING[args[1]] then
            api.nvim_exec_autocmds("User", { pattern = "GitStatusChanged", data = { root = root } })
        end
    end))
    if not ok then
        callback({ code = -1, stderr = tostring(err) })
    end
end

--- Run named git commands in parallel; callback gets { [name] = result }.
--- @param jobs table<string, string[]>
local function git_all(root, jobs, callback)
    local results, remaining = {}, vim.tbl_count(jobs)
    if remaining == 0 then
        callback(results)
        return
    end
    for name, args in pairs(jobs) do
        git(root, args, function(result)
            results[name] = result
            remaining = remaining - 1
            if remaining == 0 then
                callback(results)
            end
        end)
    end
end

local function active(view)
    return view == tray and view.frame.active()
end

--- Staging is off while the tray reads status or the index is being written.
local function busy(view)
    return view.reading or pending[view.root]
end

--- A small text file's contents, or nil for missing, large or binary files.
local function read_text(path)
    local stat = vim.uv.fs_stat(path)
    if not stat or stat.type ~= "file" or stat.size > MAX_TEXT_BYTES then
        return
    end
    local fd = io.open(path, "rb")
    if not fd then
        return
    end
    local contents = fd:read("*a")
    fd:close()
    if not contents:find("\0", 1, true) then
        return contents
    end
end

local function text_lines(contents)
    local lines = vim.split(contents, "\n", { plain = true })
    if lines[#lines] == "" then
        lines[#lines] = nil
    end
    return lines
end

--- `git diff --numstat -z` into { [path] = { added, deleted } }; binary files get no counts.
local function parse_numstat(stdout)
    local stats = {}
    local records = vim.split(stdout or "", "\0", { plain = true, trimempty = true })
    local i = 1
    while i <= #records do
        local added, deleted, path = records[i]:match("^(%S+)\t(%S+)\t(.*)$")
        if added then
            if path == "" then
                path = records[i + 2]
                i = i + 2
            end
            if path then
                stats[path] = { tonumber(added), tonumber(deleted) }
            end
        end
        i = i + 1
    end
    return stats
end

local function stat_chunks(stat)
    local chunks = {}
    if stat and stat[1] and stat[1] > 0 then
        chunks[#chunks + 1] = { "+" .. stat[1], "Added" }
    end
    if stat and stat[2] and stat[2] > 0 then
        if #chunks > 0 then
            chunks[#chunks + 1] = { " " }
        end
        chunks[#chunks + 1] = { "-" .. stat[2], "Removed" }
    end
    return chunks
end

local MARK_HL = {
    ["."] = "Comment", ["?"] = "Comment", M = "Changed", T = "Changed", R = "Changed", C = "Changed",
    A = "Added", D = "Removed", U = "Removed",
}

--- Marks, name and a fish-shortened folder on the left; line counts on the right.
local function file_item(path, file, stat, marks)
    local dir, name = path:match("^(.*/)([^/]+/?)$")
    name = vim.fn.strtrans(name or path)
    return {
        key = path, search = vim.fn.strtrans(path), path = path, file = file,
        render = function(width)
            local right = stat_chunks(stat)
            local left = {}
            for _, mark in ipairs(marks) do
                left[#left + 1] = { mark, MARK_HL[mark] or "Changed" }
            end
            local budget = width - ui.width(left) - 1 - (#right > 0 and ui.width(right) + 2 or 0)
            local label = text.truncate(name, math.max(1, budget))
            left[#left + 1] = { " " .. label }
            local folder = dir and text.fish(dir, budget - api.nvim_strwidth(label) - 1) or ""
            if folder ~= "" then
                left[#left + 1] = { " " .. folder, "Comment" }
            end
            return left, right
        end,
    }
end

local function header(view, status, counts)
    local left = {
        { " " .. vim.fn.strtrans(status.branch_name or status.head or "HEAD"), "GitTrayAccent" },
        { "  " },
    }
    if view.branch then
        left[#left + 1] = { "compared with " .. vim.fn.strtrans(view.branch), "Comment" }
    else
        local ahead, behind = (status.ab or ""):match("^%+(%d+) %-(%d+)$")
        local upstream = status.upstream and vim.fn.strtrans(status.upstream)
        local summary
        if ahead then
            local parts = {}
            if tonumber(ahead) > 0 then
                parts[#parts + 1] = "↑" .. ahead .. " ahead"
            end
            if tonumber(behind) > 0 then
                parts[#parts + 1] = "↓" .. behind .. " behind"
            end
            summary = #parts > 0 and table.concat(parts, ", ") .. " of " .. upstream or "up to date with " .. upstream
        else
            summary = upstream and "upstream unavailable" or "no upstream"
        end
        left[#left + 1] = { summary, "Comment" }
    end
    view.frame.header(left, { { counts, "Comment" } })
end

local load_hunks

local function render(view, status)
    local frame = view.frame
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
    local stats = status.stats or {}
    local message = status.message
    local counts
    if view.branch then
        local items = {}
        for _, path in ipairs(paths) do
            local file = files[path]
            table.insert(items, file_item(path, file, (stats.changes or {})[path], { file.worktree }))
        end
        counts = #items .. (#items == 1 and " file" or " files")
        frame.set("changes", items, { empty = message or "No differences" })
    else
        local unstaged, staged = {}, {}
        for _, path in ipairs(paths) do
            local file = files[path]
            local marks = { file.index, file.worktree }
            if file.worktree ~= "." or file.conflict then
                local side = file.worktree == "?" and stats.untracked or stats.unstaged
                table.insert(unstaged, file_item(path, file, (side or {})[path], marks))
            end
            if file.index ~= "." and not file.conflict then
                table.insert(staged, file_item(path, file, (stats.staged or {})[path], marks))
            end
        end
        counts = #unstaged .. " unstaged, " .. #staged .. " staged"
        frame.set("unstaged", unstaged, { empty = message or "Nothing to stage" })
        frame.set("staged", staged, { empty = message or "Nothing staged" })
    end
    header(view, status, counts)
    load_hunks(view)
end

local NUMSTAT = { "--no-optional-locks", "diff", "--no-ext-diff", "--no-textconv", "--numstat", "-z" }

--- Line counts per side, plus untracked files counted from disk once per read.
local function numstats(root, status, sides, callback)
    local jobs = {}
    for side, args in pairs(sides) do
        jobs[side] = vim.list_extend(vim.list_slice(NUMSTAT), args)
    end
    git_all(root, jobs, function(results)
        local stats = {}
        for side, result in pairs(results) do
            stats[side] = result.code == 0 and parse_numstat(result.stdout) or {}
        end
        stats.untracked = {}
        for path, file in pairs(status.files) do
            if file.worktree == "?" and path:sub(-1) ~= "/" then
                local contents = read_text(root .. "/" .. path)
                if contents then
                    local count = select(2, contents:gsub("\n", ""))
                    if contents ~= "" and contents:sub(-1) ~= "\n" then
                        count = count + 1
                    end
                    stats.untracked[path] = { count, 0 }
                end
            end
        end
        status.stats = stats
        callback(status)
    end)
end

local function read_status(root, callback)
    local args = { "--no-optional-locks", "status", "--porcelain=v2", "-z", "--branch", "--ahead-behind", "-unormal" }
    local function with_stats(status)
        local cached = status.oid == "(initial)" and { "--cached", EMPTY_TREE } or { "--cached" }
        numstats(root, status, { unstaged = {}, staged = cached }, callback)
    end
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
            with_stats(status)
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
            with_stats(detailed)
        end)
    end)
end

local function read_branch(view, callback)
    local ok, revision = pcall(require("vcs.diff.source").branch_ref, view.root, view.branch)
    if not ok then
        callback(nil, revision)
        return
    end
    git_all(view.root, {
        oid = { "rev-parse", "--verify", "HEAD" },
        name = { "branch", "--show-current" },
    }, function(head)
        if head.oid.code ~= 0 then
            callback(nil, head.oid.stderr)
            return
        end
        local oid = vim.trim(head.oid.stdout)
        local status = { files = {}, head = oid, revision = revision }
        status.branch_name = head.name.code == 0 and vim.trim(head.name.stdout) ~= "" and vim.trim(head.name.stdout) or "HEAD"
        git(view.root, { "diff", "--name-status", "-z", "--no-renames", oid, revision, "--" }, function(result)
            if result.code ~= 0 then
                callback(nil, result.stderr)
                return
            end
            for mark, path in result.stdout:gmatch("([^%z]+)%z([^%z]+)%z") do
                status.files[path] = { index = ".", worktree = mark }
            end
            numstats(view.root, status, { changes = { "--no-renames", oid, revision } }, callback)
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

--- Hunks ------------------------------------------------------------------------------

local function hunk_item(view, hunk, index)
    return {
        key = { hunk.staged and "staged" or "unstaged", index }, search = hunk.name, hunk = hunk,
        render = function(width)
            local right = stat_chunks({ hunk.added, hunk.deleted })
            if not view.branch then
                vim.list_extend(right, {
                    { "  " },
                    hunk.staged and { "  staged", "Added" } or { "unstaged", "Comment" },
                })
            end
            local marker = hunk.staged and { "●", "Added" } or { "○", "Comment" }
            local budget = width - 2 - (#right > 0 and ui.width(right) + 2 or 0)
            return { marker, { " " .. text.truncate(hunk.name, math.max(1, budget)) } }, right
        end,
    }
end

local PREFIX = 14 -- " %4s %4s %s  "

--- Treesitter highlights for one side of a hunk, placed on its preview rows; `keep`
--- picks which rows get them.
local function syntax_marks(marks, side, lang, keep)
    if #side.rows == 0 then
        return
    end
    local source = table.concat(side.code, "\n")
    local ok, parser = pcall(vim.treesitter.get_string_parser, source, lang)
    if not ok or not pcall(parser.parse, parser, true) then
        return
    end
    parser:for_each_tree(function(tree, ltree)
        local query = vim.treesitter.query.get(ltree:lang(), "highlights")
        if not query then
            return
        end
        for id, node in query:iter_captures(tree:root(), source) do
            local name = query.captures[id]
            if not name:find("^_") and name ~= "spell" and name ~= "nospell" then
                local sr, sc, er, ec = node:range()
                for row = sr, er do
                    local target = side.rows[row + 1]
                    local length = #(side.code[row + 1] or "")
                    local s = row == sr and sc or 0
                    local e = math.min(row == er and ec or length, length)
                    if target and e > s and (not keep or keep[target]) then
                        marks[#marks + 1] = { target, PREFIX + s, {
                            end_col = PREFIX + e, hl_group = "@" .. name .. "." .. ltree:lang(), priority = 110,
                        } }
                    end
                end
            end
        end
    end)
end

--- Preview lines and marks for a hunk, built once per hunk.
local function preview(hunk, lang)
    if hunk.preview then
        return hunk.preview
    end
    local lines, marks = {}, {}
    local old_side, new_side = { rows = {}, code = {} }, { rows = {}, code = {} }
    local removed_rows = {}
    local old_line, new_line = hunk.old_start, hunk.new_start
    local removed, added = {}, {}
    local function word_marks(line, ranges, group)
        for _, range in ipairs(ranges) do
            marks[#marks + 1] = { line.row, PREFIX + range[1], { end_col = PREFIX + range[2], hl_group = group, priority = 120 } }
        end
    end
    local function flush_words()
        for i = 1, math.min(#removed, #added) do
            local ra, rb = hunks.words(removed[i].code, added[i].code)
            word_marks(removed[i], ra, "GitTrayWordDelete")
            word_marks(added[i], rb, "GitTrayWordAdd")
        end
        removed, added = {}, {}
    end
    for _, body in ipairs(hunk.lines) do
        local mark, code = body:sub(1, 1), body:sub(2)
        local row = #lines
        if mark == "\\" then
            lines[#lines + 1] = string.rep(" ", PREFIX) .. code
            marks[#marks + 1] = { row, 0, { end_col = #lines[#lines], hl_group = "Comment" } }
        else
            local o = (mark ~= "+") and old_line or ""
            local n = (mark ~= "-") and new_line or ""
            lines[#lines + 1] = string.format(" %4s %4s %s  ", o, n, mark) .. code
            marks[#marks + 1] = { row, 0, { end_col = 11, hl_group = "LineNr" } }
            if mark == "-" then
                marks[#marks + 1] = { row, 0, { line_hl_group = "GitTrayLineDelete", priority = 90 } }
                marks[#marks + 1] = { row, 11, { end_col = 12, hl_group = "Removed" } }
                if #added > 0 then
                    flush_words()
                end
                removed[#removed + 1] = { row = row, code = code }
                removed_rows[row] = true
            elseif mark == "+" then
                marks[#marks + 1] = { row, 0, { line_hl_group = "GitTrayLineAdd", priority = 90 } }
                marks[#marks + 1] = { row, 11, { end_col = 12, hl_group = "Added" } }
                added[#added + 1] = { row = row, code = code }
            else
                flush_words()
            end
            if mark ~= "+" then
                old_side.rows[#old_side.rows + 1] = row
                old_side.code[#old_side.code + 1] = code
                old_line = old_line + 1
            end
            if mark ~= "-" then
                new_side.rows[#new_side.rows + 1] = row
                new_side.code[#new_side.code + 1] = code
                new_line = new_line + 1
            end
        end
    end
    flush_words()
    if lang then
        -- Context lines appear on both sides; the old side only paints removed rows.
        syntax_marks(marks, new_side, lang)
        syntax_marks(marks, old_side, lang, removed_rows)
    end
    hunk.preview = { lines = lines, marks = marks }
    return hunk.preview
end

local function render_diff(view, hunk)
    local frame = view.frame
    if not hunk then
        frame.text("diff", {}, {}, { { " " .. (view.diff_message or "No hunk selected") .. " ", "Comment" } })
        return
    end
    local shown = preview(hunk, view.hunk_lang)
    local direction = view.branch and ("HEAD → " .. vim.fn.strtrans(view.branch))
        or hunk.staged and "HEAD → Index" or "Index → Working tree"
    frame.text("diff", shown.lines, shown.marks,
        { { " " .. hunk.name .. " ", "GitTrayTitle" } },
        { { " " .. direction .. " ", "Comment" }, { "─", "FloatBorder" } })
end

local function show_hunks(view, path, list, message)
    view.diff_message = message
    local items = {}
    for i, hunk in ipairs(list) do
        items[i] = hunk_item(view, hunk, i)
    end
    view.frame.set("hunks", items, {
        suffix = path and ("in " .. vim.fn.strtrans(path)) or nil,
        empty = message or "No hunks",
    })
    local current = view.frame.current("hunks")
    render_diff(view, current and current.hunk)
end

local function diff_args(...)
    return vim.list_extend({ "--no-optional-locks", "diff", "--no-ext-diff", "--no-textconv", "--no-color", "-U3" }, { ... })
end

--- Load the selected file's staged and unstaged hunks, in file order.
load_hunks = function(view)
    view.hunk_generation = (view.hunk_generation or 0) + 1
    local generation = view.hunk_generation
    local frame = view.frame
    local item = frame.current(frame.last_list)
    if not item or not item.path then
        show_hunks(view, nil, {}, "No file selected")
        return
    end
    local path, file = item.path, item.file
    if path:sub(-1) == "/" then
        show_hunks(view, path, {}, "Untracked folder")
        return
    end
    if file.conflict then
        show_hunks(view, path, {}, "Resolve conflicts in the editor")
        return
    end
    view.hunk_lang = hunks.lang(path)
    local pathspec = { "--", path }
    if file.original then
        pathspec[#pathspec + 1] = file.original
    end

    local jobs = {}
    if view.branch then
        local status = view.status or {}
        jobs.changes = vim.list_extend(diff_args(status.head or "HEAD", status.revision or view.branch), pathspec)
        jobs.new_text = { "show", (status.revision or view.branch) .. ":" .. path }
    else
        if file.worktree ~= "." and file.worktree ~= "?" then
            jobs.unstaged = vim.list_extend(diff_args(), pathspec)
        end
        if file.index ~= "." then
            local base = view.status and view.status.oid == "(initial)" and EMPTY_TREE or nil
            jobs.staged = vim.list_extend(base and diff_args("--cached", base) or diff_args("--cached"), pathspec)
            jobs.index_text = { "show", ":" .. path }
        end
    end

    git_all(view.root, jobs, function(results)
        if generation ~= view.hunk_generation or not active(view) then
            return
        end
        local function stdout(name)
            return results[name] and results[name].code == 0 and results[name].stdout or nil
        end
        local list = {}
        local function collect(name, staged, source)
            local name_at = hunks.namer(source, view.hunk_lang)
            for _, section in ipairs(hunks.parse(stdout(name) or "")) do
                for _, hunk in ipairs(section.hunks) do
                    hunk.staged, hunk.path = staged, path
                    hunk.name = name_at(hunk.line) or ("L" .. hunk.line)
                    list[#list + 1] = hunk
                end
            end
        end
        if view.branch then
            collect("changes", nil, stdout("new_text"))
        else
            local worktree = file.worktree ~= "." and read_text(view.root .. "/" .. path) or nil
            if file.worktree == "?" then
                if worktree then
                    local hunk = hunks.untracked(text_lines(worktree))
                    hunk.name, hunk.path = "new file", path
                    list[1] = hunk
                end
            else
                collect("unstaged", false, worktree)
            end
            collect("staged", true, stdout("index_text"))
        end
        -- Both diffs share the index's line numbers: staged on their new side, unstaged on their old.
        table.sort(list, function(a, b)
            local ka = a.staged and a.new_start or a.old_start
            local kb = b.staged and b.new_start or b.old_start
            if ka ~= kb then
                return ka < kb
            end
            return (a.staged and 0 or 1) < (b.staged and 0 or 1)
        end)
        show_hunks(view, path, list, #list == 0 and "No text changes" or nil)
    end)
end

--- Staging ----------------------------------------------------------------------------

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


local function refresh_root(root)
    if tray and tray.root == root and active(tray) then
        refresh(tray)
    end
end

local function settle(view, result, after)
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
        elseif after then
            after(status)
        end
    end)
end

--- @param selected string[] selected row paths
--- @param stage boolean stage from the unstaged list, unstage from the staged one
local function toggle(view, selected, stage)
    if not view.status or busy(view) then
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
    local paths, pathspecs = {}, {}
    for path, file in pairs(files) do
        if stage and (file.worktree ~= "." or file.conflict) or not stage and file.index ~= "." then
            table.insert(paths, path)
            pathspecs[path] = true
            if file.original and (file.index == "." or not stage) then
                pathspecs[file.original] = true
            end
        end
    end
    if #paths == 0 then
        return
    end
    local expected, touched = expected_files(view.status, paths, stage)
    pending[view.root] = true
    render(view, expected)
    local args = stage and { "add", "-A" } or { "reset", "-q" }
    vim.list_extend(args, { "--pathspec-from-file=-", "--pathspec-file-nul" })
    git(view.root, args, function(result)
        settle(view, result, function(status)
            if result.code ~= 0 then
                return
            end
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
        end)
    end, table.concat(vim.tbl_keys(pathspecs), "\0") .. "\0")
end

--- Stage an unstaged hunk or unstage a staged one; files whose headers carry more than
--- content (new, deleted, renamed, mode changes) toggle as a whole.
local function toggle_hunk(view, hunk)
    if view.branch or not hunk or not view.status or busy(view) then
        return
    end
    if not hunk.file.simple then
        toggle(view, { hunk.path }, not hunk.staged)
        return
    end
    pending[view.root] = true
    local args = { "apply", "--cached", "--whitespace=nowarn" }
    if hunk.staged then
        table.insert(args, "--reverse")
    end
    git(view.root, args, function(result)
        settle(view, result)
    end, hunks.patch(hunk))
end

local function discard(view, path, release)
    if not path or not view.status or busy(view) then
        release()
        return
    end
    local folder = path:sub(-1) == "/"
    local file = view.status.files[path]
    local untracked = folder or (file.index == "." and file.worktree == "?")
    if file and file.submodule then
        release()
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
        release()
        if not accepted or not active(view) or busy(view) then
            return
        end
        pending[view.root] = true
        local function finish(result)
            pending[view.root] = nil
            refresh_root(view.root)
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
            local args = { "restore", "--source=" .. (status.oid == "(initial)" and EMPTY_TREE or "HEAD"),
                "--staged", "--worktree", "--", path }
            if original then
                table.insert(args, original)
            end
            git(view.root, args, finish)
        end)
    end)
end

local function commit(view, release)
    if busy(view) then
        release()
        return
    end
    vim.ui.input({ prompt = "Commit message: " }, function(message)
        release()
        if not message or vim.trim(message) == "" or not active(view) or busy(view) then
            return
        end
        pending[view.root] = true
        git(view.root, { "commit", "-m", message }, function(result)
            pending[view.root] = nil
            refresh_root(view.root)
            if result.code == 0 then
                notify("Committed staged changes", vim.log.levels.INFO)
            else
                local output = result.stderr and result.stderr ~= "" and result.stderr or result.stdout
                notify(output or "git commit failed", vim.log.levels.ERROR)
            end
        end)
    end)
end

--- Open ---------------------------------------------------------------------------------

M.status_tray = function(branch)
    if tray and tray.branch == branch and active(tray)
        and api.nvim_win_get_tabpage(tray.frame.win()) == api.nvim_get_current_tabpage()
    then
        api.nvim_set_current_win(tray.frame.win())
        return
    end
    local result = vim.system({ "git", "rev-parse", "--show-toplevel" }):wait()
    if result.code ~= 0 then
        notify(result.stderr, vim.log.levels.ERROR)
        return
    end
    if tray and tray.frame.active() then
        if tray.frame.owns(api.nvim_get_current_win()) and api.nvim_win_is_valid(tray.origin) then
            api.nvim_set_current_win(tray.origin)
        end
        tray.frame.close()
    end
    local origin = api.nvim_get_current_win()
    local tab = api.nvim_get_current_tabpage()
    local root = result.stdout:gsub("\n$", "")
    local view = { origin = origin, root = root, branch = branch }

    local lists = branch and { "changes" } or { "unstaged", "staged" }
    local timer = assert(vim.uv.new_timer())
    local function schedule_hunks()
        timer:stop()
        timer:start(25, 0, vim.schedule_wrap(function()
            if active(view) then
                load_hunks(view)
            end
        end))
    end
    local frame = ui.open({
        lists = lists,
        labels = { unstaged = "Unstaged", staged = "Staged", changes = "Changes", hunks = "Hunks" },
        -- Switching lists shows the other list's file.
        on_focus = function(name)
            if vim.tbl_contains(lists, name) then
                schedule_hunks()
            end
        end,
        on_close = function()
            timer:stop()
            timer:close()
        end,
    })
    view.frame = frame
    for _, name in ipairs(lists) do
        frame.panes[name].on_move = function()
            if frame.last_list == name then
                schedule_hunks()
            end
        end
    end
    frame.panes.hunks.on_move = function(item)
        render_diff(view, item and item.hunk)
    end

    local function focus_editor()
        if api.nvim_win_is_valid(origin) and api.nvim_win_get_tabpage(origin) == tab
            and not require("ui.floats").is_floating_win(origin)
        then
            api.nvim_set_current_win(origin)
            return
        end
        for _, candidate in ipairs(api.nvim_tabpage_list_wins(tab)) do
            if not require("ui.floats").is_floating_win(candidate) then
                api.nvim_set_current_win(candidate)
                return
            end
        end
    end
    -- Files and diffs open in their own tab; leave the tray focused in this one for the way back.
    local function remember_tray_focus()
        if active(view) and tab ~= api.nvim_get_current_tabpage() then
            api.nvim_tabpage_set_win(tab, frame.win())
        end
    end
    local function edit(path, line, new_tab)
        focus_editor()
        if new_tab then
            vim.cmd("tab split")
        end
        if api.nvim_buf_get_name(0) ~= path then
            vim.cmd.edit({ args = { path }, magic = { file = false, bar = false }, mods = { hide = true } })
        end
        if line then
            pcall(api.nvim_win_set_cursor, 0, { line, 0 })
            vim.cmd.normal({ args = { "zz" }, bang = true })
        end
    end
    local function current_file()
        local item = frame.current(frame.last_list)
        return item and item.path
    end
    local function open_selected(selected, diff, line)
        if not selected then
            return
        end
        if branch and diff then
            frame.hold(function()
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
            frame.hold(function()
                edit(path, line, true)
                remember_tray_focus()
            end)
            return
        end
        frame.hold(function()
            edit(path)
            if vim.bo.buftype == "" then
                require("vcs.diff").open(nil, { root = view.root, path = selected })
                remember_tray_focus()
            else
                frame.close()
            end
        end)
    end

    local all = vim.list_extend(vim.list_slice(lists), { "hunks" })
    frame.map(all, "n", ",d", function() open_selected(current_file(), true) end, "Open Ribbon Diff")
    frame.map(lists, "n", "<CR>", function() open_selected(current_file(), false) end, "Edit file in new tab")
    frame.map({ "hunks" }, "n", "<CR>", function()
        local item = frame.current("hunks")
        local line = item and not branch and not item.hunk.staged and item.hunk.line or nil
        open_selected(current_file(), false, line)
    end, "Edit file at hunk in new tab")
    frame.map(nil, "n", ",r", function() refresh(view) end, "Refresh Git status")
    if not branch then
        for _, name in ipairs(lists) do
            frame.map({ name }, { "n", "x" }, "<Tab>", function()
                local paths = vim.tbl_map(function(item) return item.path end, frame.selection(name))
                toggle(view, paths, name == "unstaged")
            end, name == "unstaged" and "Stage" or "Unstage")
        end
        frame.map(lists, "n", "dd", function()
            local path = current_file()
            frame.hold(function(release) discard(view, path, release) end)
        end, "Discard changes")
        frame.map({ "hunks" }, "n", "<Tab>", function()
            local item = frame.current("hunks")
            toggle_hunk(view, item and item.hunk)
        end, "Stage or unstage hunk")
        frame.map(nil, "n", ",c", function()
            frame.hold(function(release) commit(view, release) end)
        end, "Commit staged changes")
    end

    tray = view
    local message = not branch and pending[root] and "Updating index…" or "Loading…"
    render(view, { files = {}, message = message })
    refresh(view)
end

return M
