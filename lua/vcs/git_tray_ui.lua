--- Window layer for the Git status tray: one borderless frame float holding bordered
--- child floats (list panes and a text pane), laid out side by side or stacked.
---
--- List panes show items rendered for their width, keep a selection, and filter with `/`.
--- The frame closes as soon as focus leaves its windows, unless an action holds it.
local M = {}
local api = vim.api
local truncate = require("ui.text").truncate
local ns = api.nvim_create_namespace("user.git_tray")
local bar_ns = api.nvim_create_namespace("user.git_tray.bar")
local prompt_ns = api.nvim_create_namespace("user.git_tray.prompt")

--- Narrowest editor that still fits the two lists side by side.
local SIDE_BY_SIDE = 80
--- Gap between the screen edge and the panes.
local PAD = 1
local FILTER_PREFIX = { { " " }, { "/ ", "GitTrayAccent" } }
local FILTER_HINT = { { "esc", "Comment" } }

--- How each pane kind looks: list panes get a full rounded box, the text pane a top rule.
local KINDS = {
    list = { border = "rounded", side = 2, active_border = "GitTrayBorderActive", lead = "─", scrolloff = 1 },
    text = { border = { "─", "─", "─", "", "", "", "", "" }, side = 0, active_border = "FloatBorder", scrolloff = 0 },
}

--- @alias GitTrayChunks [string, string?][]

--- @class GitTrayItem
--- @field key any identity kept across refreshes
--- @field search string text the filter matches
--- @field render fun(width: integer): GitTrayChunks, GitTrayChunks? left and right-aligned chunks; called once per width

--- Display width of a chunk list.
function M.width(chunks)
    local width = 0
    for _, chunk in ipairs(chunks or {}) do
        width = width + api.nvim_strwidth(chunk[1])
    end
    return width
end
local width_of = M.width

local function clamp(value, low, high)
    return math.max(low, math.min(high, value))
end

local function valid(win)
    return win ~= nil and api.nvim_win_is_valid(win)
end

