-- Run from config root: nvim --headless -u NONE -i NONE -l tests/zellij.lua
vim.opt.runtimepath:prepend(".")
vim.env.ZELLIJ_SESSION_NAME = "test-session"
vim.env.ZELLIJ_PANE_ID = nil

local zellij = require("plex.zellij")
local panes = require("plex.panes")
local notify = require("plex.notify")

local function equal(expected, actual)
    assert(vim.deep_equal(expected, actual), vim.inspect({ expected = expected, actual = actual }))
end

local function pane(id, fields)
    return vim.tbl_extend("force", {
        id = id,
        tab_id = 19,
        tab_position = 2,
        tab_name = "Projects",
        is_plugin = false,
        is_selectable = true,
        is_focused = false,
        is_floating = false,
        is_suppressed = false,
        exited = false,
        attention = { status = "Idle", seen = true, changed_ms = 0 },
    }, fields or {})
end

local response
local executable = 1
vim.fn.executable = function(name)
    equal("zellij", name)
    return executable
end
local expected_command = { "zellij", "--session", "test-session", "action", "list-panes", "--all", "--json" }
vim.system = function(command, _, callback)
    equal(expected_command, command)
    callback(response)
end

local function query()
    local done, tabs, err
    zellij.panes(function(result, failure)
        done, tabs, err = true, result and panes.select_tabs(result), failure
    end)
    assert(vim.wait(1000, function()
        return done
    end))
    return tabs, err
end

equal("test-session", zellij.session_name())
executable = 0
local _, err = query()
equal("missing_binary", err.kind)
executable = 1

response = {
    code = 0,
    stdout = vim.json.encode({
        pane(1, { is_focused = true, is_floating = true, is_plugin = true }),
        pane(2, { is_focused = true, is_floating = true, is_suppressed = true }),
        pane(3, { is_focused = true, is_floating = true, exited = true }),
        pane(4, { is_focused = true, is_floating = true, is_selectable = false }),
        pane(5, { is_focused = true }),
        pane(6, {
            is_focused = true,
            is_floating = true,
            pane_cwd = "/work/project",
            pane_command = "/usr/local/bin/codex --resume",
            attention = { status = "NeedsYou", seen = false, changed_ms = 42, detail = { kind = "Question" } },
        }),
        pane(7, { tab_id = 21, tab_position = 0, tab_name = "Fallback" }),
        pane(8, { tab_id = 21, tab_position = 0 }),
        pane(9, { tab_id = 22, tab_position = 1, is_floating = true }),
        pane(10, { tab_id = 22, tab_position = 1, is_focused = true }),
    }),
}
local tabs = query()
equal({ 7, 10, 6 }, vim.tbl_map(function(tab)
    return tab.pane_id
end, tabs))
equal("Fallback", tabs[1].directory)
equal("shell", tabs[1].command)
equal("project", tabs[3].directory)
equal("/work/project", tabs[3].cwd)
equal("codex", tabs[3].command)
equal("/usr/local/bin/codex --resume", tabs[3].raw_command)
equal(42, tabs[3].attention.changed_ms)
equal({ status = "needs_input", unread = true, kind = "question", indicator = "orange" }, notify.from_pane(tabs[3]))

local indicators = {
    Idle = { "gray", "gray" },
    Working = { "spinner", "spinner" },
    NeedsYou = { "orange", "orange" },
    Done = { "orange", "gray" },
    Failed = { "red", "gray" },
    NewOutput = { "gray", "gray" },
    Quiet = { "gray", "gray" },
}
for status, expected in pairs(indicators) do
    equal(expected[1], notify.from_pane({ attention = { status = status, seen = false } }).indicator)
    equal(expected[2], notify.from_pane({ attention = { status = status, seen = true } }).indicator)
end
equal("gray", notify.from_pane({}).indicator)
equal({ status = "needs_input", unread = false, kind = "question", indicator = "orange" }, notify.from_pane({
    attention = { status = "NeedsYou", seen = true, detail = { kind = "Question" } },
}))

-- nvim's own pane marks its tab as home; that whole tab is never listed.
vim.env.ZELLIJ_PANE_ID = "11"
response = {
    code = 0,
    stdout = vim.json.encode({
        pane(11, { tab_id = 1, tab_position = 0, pane_command = "nvim" }),
        pane(12, { tab_id = 1, tab_position = 0 }),
        pane(13, { tab_id = 2, tab_position = 1 }),
    }),
}
equal({ 13 }, vim.tbl_map(function(tab)
    return tab.pane_id
end, query()))
vim.env.ZELLIJ_PANE_ID = nil

