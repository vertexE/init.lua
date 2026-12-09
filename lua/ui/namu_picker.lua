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

--- @class NamuPickerItem
--- @field row [string, string?][] Display chunks: text and optional highlight group.
--- @field value? any Passed to on_select and actions; nil marks a group header.
--- @field search? string Text the query matches against; defaults to the row text.

--- @class NamuPickerAction
--- @field keys string[]
--- @field desc string
--- @field handler fun(value: any, item: NamuPickerItem): boolean? Return true to close the picker.

--- @class NamuPickerOpts
--- @field title string
--- @field title_prefix? string Icon shown before the title.
--- @field width integer Content width in display cells; the window's minimum.
--- @field max_width? integer Widest the content may grow to fit rows; defaults to width.
--- @field initial_index? integer Item the cursor starts on.
--- @field on_select fun(value: any, item: NamuPickerItem)
--- @field actions? table<string, NamuPickerAction>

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
function M.pick(items, opts)
    local all = entries(items)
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
    local function highlight(buf, filtered)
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

    local keymaps = {}
    for name, action in pairs(opts.actions or {}) do
        keymaps[name] = {
            keys = action.keys,
            desc = action.desc,
            handler = function(item) return action.handler(resolve(item)) end,
        }
    end

    require("namu.selecta.selecta").pick(all, {
        title = opts.title,
        display = { mode = "raw" },
        preserve_order = true,
        initial_index = opts.initial_index,
        row_position = "top10",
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
        on_select = function(item) opts.on_select(resolve(item)) end,
    })
end

return M
