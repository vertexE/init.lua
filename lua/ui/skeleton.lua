-- Skeleton loader: statusline-style pills drawn over a range of code while it's pending.
-- Each non-blank line becomes one pill from its first to last character; the pills fade in/out.
local M = {}
local api = vim.api
local blend = require("color").blend_int

local ns = api.nvim_create_namespace("user.skeleton")
local LEFT, RIGHT = "\u{e0b6}", "\u{e0b4}" -- same rounded caps as the statusline segments
local ICON = "󰛄" -- nf-md-asterisk
local INTERVAL = 50
local PERIOD = 40 -- frames per fade cycle: two seconds at 50 ms

--- @class ui.Skeleton
--- @field bufnr integer
--- @field label string|nil
--- @field anchor integer range extmark tracking the covered lines through edits
--- @field marks integer[] pill + label extmarks from the last render
--- @field stop fun() clear the skeleton (idempotent)
--- @field active fun(): boolean

--- @type table<ui.Skeleton, true>
local skeletons = {}
local fade = { frame = 0, base = 0, bg = 0 }
local timer, augroup

-- Shared groups are recoloured per frame, so pills are only re-placed when the text changes.
local function set_fade()
    local breath = (math.cos(fade.frame * 2 * math.pi / PERIOD) + 1) / 2
    local color = blend(fade.base, fade.bg, 0.15 + 0.85 * breath)
    api.nvim_set_hl(0, "SkeletonPill", { bg = color })
    api.nvim_set_hl(0, "SkeletonPillEdge", { fg = color })
end

function M.highlights()
    local function hl(name)
        return api.nvim_get_hl(0, { name = name, link = false })
    end
    fade.bg = hl("Normal").bg or 0x000000
    fade.base = hl("CodeLensSeparator").fg or hl("CodeLensContentIcon").bg or 0x3a3a3a
    api.nvim_set_hl(0, "SkeletonIcon", { link = "MiniIconsOrange", default = true })
    api.nvim_set_hl(0, "SkeletonLabel", { link = "Comment", default = true })
    set_fade()
end

--- @param width integer display cells
local function pill(width)
    if width < 2 then
        return { { string.rep(" ", width), "SkeletonPill" } }
    end
    return {
        { LEFT, "SkeletonPillEdge" },
        { string.rep(" ", width - 2), "SkeletonPill" },
        { RIGHT, "SkeletonPillEdge" },
    }
end

--- @param s ui.Skeleton
local function render(s)
    for _, id in ipairs(s.marks) do
        api.nvim_buf_del_extmark(s.bufnr, ns, id)
    end
    s.marks = {}
    local anchor = api.nvim_buf_get_extmark_by_id(s.bufnr, ns, s.anchor, { details = true })
    if not anchor[1] then
        return
    end
    local first, last = anchor[1], math.max(anchor[1], anchor[3].end_row or anchor[1])
    local function mark(row, col, opts)
        s.marks[#s.marks + 1] = api.nvim_buf_set_extmark(s.bufnr, ns, row, col, opts)
    end
    local indent
    for i, line in ipairs(api.nvim_buf_get_lines(s.bufnr, first, last + 1, false)) do
        local col = line:find("%S")
        if col then
            local start = vim.fn.strdisplaywidth(line:sub(1, col - 1))
            local width = vim.fn.strdisplaywidth((line:gsub("%s+$", ""))) - start
            indent = indent or start
            mark(first + i - 1, col - 1, {
                virt_text = pill(width),
                virt_text_pos = "overlay",
                hl_mode = "replace",
                priority = 4096,
            })
        end
    end
    if s.label then
        mark(first, 0, {
            virt_lines = { {
                { string.rep(" ", indent or 0) },
                { ICON .. " ", "SkeletonIcon" },
                { "- " .. s.label, "SkeletonLabel" },
            } },
            virt_lines_above = true,
        })
    end
end

local function sync_timer()
    if next(skeletons) and not timer:is_active() then
        timer:start(0, INTERVAL, vim.schedule_wrap(function()
            fade.frame = fade.frame + 1
            set_fade()
        end))
    elseif not next(skeletons) then
        timer:stop()
    end
end

local function setup()
    if augroup then
        return
    end
    timer = assert(vim.uv.new_timer())
    augroup = api.nvim_create_augroup("user.skeleton", { clear = true })
    M.highlights()
    api.nvim_create_autocmd("ColorScheme", { group = augroup, callback = M.highlights })
    api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
        group = augroup,
        callback = function(ev)
            for s in pairs(skeletons) do
                if s.bufnr == ev.buf then
                    render(s)
                end
            end
        end,
    })
    api.nvim_create_autocmd("BufWipeout", {
        group = augroup,
        callback = function(ev)
            for s in pairs(skeletons) do
                if s.bufnr == ev.buf then
                    s.stop()
                end
            end
        end,
    })
    api.nvim_create_autocmd("VimLeavePre", {
        group = augroup,
        callback = function()
            timer:stop()
        end,
    })
end

--- Draw a skeleton over lines `range[1]..range[2]` (1-based, inclusive, like a :range).
--- @param bufnr integer 0 for current
--- @param range { [1]: integer, [2]: integer }
--- @param opts? { label?: string } label is shown above as "<asterisk> - label"
--- @return ui.Skeleton
function M.start(bufnr, range, opts)
    setup()
    bufnr = bufnr == 0 and api.nvim_get_current_buf() or bufnr
    local count = api.nvim_buf_line_count(bufnr)
    local first = math.max(1, math.min(range[1], range[2]))
    local last = math.min(count, math.max(range[1], range[2]))
    --- @type ui.Skeleton
    local s = { bufnr = bufnr, label = opts and opts.label, marks = {} }
    -- Grows with lines inserted inside the range; shrinks as covered lines are deleted.
    s.anchor = api.nvim_buf_set_extmark(bufnr, ns, first - 1, 0, {
        end_row = last - 1,
        end_col = 0,
        right_gravity = false,
        end_right_gravity = true,
    })
    s.active = function()
        return skeletons[s] == true
    end
    s.stop = function()
        if not skeletons[s] then
            return
        end
        skeletons[s] = nil
        if api.nvim_buf_is_valid(bufnr) then
            for _, id in ipairs(s.marks) do
                api.nvim_buf_del_extmark(bufnr, ns, id)
            end
            api.nvim_buf_del_extmark(bufnr, ns, s.anchor)
        end
        s.marks = {}
        sync_timer()
    end
    skeletons[s] = true
    render(s)
    sync_timer()
    return s
end

return M
