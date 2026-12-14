local M = {}
local ffi = require("ffi")
local escape = "\27_G"
local terminator = "\27\\"
local next_id = (vim.uv.os_getpid() * 257) % 0xffffff

-- Row and column indices from Kitty's Unicode placeholder protocol.
local diacritics = {
    0x0305, 0x030D, 0x030E, 0x0310, 0x0312, 0x033D, 0x033E, 0x033F, 0x0346, 0x034A, 0x034B, 0x034C,
    0x0350, 0x0351, 0x0352, 0x0357, 0x035B, 0x0363, 0x0364, 0x0365, 0x0366, 0x0367, 0x0368, 0x0369,
    0x036A, 0x036B, 0x036C, 0x036D, 0x036E, 0x036F, 0x0483, 0x0484, 0x0485, 0x0486, 0x0487, 0x0592,
    0x0593, 0x0594, 0x0595, 0x0597, 0x0598, 0x0599, 0x059C, 0x059D, 0x059E, 0x059F, 0x05A0, 0x05A1,
    0x05A8, 0x05A9, 0x05AB, 0x05AC, 0x05AF, 0x05C4, 0x0610, 0x0611, 0x0612, 0x0613, 0x0614, 0x0615,
    0x0616, 0x0617, 0x0657, 0x0658, 0x0659, 0x065A, 0x065B, 0x065D, 0x065E, 0x06D6, 0x06D7, 0x06D8,
    0x06D9, 0x06DA, 0x06DB, 0x06DC, 0x06DF, 0x06E0, 0x06E1, 0x06E2, 0x06E4, 0x06E7, 0x06E8, 0x06EB,
    0x06EC, 0x0730, 0x0732, 0x0733, 0x0735, 0x0736, 0x073A, 0x073D, 0x073F, 0x0740, 0x0741, 0x0743,
    0x0745, 0x0747, 0x0749, 0x074A, 0x07EB, 0x07EC, 0x07ED, 0x07EE, 0x07EF, 0x07F0, 0x07F1, 0x07F3,
    0x0816, 0x0817, 0x0818, 0x0819, 0x081B, 0x081C, 0x081D, 0x081E, 0x081F, 0x0820, 0x0821, 0x0822,
    0x0823, 0x0825, 0x0826, 0x0827, 0x0829, 0x082A, 0x082B, 0x082C, 0x082D, 0x0951, 0x0953, 0x0954,
    0x0F82, 0x0F83, 0x0F86, 0x0F87, 0x135D, 0x135E, 0x135F, 0x17DD, 0x193A, 0x1A17, 0x1A75, 0x1A76,
    0x1A77, 0x1A78, 0x1A79, 0x1A7A, 0x1A7B, 0x1A7C, 0x1B6B, 0x1B6D, 0x1B6E, 0x1B6F, 0x1B70, 0x1B71,
    0x1B72, 0x1B73, 0x1CD0, 0x1CD1, 0x1CD2, 0x1CDA, 0x1CDB, 0x1CE0, 0x1DC0, 0x1DC1, 0x1DC3, 0x1DC4,
    0x1DC5, 0x1DC6, 0x1DC7, 0x1DC8, 0x1DC9, 0x1DCB, 0x1DCC, 0x1DD1, 0x1DD2, 0x1DD3, 0x1DD4, 0x1DD5,
    0x1DD6, 0x1DD7, 0x1DD8, 0x1DD9, 0x1DDA, 0x1DDB, 0x1DDC, 0x1DDD, 0x1DDE, 0x1DDF, 0x1DE0, 0x1DE1,
    0x1DE2, 0x1DE3, 0x1DE4, 0x1DE5, 0x1DE6, 0x1DFE, 0x20D0, 0x20D1, 0x20D4, 0x20D5, 0x20D6, 0x20D7,
    0x20DB, 0x20DC, 0x20E1, 0x20E7, 0x20E9, 0x20F0, 0x2CEF, 0x2CF0, 0x2CF1, 0x2DE0, 0x2DE1, 0x2DE2,
    0x2DE3, 0x2DE4, 0x2DE5, 0x2DE6, 0x2DE7, 0x2DE8, 0x2DE9, 0x2DEA, 0x2DEB, 0x2DEC, 0x2DED, 0x2DEE,
    0x2DEF, 0x2DF0, 0x2DF1, 0x2DF2, 0x2DF3, 0x2DF4, 0x2DF5, 0x2DF6, 0x2DF7, 0x2DF8, 0x2DF9, 0x2DFA,
    0x2DFB, 0x2DFC, 0x2DFD, 0x2DFE, 0x2DFF, 0xA66F, 0xA67C, 0xA67D, 0xA6F0, 0xA6F1, 0xA8E0, 0xA8E1,
    0xA8E2, 0xA8E3, 0xA8E4, 0xA8E5, 0xA8E6, 0xA8E7, 0xA8E8, 0xA8E9, 0xA8EA, 0xA8EB, 0xA8EC, 0xA8ED,
    0xA8EE, 0xA8EF, 0xA8F0, 0xA8F1, 0xAAB0, 0xAAB2, 0xAAB3, 0xAAB7, 0xAAB8, 0xAABE, 0xAABF, 0xAAC1,
    0xFE20, 0xFE21, 0xFE22, 0xFE23, 0xFE24, 0xFE25, 0xFE26, 0x10A0F, 0x10A38, 0x1D185, 0x1D186, 0x1D187,
    0x1D188, 0x1D189, 0x1D1AA, 0x1D1AB, 0x1D1AC, 0x1D1AD, 0x1D242, 0x1D243, 0x1D244,
}

