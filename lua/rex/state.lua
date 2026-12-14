-- Live model of this Rex session's tabs, kept in sync with `rex events`.
-- A snapshot (window ls + block ls + per-block process/program_status) seeds it;
-- block events then patch it in place, and layout changes trigger a re-snapshot.
local cli = require("rex.cli")
local git_worktree = require("vcs.git_worktree")

local M = {}

local windows = {} -- ordered { window_id, label, focused_block_id }
local blocks = {} -- block_id -> { block_id, window_id, process, records }
local listeners = {}
local stream, stopped
local refreshing, dirty, debounce = false, false, nil

-- Most urgent record wins when a block (or window) has several.
local urgency = { idle = 1, done = 2, working = 3, error = 4, blocked = 5 }

local function home_block()
    return vim.env.REX_BLOCK
end

local function command_name(process)
    local name = process and (process.argv0 or process.name)
    if not name or name == "" then
        return "shell"
    end
    return (vim.fn.fnamemodify(name, ":t"):gsub("^%-", ""))
end

--- Collapse a block's records into one status.
function M.status(records)
    local best
    for _, record in pairs(records or {}) do
        local state = urgency[record.state] and record.state or "idle"
        if not best or urgency[state] > urgency[best.status] then
            best = { status = state, kind = record.kind, message = record.msg }
        end
    end
    return best or { status = "idle" }
end

local function tab(window, block, position)
    local cwd = block.process and block.process.cwd
    local worktree = cwd and git_worktree.parse(cwd)
    local directory = worktree and (vim.fn.fnamemodify(worktree.root, ":t") .. "@" .. worktree.id)
        or cwd and vim.fn.fnamemodify(cwd, ":t")
    local status = M.status(block.records)
    return {
        block_id = block.block_id,
        window_id = window.window_id,
        window_label = window.label ~= "" and window.label or ("Tab #" .. position),
        position = position,
        cwd = cwd,
        worktree = worktree,
        directory = directory ~= "" and directory or cwd or window.label,
        command = command_name(block.process),
        status = status.status,
        kind = status.kind,
        message = status.message,
    }
end

