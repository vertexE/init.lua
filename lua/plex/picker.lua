-- Namu-style Plex picker: same rows as the status split, filtered with rg.
local M = {}
local api = vim.api
local plex = require("plex")
local ui = require("plex.ui")

local WIDTH = 46
local CURRENT_ICON = " " -- namu's current-item marker
local PADDING = string.rep(" ", api.nvim_strwidth(CURRENT_ICON))
local namespace = api.nvim_create_namespace("user.plex.picker")

local function text(row)
    return table.concat(vim.tbl_map(function(chunk) return chunk[1] end, row))
end

--- Selecta items: one per row; process rows carry their pane and directory header.
local function items()
    local rows, panes = ui.rows(WIDTH)
    local result, header = {}, nil
    for i, row in ipairs(rows) do
        local pane = panes[i]
        local item = { row = row, text = vim.trim(text(row)), value = pane }
        if pane then
            item.header = header
            -- Search directory and process names (not icons), so "nvimcl" finds claude in nvim.
            item.search = header.row[2][1] .. " " .. row[2][1] .. row[3][1]
        else
            header = item
        end
        result[#result + 1] = item
    end
    return result
end

-- rg as the fuzzy matcher: query characters in order, anything between them.
local function pattern(query)
    local chars = {}
    for char in query:gsub("%s", ""):gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        chars[#chars + 1] = char:gsub("[%^%$%(%)%.%[%]%*%+%-%?%{%}|\\]", "\\%0")
    end
    return table.concat(chars, ".*?")
end

-- Items currently shown, so a directory row can resolve to the first process under it.
local visible = {}

local function filter(all, query)
    local regex = pattern(query)
    if regex == "" then
        visible = all
        return all, ""
    end
    local processes = vim.tbl_filter(function(item) return item.header ~= nil end, all)
    local input = table.concat(vim.tbl_map(function(item) return item.search end, processes), "\n")
    local result = vim.system({ "rg", "--no-config", "--smart-case", "--line-number", "--color=never", "-e", regex },
        { stdin = input, text = true }):wait()
    local matched = {}
    for line in (result.stdout or ""):gmatch("[^\n]+") do
        local item = processes[tonumber(line:match("^(%d+):"))]
        if item then
            matched[item] = true
            matched[item.header] = true
        end
    end
    visible = vim.tbl_filter(function(item) return matched[item] end, all)
    -- Empty query string stops selecta from re-filtering with its own matcher.
    return visible, ""
end

-- Re-apply plex row highlights (icon state, Comment directories) after selecta renders.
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

function M.open()
    local all = items()
    if #all == 0 then
        vim.notify("No Plex tabs", vim.log.levels.WARN, { title = "Plex" })
        return
    end
    require("namu.selecta.selecta").pick(all, {
        title = " Plex ",
        display = { mode = "raw" },
        preserve_order = true,
        row_position = "top10",
        current_highlight = { enabled = true, hl_group = "NamuCurrentItem", prefix_icon = CURRENT_ICON },
        window = {
            border = "rounded",
            title_pos = "center",
            title_prefix = "󱙝 ",
            min_width = WIDTH + 4,
            max_width = WIDTH + 4,
            show_footer = true,
            footer_pos = "right",
        },
        formatter = function(item) return PADDING .. text(item.row) end,
        pre_filter = filter,
        hooks = { on_render = highlight },
        custom_keymaps = {
            tag = {
                keys = { "<C-e>" },
                desc = "Tag Plex tab",
                handler = function(item)
                    if item and item.value then
                        vim.schedule(function() plex.tag_tab(item.value) end)
                    end
                    return true
                end,
            },
        },
        on_select = function(item)
            -- Directory rows open the first process shown beneath them.
            for i, shown in ipairs(visible) do
                if shown == item and not item.value then
                    item = visible[i + 1]
                    break
                end
            end
            plex.open_tab(item and item.value)
        end,
    })
end

return M