local placeholder = vim.fn.nr2char(0x10eeee)
for i, number in ipairs(diacritics) do
    diacritics[i] = vim.fn.nr2char(number)
end

ffi.cdef([[
    struct ribbon_winsize { unsigned short rows, cols, xpixel, ypixel; };
    int ioctl(int fd, unsigned long request, ...);
]])

local function cell_size()
    local size = ffi.new("struct ribbon_winsize")
    local request = ffi.os == "OSX" and 0x40087468 or 0x5413
    for fd = 0, 2 do
        if ffi.C.ioctl(fd, request, size) == 0 and size.xpixel >= size.cols and size.ypixel >= size.rows
            and size.rows > 0 and size.cols > 0 and size.xpixel > 0 and size.ypixel > 0
        then
            return math.floor(size.xpixel / size.cols), math.floor(size.ypixel / size.rows)
        end
    end
    return 10, 20
end

-- Terminals built on Ghostty's renderer, which supports Kitty graphics with Unicode placeholders.
local function ghostty_based()
    return vim.env.TERM_PROGRAM == "ghostty" or vim.env.TERM == "xterm-ghostty"
        -- Rex embeds libghostty but reports its own TERM_PROGRAM and a generic TERM.
        or vim.env.TERM_PROGRAM == "rex" or vim.env.REX_BLOCK ~= nil
end

function M.enabled()
    return ghostty_based()
        and not (vim.env.TMUX or vim.env.ZELLIJ or vim.env.ZELLIJ_SESSION_NAME or vim.env.STY)
        and vim.o.termguicolors
        and vim.api.nvim_ui_send
        and not not vim.iter(vim.api.nvim_list_uis()):find(function(ui)
            return ui.stdout_tty
        end)
end

function M.destroy(state)
    if state.grid then
        pcall(vim.api.nvim_ui_send, escape .. "a=d,d=I,i=" .. state.id .. terminator)
        state.grid = nil
    end
end

local function linear_channel(value)
    value = value / 255
    return value <= 0.04045 and value / 12.92 or ((value + 0.055) / 1.055) ^ 2.4
end

local function encoded_channel(value)
    value = value <= 0.0031308 and 12.92 * value or 1.055 * value ^ (1 / 2.4) - 0.055
    return math.floor(math.max(0, math.min(1, value)) * 255 + 0.5)
end

local function srgb_to_p3(color)
    local r = linear_channel(bit.band(bit.rshift(color, 16), 255))
    local g = linear_channel(bit.band(bit.rshift(color, 8), 255))
    local b = linear_channel(bit.band(color, 255))
    -- Linear sRGB -> XYZ D65 -> linear Display P3; both use sRGB transfer curves.
    return {
        encoded_channel(0.8224619687 * r + 0.1775380313 * g),
        encoded_channel(0.0331941989 * r + 0.9668058011 * g),
        encoded_channel(0.0170826307 * r + 0.0723974407 * g + 0.9105199286 * b),
    }
end

