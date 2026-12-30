-- Thin async wrapper over `zellij action`. Callbacks run on the main loop.
local M = {}

--- Run `zellij action ARGS...`; callback(stdout) or callback(nil, message).
function M.action(args, callback)
    callback = callback or function() end
    local command = vim.list_extend({ "zellij", "action" }, args)
    local ok, process = pcall(vim.system, command, { text = true, timeout = 5000 }, vim.schedule_wrap(function(result)
        if result.code == 0 then
            return callback(result.stdout or "")
        end
        local detail = vim.trim(result.stderr or "")
        callback(nil, ("zellij %s failed: %s"):format(args[1], detail ~= "" and detail or ("exit " .. result.code)))
    end))
    if not ok then
        callback(nil, "Could not start zellij: " .. tostring(process))
    end
end

--- Every pane of the session, as decoded by `list-panes --all --json`.
function M.panes(callback)
    M.action({ "list-panes", "--all", "--json" }, function(stdout, err)
        if err then
            return callback(nil, err)
        end
        local ok, panes = pcall(vim.json.decode, stdout, { luanil = { object = true, array = true } })
        if not ok or not vim.islist(panes) then
            return callback(nil, "zellij list-panes returned invalid JSON")
        end
        callback(panes)
    end)
end

--- Open a tab in `cwd`. opts.command is an argv list; opts.focus = false stays on the current tab.
function M.new_tab(name, cwd, opts, callback)
    opts = opts or {}
    local args = { "new-tab", "--name=" .. name, "--cwd", cwd }
    if opts.focus == false then
        args[#args + 1] = "--no-focus"
    end
    if opts.command then
        args[#args + 1] = "--"
        vim.list_extend(args, opts.command)
    end
    M.action(args, callback)
end

function M.rename_tab(tab_id, name, callback)
    M.action({ "rename-tab-by-id", "--", tostring(tab_id), name }, callback)
end

function M.close_tab(tab_id, callback)
    M.action({ "close-tab-by-id", tostring(tab_id) }, callback)
end

--- By position, not id: Zellij 0.46's `go-to-tab-by-id` also pushes the destination onto the tab
--- history, which makes the next ToggleTab a no-op.
--- @param tab zellij.Tab
function M.focus_tab(tab, callback)
    M.action({ "go-to-tab", tostring(tab.position + 1) }, callback) -- the CLI counts from 1
end

--- Pane ids the session's clients are focused on, as a set.
local function focused(callback)
    M.action({ "list-clients" }, function(stdout, err)
        if err then
            return callback(nil, err)
        end
        local ids = {}
        for id in stdout:gmatch("terminal_(%d+)") do
            ids[tonumber(id)] = true
        end
        callback(ids)
    end)
end

--- Go to a tab, then to one of its panes. Zellij 0.46's `focus-pane-id` exits 0 but only moves
--- the CLI's own client, so step through the tab's panes until the target has focus.
--- @param tab zellij.Tab
--- @param pane zellij.Pane
function M.focus_pane(tab, pane, callback)
    local steps = #tab.panes
    local function step(_, err)
        if err then
            return callback(nil, err)
        end
        focused(function(ids, clients_err)
            if clients_err or ids[pane.id] then
                return callback(ids and "", clients_err)
            end
            if steps == 0 then
                return callback(nil, "Could not focus pane " .. pane.id)
            end
            steps = steps - 1
            M.action({ "focus-next-pane" }, step)
        end)
    end
    M.focus_tab(tab, function(_, err)
        local floats = vim.iter(tab.panes):any(function(entry) return entry.floating end)
        if err or not floats then
            return step(nil, err)
        end
        -- Stepping stays within the floating or the tiled panes.
        M.action({ pane.floating and "show-floating-panes" or "hide-floating-panes", "--tab-id", tostring(tab.id) }, function() step() end)
    end)
end

--- Paste `text` into a pane as one bracketed paste, then press Enter.
function M.send_message(pane_id, text, callback)
    local target = "terminal_" .. pane_id
    M.action({ "paste", "--pane-id", target, "--", text }, function(_, err)
        if err then
            return callback(nil, err)
        end
        M.action({ "send-keys", "--pane-id", target, "Enter" }, function(stdout, submit_err)
            callback(stdout, submit_err and ("Message pasted. " .. submit_err))
        end)
    end)
end

return M
