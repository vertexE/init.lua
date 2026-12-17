-- Namu-style picker: pre-highlighted rows in a selecta window, filtered with rg.
--
-- Rows are chunk lists ({ { text, hl_group? }, ... }) so callers render once and the
-- picker re-applies their highlights. Items without a `value` are group headers: they
-- stay visible while any item beneath them matches, and selecting one picks the first
-- item shown under it.
local M = {}
local api = vim.api

local CURRENT_ICON = " " -- namu's current-item marker
local PADDING = string.rep(" ", api.nvim_strwidth(CURRENT_ICON))
local namespace = api.nvim_create_namespace("user.namu_picker")
local range_namespace = api.nvim_create_namespace("user.namu_picker.range")

--- @class NamuPickerItem
--- @field row [string, string?][] Display chunks: text and optional highlight group.
--- @field value? any Passed to on_select and actions; nil marks a group header.
--- @field search? string Text the query matches against; defaults to the row text.

--- @class NamuPickerAction
--- @field keys string[]
--- @field desc string
--- @field handler fun(value: any, item: NamuPickerItem, values: any[]): boolean? Return true to close
---   the picker. `values` is the `V` range in normal_mode pickers, else just `value`.
--- @field modes? string[] normal_mode pickers only: where the keys work; defaults to { "n" }.

--- @class NamuPickerOpts
--- @field title string
--- @field title_prefix? string Icon shown before the title.
--- @field width integer Content width in display cells; the window's minimum.
--- @field max_width? integer Widest the content may grow to fit rows; defaults to width.
--- @field initial_index? integer Item the cursor starts on.
--- @field on_select? fun(value: any, item: NamuPickerItem)
--- @field actions? table<string, NamuPickerAction>
--- @field normal_mode? boolean Open in normal mode, where actions live; insert mode only edits the query.

--- @class NamuPicker
--- @field active fun(): boolean
--- @field win fun(): integer Prompt window, which holds focus.
--- @field close fun()
--- @field set fun(items: NamuPickerItem[], title?: string) Replace the rows, keeping query and selection.
--- @field hold fun(fn: fun()) Run fn without the picker closing when focus leaves it.

--- @param row [string, string?][]
--- @return string
function M.text(row)
    return table.concat(vim.tbl_map(function(chunk) return chunk[1] end, row))
end

