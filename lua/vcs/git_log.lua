--- Commit log: one float listing every branch's commits beside a lane graph. Enter swaps
--- the float's content for the commit's files and diff; q or Esc swaps it back.
local M = {}

local api = vim.api
local graphs = require("vcs.git_graph")
local text = require("ui.text")
local ns = api.nvim_create_namespace("user.git_log")
local cursor_ns = api.nvim_create_namespace("user.git_log.cursor")
local prompt_ns = api.nvim_create_namespace("user.git_log.prompt")

local PAGE = 100
--- Fetch the next page when the cursor is this close to the last row.
local LOOKAHEAD = 30
local MAX_LANES = 8
local MAX_AUTHOR = 16
local MAX_DETAIL_LINES = 20000
local LANES = { "Purple", "Cyan", "Orange", "Green", "Blue", "Yellow", "Red" }
local FORMAT = "--format=" .. table.concat({ "%H", "%P", "%an", "%ct", "%D", "%s" }, "%x1f")

local current

local function notify(message, level)
    vim.notify(vim.trim(message or ""), level or vim.log.levels.ERROR, { title = "Git log" })
end

local function git(root, args, callback, stdin)
    local ok, err = pcall(vim.system, vim.list_extend({ "git" }, args), { cwd = root, stdin = stdin },
        vim.schedule_wrap(callback))
    if not ok then
        callback({ code = -1, stdout = "", stderr = tostring(err) })
    end
end

local function highlights()
    local function get(name)
        return api.nvim_get_hl(0, { name = name, link = false })
    end
    local accent = get("MiniIconsPurple").fg or get("Title").fg or get("Special").fg
    local base = get("NormalFloat").bg or get("Normal").bg or 0
    local selection = get("PmenuSel").bg or get("Visual").bg
    local set = api.nvim_set_hl
    local function tint(amount)
        return accent and require("color").blend_int(accent, base, amount)
    end
    set(0, "GitLogBorder", { fg = accent, bg = get("NormalFloat").bg })
    set(0, "GitLogTitle", { fg = get("Normal").fg, bold = true })
    set(0, "GitLogAccent", { fg = accent, bold = true })
    set(0, "GitLogLocal", { fg = accent })
    set(0, "GitLogSelection", { bg = selection })
    set(0, "GitLogSelected", { bold = true })
    set(0, "GitLogBar", { fg = accent, bg = selection })
    set(0, "GitLogRef", { fg = accent, bg = tint(0.25) })
    set(0, "GitLogHead", { fg = base, bg = accent, bold = true })
    set(0, "GitLogMatch", { fg = get("Normal").fg, bg = tint(0.45) })
    for i, color in ipairs(LANES) do
        set(0, "GitLogLane" .. i, { link = "MiniIcons" .. color })
    end
end

