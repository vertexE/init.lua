-- Run from config root: nvim --headless -u NONE -i NONE -l tests/skeleton.lua
vim.opt.runtimepath:prepend(".")
local api = vim.api

local function equal(expected, actual)
    assert(vim.deep_equal(expected, actual), vim.inspect({ expected = expected, actual = actual }))
end

local skeleton = require("ui.skeleton")
local ns = api.nvim_create_namespace("user.skeleton")
local buf = api.nvim_create_buf(false, true)
api.nvim_buf_set_lines(buf, 0, -1, false, { "keep", "  local a = 1  ", "", "\tb()", "keep" })

local function marks()
    local overlays, labels = {}, {}
    for _, m in ipairs(api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
        local d = m[4]
        if d.virt_text then
            local text = ""
            for _, chunk in ipairs(d.virt_text) do
                text = text .. chunk[1]
            end
            overlays[#overlays + 1] = { m[2], m[3], text }
        elseif d.virt_lines then
            local text = ""
            for _, chunk in ipairs(d.virt_lines[1]) do
                text = text .. chunk[1]
            end
            labels[#labels + 1] = { m[2], text }
        end
    end
    return overlays, labels
end

-- One pill per non-blank line, from first to last character; label above, at the indent.
local s = skeleton.start(buf, { 2, 4 }, { label = "ab12cd34" })
assert(s.active())
local overlays, labels = marks()
equal({ { 1, 2, "" .. string.rep(" ", 9) .. "" }, { 3, 1, "" .. string.rep(" ", 1) .. "" } }, overlays)
equal({ { 1, "  󰛄 - ab12cd34" } }, labels)

-- Fade recolours the shared groups between Normal bg and the pill colour.
local before = api.nvim_get_hl(0, { name = "SkeletonPill" }).bg
vim.wait(300, function() return api.nvim_get_hl(0, { name = "SkeletonPill" }).bg ~= before end)
assert(api.nvim_get_hl(0, { name = "SkeletonPill" }).bg ~= before, "fade did not animate")

-- Edits: inserted lines inside the range grow it; pills re-place.
api.nvim_buf_set_lines(buf, 2, 2, false, { "  c" })
api.nvim_exec_autocmds("TextChanged", { buffer = buf })
overlays = marks()
equal(3, #overlays)

-- A second skeleton is independent.
local other = skeleton.start(buf, { 1, 1 })
s.stop()
s.stop() -- idempotent
assert(not s.active() and other.active())
overlays, labels = marks()
equal({ { 0, 0, "  " } }, overlays)
equal({}, labels)

-- Wiping the buffer stops what's left.
api.nvim_buf_delete(buf, { force = true })
assert(not other.active())
print("Skeleton tests passed")