local function underline_metrics(cell_height)
    -- CommitMono450: 1000 units/em, ascent 900, descent -200, line gap 0,
    -- underline position -100, thickness 50. Ghostty adjust-cell-height = 12%.
    -- Recover integer font pixels from the adjusted cell height (includes Retina scaling).
    local face_cell = math.floor(cell_height / 1.12 + 0.5)
    local em = math.floor(face_cell / 1.1 + 0.5)
    local face_height = em * 1.1
    face_cell = math.floor(face_height + 0.5)
    local face_baseline = em * 0.2
    local baseline = math.floor(face_baseline - (face_cell - face_height) / 2 + 0.5)
    local position = math.floor(face_cell - baseline + em * 0.1 + 0.5)
    -- Ghostty centers added cell padding; odd padding follows the baseline rounding error.
    local padding = (cell_height - face_cell) / 2
    local face_y = baseline - face_baseline
    position = position + (face_y > (face_cell - face_height) / 2 and math.ceil(padding) or math.floor(padding))
    position = math.max(0, math.min(cell_height - 1, position))
    local thickness = math.min(cell_height - position, math.max(1, math.ceil(em * 0.05)))
    return position, thickness
end

local function raster(ribbons, cols, rows, palette, curve)
    local cell_width, cell_height = cell_size()
    local width, height = cols * cell_width, rows * cell_height
    local pixels = ffi.new("uint8_t[?]", width * height * 4)
    local underline, thickness = underline_metrics(cell_height)
    local colors = {}
    for kind, color in pairs(palette) do
        colors[kind] = srgb_to_p3(color)
    end
    for x = 0, width - 1 do
        local t = curve(x / math.max(1, width - 1))
        for _, ribbon in ipairs(ribbons) do
            -- Empty endpoints occupy the native underline in the preceding cell.
            local lt, lb = ribbon.lt * cell_height, ribbon.lb * cell_height
            local rt, rb = ribbon.rt * cell_height, ribbon.rb * cell_height
            if ribbon.lt == ribbon.lb then
                lt = lt - cell_height + underline
                lb = lt + thickness
            end
            if ribbon.rt == ribbon.rb then
                rt = rt - cell_height + underline
                rb = rt + thickness
            end
            local top = lt + (rt - lt) * t
            local bottom = lb + (rb - lb) * t
            if bottom - top < 1 then
                local middle = (top + bottom) / 2
                top, bottom = middle - 0.5, middle + 0.5
            end
            local color = colors[ribbon.kind]
            for y = math.max(0, math.floor(top)), math.min(height, math.ceil(bottom)) - 1 do
                local index = (y * width + x) * 4
                local coverage = math.min(y + 1, bottom) - math.max(y, top)
                pixels[index], pixels[index + 1], pixels[index + 2] = color[1], color[2], color[3]
                pixels[index + 3] = math.floor(255 * coverage + 0.5)
            end
        end
    end
    return vim.base64.encode(ffi.string(pixels, width * height * 4)), width, height
end

function M.paint(state, ribbons, cols, rows, palette, curve)
    if rows > #diacritics or cols > #diacritics then
        M.destroy(state)
        return
    end
    if not state.id then
        next_id = next_id % 0xffffff + 1
        state.id = next_id
        state.hl = "VcsRibbonImage" .. state.id
    end
    local grid = cols .. ":" .. rows
    local lines
    if state.grid ~= grid then
        M.destroy(state)
        vim.api.nvim_set_hl(0, state.hl, { fg = state.id, nocombine = true })
        lines = {}
        for row = 1, rows do
            local parts = {}
            for col = 1, cols do
                parts[col] = placeholder .. diacritics[row] .. diacritics[col]
            end
            lines[row] = table.concat(parts)
        end
    end

    local payload, width, height = raster(ribbons, cols, rows, palette, curve)
    local header = ("a=T,U=1,f=32,i=%d,s=%d,v=%d,c=%d,r=%d,"):format(state.id, width, height, cols, rows)
    local chunks = {}
    for offset = 1, #payload, 4096 do
        local more = offset + 4096 <= #payload and 1 or 0
        chunks[#chunks + 1] = escape .. header .. "q=2,m=" .. more .. ";"
            .. payload:sub(offset, offset + 4095) .. terminator
        header = ""
    end
    if not pcall(vim.api.nvim_ui_send, table.concat(chunks)) then
        M.destroy(state)
        return
    end
    state.grid = grid
    return state.hl, lines
end

return M
