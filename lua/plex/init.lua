local attention = require("plex.notify")
local panes = require("plex.panes")
local zellij = require("plex.zellij")

local M = {}
local tabs = {}
local listeners = {}
local monitoring = false
local notification_opts

local function warn(message)
    vim.notify(message, vim.log.levels.WARN, { title = "Plex" })
end

--- Plex only works when nvim runs inside a Zellij session.
function M.enabled()
    return vim.env.ZELLIJ ~= nil and zellij.session_name() ~= nil
end

function M.open_tab(tab)
    if not tab then
        return
    end
    zellij.focus(tab, function(err)
        if err then
            warn(err)
        end
    end)
end

local function start_monitor()
    if monitoring or not M.enabled() then
        return
    end
    monitoring = true
    attention.subscribe(function(current, err)
        tabs = not err and panes.select_tabs(current or {}) or {}
        for callback in pairs(listeners) do
            callback(tabs)
        end
    end)
    attention.start(zellij, notification_opts)
end

function M.subscribe_tabs(callback)
    listeners[callback] = true
    start_monitor()
    callback(tabs)
    return function()
        listeners[callback] = nil
    end
end

function M.message()
    if #tabs == 0 then
        warn("No Plex tabs available")
        return
    end
    vim.ui.select(tabs, {
        prompt = "Send message to",
        format_item = function(tab)
            return ("%s · %s · %s"):format(tab.directory, tab.tab_name, tab.command)
        end,
    }, function(tab)
        if tab then
            require("plex.message").open(tab, zellij)
        end
    end)
end

local function prompt_tag(tab)
    require("snacks").input({ prompt = "Tag", default = tab.tab_tag or "" }, function(value)
        if value == nil then
            return
        end
        local tag = vim.trim(value:gsub("%c", " "))
        tag = tag ~= "" and tag or nil
        if tag ~= tab.tab_tag then
            zellij.set_tab_tag(tab.tab_id, tab.tab_name, tag, function(_, err)
                if err then
                    warn(err.message)
                end
            end)
        end
    end)
end

--- Prompt for a tab's tag. Deferred so callers inside a picker can close it first.
function M.tag_tab(tab)
    if not tab then
        return
    end
    vim.schedule(function() prompt_tag(tab) end)
end

function M.setup(opts)
    notification_opts = opts
    if not M.enabled() then
        return
    end
    vim.api.nvim_create_user_command("PlexNew", function()
        require("snacks").input({ prompt = "Directory", default = vim.fn.getcwd(), completion = "dir" }, function(directory)
            if directory and vim.trim(directory) ~= "" then
                zellij.new_tab(vim.fn.fnamemodify(vim.fn.expand(directory), ":p"), function(err)
                    if err then
                        warn(err.message)
                    end
                end)
            end
        end)
    end, {})
    vim.api.nvim_create_user_command("PlexTag", function()
        require("plex.picker").open({
            title = " Plex Tag ",
            on_select = M.tag_tab,
        })
    end, {})
    vim.api.nvim_create_user_command("PlexTree", function(o)
        require("plex.tree").run(0, o.line1, o.line2)
    end, { range = true, desc = "Claude fills in the selection in a new worktree tab" })
    vim.api.nvim_create_autocmd("VimLeavePre", {
        group = vim.api.nvim_create_augroup("user.plex", { clear = true }),
        callback = attention.stop,
    })
end

return M