-- rg as the fuzzy matcher: query characters in order, anything between them.
local function pattern(query)
    local chars = {}
    for char in query:gsub("%s", ""):gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        chars[#chars + 1] = char:gsub("[%^%$%(%)%.%[%]%*%+%-%?%{%}|\\]", "\\%0")
    end
    return table.concat(chars, ".*?")
end

--- Wrap items for selecta, which expects `value` to be a table it can index, so the
--- caller's item sits on `item` instead. Choices also record their group header.
local function entries(items)
    local result, header = {}, nil
    for _, item in ipairs(items) do
        local entry = { item = item, row = item.row, text = vim.trim(M.text(item.row)) }
        if item.value == nil then
            header = entry
        else
            entry.choice = true
            entry.header = header
            entry.search = item.search or entry.text
        end
        result[#result + 1] = entry
    end
    return result
end

--- @param items NamuPickerItem[]
--- @param opts NamuPickerOpts
--- @return NamuPicker
function M.pick(items, opts)
    local selecta = require("namu.selecta.selecta")
    local all = entries(items)
    local state, namu_opts -- selecta's own, captured below
    local anchor -- first row of a `V` range
    -- Entries currently shown, so a header can resolve to the first choice under it.
    local visible = all

    local function filter(all, query)
        local regex = pattern(query)
        if regex == "" then
            visible = all
            return all, ""
        end
        local choices = vim.tbl_filter(function(item) return item.choice end, all)
        local input = table.concat(vim.tbl_map(function(item) return item.search end, choices), "\n")
        local result = vim.system(
            { "rg", "--no-config", "--smart-case", "--line-number", "--color=never", "-e", regex },
            { stdin = input, text = true }
        ):wait()
        local matched = {}
        for line in (result.stdout or ""):gmatch("[^\n]+") do
            local item = choices[tonumber(line:match("^(%d+):"))]
            if item then
                matched[item] = true
                if item.header then
                    matched[item.header] = true
                end
            end
        end
        visible = vim.tbl_filter(function(item) return matched[item] end, all)
        -- Empty query string stops selecta from re-filtering with its own matcher.
        return visible, ""
    end

    -- Re-apply row highlights after selecta renders.
    local function highlight(buf, filtered, merged)
        namu_opts = merged
        anchor = nil -- rows moved
        api.nvim_buf_clear_namespace(buf, namespace, 0, -1)
        for line, item in ipairs(filtered) do
            local col = #PADDING
            for _, chunk in ipairs(item.row or {}) do
                if chunk[2] and #chunk[1] > 0 then
                    api.nvim_buf_set_extmark(buf, namespace, line - 1, col, {
                        end_col = col + #chunk[1], hl_group = chunk[2], priority = 150,
                    })
                end
                col = col + #chunk[1]
            end
        end
    end

    -- Headers resolve to the first item shown beneath them.
    local function resolve(item)
        if item and not item.choice then
            for i, shown in ipairs(visible) do
                if shown == item then
                    item = visible[i + 1]
                    break
                end
            end
        end
        if item and item.choice then
            return item.item.value, item.item
        end
    end

    local keymaps = {
        capture = { keys = { "<Plug>(namu-picker-state)" }, handler = function(_, current) state = current end },
    }
    if opts.normal_mode then
        -- Drop namu's own insert-mode extras; actions are mapped separately, per mode.
        keymaps.bookmark = { keys = {} }
        keymaps.sidebar = { keys = {} }
    end
    for name, action in pairs(not opts.normal_mode and opts.actions or {}) do
        keymaps[name] = {
            keys = action.keys,
            desc = action.desc,
            handler = function(item)
                local value, source = resolve(item)
                return action.handler(value, source, { value })
            end,
        }
    end

    local function paint_range()
        if not state then
            return
        end
        api.nvim_buf_clear_namespace(state.buf, range_namespace, 0, -1)
        if anchor then
            local row = api.nvim_win_get_cursor(state.win)[1]
            for line = math.min(anchor, row), math.max(anchor, row) do
                -- Above namu's current-row highlight, so the whole range reads as one block.
                api.nvim_buf_set_extmark(state.buf, range_namespace, line - 1, 0, { line_hl_group = "Visual", priority = 210 })
            end
        end
    end

    selecta.pick(all, {
        title = opts.title,
        display = { mode = "raw" },
        preserve_order = true,
        initial_index = opts.initial_index,
        row_position = "top10",
        normal_mode = opts.normal_mode,
        jump = opts.normal_mode and { enabled = false } or nil,
        logical_item_counter = function(list)
            return #vim.tbl_filter(function(item) return item.choice end, list)
        end,
        on_move = opts.normal_mode and paint_range or nil,
        current_highlight = { enabled = true, hl_group = "NamuCurrentItem", prefix_icon = CURRENT_ICON },
        window = {
            border = "rounded",
            title_pos = "center",
            title_prefix = opts.title_prefix,
            min_width = opts.width + 4,
            max_width = (opts.max_width or opts.width) + 4,
            show_footer = true,
            footer_pos = "right",
        },
        formatter = function(item) return PADDING .. M.text(item.row) end,
        pre_filter = filter,
        hooks = { on_render = highlight },
        custom_keymaps = keymaps,
        on_select = function(item)
            if opts.on_select then
                opts.on_select(resolve(item))
            end
        end,
    })
    vim.fn.maparg("<Plug>(namu-picker-state)", "i", false, true).callback()

    local picker = {}

    function picker.active()
        return state.active and api.nvim_win_is_valid(state.prompt_win) and api.nvim_win_is_valid(state.win)
    end

    function picker.win()
        return state.prompt_win
    end

    function picker.close()
        if state.active then
            selecta.close_picker(state)
        end
    end

    local function move_to(row)
        row = math.max(1, math.min(row, #state.filtered_items))
        if #state.filtered_items > 0 then
            api.nvim_win_set_cursor(state.win, { row, 0 })
            state.user_navigated = true
            require("namu.selecta.common").update_current_highlight(state, namu_opts, row - 1)
            paint_range()
        end
    end

    local function current_row()
        return api.nvim_win_get_cursor(state.win)[1]
    end

    function picker.set(new_items, title)
        if not picker.active() then
            return
        end
        local ui = require("namu.selecta.ui")
        local selected = resolve(visible[current_row()])
        local fresh = entries(new_items)
        -- Selecta holds on to this table, so refill it in place.
        for i = 1, math.max(#all, #fresh) do
            all[i] = fresh[i]
        end
        namu_opts.title = title or namu_opts.title
        -- Fit the longest row and stay centred; filtering then keeps that width.
        namu_opts.window.min_width = math.max(opts.width + 4, api.nvim_strwidth(namu_opts.title) + 2)
        local width = ui.calculate_window_size(all, namu_opts, namu_opts.formatter, 0, state.picker_id)
        namu_opts.window.min_width = width - namu_opts.window.padding - 1 -- selecta adds these back
        _, state.col = ui.get_window_position(width, namu_opts.row_position, namu_opts, state.picker_id)
        selecta.process_query(state, namu_opts)
        if selected ~= nil then
            for row, entry in ipairs(visible) do
                if entry.choice and vim.deep_equal(entry.item.value, selected) then
                    move_to(row)
                    break
                end
            end
        end
    end

    function picker.hold(fn)
        if not picker.active() then
            return
        end
        state.in_custom_action = true -- selecta checks this before closing on WinLeave
        fn()
        if api.nvim_get_current_win() == state.prompt_win then
            state.in_custom_action = false
        end
    end

    if opts.normal_mode then
        -- `Namu resume` can't restore these mappings, so keep this picker out of it.
        state._resume_saved = true
        local function map(modes, key, fn, desc)
            vim.keymap.set(modes, key, fn, { buffer = state.prompt_buf, nowait = true, silent = true, desc = desc })
        end
        api.nvim_create_autocmd("WinEnter", {
            buffer = state.prompt_buf,
            callback = function()
                -- A new float briefly shows the prompt's buffer, so check the window too.
                if api.nvim_get_current_win() == state.prompt_win then
                    state.in_custom_action = false
                end
            end,
        })
        map("n", "q", picker.close, "Close")
        map("n", "<Esc>", function()
            if anchor then
                anchor = nil
                paint_range()
            else
                picker.close()
            end
        end, "Cancel range or close")
        map("n", "gg", function() move_to(1) end, "First item")
        map("n", "G", function() move_to(#state.filtered_items) end, "Last item")
        for key, direction in pairs({ ["<C-d>"] = 1, ["<C-u>"] = -1 }) do
            map("n", key, function()
                local half = math.max(1, math.floor(api.nvim_win_get_height(state.win) / 2))
                move_to(current_row() + direction * half)
            end, "Half page")
        end
        for _, key in ipairs({ "v", "V" }) do
            map("n", key, function()
                anchor = not anchor and current_row() or nil
                paint_range()
            end, "Select a range")
        end
        -- The prompt is a single line.
        map("n", "o", "<Nop>")
        map("n", "O", "<Nop>")
        for _, action in pairs(opts.actions or {}) do
            for _, key in ipairs(action.keys) do
                map(action.modes or { "n" }, key, function()
                    local row = current_row()
                    local value, item = resolve(visible[row])
                    local values = {}
                    for line = math.min(anchor or row, row), math.max(anchor or row, row) do
                        local entry = visible[line]
                        if entry and entry.choice then
                            values[#values + 1] = entry.item.value
                        end
                    end
                    anchor = nil
                    paint_range()
                    if action.handler(value, item, values) then
                        picker.close()
                    end
                end, action.desc)
            end
        end
        vim.cmd.stopinsert()
    end
    return picker
end

return M
