local M = {}
local api = vim.api
local graphics = require("vcs.diff.graphics")
local alignment = require("vcs.diff.alignment")
local canvas_ns = api.nvim_create_namespace("vcs.diff.canvas")
local window_marks = {}

local styles = {
    add = { name = "DiffAdd", fallback = 0x345445 },
    delete = { name = "DiffDelete", fallback = 0x633e49 },
    change = { name = "DiffChange", fallback = 0x454963 },
}

local function palette()
    local colors = {}
    local number = api.nvim_get_hl(0, { name = "LineNr", link = false })
    local normal = api.nvim_get_hl(0, { name = "Normal", link = false })
    api.nvim_set_hl(0, "VcsRibbonNumber", { fg = number.fg or normal.fg })
    local text = api.nvim_get_hl(0, { name = "DiffText", link = false })
    for kind, style in pairs(styles) do
        local highlight = api.nvim_get_hl(0, { name = style.name, link = false })
        local color = highlight.bg or style.fallback
        colors[kind] = color
        api.nvim_set_hl(0, "VcsRibbonFill" .. kind, { bg = color })
        api.nvim_set_hl(0, "VcsRibbonNumber" .. kind, { fg = normal.fg, bg = color })
        api.nvim_set_hl(0, "VcsRibbonOrigin" .. kind, { sp = color, underline = true })
        api.nvim_set_hl(0, "VcsRibbonPoint" .. kind, { fg = number.fg, sp = color, underline = true })
        api.nvim_set_hl(0, "VcsRibbon" .. kind, { fg = color, nocombine = true })
        local word = 0
        for shift = 0, 2 do
            local channel = math.floor(color / 256 ^ shift) % 256
            word = word + math.floor(channel + (255 - channel) * 0.2) * 256 ^ shift
        end
        local suffix = kind == "change" and "Text" or kind == "delete" and "Delete" or "Add"
        api.nvim_set_hl(0, "VcsRibbonWord" .. suffix, {
            bg = kind == "change" and text.bg and text.bg ~= color and text.bg or word,
        })
    end
    return colors
end

local function curve(x)
    -- Cubic Bézier with horizontal tangents and x controls at 30% and 70%.
    local t = x
    for _ = 1, 3 do
        t = t - (((-0.2 * t + 0.3) * t + 0.9) * t - x) / ((-0.6 * t + 0.6) * t + 0.9)
    end
    return t * t * (3 - 2 * t)
end

