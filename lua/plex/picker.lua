-- Plex picker: same rows as the status split, shown in the namu-style picker.
local M = {}
local plex = require("plex")
local ui = require("plex.ui")

local WIDTH = 46

--- Picker items: one per row; directory rows are headers, process rows carry their pane.
local function items()
    local rows, panes = ui.rows(WIDTH)
    local result, header = {}, nil
    for i, row in ipairs(rows) do
        local pane = panes[i]
        local item = { row = row, value = pane }
        if pane then
            -- Search directory and process names (not icons), so "nvimcl" finds claude in nvim.
            item.search = header[2][1] .. " " .. row[2][1] .. row[3][1]
        else
            header = row
        end
        result[#result + 1] = item
    end
    return result
end

--- Worktree action: picker closes first, then `fn(worktree, tab_ids)` runs.
local function worktree_action(all, fn)
    return function(pane)
        local wt = pane and pane.worktree
        if not wt then
            vim.notify("Not a PlexTree worktree", vim.log.levels.WARN, { title = "Plex" })
            return false
        end
        local tab_ids = {}
        for _, entry in ipairs(all) do
            local value = entry.value
            if value and value.worktree and value.worktree.path == wt.path then
                tab_ids[#tab_ids + 1] = value.tab_id
            end
        end
        vim.schedule(function() fn(wt, tab_ids) end)
        return true
    end
end

--- Open the picker. `opts.title` replaces the window title; `opts.on_select` receives
--- the chosen tab instead of focusing it (e.g. tagging).
function M.open(opts)
    opts = opts or {}
    local all = items()
    if #all == 0 then
        vim.notify("No Plex tabs", vim.log.levels.WARN, { title = "Plex" })
        return
    end
    require("ui.namu_picker").pick(all, {
        title = opts.title or " Plex ",
        title_prefix = "󱙝 ",
        width = WIDTH,
        on_select = opts.on_select or plex.open_tab,
        actions = {
            tag = {
                keys = { "<C-e>" },
                desc = "Tag Plex tab",
                handler = function(pane)
                    plex.tag_tab(pane)
                    return true
                end,
            },
            tree_apply = {
                keys = { "<C-a>" },
                desc = "Apply worktree changes (3-way)",
                handler = worktree_action(all, function(wt) require("plex.tree").apply(wt) end),
            },
            tree_diff = {
                keys = { "<C-d>" },
                desc = "Diff Claude's commit against the working tree",
                handler = worktree_action(all, function(wt) require("plex.tree").diff(wt) end),
            },
            tree_remove = {
                keys = { "<C-x>" },
                desc = "Close worktree tabs and remove it",
                handler = worktree_action(all, function(wt, tab_ids) require("plex.tree").remove(wt, tab_ids) end),
            },
        },
    })
end

return M