--- Query words, case-folded unless the query has an uppercase letter.
local function needles(query)
    local smart = query:find("%u") == nil
    local words = {}
    for word in query:gmatch("%S+") do
        words[#words + 1] = smart and word:lower() or word
    end
    return words, smart
end

local function highlights()
    local function get(name)
        return api.nvim_get_hl(0, { name = name, link = false })
    end
    local accent = get("MiniIconsPurple").fg or get("Title").fg or get("Special").fg
    local normal = get("NormalFloat")
    local selection = get("PmenuSel").bg or get("Visual").bg
    local subtle = get("CodeLensSeparator").fg or get("CursorLine").bg
    local set = api.nvim_set_hl
    set(0, "GitTrayBorderActive", { fg = accent, bg = normal.bg })
    set(0, "GitTrayBar", { fg = accent, bg = selection })
    set(0, "GitTrayAccent", { fg = accent, bold = true })
    set(0, "GitTraySelection", { bg = selection })
    set(0, "GitTraySelectionNC", { bg = subtle })
    set(0, "GitTrayTitle", { fg = get("Normal").fg, bold = true })
    set(0, "GitTrayTitleNC", { fg = get("Comment").fg })
    local function bg(name, fallback)
        return get(name).bg and { bg = get(name).bg } or { link = fallback }
    end
    set(0, "GitTrayLineAdd", bg("CodeDiffLineInsert", "DiffAdd"))
    set(0, "GitTrayLineDelete", bg("CodeDiffLineDelete", "DiffDelete"))
    set(0, "GitTrayWordAdd", bg("CodeDiffCharInsert", "DiffText"))
    set(0, "GitTrayWordDelete", bg("CodeDiffCharDelete", "DiffText"))
    set(0, "GitTrayMatch", { fg = get("Normal").fg, bg = accent and require("color").blend_int(accent, normal.bg or 0, 0.45) })
end

--- @class GitTrayPane
--- @field name string
--- @field kind "list"|"text"
--- @field style table entry of KINDS
--- @field buf integer
--- @field win? integer
--- @field width? integer content width
--- @field items GitTrayItem[]
--- @field visible GitTrayItem[]
--- @field cursor integer index into visible
--- @field query string
--- @field filtering boolean prompt open
--- @field label string title text for list panes
--- @field suffix? string after the count, e.g. "in lua/auth/session.lua"
--- @field title? GitTrayChunks override for the title's left part
--- @field title_right? GitTrayChunks
--- @field empty string placeholder when there are no items
--- @field on_move? fun(item: GitTrayItem?)

--- @class GitTrayFrameOpts
--- @field lists string[] list panes that sit side by side ("unstaged", "staged") or alone
--- @field labels table<string, string> list titles
--- @field on_close? fun()
--- @field on_focus? fun(name: string)

--- @param opts GitTrayFrameOpts
function M.open(opts)
    highlights()
    local frame = { lists = opts.lists, panes = {}, order = {}, holding = false, closed = false }
    frame.focused = opts.lists[1]
    frame.last_list = opts.lists[1]
    local group = api.nvim_create_augroup("user.git_tray." .. tostring(frame):match("0x%x+"), { clear = true })

    frame.outer_buf = api.nvim_create_buf(false, true)
    vim.bo[frame.outer_buf].bufhidden = "wipe"

    local function new_pane(name, kind)
        local buf = api.nvim_create_buf(false, true)
        vim.bo[buf].bufhidden = "wipe"
        vim.bo[buf].modifiable = false
        vim.b[buf].git_tray_pane = name
        frame.panes[name] = {
            name = name, kind = kind, style = KINDS[kind], buf = buf, items = {}, visible = {}, cursor = 1,
            query = "", filtering = false, label = opts.labels[name] or name, empty = "",
        }
        frame.order[#frame.order + 1] = name
    end
    for _, name in ipairs(opts.lists) do
        new_pane(name, "list")
    end
    new_pane("hunks", "list")
    new_pane("diff", "text")

    --- Lines before the first item: the filter row and its rule.
    local function offset(pane)
        return (pane.filtering or pane.query ~= "") and 2 or 0
    end

    local function rows(pane)
        if pane.kind == "text" then
            return api.nvim_buf_line_count(pane.buf)
        end
        return offset(pane) + math.max(1, #pane.visible)
    end

    function frame.owns(win)
        if win == frame.outer_win then
            return true
        end
        for _, pane in pairs(frame.panes) do
            if win == pane.win or win == pane.prompt_win then
                return true
            end
        end
        return false
    end

    function frame.active()
        return not frame.closed and valid(frame.outer_win)
    end

    function frame.close()
        if frame.closed then
            return
        end
        frame.closed = true
        pcall(api.nvim_del_augroup_by_id, group)
        for _, pane in pairs(frame.panes) do
            for _, win in ipairs({ pane.prompt_win or -1, pane.win or -1 }) do
                if valid(win) then
                    pcall(api.nvim_win_close, win, true)
                end
            end
        end
        if valid(frame.outer_win) then
            pcall(api.nvim_win_close, frame.outer_win, true)
        end
        vim.cmd.stopinsert()
        if opts.on_close then
            opts.on_close()
        end
    end

    function frame.focus(name)
        local pane = frame.panes[name]
        if pane and valid(pane.win) then
            api.nvim_set_current_win(pane.win)
        end
    end

    --- Run fn without closing when focus leaves (a diff tab, a confirm prompt). fn gets a
    --- release() for async work: it ends the hold and returns focus to the pane it left.
    function frame.hold(fn)
        if not frame.active() then
            return
        end
        local pane = frame.focused
        frame.holding = true
        local function release()
            frame.holding = false
            if frame.active() then
                frame.focus(pane)
            end
        end
        fn(release)
        if frame.owns(api.nvim_get_current_win()) then
            frame.holding = false
        end
    end

    function frame.win(name)
        return frame.panes[name or frame.focused].win
    end

    local function title_chunks(pane)
        local focused = frame.focused == pane.name
        local hl = focused and "GitTrayTitle" or "GitTrayTitleNC"
        local left = pane.title
        if left then
            left = vim.tbl_map(function(chunk) return { chunk[1], chunk[2] or hl } end, left)
        else
            local count = #pane.items
            local shown = (pane.query ~= "") and (#pane.visible .. " of " .. count) or tostring(count)
            left = { { " " .. pane.label .. " " .. shown .. (pane.suffix and " " .. pane.suffix or "") .. " ", hl } }
        end
        local border = focused and pane.style.active_border or "FloatBorder"
        local room = (pane.width or 0) + pane.style.side - 2
        local result, used = {}, 0
        if pane.style.lead then
            result[1], used = { pane.style.lead, border }, 1
        end
        for _, chunk in ipairs(left) do
            local text = truncate(chunk[1], math.max(0, room - used))
            if text ~= "" then
                result[#result + 1] = { text, chunk[2] }
                used = used + api.nvim_strwidth(text)
            end
        end
        local right = pane.title_right
        if right and used + width_of(right) + 3 <= room then
            result[#result + 1] = { string.rep("─", room - used - width_of(right) - 1), border }
            vim.list_extend(result, right)
        end
        return result
    end

    --- Window options and title: everything that follows focus and counts, not content.
    local function chrome(pane)
        if not valid(pane.win) then
            return
        end
        local focused = frame.focused == pane.name
        local wo = vim.wo[pane.win]
        wo.winhighlight = table.concat({
            "Normal:NormalFloat",
            "FloatBorder:" .. (focused and pane.style.active_border or "FloatBorder"),
            "CursorLine:" .. (focused and "GitTraySelection" or "GitTraySelectionNC"),
        }, ",")
        wo.cursorline = pane.kind == "list" and #pane.visible > 0
        wo.wrap = false
        wo.scrolloff = pane.style.scrolloff
        wo.sidescrolloff = 0
        api.nvim_win_set_config(pane.win, { title = title_chunks(pane), title_pos = "left" })
    end

    local function draw_bar(pane)
        api.nvim_buf_clear_namespace(pane.buf, bar_ns, 0, -1)
        if frame.focused == pane.name and pane.visible[pane.cursor] then
            api.nvim_buf_set_extmark(pane.buf, bar_ns, offset(pane) + pane.cursor - 1, 0, {
                virt_text = { { "▎", "GitTrayBar" } }, virt_text_pos = "overlay", priority = 300,
            })
        end
    end

    local function set_cursor(pane)
        if valid(pane.win) and #pane.visible > 0 then
            api.nvim_win_set_cursor(pane.win, { offset(pane) + pane.cursor, 0 })
        end
    end

    --- Size every pane for the editor and the current row counts; panes whose width
    --- changed are re-rendered.
    function frame.layout()
        if not frame.active() then
            return
        end
        local columns = vim.o.columns
        local lines = vim.o.lines - vim.o.cmdheight - (vim.o.laststatus > 0 and 1 or 0)
        local side = #frame.lists == 2 and columns >= SIDE_BY_SIDE
        -- The frame fills the editor; panes sit inside a one-cell margin.
        local width = math.max(20, columns - 2 * PAD)
        local height = math.max(12, lines - PAD)
        api.nvim_win_set_config(frame.outer_win, {
            relative = "editor", row = 0, col = 0, width = columns, height = math.max(12, lines),
        })
        frame.width = width

        local geometry, y = {}, PAD + 2
        local hunks_h = clamp(rows(frame.panes.hunks), 2, 6)
        if side then
            local list_h = clamp(math.max(rows(frame.panes[frame.lists[1]]), rows(frame.panes[frame.lists[2]])),
                2, math.max(2, math.floor(height / 4)))
            local left = math.floor((width - 2) / 2)
            geometry[frame.lists[1]] = { row = y, col = PAD, width = left - 2, height = list_h }
            geometry[frame.lists[2]] = { row = y, col = PAD + left + 2, width = width - left - 4, height = list_h }
            y = y + list_h + 3
        else
            local cap = #frame.lists == 1 and math.max(2, math.floor(height / 4)) or math.max(1, math.floor(height / 6))
            for _, name in ipairs(frame.lists) do
                local h = clamp(rows(frame.panes[name]), 1, cap)
                geometry[name] = { row = y, col = PAD, width = width - 2, height = h }
                y = y + h + 2
            end
            y = y + 1
        end
        geometry.hunks = { row = y, col = PAD, width = width - 2, height = hunks_h }
        y = y + hunks_h + 3
        geometry.diff = { row = y, col = PAD, width = width, height = math.max(1, lines - y - 1) }

        for _, name in ipairs(frame.order) do
            local pane, g = frame.panes[name], geometry[name]
            local resized = pane.width ~= math.max(1, g.width)
            pane.width = math.max(1, g.width)
            local config = {
                relative = "win", win = frame.outer_win, row = g.row, col = g.col, width = pane.width,
                height = math.max(1, g.height), zindex = 51, style = "minimal", focusable = true,
                border = pane.style.border, title = title_chunks(pane), title_pos = "left",
            }
            if valid(pane.win) then
                api.nvim_win_set_config(pane.win, config)
            else
                pane.win = api.nvim_open_win(pane.buf, false, config)
            end
            pane.rows = rows(pane)
            if resized and pane.kind == "list" then
                frame.render(name)
            else
                chrome(pane)
            end
        end
        local fill = {}
        for i = 1, math.max(12, lines) do
            fill[i] = ""
        end
        vim.bo[frame.outer_buf].modifiable = true
        api.nvim_buf_set_lines(frame.outer_buf, 0, -1, false, fill)
        vim.bo[frame.outer_buf].modifiable = false
        frame.render_header()
    end

    --- Re-layout when a pane's row count changed.
    local function reflow(pane)
        if rows(pane) ~= pane.rows then
            frame.layout()
        end
    end

    function frame.header(left, right)
        frame.header_left, frame.header_right = left, right
        frame.render_header()
    end

    function frame.render_header()
        if not frame.active() or not frame.header_left then
            return
        end
        local left, right = frame.header_left, frame.header_right or {}
        local gap = math.max(1, frame.width - width_of(left) - width_of(right))
        local chunks = vim.list_extend({ { string.rep(" ", PAD) } }, left)
        chunks[#chunks + 1] = { string.rep(" ", gap) }
        if width_of(left) + width_of(right) + 1 <= frame.width then
            vim.list_extend(chunks, right)
        end
        local buf = frame.outer_buf
        vim.bo[buf].modifiable = true
        api.nvim_buf_set_lines(buf, PAD, PAD + 1, false, {
            table.concat(vim.tbl_map(function(chunk) return chunk[1] end, chunks)),
        })
        vim.bo[buf].modifiable = false
        api.nvim_buf_clear_namespace(buf, ns, 0, -1)
        local col = 0
        for _, chunk in ipairs(chunks) do
            if chunk[2] and #chunk[1] > 0 then
                api.nvim_buf_set_extmark(buf, ns, PAD, col, { end_col = col + #chunk[1], hl_group = chunk[2] })
            end
            col = col + #chunk[1]
        end
    end

    local function matches(item, words, smart)
        local search = item.search or ""
        if smart then
            item.search_lower = item.search_lower or search:lower()
            search = item.search_lower
        end
        for _, word in ipairs(words) do
            if not search:find(word, 1, true) then
                return false
            end
        end
        return true
    end

    --- Rendered chunks for an item, computed once per width.
    local function rendered(item, width)
        if item.rendered_width ~= width then
            item.rendered_width = width
            item.left, item.right = item.render(width)
        end
        return item.left, item.right
    end

    function frame.render(name)
        local pane = frame.panes[name]
        if pane.kind ~= "list" or not frame.active() then
            return
        end
        local width = pane.width or 40
        local words, smart = needles(pane.query)
        local lines, marks = {}, {}
        local function add(left, right, highlight_matches)
            local line, col = "", 0
            local chunks = vim.list_extend({ { " " } }, left)
            if right and #right > 0 then
                local gap = width - 1 - width_of(left) - width_of(right) - 1
                if gap >= 1 then
                    chunks[#chunks + 1] = { string.rep(" ", gap) }
                    vim.list_extend(chunks, right)
                end
            end
            for _, chunk in ipairs(chunks) do
                if chunk[2] and #chunk[1] > 0 then
                    marks[#marks + 1] = { #lines, col, col + #chunk[1], chunk[2] }
                end
                line = line .. chunk[1]
                col = col + #chunk[1]
            end
            lines[#lines + 1] = line
            if highlight_matches and #words > 0 then
                local haystack = smart and line:lower() or line
                local stop = #line - (right and #table.concat(vim.tbl_map(function(c) return c[1] end, right)) or 0)
                for _, needle in ipairs(words) do
                    local from = 2
                    while true do
                        local s, e = haystack:find(needle, from, true)
                        if not s or e > stop then
                            break
                        end
                        marks[#marks + 1] = { #lines - 1, s - 1, e, "GitTrayMatch", 160 }
                        from = e + 1
                    end
                end
            end
        end

        if offset(pane) > 0 then
            -- While typing, the prompt float covers this row.
            if pane.filtering then
                lines[1] = ""
            else
                add(vim.list_extend(vim.list_slice(FILTER_PREFIX, 2), { { pane.query } }), FILTER_HINT)
            end
            lines[#lines + 1] = string.rep("─", width)
            marks[#marks + 1] = { #lines - 1, 0, #lines[#lines], "FloatBorder" }
        end
        for _, item in ipairs(pane.visible) do
            local left, right = rendered(item, width - 2)
            add(left, right, true)
        end
        if #pane.visible == 0 then
            add({ { pane.query ~= "" and "No matches" or pane.empty, "Comment" } })
        end

        vim.bo[pane.buf].modifiable = true
        api.nvim_buf_set_lines(pane.buf, 0, -1, false, lines)
        vim.bo[pane.buf].modifiable = false
        api.nvim_buf_clear_namespace(pane.buf, ns, 0, -1)
        for _, mark in ipairs(marks) do
            api.nvim_buf_set_extmark(pane.buf, ns, mark[1], mark[2], {
                end_col = mark[3], hl_group = mark[4], priority = mark[5] or 150,
            })
        end
        chrome(pane)
        set_cursor(pane)
        -- A list that shrank to fit keeps its old scroll; show it from the top.
        if valid(pane.win) and #lines <= api.nvim_win_get_height(pane.win) then
            api.nvim_win_call(pane.win, function() vim.fn.winrestview({ topline = 1 }) end)
        end
        draw_bar(pane)
    end

    --- Tell the pane's owner when the selected item changed.
    local function moved(pane, before)
        if not pane.on_move then
            return
        end
        local after = pane.visible[pane.cursor]
        if (before == nil) ~= (after == nil) or before and after and not vim.deep_equal(before.key, after.key) then
            pane.on_move(after)
        end
    end

    local function refilter(pane)
        local key = pane.visible[pane.cursor] and pane.visible[pane.cursor].key
        local words, smart = needles(pane.query)
        pane.visible = vim.tbl_filter(function(item) return matches(item, words, smart) end, pane.items)
        pane.cursor = 1
        for i, item in ipairs(pane.visible) do
            if key ~= nil and vim.deep_equal(item.key, key) then
                pane.cursor = i
                break
            end
        end
    end

    --- Re-filter after a query change, then resize, render and report the move.
    local function requery(pane)
        local before = pane.visible[pane.cursor]
        refilter(pane)
        reflow(pane)
        frame.render(pane.name)
        moved(pane, before)
    end

    --- Replace a list's items, keeping the selected key, query and focus.
    --- @param items GitTrayItem[]
    function frame.set(name, items, extra)
        local pane = frame.panes[name]
        local before = pane.visible[pane.cursor]
        local index = pane.cursor
        pane.items = items
        for k, v in pairs(extra or {}) do
            pane[k] = v
        end
        refilter(pane)
        if before and not (pane.visible[pane.cursor] and vim.deep_equal(pane.visible[pane.cursor].key, before.key)) then
            pane.cursor = clamp(index, 1, math.max(1, #pane.visible))
        end
        reflow(pane)
        frame.render(name)
        moved(pane, before)
    end

    --- @return GitTrayItem?
    function frame.current(name)
        local pane = frame.panes[name]
        return pane.visible[pane.cursor]
    end

    --- Items under a visual range in a list pane, or the current item.
    function frame.selection(name)
        local pane = frame.panes[name]
        local mode = api.nvim_get_mode().mode
        if mode == "v" or mode == "V" or mode == "\22" then
            local a, b = vim.fn.line("v"), vim.fn.line(".")
            vim.cmd.normal({ args = { vim.keycode("<Esc>") }, bang = true })
            local result = {}
            for line = math.min(a, b), math.max(a, b) do
                local item = pane.visible[line - offset(pane)]
                if item then
                    result[#result + 1] = item
                end
            end
            return result
        end
        return { pane.visible[pane.cursor] }
    end

    --- @param lines string[]
    --- @param marks { [1]: integer, [2]: integer, [3]: table }[] row, col, extmark opts
    function frame.text(name, lines, marks, title, title_right)
        local pane = frame.panes[name]
        pane.title, pane.title_right = title, title_right
        vim.bo[pane.buf].modifiable = true
        api.nvim_buf_set_lines(pane.buf, 0, -1, false, lines)
        vim.bo[pane.buf].modifiable = false
        api.nvim_buf_clear_namespace(pane.buf, ns, 0, -1)
        for _, mark in ipairs(marks) do
            pcall(api.nvim_buf_set_extmark, pane.buf, ns, mark[1], mark[2], mark[3])
        end
        if valid(pane.win) then
            api.nvim_win_set_cursor(pane.win, { 1, 0 })
            chrome(pane)
        end
    end

    local function focused(name)
        if frame.focused == name then
            return
        end
        frame.focused = name
        if vim.tbl_contains(frame.lists, name) then
            frame.last_list = name
        end
        for _, pane in pairs(frame.panes) do
            chrome(pane)
            draw_bar(pane)
        end
        if opts.on_focus then
            opts.on_focus(name)
        end
    end

    -- Filter prompt: a one-line float over the pane's first row.
    function frame.filter(name)
        local pane = frame.panes[name]
        pane.filtering = true
        reflow(pane)
        frame.render(name)
        local buf = api.nvim_create_buf(false, true)
        vim.bo[buf].bufhidden = "wipe"
        api.nvim_buf_set_lines(buf, 0, -1, false, { pane.query })
        pane.prompt_win = api.nvim_open_win(buf, true, {
            relative = "win", win = pane.win, row = 0, col = 0, width = pane.width, height = 1,
            zindex = 53, style = "minimal", border = "none",
        })
        vim.wo[pane.prompt_win].winhighlight = "Normal:NormalFloat"
        local function decorate()
            api.nvim_buf_clear_namespace(buf, prompt_ns, 0, -1)
            api.nvim_buf_set_extmark(buf, prompt_ns, 0, 0, {
                virt_text = FILTER_PREFIX, virt_text_pos = "inline", right_gravity = false,
            })
            api.nvim_buf_set_extmark(buf, prompt_ns, 0, 0, {
                virt_text = vim.list_extend(vim.list_slice(FILTER_HINT), { { " " } }), virt_text_pos = "right_align",
            })
        end
        decorate()
        local function finish()
            vim.cmd.stopinsert()
            local win = pane.prompt_win
            pane.prompt_win = nil
            pane.filtering = false
            -- Focus first: closing a window that isn't current enters nothing foreign.
            frame.focus(name)
            if valid(win) then
                api.nvim_win_close(win, true)
            end
            if frame.active() then
                reflow(pane)
                frame.render(name)
            end
        end
        api.nvim_create_autocmd({ "TextChangedI", "TextChanged" }, {
            buffer = buf,
            callback = function()
                pane.query = api.nvim_buf_get_lines(buf, 0, 1, false)[1] or ""
                requery(pane)
                decorate()
            end,
        })
        for _, key in ipairs({ "<Esc>", "<CR>", "<C-c>" }) do
            vim.keymap.set({ "i", "n" }, key, finish, { buffer = buf, nowait = true })
        end
        for key, delta in pairs({ ["<C-j>"] = 1, ["<C-k>"] = -1 }) do
            vim.keymap.set("i", key, function()
                local before = pane.visible[pane.cursor]
                pane.cursor = clamp(pane.cursor + delta, 1, math.max(1, #pane.visible))
                set_cursor(pane)
                draw_bar(pane)
                moved(pane, before)
            end, { buffer = buf })
        end
        vim.cmd.startinsert({ bang = true })
    end

    function frame.clear_filter(name)
        local pane = frame.panes[name]
        if pane.query == "" then
            return false
        end
        pane.query = ""
        requery(pane)
        return true
    end

    --- Map keys in panes; names nil = every pane.
    function frame.map(names, modes, lhs, fn, desc)
        for _, name in ipairs(names or frame.order) do
            vim.keymap.set(modes, lhs, fn, { buffer = frame.panes[name].buf, nowait = true, silent = true, desc = desc })
        end
    end

    -- Open windows.
    frame.outer_win = api.nvim_open_win(frame.outer_buf, false, {
        relative = "editor", row = 1, col = 1, width = 40, height = 12, style = "minimal",
        border = "none", focusable = false, zindex = 50,
    })
    vim.wo[frame.outer_win].winhighlight = "Normal:NormalFloat"
    frame.layout()

    for _, name in ipairs(frame.order) do
        local pane = frame.panes[name]
        if pane.kind == "list" then
            api.nvim_create_autocmd("CursorMoved", {
                group = group,
                buffer = pane.buf,
                callback = function()
                    if api.nvim_get_current_win() ~= pane.win then
                        return
                    end
                    local cursor = api.nvim_win_get_cursor(pane.win)
                    local index = clamp(cursor[1] - offset(pane), 1, math.max(1, #pane.visible))
                    if cursor[1] ~= offset(pane) + index or cursor[2] ~= 0 then
                        set_cursor(pane)
                    end
                    if index ~= pane.cursor then
                        local before = pane.visible[pane.cursor]
                        pane.cursor = index
                        draw_bar(pane)
                        moved(pane, before)
                    end
                end,
            })
        end
    end

    api.nvim_create_autocmd("WinEnter", {
        group = group,
        callback = function()
            local win = api.nvim_get_current_win()
            if frame.owns(win) then
                frame.holding = false
                for _, name in ipairs(frame.order) do
                    if frame.panes[name].win == win then
                        focused(name)
                    end
                end
                return
            end
            if frame.holding then
                return
            end
            -- A new float briefly shows another buffer; check once things settle.
            vim.schedule(function()
                if frame.active() and not frame.holding and not frame.owns(api.nvim_get_current_win()) then
                    frame.close()
                end
            end)
        end,
    })
    api.nvim_create_autocmd("WinClosed", {
        group = group,
        callback = function(args)
            local win = tonumber(args.match)
            if frame.closed or frame.holding then
                return
            end
            for _, pane in pairs(frame.panes) do
                if win == pane.win then
                    vim.schedule(frame.close)
                end
            end
        end,
    })
    api.nvim_create_autocmd("VimResized", { group = group, callback = frame.layout })
    api.nvim_create_autocmd("ColorScheme", { group = group, callback = highlights })

    -- Shared keys. J/K walk lists → hunks → diff.
    local below = { hunks = "diff" }
    local above = { diff = "hunks", hunks = true }
    for _, name in ipairs(opts.lists) do
        below[name] = "hunks"
    end
    frame.map(nil, "n", "q", frame.close, "Close")
    frame.map(nil, "n", "<Esc>", function()
        if not frame.clear_filter(frame.focused) then
            frame.close()
        end
    end, "Clear filter or close")
    frame.map(nil, "n", "J", function()
        if below[frame.focused] then
            frame.focus(below[frame.focused])
        end
    end, "Next pane")
    frame.map(nil, "n", "K", function()
        local target = above[frame.focused]
        if target then
            frame.focus(target == true and frame.last_list or target)
        end
    end, "Previous pane")
    frame.map(opts.lists, "n", "h", function() frame.focus(frame.lists[1]) end, "Left list")
    frame.map(opts.lists, "n", "l", function() frame.focus(frame.lists[#frame.lists]) end, "Right list")
    local filterable = vim.list_extend(vim.list_slice(opts.lists), { "hunks" })
    frame.map(filterable, "n", "/", function() frame.filter(frame.focused) end, "Filter")
    for _, key in ipairs({ "o", "O", "i", "a", "I", "A", "c", "s", "S", "C" }) do
        frame.map(nil, "n", key, "<Nop>")
    end

    api.nvim_set_current_win(frame.panes[frame.focused].win)
    return frame
end

return M