local function characters(line)
    local chars = vim.fn.split(line, "\\zs")
    local offsets = { 0 }
    for i, char in ipairs(chars) do
        offsets[i + 1] = offsets[i] + #char
    end
    return table.concat(chars, "\n") .. (#chars > 0 and "\n" or ""), offsets
end

local function word_ranges(left, right, lrow, rrow, words)
    local a, acols = characters(left)
    local b, bcols = characters(right)
    for _, change in ipairs(vim.text.diff(a, b, { result_type = "indices", algorithm = "minimal" })) do
        local first, count, other, length = unpack(change)
        local group = count > 0 and length > 0 and "Text" or count > 0 and "Delete" or "Add"
        if count > 0 then
            words.left[#words.left + 1] = { lrow, acols[first], acols[first + count], group }
        end
        if length > 0 then
            words.right[#words.right + 1] = { rrow, bcols[other], bcols[other + length], group }
        end
    end
end

-- Diagonal wedges from Symbols for Legacy Computing, one cell each, left to right.
-- open: thin on the left, full row on the right. close: the reverse.
-- bottom/top: the edge of the row the thin side sits on.
local WEDGE = {
    bottom = { open = { "🭈", "🭆", "🭂" }, close = { "🭍", "🭑", "🬽" } },
    top = { open = { "🭣", "🭧", "🭓" }, close = { "🭞", "🭜", "🭘" } },
}
local FULL = { "█", "█", "█" }

-- Terminals that lack the wedge glyphs can set vim.g.vcs_diff_wedges = false.
-- Neovim cannot detect missing glyphs, so this stays a manual switch.
local function wedges_enabled()
    return vim.g.vcs_diff_wedges ~= false
end

local function connector_mode()
    if graphics.enabled() then
        return "images"
    end
    return wedges_enabled() and "wedges" or "blocks"
end

function M.hunks(pair, left, right)
    pair.hunks = {}
    pair.words = { left = {}, right = {} }
    local left_lines = vim.split(left, "\n", { plain = true })
    local right_lines = vim.split(right, "\n", { plain = true })
    for _, hunk in ipairs(vim.diff(left, right, { result_type = "indices", algorithm = "histogram" })) do
        local a, na, b, nb = unpack(hunk)
        local kind = na == 0 and "add" or nb == 0 and "delete" or "change"
        local l = na == 0 and a or a - 1
        local r = nb == 0 and b or b - 1
        pair.hunks[#pair.hunks + 1] = { lt = l, lb = l + na, rt = r, rb = r + nb, kind = kind }
        if kind == "change" then
            for row = 0, math.min(na, nb) - 1 do
                word_ranges(left_lines[a + row], right_lines[b + row], l + row, r + row, pair.words)
            end
        end
    end
    pair.viewport = nil
end

function M.highlight(contexts)
    local spans = {}
    local words = {}
    for _, pair in ipairs(contexts) do
        spans[pair.left] = {}
        spans[pair.right] = {}
        words[pair.left] = {}
        words[pair.right] = {}
    end
    local padding = contexts[1].alignment or {}
    local thin = connector_mode() == "wedges"
    for _, pair in ipairs(contexts) do
        for _, side in ipairs({ "left", "right" }) do
            vim.list_extend(words[pair[side]], pair.words[side])
        end
        for _, hunk in ipairs(pair.hunks) do
            spans[pair.left][#spans[pair.left] + 1] = { hunk.lt, hunk.lb, hunk.kind }
            spans[pair.right][#spans[pair.right] + 1] = { hunk.rt, hunk.rb, hunk.kind }
        end
    end
    for win, ranges in pairs(spans) do
        local buf = api.nvim_win_get_buf(win)
        local marks = window_marks[win]
        if not marks then
            local ns = api.nvim_create_namespace("")
            api.nvim__ns_set(ns, { wins = { win } })
            marks = { buf = buf, ns = ns }
            window_marks[win] = marks
        end
        api.nvim_buf_clear_namespace(buf, marks.ns, 0, -1)
        if padding[win] then
            alignment.pad(buf, marks.ns, padding[win], thin)
        end
        local count = api.nvim_buf_line_count(buf)
        for _, range in ipairs(ranges) do
            local first, last, kind = unpack(range)
            if not padding[win] and first == last and first > 0 and first <= count then
                api.nvim_buf_set_extmark(buf, marks.ns, first - 1, 0, {
                    line_hl_group = "VcsRibbonOrigin" .. kind,
                    priority = 91,
                })
            end
            for row = first, math.min(last, count) - 1 do
                api.nvim_buf_set_extmark(buf, marks.ns, row, 0, {
                    end_row = row + 1,
                    end_col = 0,
                    hl_group = "VcsRibbonFill" .. kind,
                    hl_eol = true,
                    priority = 90,
                })
            end
        end
        for _, range in ipairs(words[win]) do
            api.nvim_buf_set_extmark(buf, marks.ns, range[1], range[2], {
                end_col = range[3],
                hl_group = "VcsRibbonWord" .. range[4],
                priority = 100,
            })
        end
    end
end

-- Rows are one-based and row k spans boundaries [k - 1, k].
local function covers(top, bottom, row)
    return row - 1 >= top and row <= bottom
end

-- Wedges only connect sides that meet on screen; others keep the curved half blocks.
local function wedgeable(ribbon)
    if ribbon.lt == ribbon.lb then
        return ribbon.rt <= ribbon.lt and ribbon.lt <= ribbon.rb
    elseif ribbon.rt == ribbon.rb then
        return ribbon.lt <= ribbon.rt and ribbon.rt <= ribbon.lb
    end
    return math.max(ribbon.lt, ribbon.rt) <= math.min(ribbon.lb, ribbon.rb)
end

-- The wedge for a row filled on one side only, pointing at the other side's edge.
local function wedge_edge(thin_top, thin_bottom, filled_top, filled_bottom, row)
    if row == thin_top then
        return "bottom"
    end
    local point = thin_top == thin_bottom
    if row - 1 == thin_bottom and not (point and covers(filled_top, filled_bottom, thin_bottom)) then
        return "top"
    end
end

local function wedge_cells(cells, ribbon, rows)
    for row = 1, rows do
        local left = covers(ribbon.lt, ribbon.lb, row)
        local right = covers(ribbon.rt, ribbon.rb, row)
        local shapes
        if left and right then
            shapes = FULL
        elseif right then
            local edge = wedge_edge(ribbon.lt, ribbon.lb, ribbon.rt, ribbon.rb, row)
            shapes = edge and WEDGE[edge].open
        elseif left then
            local edge = wedge_edge(ribbon.rt, ribbon.rb, ribbon.lt, ribbon.lb, row)
            shapes = edge and WEDGE[edge].close
        end
        for col, shape in ipairs(shapes or {}) do
            cells[row][col] = { kind = ribbon.kind, shape = shape }
        end
    end
end

local function block_cells(cells, ribbon, cols, rows)
    for col = 1, cols do
        local t = curve((col - 1) / math.max(1, cols - 1))
        -- Empty endpoints meet the underlined row above the boundary.
        local lt = ribbon.lt == ribbon.lb and ribbon.lt - 0.5 or ribbon.lt
        local rt = ribbon.rt == ribbon.rb and ribbon.rt - 0.5 or ribbon.rt
        local top = lt + (rt - lt) * t
        local bottom = ribbon.lb + (ribbon.rb - ribbon.lb) * t
        local first = math.floor(top * 2)
        local last = math.max(first, math.ceil(bottom * 2) - 1)
        for half = math.max(0, first), math.min(rows * 2 - 1, last) do
            local row = math.floor(half / 2) + 1
            local cell = cells[row][col]
            local shape = half % 2 == 0 and "▀" or "▄"
            if cell and cell.kind == ribbon.kind and cell.shape ~= shape then
                shape = "█"
            end
            cells[row][col] = { kind = ribbon.kind, shape = shape }
        end
    end
end

local function glyphs(ribbons, cols, rows, wedges)
    local cells = {}
    for row = 1, rows do
        cells[row] = {}
    end
    wedges = wedges and cols == #FULL
    for _, ribbon in ipairs(ribbons) do
        if wedges and wedgeable(ribbon) then
            wedge_cells(cells, ribbon, rows)
        else
            block_cells(cells, ribbon, cols, rows)
        end
    end
    local lines, marks = {}, {}
    for row, cells_on_row in ipairs(cells) do
        local parts, byte = {}, 0
        for col = 1, cols do
            local cell = cells_on_row[col]
            local part = cell and cell.shape or " "
            parts[col] = part
            if cell then
                marks[#marks + 1] = { row - 1, byte, byte + #part, "VcsRibbon" .. cell.kind }
            end
            byte = byte + #part
        end
        lines[row] = table.concat(parts)
    end
    return lines, marks
end

local function viewport_offset(info, gutter, pads)
    local top = info.topline - 1
    if pads then
        top = alignment.top(pads, api.nvim_win_call(info.winid, vim.fn.winsaveview))
    end
    return top - (info.winrow + info.winbar - gutter.winrow)
end

local function numbers(info, buf, offset, rows, width, ribbons, side, pads, thin)
    local cells, highlights, points = {}, {}, {}
    local count = api.nvim_buf_line_count(buf)
    for _, ribbon in ipairs(ribbons) do
        local top, bottom = ribbon[side .. "t"], ribbon[side .. "b"]
        if top == bottom and top >= 1 and top <= rows then
            highlights[top] = "VcsRibbonPoint" .. ribbon.kind
            points[top] = ribbon.kind
        end
        for row = math.max(1, top + 1), math.min(rows, bottom) do
            highlights[row] = "VcsRibbonNumber" .. ribbon.kind
        end
    end
    for row = 1, rows do
        local line = row + offset
        local fill = 0
        if pads then
            line, fill = alignment.buffer_line(pads, line - 1)
        end
        local label = fill == 0 and line >= info.topline and line <= count and tostring(line) or ""
        label = #label < width and label or ""
        local padding = string.rep(" ", math.max(0, width - #label - 1))
        cells[row] = width == 0 and "" or (side == "l" and padding .. label .. " " or " " .. label .. padding)
        if thin and fill > 0 and points[row] then
            -- Filler rows carry the thin line as a glyph that lines up with the wedge tip.
            cells[row] = string.rep("▁", width)
            highlights[row] = "VcsRibbon" .. points[row]
        end
    end
    return cells, highlights
end

function M.paint(pair)
    local left = vim.fn.getwininfo(pair.left)[1]
    local right = vim.fn.getwininfo(pair.right)[1]
    local gutter = vim.fn.getwininfo(pair.gutter)[1]
    local rows, cols = gutter.height, gutter.width + 2
    local margin = math.min(pair.number_width, math.floor((cols - 1) / 2))
    local core = cols - 2 * margin
    local lpads = pair.alignment and pair.alignment[pair.left]
    local rpads = pair.alignment and pair.alignment[pair.right]
    local l, r = viewport_offset(left, gutter, lpads), viewport_offset(right, gutter, rpads)
    local mode = connector_mode()
    local images = mode == "images"
    local viewport = { l, r, rows, cols, gutter.winrow, gutter.wincol, mode }
    if vim.deep_equal(pair.viewport, viewport) then
        return
    end
    pair.viewport = viewport
    local config = {
        relative = "editor",
        row = gutter.winrow - 1,
        col = gutter.wincol - 2,
        width = cols,
        height = rows,
        style = "minimal",
        border = "none",
        focusable = false,
        mouse = false,
        zindex = 10,
    }
    if pair.float and api.nvim_win_is_valid(pair.float) then
        api.nvim_win_set_config(pair.float, config)
    else
        config.noautocmd = true
        pair.float = api.nvim_open_win(pair.canvas, false, config)
        vim.wo[pair.float].wrap = false
        vim.wo[pair.float].winblend = 0
        vim.wo[pair.float].winhighlight = "NormalFloat:Normal,Normal:Normal"
    end

    local ribbons = {}
    for _, hunk in ipairs(pair.display_hunks or pair.hunks) do
        local lt, lb, rt, rb = hunk.lt - l, hunk.lb - l, hunk.rt - r, hunk.rb - r
        if (lb > 0 or rb > 0) and (lt < rows or rt < rows) then
            ribbons[#ribbons + 1] = { lt = lt, lb = lb, rt = rt, rb = rb, kind = hunk.kind }
        end
    end
    local colors = palette()
    local hl, lines, marks
    if #ribbons > 0 and images then
        hl, lines = graphics.paint(pair.image, ribbons, core, rows, colors, curve)
        if hl then
            pair.placeholders = lines or pair.placeholders
            lines = pair.placeholders
        end
    end
    if not hl then
        graphics.destroy(pair.image)
        lines, marks = glyphs(ribbons, core, rows, mode == "wedges")
    end

    local left_numbers, left_hl = numbers(left, left.bufnr, l, rows, margin, ribbons, "l", lpads, mode == "wedges")
    local right_numbers, right_hl = numbers(right, right.bufnr, r, rows, margin, ribbons, "r", rpads, mode == "wedges")
    local canvas = {}
    for row, line in ipairs(lines) do
        canvas[row] = left_numbers[row] .. line .. right_numbers[row]
    end
    api.nvim_buf_set_lines(pair.canvas, 0, -1, false, canvas)
    api.nvim_buf_clear_namespace(pair.canvas, canvas_ns, 0, -1)
    local function mark(row, first, last, group)
        if first < last then
            api.nvim_buf_set_extmark(pair.canvas, canvas_ns, row, first, {
                end_col = last,
                hl_group = group,
                hl_mode = "replace",
            })
        end
    end
    for row, line in ipairs(lines) do
        local first = #left_numbers[row]
        mark(row - 1, 0, first, left_hl[row] or "VcsRibbonNumber")
        mark(row - 1, first + #line, #canvas[row], right_hl[row] or "VcsRibbonNumber")
        if hl then
            mark(row - 1, first, first + #line, hl)
        end
    end
    for _, cell in ipairs(marks or {}) do
        local first = #left_numbers[cell[1] + 1]
        mark(cell[1], first + cell[2], first + cell[3], cell[4])
    end
end

function M.invalidate(pair)
    pair.viewport = nil
    graphics.destroy(pair.image)
end

function M.close(pair)
    for _, win in ipairs({ pair.left, pair.right }) do
        local marks = window_marks[win]
        if marks and api.nvim_buf_is_valid(marks.buf) then
            api.nvim_buf_clear_namespace(marks.buf, marks.ns, 0, -1)
        end
        window_marks[win] = nil
    end
    graphics.destroy(pair.image)
end

return M