--- One tab per Rex window (except nvim's own): its most urgent block, else its focused one.
function M.tabs()
    local by_window = {}
    for _, block in pairs(blocks) do
        by_window[block.window_id] = by_window[block.window_id] or {}
        table.insert(by_window[block.window_id], block)
    end
    local home = blocks[home_block()]
    local result = {}
    for position, window in ipairs(windows) do
        local members = by_window[window.window_id]
        if members and not (home and home.window_id == window.window_id) then
            local chosen, rank = nil, -1
            for _, block in ipairs(members) do
                local r = urgency[M.status(block.records).status] * 2 + (block.block_id == window.focused_block_id and 1 or 0)
                if r > rank then
                    chosen, rank = block, r
                end
            end
            result[#result + 1] = tab(window, chosen, position)
        end
    end
    return result
end

local function publish()
    local tabs = M.tabs()
    for callback in pairs(listeners) do
        callback(tabs)
    end
end

local function records_from(result)
    local records = {}
    for _, record in ipairs(result and result.records or {}) do
        records[record.id or ""] = record
    end
    return records
end

local refresh

local function finish_refresh()
    refreshing = false
    publish()
    if dirty then
        dirty = false
        refresh()
    end
end

--- Re-read windows and blocks; fetch details only for blocks not seen before.
function refresh()
    if refreshing then
        dirty = true
        return
    end
    refreshing = true
    local view, list, pending = nil, nil, 2
    local function listed()
        pending = pending - 1
        if pending > 0 then
            return
        end
        if not view or not list then
            return finish_refresh()
        end
        windows = {}
        for _, window in ipairs(view.windows or {}) do
            windows[#windows + 1] = { window_id = window.window_id, label = window.label or "", focused_block_id = window.focused_block_id }
        end
        local next_blocks, fresh = {}, {}
        for _, entry in ipairs(list.blocks or {}) do
            if entry.window_id and entry.creator_name == "com.superlogical.terminal" then
                local block = blocks[entry.block_id] or { block_id = entry.block_id, records = {} }
                block.window_id = entry.window_id
                next_blocks[entry.block_id] = block
                if not blocks[entry.block_id] then
                    fresh[#fresh + 1] = block
                end
            end
        end
        blocks = next_blocks
        local remaining = #fresh * 2
        if remaining == 0 then
            return finish_refresh()
        end
        local function fetched()
            remaining = remaining - 1
            if remaining == 0 then
                finish_refresh()
            end
        end
        for _, block in ipairs(fresh) do
            cli.block_call(block.block_id, "process", function(result)
                -- An event may have arrived first; it is newer.
                if result and not block.process_from_event then
                    block.process = result.foreground
                end
                fetched()
            end)
            cli.block_call(block.block_id, "program_status", function(result)
                if result and not block.records_from_event then
                    block.records = records_from(result)
                end
                fetched()
            end)
        end
    end
    cli.json({ "window", "ls", "--json" }, function(result)
        view = result
        listed()
    end)
    cli.json({ "block", "ls", "--json" }, function(result)
        list = result
        listed()
    end)
end

local function schedule_refresh()
    if debounce then
        debounce:stop()
    else
        debounce = assert(vim.uv.new_timer())
    end
    debounce:start(100, 0, vim.schedule_wrap(refresh))
end

--- Apply one decoded `rex events --json` line. Exposed for tests.
function M.handle(event)
    local inner = event.type == "session_event" and event.payload and event.payload.event
    if not inner then
        return
    end
    if inner.type == "session_view_changed" then
        return schedule_refresh()
    end
    if inner.type ~= "block_event" then
        return
    end
    local payload = inner.payload or {}
    local block = blocks[payload.block_id]
    local data = payload.payload or {}
    if payload.name == "program_status_changed" then
        if not block then
            return schedule_refresh()
        end
        block.records_from_event = true
        block.records[data.id or ""] = data.record
    elseif payload.name == "program_status_removed" then
        if not block then
            return
        end
        block.records_from_event = true
        for _, id in ipairs(data.ids or {}) do
            block.records[id] = nil
        end
    elseif payload.name == "process_changed" then
        if not block then
            return schedule_refresh()
        end
        block.process_from_event = true
        block.process = data.foreground
    else
        return
    end
    publish()
end

local function start_stream()
    local buffered = ""
    local ok, process = pcall(vim.system, { "rex", "events", "-s", home_block(), "--json" }, {
        text = true,
        stdout = function(_, data)
            if not data then
                return
            end
            buffered = buffered .. data
            local lines = {}
            for line in buffered:gmatch("([^\n]*)\n") do
                lines[#lines + 1] = line
            end
            buffered = buffered:match("[^\n]*$")
            vim.schedule(function()
                for _, line in ipairs(lines) do
                    local decoded, event = pcall(vim.json.decode, line, { luanil = { object = true, array = true } })
                    if decoded and type(event) == "table" then
                        M.handle(event)
                    end
                end
            end)
        end,
    }, vim.schedule_wrap(function()
        stream = nil
        -- Server restarted or the stream dropped: reconnect and resync.
        if not stopped then
            vim.defer_fn(function()
                if not stopped and not stream then
                    start_stream()
                    refresh()
                end
            end, 2000)
        end
    end))
    stream = ok and process or nil
end

function M.start()
    if stream or stopped == false then
        return
    end
    stopped = false
    start_stream()
    refresh()
end

function M.stop()
    stopped = true
    if stream then
        stream:kill("sigterm")
        stream = nil
    end
    if debounce then
        debounce:stop()
        debounce:close()
        debounce = nil
    end
end

function M.subscribe(callback)
    listeners[callback] = true
    M.start()
    callback(M.tabs())
    return function()
        listeners[callback] = nil
    end
end

return M