local function lane_hl(color)
    return color and "GitLogLane" .. ((color - 1) % #LANES + 1) or "Comment"
end

--- Data -------------------------------------------------------------------------------

--- Badges for a full %D decoration: the checked-out branch first, then branches, remote
--- branches with no local twin on the same commit, and tags.
local function parse_refs(decoration)
    local head, locals, remotes, tags, twins = {}, {}, {}, {}, {}
    for _, ref in ipairs(vim.split(decoration, ", ", { plain = true, trimempty = true })) do
        local checked_out = ref:match("^HEAD %-> refs/heads/(.+)$")
        local branch = checked_out or ref:match("^refs/heads/(.+)$")
        local remote, tag = ref:match("^refs/remotes/(.+)$"), ref:match("^tag: refs/tags/(.+)$")
        if checked_out or ref == "HEAD" then
            head[1] = { name = checked_out or "HEAD", head = true }
        elseif branch then
            locals[#locals + 1] = { name = branch }
        elseif remote and not remote:find("/HEAD$") then
            remotes[#remotes + 1] = { name = remote }
        elseif tag then
            tags[#tags + 1] = { name = tag }
        end
        if branch then
            twins[branch] = true
        end
    end
    remotes = vim.tbl_filter(function(ref) return not twins[ref.name:match("^[^/]+/(.+)$")] end, remotes)
    return vim.iter({ head, locals, remotes, tags }):flatten():totable()
end

local function parse_commits(stdout)
    local commits = {}
    for _, record in ipairs(vim.split(stdout, "\0", { plain = true, trimempty = true })) do
        local sha, parents, author, time, refs, title =
            record:match("^(%x+)\31([^\31]*)\31([^\31]*)\31(%d*)\31([^\31]*)\31(.*)$")
        if sha then
            commits[#commits + 1] = {
                sha = sha, parents = vim.split(parents, " ", { trimempty = true }), author = author,
                time = tonumber(time) or 0, refs = parse_refs(refs), title = title,
            }
        end
    end
    return commits
end

local AGES = { { 31536000, "y" }, { 2592000, "mo" }, { 604800, "w" }, { 86400, "d" }, { 3600, "h" }, { 60, "m" } }

local function age(time, now)
    local seconds = math.max(0, now - time)
    for _, unit in ipairs(AGES) do
        if seconds >= unit[1] then
            return math.floor(seconds / unit[1]) .. unit[2]
        end
    end
    return "now"
end

--- Every query word must appear; case matters only when the query has an uppercase letter.
local function search(commits, query)
    local smart = not query:find("%u")
    local words = vim.split(query, "%s+", { trimempty = true })
    local found, total = {}, 0
    for _, commit in ipairs(commits) do
        if not commit.search then
            local names = vim.tbl_map(function(ref) return ref.name end, commit.refs)
            commit.search = table.concat({ commit.sha, commit.author, commit.title, table.concat(names, " ") }, "\n")
            commit.search_lower = commit.search:lower()
        end
        local haystack, hit = smart and commit.search_lower or commit.search, true
        for _, word in ipairs(words) do
            if not haystack:find(word, 1, true) then
                hit = false
                break
            end
        end
        if hit then
            total = total + 1
            if total <= PAGE then
                found[total] = commit
            end
        end
    end
    return found, total, words, smart
end

--- View -------------------------------------------------------------------------------

--- @param root string repository root
function M.open(root)
    if current then
        current.close()
    end
    highlights()

    local origin = api.nvim_get_current_win()
    local group = api.nvim_create_augroup("user.git_log", { clear = true })
    local view = {
        commits = {}, -- loaded into the graph so far
        all = nil, -- full history, once a filter has asked for it
        rows = {}, -- graph rows for `commits`
        lines = {}, -- buffer line → commit, false on connector lines
        titles = {}, -- buffer line → byte range of the commit title
        unpushed = {}, query = "", total = 0, more = true, loading = true, message = "Loading…",
    }
    local now = os.time()
    local win, prompt, detail
    local closed = false
    local buf = api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden = "hide"
    vim.bo[buf].modifiable = false
    vim.b[buf].git_log = "list"

    local function valid(id)
        return id ~= nil and api.nvim_win_is_valid(id)
    end

    local function close()
        if closed then
            return
        end
        closed = true
        current = nil
        pcall(api.nvim_del_augroup_by_id, group)
        local inside = api.nvim_get_current_win() == win or api.nvim_get_current_win() == prompt
        if inside then
            vim.cmd.stopinsert()
            if valid(origin) then
                api.nvim_set_current_win(origin)
            end
        end
        for _, id in ipairs({ prompt or -1, win or -1 }) do
            if valid(id) then
                pcall(api.nvim_win_close, id, true)
            end
        end
        if api.nvim_buf_is_valid(buf) then
            api.nvim_buf_delete(buf, { force = true })
        end
    end
    view.close = close

    local function geometry()
        local columns, lines = vim.o.columns, vim.o.lines - vim.o.cmdheight
        local width = math.max(20, math.min(math.floor(columns * 0.92), 180) - 2)
        local height = math.max(5, math.floor(lines * 0.85) - 2)
        return {
            relative = "editor", width = width, height = height,
            row = math.max(0, math.floor((lines - height - 2) / 2)),
            col = math.max(0, math.floor((columns - width - 2) / 2)),
        }
    end

    local function chrome()
        if not valid(win) then
            return
        end
        local wo = vim.wo[win]
        local title
        if detail then
            title = " " .. detail.commit.sha:sub(1, 7) .. " " .. text.truncate(detail.commit.title, 60) .. " "
        elseif view.query ~= "" then
            local shown = #view.found < view.total and (#view.found .. " of " .. view.total) or tostring(view.total)
            title = " Commits " .. shown .. (view.total == 1 and " match" or " matches")
                .. (view.all and "" or ", searching…") .. " "
        else
            title = " Commits "
        end
        local query = view.query:gsub("%%", "%%%%")
        wo.winbar = not detail and (prompt or view.query ~= "") and " %#GitLogAccent#/ %*" .. query or ""
        wo.cursorline = not detail and #view.lines > 0
        wo.wrap = false
        wo.foldenable = false
        wo.scrolloff = 1
        wo.winhighlight = "Normal:NormalFloat,FloatBorder:GitLogBorder,CursorLine:GitLogSelection,"
            .. "WinBar:NormalFloat,WinBarNC:NormalFloat"
        api.nvim_win_set_config(win, { title = { { title, "GitLogTitle" } }, title_pos = "left" })
    end

    --- Badges and age for the right edge, in at most `room` cells plus the age column.
    local function right_side(commit, room)
        local chunks, used = {}, 0
        for i, ref in ipairs(commit.refs) do
            local left = #commit.refs - i
            local label = " " .. text.truncate(ref.name, math.max(4, math.min(32, room - used - 7))) .. " "
            local width = api.nvim_strwidth(label) + 1
            if i > 1 and used + width + (left > 0 and 4 or 0) > room then
                chunks[#chunks + 1] = { "+" .. (left + 1) .. " ", "Comment" }
                break
            end
            chunks[#chunks + 1] = { label, ref.head and "GitLogHead" or "GitLogRef" }
            chunks[#chunks + 1] = { " " }
            used = used + width
        end
        chunks[#chunks + 1] = { ("%4s "):format(age(commit.time, now)), "Comment" }
        return chunks
    end

    local function width_of(chunks)
        local width = 0
        for _, chunk in ipairs(chunks) do
            width = width + api.nvim_strwidth(chunk[1])
        end
        return width
    end

    --- Chunks for a commit line, and which chunk is the title.
    local function commit_chunks(commit, graph, width, author_width)
        local chunks = vim.list_extend({ { " " } }, graph)
        chunks[#chunks + 1] = { graph[1] and "  " or "" }
        chunks[#chunks + 1] = { commit.sha:sub(1, 7), view.unpushed[commit.sha] and "GitLogLocal" or "Comment" }
        local author = text.truncate(commit.author, author_width)
        chunks[#chunks + 1] = { "  " .. author .. (" "):rep(author_width - api.nvim_strwidth(author) + 2), "Comment" }
        local left = width_of(chunks)
        local right = right_side(commit, math.floor((width - left) * 0.45))
        local room = math.max(1, width - left - width_of(right) - 2)
        local title = text.truncate(commit.title, room)
        chunks[#chunks + 1] = { title }
        local index = #chunks
        chunks[#chunks + 1] = { (" "):rep(math.max(1, width - left - width_of(right) - api.nvim_strwidth(title))) }
        local stop = #chunks
        return vim.list_extend(chunks, right), index, stop
    end

    local function draw_cursor()
        api.nvim_buf_clear_namespace(buf, cursor_ns, 0, -1)
        if detail or not valid(win) then
            return
        end
        local line = api.nvim_win_get_cursor(win)[1]
        if view.lines[line] then
            api.nvim_buf_set_extmark(buf, cursor_ns, line - 1, 0, {
                virt_text = { { "▎", "GitLogBar" } }, virt_text_pos = "overlay", priority = 300,
            })
            local title = view.titles[line]
            api.nvim_buf_set_extmark(buf, cursor_ns, line - 1, title[1], { end_col = title[2], hl_group = "GitLogSelected" })
        end
    end

    local function line_of(sha)
        for line, commit in ipairs(view.lines) do
            if commit and commit.sha == sha then
                return line
            end
        end
    end

    --- Draw the list. When a page only adds rows, earlier lines are left alone.
    local function render()
        if closed then
            return
        end
        local filtered = view.query ~= ""
        local width = geometry().width
        local cap = math.min(MAX_LANES, math.max(1, math.floor(width / 10)))
        local words, smart = {}, false
        local source = view.rows
        if filtered then
            local found
            found, view.total, words, smart = search(view.all or view.commits, view.query)
            view.found = found
            source = vim.tbl_map(function(commit) return { commit = commit } end, found)
        end
        local author_width = 0
        for _, row in ipairs(source) do
            if row.commit and author_width < MAX_AUTHOR then
                author_width = math.max(author_width, api.nvim_strwidth(vim.fn.strtrans(row.commit.author)))
            end
        end
        author_width = math.min(author_width, width >= 80 and MAX_AUTHOR or 8)

        local shape = not filtered and table.concat({ width, author_width, view.graph and view.graph:columns(cap) or 0 }, ":")
        local append = shape and shape == view.shape and view.drawn > 0
        local first = append and view.drawn + 1 or 1
        view.shape, view.drawn = shape, #source
        if not append then
            view.lines, view.titles = {}, {}
        end
        local start = #view.lines
        local lines, marks = {}, {}
        for i = first, #source do
            local row = source[i]
            local cells = filtered and {} or view.graph:draw(row, cap)
            if cells then
                local graph = vim.tbl_map(function(cell)
                    return { cell[1], cell[1] ~= " " and lane_hl(cell[2]) or nil }
                end, cells)
                local chunks, title, stop
                if row.commit then
                    chunks, title, stop = commit_chunks(row.commit, graph, width, author_width)
                else
                    chunks = vim.list_extend({ { " " } }, graph)
                end
                local at, parts, col, search_end = start + #lines, {}, 0, 0
                for c, chunk in ipairs(chunks) do
                    local next_col = col + #chunk[1]
                    if chunk[2] and next_col > col then
                        marks[#marks + 1] = { at, col, next_col, chunk[2], 150 }
                    end
                    if c == title then
                        view.titles[at + 1] = { col, next_col }
                    elseif c == stop then
                        search_end = col
                    end
                    parts[c], col = chunk[1], next_col
                end
                local line = table.concat(parts)
                local haystack = smart and line:lower() or line
                for _, word in ipairs(words) do
                    local s, e = haystack:find(word, 1, true)
                    while s and e <= search_end do
                        marks[#marks + 1] = { at, s - 1, e, "GitLogMatch", 160 }
                        s, e = haystack:find(word, e + 1, true)
                    end
                end
                lines[#lines + 1] = line
                view.lines[at + 1] = row.commit or false
            end
        end
        if #view.lines == 0 then
            local message = filtered and (view.all and "No matches" or "Searching…") or view.message
            lines = { " " .. message }
            marks = { { 0, 0, #lines[1], "Comment", 150 } }
        end
        vim.bo[buf].modifiable = true
        api.nvim_buf_set_lines(buf, start, -1, false, lines)
        vim.bo[buf].modifiable = false
        api.nvim_buf_clear_namespace(buf, ns, start, -1)
        for _, mark in ipairs(marks) do
            api.nvim_buf_set_extmark(buf, ns, mark[1], mark[2], { end_col = mark[3], hl_group = mark[4], priority = mark[5] })
        end
        chrome()
        draw_cursor()
    end

    local function select(line)
        if valid(win) and not detail then
            api.nvim_win_set_cursor(win, { math.max(1, math.min(line, api.nvim_buf_line_count(buf))), 0 })
            view.last_line = api.nvim_win_get_cursor(win)[1]
            draw_cursor()
        end
    end

    local function current_commit()
        return view.lines[detail and detail.line or api.nvim_win_get_cursor(win)[1]] or nil
    end

    --- Loading ------------------------------------------------------------------------

    local function add(commits, more)
        for _, commit in ipairs(commits) do
            view.commits[#view.commits + 1] = commit
            vim.list_extend(view.rows, view.graph:feed(commit))
        end
        view.more = more
        view.message = "No commits"
    end

    local function log(args, callback)
        local cmd = vim.list_extend({ "log", "--stdin", "--topo-order", "--decorate=full", "--no-show-signature",
            "--no-color", "-z", FORMAT }, args)
        git(root, cmd, function(result)
            if not closed then
                callback(result.code == 0 and parse_commits(result.stdout) or nil, result.stderr)
            end
        end, view.tips)
    end

    local function load_page()
        if view.all then
            local from = #view.commits
            add(vim.list_slice(view.all, from + 1, from + PAGE), #view.all > from + PAGE)
            render()
            return
        end
        view.loading = true
        log({ "-n", tostring(PAGE), "--skip", tostring(#view.commits) }, function(commits, err)
            view.loading = false
            if not commits then
                view.more, view.message = false, "Log unavailable"
                notify(err)
            else
                add(commits, #commits == PAGE)
            end
            if view.query == "" then
                render()
            end
        end)
    end

    local function load_more()
        if view.more and not view.loading and not detail and view.query == ""
            and #view.lines - api.nvim_win_get_cursor(win)[1] < LOOKAHEAD
        then
            load_page()
        end
    end

    --- Read the whole history once, so filters aren't limited to the loaded pages.
    local function load_all()
        if view.all or view.loading_all or not view.tips then
            return
        end
        view.loading_all = true
        log({}, function(commits, err)
            view.loading_all = false
            if not commits then
                notify(err)
                commits = view.commits
            end
            view.all = commits
            if view.query ~= "" then
                local commit = current_commit()
                render()
                if not detail then
                    select(commit and line_of(commit.sha) or 1)
                end
            end
        end)
    end

    local function load()
        git(root, { "rev-parse", "--verify", "--quiet", "HEAD" }, function(head)
            if closed then
                return
            end
            local oid = head.code == 0 and vim.trim(head.stdout) or nil
            view.graph = graphs.new(oid)
            git(root, { "rev-parse", "--branches", "--remotes", "--tags" }, function(refs)
                if closed then
                    return
                end
                -- Later pages start from these same commits even if a branch moves meanwhile.
                local tips = (oid and oid .. "\n" or "") .. (refs.code == 0 and refs.stdout or "")
                if tips == "" then
                    view.loading, view.more, view.message = false, false, "No commits yet"
                    render()
                    return
                end
                view.tips = tips
                local unpushed = { "rev-list", "--branches", "--not", "--remotes" }
                if oid then
                    table.insert(unpushed, 2, oid)
                end
                git(root, unpushed, function(result)
                    if closed then
                        return
                    end
                    for sha in (result.code == 0 and result.stdout or ""):gmatch("%x+") do
                        view.unpushed[sha] = true
                    end
                    load_page()
                    if view.query ~= "" then
                        load_all()
                    end
                end)
            end)
        end)
    end

    --- Commit detail ------------------------------------------------------------------

    local function back()
        if not detail then
            return
        end
        local previous = detail
        detail = nil
        api.nvim_win_set_buf(win, buf)
        chrome()
        api.nvim_win_call(win, function() vim.fn.winrestview(previous.view) end)
        draw_cursor()
    end

    local function show_commit()
        local commit = current_commit()
        if not commit or detail or view.opening then
            return
        end
        view.opening = true
        -- First-parent diffs show what a merge brought in; git's default is usually empty.
        git(root, {
            "show", "--no-color", "--no-show-signature", "--no-ext-diff", "--first-parent",
            "--stat=" .. (geometry().width - 2), "--patch", commit.sha, "--",
        }, function(result)
            view.opening = false
            if closed or prompt then
                return
            end
            if result.code ~= 0 then
                notify(result.stderr)
                return
            end
            local lines = vim.split(result.stdout, "\n", { plain = true })
            if lines[#lines] == "" then
                lines[#lines] = nil
            end
            if #lines > MAX_DETAIL_LINES then
                local cut = #lines - MAX_DETAIL_LINES
                lines = vim.list_slice(lines, 1, MAX_DETAIL_LINES)
                lines[#lines + 1] = ("… %d more lines"):format(cut)
            end
            local detail_buf = api.nvim_create_buf(false, true)
            api.nvim_buf_set_lines(detail_buf, 0, -1, false, lines)
            vim.bo[detail_buf].bufhidden = "wipe"
            detail = {
                commit = commit, line = api.nvim_win_get_cursor(win)[1],
                view = api.nvim_win_call(win, vim.fn.winsaveview),
            }
            api.nvim_win_set_buf(win, detail_buf)
            vim.bo[detail_buf].filetype = "git"
            vim.bo[detail_buf].modifiable = false
            vim.b[detail_buf].git_log = "detail"
            api.nvim_win_set_cursor(win, { 1, 0 })
            chrome()
            for _, key in ipairs({ "q", "<Esc>" }) do
                vim.keymap.set("n", key, back, { buffer = detail_buf, nowait = true, desc = "Back to commits" })
            end
        end)
    end

    --- Filter -------------------------------------------------------------------------

    local function set_query(query)
        if query == view.query then
            return
        end
        local commit = current_commit()
        view.query = query
        if query ~= "" then
            load_all()
        end
        render()
        select(query == "" and commit and line_of(commit.sha) or 1)
    end

    --- Move by commits, passing over connector lines.
    local function move(delta)
        local line = api.nvim_win_get_cursor(win)[1]
        local step = delta > 0 and 1 or -1
        local target, left = line, math.abs(delta)
        while left > 0 and view.lines[line + step] ~= nil do
            line = line + step
            if view.lines[line] then
                target, left = line, left - 1
            end
        end
        select(target)
        load_more()
    end

    local function prompt_config()
        local g = geometry()
        return {
            relative = "editor", row = g.row + 1, col = g.col + 1, width = g.width, height = 1,
            zindex = 52, style = "minimal", border = "none",
        }
    end

    local function filter()
        local input = api.nvim_create_buf(false, true)
        vim.bo[input].bufhidden = "wipe"
        vim.b[input].git_log = "prompt"
        api.nvim_buf_set_lines(input, 0, -1, false, { view.query })
        prompt = api.nvim_open_win(input, true, prompt_config())
        vim.wo[prompt].winhighlight = "Normal:NormalFloat"
        api.nvim_buf_set_extmark(input, prompt_ns, 0, 0, {
            virt_text = { { " " }, { "/ ", "GitLogAccent" } }, virt_text_pos = "inline", right_gravity = false,
        })
        chrome()
        local function apply()
            set_query(vim.trim(api.nvim_buf_get_lines(input, 0, 1, false)[1] or ""))
        end
        local function finish()
            -- TextChangedI waits for pending keys, so fast typing can get here first.
            apply()
            vim.cmd.stopinsert()
            local id = prompt
            prompt = nil
            api.nvim_set_current_win(win)
            if valid(id) then
                api.nvim_win_close(id, true)
            end
            chrome()
        end
        api.nvim_create_autocmd({ "TextChangedI", "TextChanged" }, {
            buffer = input,
            callback = apply,
        })
        for _, key in ipairs({ "<CR>", "<Esc>", "<C-c>" }) do
            vim.keymap.set({ "i", "n" }, key, finish, { buffer = input, nowait = true })
        end
        vim.keymap.set("i", "<C-j>", function() move(1) end, { buffer = input })
        vim.keymap.set("i", "<C-k>", function() move(-1) end, { buffer = input })
        vim.cmd.startinsert({ bang = true })
    end

    --- Window -------------------------------------------------------------------------

    win = api.nvim_open_win(buf, true, vim.tbl_extend("force", geometry(), {
        style = "minimal", border = "rounded", zindex = 50,
    }))
    current = view

    local function map(lhs, fn, desc)
        vim.keymap.set("n", lhs, fn, { buffer = buf, nowait = true, silent = true, desc = desc })
    end
    map("q", close, "Close")
    map("<Esc>", function()
        if view.query ~= "" then
            set_query("")
        else
            close()
        end
    end, "Clear filter or close")
    map("<CR>", show_commit, "Show commit")
    map("/", filter, "Filter all commits")
    for _, key in ipairs({ "j", "<Down>" }) do
        map(key, function() move(vim.v.count1) end, "Next commit")
    end
    for _, key in ipairs({ "k", "<Up>" }) do
        map(key, function() move(-vim.v.count1) end, "Previous commit")
    end

    api.nvim_create_autocmd("CursorMoved", {
        group = group,
        buffer = buf,
        callback = function()
            if detail or api.nvim_get_current_win() ~= win then
                return
            end
            local cursor = api.nvim_win_get_cursor(win)
            local line = cursor[1]
            if view.lines[line] == false then
                -- Keep going the way the cursor was heading; a commit always bounds connectors.
                local step = line < (view.last_line or 1) and -1 or 1
                local from = line
                while view.lines[line] == false do
                    line = line + step
                end
                if not view.lines[line] then
                    line = from
                    while view.lines[line] == false do
                        line = line - step
                    end
                end
            end
            if line ~= cursor[1] or cursor[2] ~= 0 then
                api.nvim_win_set_cursor(win, { line, 0 })
            end
            view.last_line = line
            draw_cursor()
            load_more()
        end,
    })
    api.nvim_create_autocmd("WinEnter", {
        group = group,
        callback = function()
            vim.schedule(function()
                local id = api.nvim_get_current_win()
                if not closed and id ~= win and id ~= prompt then
                    close()
                end
            end)
        end,
    })
    api.nvim_create_autocmd("WinClosed", {
        group = group,
        callback = function(args)
            if tonumber(args.match) == win then
                vim.schedule(close)
            end
        end,
    })
    api.nvim_create_autocmd("VimResized", {
        group = group,
        callback = function()
            api.nvim_win_set_config(win, geometry())
            if prompt then
                api.nvim_win_set_config(prompt, prompt_config())
            end
            render()
        end,
    })
    api.nvim_create_autocmd("ColorScheme", { group = group, callback = highlights })

    render()
    load()
end

return M
