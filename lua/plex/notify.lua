local M = {}

local timer
local subscribers = {}
local debounces = {}

local function cancel_debounce(pane_id)
    local debounce = debounces[pane_id]
    if debounce then
        debounce:stop()
        debounce:close()
        debounces[pane_id] = nil
    end
end

local statuses = {
    Working = "working",
    NeedsYou = "needs_input",
    Done = "done",
    Failed = "failed",
}

local kinds = {
    Permission = "permission",
    Question = "question",
    Auth = "auth",
}

local unseen_indicators = {
    needs_input = "orange",
    done = "orange",
    failed = "red",
}

local alerts = {
    needs_input = { text = "needs input", level = vim.log.levels.WARN },
    done = { text = "finished", level = vim.log.levels.INFO },
    failed = { text = "failed", level = vim.log.levels.ERROR },
}

local input_messages = {
    permission = "needs permission",
    question = "has a question",
    auth = "needs authentication",
}

-- Zellij decodes OSC 7501 `msg` into detail.body; flatten it for one-line alerts.
local function detail_text(value)
    if type(value) ~= "string" then
        return nil
    end
    local text = vim.trim((value:gsub("%c", " "):gsub("%s+", " ")))
    return text ~= "" and text or nil
end

function M.from_pane(pane)
    local attention = pane.attention or {}
    local status = statuses[attention.status] or "idle"
    local unread = attention.seen == false
    local detail = type(attention.detail) == "table" and attention.detail or {}

    return {
        status = status,
        unread = unread,
        kind = kinds[detail.kind],
        message = detail_text(detail.body) or detail_text(detail.title),
        indicator = status == "working" and "spinner"
            or status == "needs_input" and "orange"
            or (unread and unseen_indicators[status])
            or "gray",
    }
end

function M.subscribe(callback)
    subscribers[callback] = true
    return function()
        subscribers[callback] = nil
    end
end

-- nvim's own pane; when no client is viewing it, toasts inside nvim go unseen.
local function home_visible(active_panes)
    local home = tonumber(vim.env.ZELLIJ_PANE_ID)
    return not home or active_panes[home]
end

local function banner(message)
    -- Message passed as argv, never spliced into the script.
    pcall(vim.system, {
        "osascript",
        "-e", "on run argv",
        "-e", 'display notification (item 1 of argv) with title "Plex"',
        "-e", "end run",
        message,
    }, { detach = true }, function() end)
end

function M.start(strategy, opts)
    if timer then
        return
    end

    opts = opts or {}
    local sound = vim.F.if_nil(opts.sound, vim.fn.has("mac") == 1)
    local sound_path = opts.sound_path or "/System/Library/Sounds/Glass.aiff"
    -- Panes a Zellij client is looking at; their alerts are redundant.
    local active_panes = {}
    local function deliver(message, level)
        if home_visible(active_panes) or vim.fn.has("mac") == 0 then
            vim.notify(message, level, { title = "Plex" })
        else
            banner(message)
        end
    end
    local last_events = {}
    local last_statuses = {}
    local baseline = true
    local pending = false
    local monitor = assert(vim.uv.new_timer())
    timer = monitor

    monitor:start(0, 1000, vim.schedule_wrap(function()
        if timer ~= monitor or pending then
            return
        end
        pending = true
        local function handle(panes, err)
            pending = false
            if panes then
                for _, pane in ipairs(panes) do
                    local active = active_panes[pane.pane_id]
                    if active then
                        cancel_debounce(pane.pane_id)
                    end
                    local state = M.from_pane(pane)
                    local previous_status = last_statuses[pane.pane_id]
                    local finished = previous_status == "working"
                        and state.status == "done"
                        and pane.attention.source ~= "PaneIdle"
                    last_statuses[pane.pane_id] = state.status
                    local alert = alerts[state.status]
                    if alert then
                        local message = pane.attention.source == "PaneIdle" and "ready to be looked at" or alert.text
                        if state.status == "needs_input" then
                            message = input_messages[state.kind]
                                or (pane.attention.source == "Bell" and "rang bell")
                                or message
                        end
                        if state.message then
                            message = message .. ": " .. state.message
                        end
                        local events = last_events[pane.pane_id] or {}
                        last_events[pane.pane_id] = events
                        local changed_ms = pane.attention.changed_ms
                        if events[state.status] ~= changed_ms then
                            events[state.status] = changed_ms
                            cancel_debounce(pane.pane_id)
                            if (state.unread or finished) and not baseline and not active then
                                local function notify()
                                    debounces[pane.pane_id] = nil
                                    if timer ~= monitor or active_panes[pane.pane_id] then
                                        return
                                    end
                                    deliver(("%s · %s %s"):format(pane.directory, pane.command, message), alert.level)
                                    if sound then
                                        pcall(vim.system, { "afplay", sound_path }, { detach = true }, function() end)
                                    end
                                end
                                if pane.attention.source == "PaneIdle" then
                                    notify()
                                else
                                    debounces[pane.pane_id] = vim.defer_fn(notify, 2000)
                                end
                            end
                        end
                    else
                        cancel_debounce(pane.pane_id)
                    end
                end
                baseline = false
            end
            for callback in pairs(subscribers) do
                callback(panes, err)
            end
        end
        -- Query clients and panes concurrently; handle once both return.
        local result, remaining = {}, 2
        local function join()
            remaining = remaining - 1
            if remaining > 0 or timer ~= monitor then
                return
            end
            active_panes = {}
            for _, client in ipairs(result.clients or {}) do
                active_panes[client] = true
            end
            handle(result.panes, result.err)
        end
        strategy.clients(function(clients)
            result.clients = clients
            join()
        end)
        strategy.panes(function(panes, err)
            result.panes, result.err = panes, err
            join()
        end)
    end))
end

function M.stop()
    for pane_id in pairs(debounces) do
        cancel_debounce(pane_id)
    end
    if timer then
        timer:stop()
        timer:close()
        timer = nil
    end
end

return M