response = { code = 0, stdout = "[]" }
equal({}, query())
response = { code = 0, stdout = "{" }
_, err = query()
equal("invalid_json", err.kind)
response = { code = 0, stdout = vim.json.encode({ pane(1, { attention = vim.NIL }) }) }
local fallback_tabs
fallback_tabs, err = query()
equal(nil, err)
equal(nil, fallback_tabs[1].attention)
response = { code = 0, stdout = vim.json.encode({ pane(1, { tab_id = vim.NIL }) }) }
_, err = query()
equal("incompatible_version", err.kind)
response = { code = 1, stderr = "Session not found\n" }
_, err = query()
equal("command_failed", err.kind)
assert(err.message:find("Session not found", 1, true))

expected_command = { "zellij", "--session", "test-session", "action", "dump-screen", "--pane-id", "terminal_6" }
response = { code = 0, stdout = "agent output\n" }
local dumped
zellij.dump_pane(6, function(stdout, dump_err)
    equal(nil, dump_err)
    dumped = stdout
end)
assert(vim.wait(1000, function() return dumped ~= nil end))
equal("agent output\n", dumped)

-- Focus: switch tab, then focus the pane unless the tab switch already did.
local actions = {}
local focus_result
vim.system = function(command, _, callback)
    actions[#actions + 1] = command[5]
    callback(focus_result(command[5]))
end
focus_result = function() return { code = 0, stdout = "" } end
local focus_err = false
zellij.focus({ tab_id = 3, pane_id = 7, is_focused = true }, function(e) focus_err = e end)
assert(vim.wait(1000, function() return focus_err ~= false end))
equal({ { "go-to-tab-by-id" }, nil }, { actions, focus_err })
actions, focus_err = {}, false
focus_result = function(action)
    if action == "focus-pane-id" then
        return { code = 1, stderr = "Pane Terminal(7) is already focused" }
    end
    return { code = 0, stdout = "" }
end
zellij.focus({ tab_id = 3, pane_id = 7, is_focused = false }, function(e) focus_err = e end)
assert(vim.wait(1000, function() return focus_err ~= false end))
equal({ { "go-to-tab-by-id", "focus-pane-id" }, nil }, { actions, focus_err })

local levels = vim.log.levels
local messages, sounds = {}, {}
vim.notify = function(message, level)
    messages[#messages + 1] = { message, level }
end
local sample = vim.deepcopy(tabs[3])
local other_sample
zellij.panes = function(callback)
    callback(other_sample and { sample, other_sample } or { sample })
end
vim.system = function(command, opts)
    equal({ "afplay", "/test/sound.aiff" }, command)
    assert(opts.detach)
    sounds[#sounds + 1] = command
end
local deferred = {}
local defer_fn = vim.defer_fn
vim.defer_fn = function(callback, delay)
    equal(2000, delay)
    local job = { callback = callback }
    function job:stop() self.cancelled = true end
    function job:close() self.closed = true end
    deferred[#deferred + 1] = job
    return job
end
local function flush()
    local jobs = deferred
    deferred = {}
    for _, job in ipairs(jobs) do
        if not job.cancelled then job.callback() end
    end
end
local hold_debounces = false
local tick
local stopped, closed
local new_timer = vim.uv.new_timer
vim.uv.new_timer = function()
    return {
        start = function(_, delay, interval, callback)
            equal(0, delay)
            equal(1000, interval)
            tick = callback
        end,
        stop = function()
            stopped = true
        end,
        close = function()
            closed = true
        end,
    }
end
local polls = 0
local unsubscribe = notify.subscribe(function()
    polls = polls + 1
end)
local function poll(status, changed_ms, seen, source, kind)
    sample.attention = { status = status, changed_ms = changed_ms, seen = seen, source = source, detail = { kind = kind } }
    local previous = polls
    tick()
    assert(vim.wait(1000, function()
        return polls > previous
    end))
    if not hold_debounces then flush() end
end
local viewing = false
zellij.clients = function(callback)
    callback(viewing and { sample.pane_id } or {})
end
notify.start(zellij, {
    sound = true,
    sound_path = "/test/sound.aiff",
})
vim.uv.new_timer = new_timer
poll("NeedsYou", 42, false)
equal(0, #messages)
poll("Working", 43, false)
poll("Done", 44, false)
poll("Done", 44, false)
poll("NeedsYou", 45, false)
poll("Failed", 46, true)
poll("Failed", 47, false)
poll("Working", 48, true)
poll("Done", 49, true)
poll("Done", 49, true)
poll("Done", 50, true)
poll("NeedsYou", 51, false, "Bell")
poll("NeedsYou", 52, false, "ProgramStatus", "Permission")
poll("NeedsYou", 53, false, "ProgramStatus", "Question")
poll("NeedsYou", 54, false, "ProgramStatus", "Auth")
-- Stable completion alerts after debounce, regardless of previous status.
poll("Done", 55, false)
poll("Done", 55, false)
-- Actual work after input still earns a completion alert.
poll("Working", 56, false)
poll("Done", 57, false)
equal({
    { "project · codex finished", levels.INFO },
    { "project · codex needs input", levels.WARN },
    { "project · codex failed", levels.ERROR },
    { "project · codex finished", levels.INFO },
    { "project · codex rang bell", levels.WARN },
    { "project · codex needs permission", levels.WARN },
    { "project · codex has a question", levels.WARN },
    { "project · codex needs authentication", levels.WARN },
    { "project · codex finished", levels.INFO },
    { "project · codex finished", levels.INFO },
}, messages)
equal(10, #sounds)
-- Burst updates coalesce per pane without delaying other panes.
messages, sounds = {}, {}
hold_debounces = true
other_sample = vim.deepcopy(sample)
other_sample.pane_id = 999
other_sample.attention = { status = "Working", changed_ms = 60, seen = false }
poll("Working", 60, false)
other_sample.attention = { status = "NeedsYou", changed_ms = 61, seen = false }
poll("NeedsYou", 61, false)
local first_job, other_job = deferred[1], deferred[2]
poll("Done", 62, false)
assert(first_job.cancelled and first_job.closed)
assert(not other_job.cancelled)
equal(0, #messages)
flush()
equal(2, #messages)
equal("project · codex needs input", messages[1][1])
equal("project · codex finished", messages[2][1])
-- Working cancels pending alert; stopping cancels remaining pane timers.
poll("NeedsYou", 63, false)
poll("Working", 64, false)
flush()
equal(2, #messages)
poll("Done", 65, false)
-- Focusing pane cancels queued alert; leaving does not replay it.
viewing = true
poll("Done", 65, false)
flush()
equal(2, #messages)
poll("NeedsYou", 66, false)
flush()
equal(2, #messages)
viewing = false
poll("NeedsYou", 66, false)
flush()
equal(2, #messages)
poll("Done", 67, false)
unsubscribe()
notify.stop()
assert(stopped and closed)
flush()
equal(2, #messages)
vim.defer_fn = defer_fn

-- Home tab hidden: alerts go to a macOS banner instead of an unseen nvim toast.
do
    vim.env.ZELLIJ_PANE_ID = "0"
    local toasts, commands = {}, {}
    vim.notify = function(message) toasts[#toasts + 1] = message end
    vim.system = function(command) commands[#commands + 1] = command end
    local status = "Working"
    local viewers = { 9 }
    zellij.panes = function(callback)
        callback({ { pane_id = 5, directory = "repo", command = "claude",
            attention = { status = status, seen = false, changed_ms = status == "Working" and 1 or 2 } } })
    end
    zellij.clients = function(callback) callback(viewers) end
    local banner_tick
    vim.uv.new_timer = function()
        return { start = function(_, _, _, cb) banner_tick = cb end, stop = function() end, close = function() end }
    end
    local polled = 0
    local unsub = notify.subscribe(function() polled = polled + 1 end)
    notify.start(zellij, { sound = false })
    vim.uv.new_timer = new_timer
    local function step()
        local before = polled
        banner_tick()
        assert(vim.wait(1000, function() return polled > before end))
    end
    vim.defer_fn = function(cb) cb() end
    step()
    status = "Done"
    step()
    equal({}, toasts)
    equal("osascript", commands[1] and commands[1][1])
    equal("repo · claude finished", commands[1][#commands[1]])
    -- Viewing home again: back to nvim toasts.
    viewers = { 0 }
    status = "NeedsYou"
    step()
    equal({ "repo · claude needs input" }, toasts)
    notify.stop()
    unsub()
    vim.defer_fn = defer_fn
    vim.env.ZELLIJ_PANE_ID = nil
end

print("Zellij pane query and attention tests passed")
