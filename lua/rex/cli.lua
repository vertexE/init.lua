-- Thin async wrapper over the `rex` CLI. Callbacks run on the main loop.
local M = {}

local function failure(message)
    return { message = message }
end

--- Run `rex ARGS...`; callback(stdout) or callback(nil, err).
function M.run(args, callback)
    callback = callback or function() end
    if vim.fn.executable("rex") == 0 then
        callback(nil, failure("rex executable missing from PATH"))
        return
    end
    local command = vim.list_extend({ "rex" }, args)
    local ok, process = pcall(vim.system, command, { text = true, timeout = 5000 }, vim.schedule_wrap(function(result)
        if result.code ~= 0 then
            local detail = vim.trim(result.stderr or "")
            callback(nil, failure(("rex %s failed: %s"):format(args[1], detail ~= "" and detail or ("exit " .. result.code))))
            return
        end
        callback(result.stdout or "")
    end))
    if not ok then
        callback(nil, failure("Could not start rex: " .. tostring(process)))
    end
end

--- Like `run`, decoding stdout as JSON.
function M.json(args, callback)
    M.run(args, function(stdout, err)
        if err then
            return callback(nil, err)
        end
        local ok, decoded = pcall(vim.json.decode, stdout, { luanil = { object = true, array = true } })
        if not ok or type(decoded) ~= "table" then
            return callback(nil, failure(("rex %s returned invalid JSON"):format(args[1])))
        end
        callback(decoded)
    end)
end

function M.block_call(block_id, method, callback)
    M.json({ "block", "call", "-b", block_id, method }, callback)
end

--- Open a window (tab) named `name` in `cwd` running `command` (argv, no shell).
--- callback({ window_id, block_ids }) or callback(nil, err).
function M.window_new(cwd, name, command, callback)
    local args = { "window", "new", name, "-c", cwd, "--json", "--" }
    M.json(vim.list_extend(args, command), callback)
end

function M.window_close(window_ids, callback)
    M.run(vim.list_extend({ "window", "close" }, window_ids), function(_, err)
        callback(err)
    end)
end

function M.focus_block(block_id, callback)
    M.run({ "focus", block_id }, function(_, err)
        callback(err)
    end)
end

--- Paste `text` into a block as one bracketed paste, then press Enter.
function M.send_message(block_id, text, callback)
    M.run({ "send", "-b", block_id, "\27[200~" .. text .. "\27[201~" }, function(_, err)
        if err then
            return callback(err)
        end
        M.run({ "send-key", "-b", block_id, "enter" }, function(_, submit_err)
            if submit_err then
                submit_err.message = "Message pasted. " .. submit_err.message
            end
            callback(submit_err)
        end)
    end)
end

return M
