-- Rex integration: worktree agents (RexTree), messages to agents, and the tab
-- model behind the status split. Tab switching and alerts belong to Rex itself.
local state = require("rex.state")

local M = {}
local tabs = {}

local function warn(message)
    vim.notify(message, vim.log.levels.WARN, { title = "Rex" })
end

--- Rex integration only works when nvim runs inside a Rex terminal.
function M.enabled()
    return vim.env.REX_BLOCK ~= nil and vim.fn.executable("rex") == 1
end

function M.subscribe_tabs(callback)
    return state.subscribe(function(current)
        tabs = current
        callback(current)
    end)
end

--- Pick an agent tab and send it every code comment.
function M.message()
    if #tabs == 0 then
        warn("No Rex tabs available")
        return
    end
    if select(2, require("editor.comments").format()) == 0 then
        warn("No code comments to send")
        return
    end
    local max_width = math.floor(0.7 * vim.o.columns)
    local items = vim.tbl_map(function(tab)
        local label = tab.window_label:gsub("%c", " ")
        local row = { { label }, { "  " .. tab.command, "Comment" }, { "  " .. vim.fn.fnamemodify(tab.directory, ":~"), "Comment" } }
        return { row = row, value = tab, search = label .. " " .. tab.command .. " " .. tab.directory }
    end, tabs)
    require("ui.namu_picker").pick(items, {
        title = " Send comments to ",
        width = 40,
        max_width = max_width,
        on_select = function(tab)
            if tab then
                require("rex.message").send(tab)
            end
        end,
    })
end

--- RexTree worktrees with open tabs: { [path] = { worktree, window_ids } }, in tab order.
local function worktrees()
    local list, by_path = {}, {}
    for _, tab in ipairs(tabs) do
        local wt = tab.worktree
        if wt then
            if not by_path[wt.path] then
                by_path[wt.path] = { worktree = wt, window_ids = {} }
                list[#list + 1] = by_path[wt.path]
            end
            table.insert(by_path[wt.path].window_ids, tab.window_id)
        end
    end
    return list
end

--- Resolve a worktree by id, or ask when there are several; then call fn(worktree, window_ids).
local function with_worktree(id, fn)
    local list = worktrees()
    if id and id ~= "" then
        list = vim.tbl_filter(function(entry) return entry.worktree.id == id end, list)
    end
    if #list == 0 then
        warn(id and id ~= "" and ("No RexTree worktree " .. id) or "No RexTree worktrees open")
    elseif #list == 1 then
        fn(list[1].worktree, list[1].window_ids)
    else
        vim.ui.select(list, {
            prompt = "Worktree",
            format_item = function(entry) return entry.worktree.id .. " · " .. vim.fn.fnamemodify(entry.worktree.root, ":t") end,
        }, function(entry)
            if entry then
                fn(entry.worktree, entry.window_ids)
            end
        end)
    end
end

local function complete_ids()
    return vim.tbl_map(function(entry) return entry.worktree.id end, worktrees())
end

function M.setup()
    if not M.enabled() then
        return
    end
    vim.api.nvim_create_user_command("RexTree", function(o)
        require("rex.tree").run(0, o.line1, o.line2)
    end, { range = true, desc = "Claude fills in the selection in a new worktree tab" })
    local actions = {
        RexTreeApply = { "apply", "Apply a RexTree worktree's commit (3-way)" },
        RexTreeDiff = { "diff", "Diff a RexTree worktree's commit against the working tree" },
        RexTreeRemove = { "remove", "Close a RexTree worktree's tabs and remove it" },
    }
    for name, action in pairs(actions) do
        vim.api.nvim_create_user_command(name, function(o)
            with_worktree(o.args, function(wt, window_ids)
                require("rex.tree")[action[1]](wt, window_ids)
            end)
        end, { nargs = "?", complete = complete_ids, desc = action[2] })
    end
    vim.api.nvim_create_autocmd("VimLeavePre", {
        group = vim.api.nvim_create_augroup("user.rex", { clear = true }),
        callback = state.stop,
    })
end

return M
