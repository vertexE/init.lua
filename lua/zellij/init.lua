-- Zellij integration: the tab menu, named tabs, worktree agents and messages to agents.
local cli = require("zellij.cli")
local state = require("zellij.state")
local ui = require("zellij.ui")

local M = {}

-- add descriptive comment of what this does
local MIN_WIDTH = 46

local function warn(message)
    vim.notify(message, vim.log.levels.WARN, { title = "Zellij" })
end

local function warn_on_error(_, err)
    if err then
        warn(err)
    end
end

--- Only works when nvim runs inside a Zellij session.
function M.enabled()
    return vim.env.ZELLIJ ~= nil and vim.fn.executable("zellij") == 1
end

--- Read the session, then call fn(tabs); warns instead when that's not possible.
local function with_tabs(fn)
    if not M.enabled() then
        return warn("Not running inside Zellij")
    end
    state.refresh(function(tabs, err)
        if err then
            return warn(err)
        end
        fn(tabs)
    end)
end

local function max_width()
    return math.max(MIN_WIDTH, math.floor(0.7 * vim.o.columns))
end

-- Values are ids, not records, so the cursor keeps its place when a status changes.
local function menu_items()
    return vim.tbl_map(function(entry)
        local function search(pane) return pane.command .. " " .. (pane.agent and pane.title or "") end
        -- A tab matches whatever its panes match, so filtering keeps them together.
        local panes = entry.pane and { entry.pane } or entry.tab.panes
        return {
            row = entry.row,
            value = { tab = entry.tab.id, pane = entry.pane and entry.pane.id },
            search = entry.tab.name .. " " .. table.concat(vim.tbl_map(search, panes), " "),
        }
    end, ui.rows(state.tabs(), max_width(), true))
end

local function find(list, id)
    return vim.iter(list):find(function(entry) return entry.id == id end)
end

--- Go to the tab or pane behind a menu row.
local function focus(value)
    local tab = value and find(state.tabs(), value.tab)
    local pane = tab and find(tab.panes, value.pane)
    if pane then
        cli.focus_pane(tab, pane, warn_on_error)
    elseif value then
        cli.focus_tab(value.tab, warn_on_error)
    end
end

--- Worktree action: the menu closes first, then tree[name](worktree, tab_id) runs.
local function worktree_action(name)
    return function(value)
        local tab = value and find(state.tabs(), value.tab)
        if not (tab and tab.worktree) then
            warn("Not a worktree agent tab")
            return false
        end
        vim.schedule(function() require("zellij.tree")[name](tab.worktree, tab.id) end)
        return true
    end
end

--- Menu of every tab and its panes; stays live while open.
function M.menu()
    with_tabs(function()
        local picker = require("ui.namu_picker").pick(menu_items(), {
            title = " Zellij ",
            width = MIN_WIDTH,
            max_width = max_width(),
            on_select = focus,
            actions = {
                apply = { keys = { "<C-a>" }, desc = "Apply worktree changes (3-way)", handler = worktree_action("apply") },
                diff = { keys = { "<C-d>" }, desc = "Diff the working tree against the worktree", handler = worktree_action("diff") },
                remove = { keys = { "<C-x>" }, desc = "Close the tab and remove its worktree", handler = worktree_action("remove") },
            },
        })
        local group = vim.api.nvim_create_augroup("user.zellij.menu", { clear = true })
        vim.api.nvim_create_autocmd("User", {
            group = group,
            pattern = "ZellijChanged",
            callback = function() picker.set(menu_items()) end,
        })
        local unwatch = state.watch()
        vim.api.nvim_create_autocmd("WinClosed", {
            group = group,
            pattern = tostring(picker.win()),
            once = true,
            callback = function()
                vim.api.nvim_clear_autocmds({ group = group })
                unwatch()
            end,
        })
    end)
end

--- Pick an agent and send it every code comment.
function M.message()
    if select(2, require("editor.comments").format()) == 0 then
        return warn("No code comments to send")
    end
    with_tabs(function(tabs)
        local items = {}
        for _, entry in ipairs(ui.rows(tabs, max_width(), true)) do
            if entry.pane and entry.pane.agent and not entry.pane.exited then
                items[#items + 1] = {
                    row = vim.list_extend({ { entry.tab.name } }, entry.row),
                    value = { id = entry.pane.id, name = entry.tab.name .. " · " .. entry.pane.command },
                }
            end
        end
        if #items == 0 then
            return warn("No agents running")
        end
        require("ui.namu_picker").pick(items, {
            title = " Send comments to ",
            width = MIN_WIDTH,
            max_width = max_width(),
            on_select = function(pane)
                if pane then
                    require("zellij.message").send(pane)
                end
            end,
        })
    end)
end

--- Use `name` when given, else prompt; fn only runs with a non-empty name.
local function with_name(name, prompt, default, fn)
    local function accept(value)
        value = value and vim.trim((value:gsub("%c", " "))) or ""
        if value ~= "" then
            fn(value)
        end
    end
    if name ~= "" then
        return accept(name)
    end
    vim.ui.input({ prompt = prompt, default = default }, accept)
end

function M.new(name)
    if not M.enabled() then
        return warn("Not running inside Zellij")
    end
    with_name(name or "", "New tab name", nil, function(value)
        cli.new_tab(value, vim.fn.getcwd(), {}, warn_on_error)
    end)
end

--- Rename the tab this nvim is in.
function M.rename(name)
    with_tabs(function(tabs)
        local tab = vim.iter(tabs):find(function(entry) return entry.current end)
        if not tab then
            return warn("Could not find the current tab")
        end
        with_name(name or "", "Rename tab", tab.name, function(value)
            cli.rename_tab(tab.id, value, warn_on_error)
        end)
    end)
end

function M.setup()
    ui.setup()
    local command = vim.api.nvim_create_user_command
    command("ZellijNew", function(o) M.new(o.args) end, { nargs = "*", desc = "Open a named Zellij tab" })
    command("ZellijRename", function(o) M.rename(o.args) end, { nargs = "*", desc = "Rename the current Zellij tab" })
    command("ZellijTree", function(o)
        if not M.enabled() then
            return warn("Not running inside Zellij")
        end
        require("zellij.tree").run(0, o.line1, o.line2)
    end, { range = true, desc = "Claude fills in the selection in a new worktree tab" })
end

return M
