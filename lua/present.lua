--- Present a markdown buffer as slides.
---   `---`  on its own line separates slides
---   `%%`   prefixes a comment line, hidden while presenting
--- A slide's leading heading becomes its header, drawn in the tabline next to the slide counter.
local M = {}

local MARGIN = 8

--- @class present.Slide
--- @field title string
--- @field body string[]
--- @field row integer 1-indexed row in the source where the slide starts
--- @field buf integer? scratch buffer showing the slide
--- @field images snacks.image.Placement[]?

--- @class present.State
--- @field source integer source buffer
--- @field source_win integer
--- @field slides present.Slide[]
--- @field index integer
--- @field win integer
--- @field tab integer
--- @field saved table<string, any>? global options to put back, set while the slides are on screen

--- @type present.State?
local state

local group = vim.api.nvim_create_augroup("user.present", { clear = true })

--- Row of the first line after YAML frontmatter.
--- @param lines string[]
local function skip_frontmatter(lines)
    -- A deck may also open with a plain `---`, so require something that looks like a key.
    if lines[1] ~= "---" or not (lines[2] or ""):match("^[%w_-]+:") then
        return 1
    end
    for row = 3, #lines do
        if lines[row] == "---" then
            return row + 1
        end
    end
    return 1
end

--- @param lines string[]
--- @return present.Slide[]
M.parse = function(lines)
    local slides = {}
    local first = skip_frontmatter(lines)
    local slide = { title = "", body = {}, row = first }
    local fence -- opening marker of the code block we are inside of

    local function push()
        local body = slide.body
        while body[1] and vim.trim(body[1]) == "" do
            table.remove(body, 1)
        end
        while #body > 0 and vim.trim(body[#body]) == "" do
            table.remove(body)
        end
        if #body == 0 then
            return
        end
        local title = body[1]:match("^#+%s+(.-)%s*#*$")
        if title then
            slide.title = title
            table.remove(body, 1)
            while body[1] and vim.trim(body[1]) == "" do
                table.remove(body, 1)
            end
        end
        table.insert(slides, slide)
    end

    for row = first, #lines do
        local line = lines[row]
        local marker, rest = line:match("^%s*(```+)(.*)$")
        if not marker then
            marker, rest = line:match("^%s*(~~~+)(.*)$")
        end

        if fence then
            if marker and vim.startswith(marker, fence) and vim.trim(rest) == "" then
                fence = nil
            end
            table.insert(slide.body, line)
        elseif line:match("^%-%-%-%s*$") then
            push()
            slide = { title = "", body = {}, row = row + 1 }
        elseif not line:match("^%s*%%%%") then
            fence = marker
            table.insert(slide.body, line)
        end
    end
    push()

    return slides
end

--- @param s present.State
--- @param slide present.Slide
local function create_buf(s, slide)
    local buf = vim.api.nvim_create_buf(false, true)
    slide.buf = buf
    -- The trailing blank line gives images on the last line something to anchor to.
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.list_extend(vim.list_slice(slide.body), { "" }))

    -- We place images ourselves, sized for the slide.
    vim.b[buf].snacks_image_attached = true
    local ok, render_markdown = pcall(require, "render-markdown")
    if ok then
        -- No windows yet, this only registers the config for the buffer.
        render_markdown.render({
            buf = buf,
            win = {},
            config = {
                anti_conceal = { enabled = false },
                code = { disable = { "mermaid" } },
                win_options = { concealcursor = { rendered = "nvc" } },
            },
        })
    end
    vim.bo[buf].filetype = "markdown"
    vim.bo[buf].modifiable = false

    local function map(lhs, rhs, desc)
        vim.keymap.set("n", lhs, rhs, { buffer = buf, nowait = true, desc = "present: " .. desc })
    end
    map("<C-n>", M.next, "next slide")
    map("<C-p>", M.prev, "previous slide")
    map("q", function()
        M.stop(s)
    end, "quit")
end

--- Biggest an image can be while leaving room for the text around it.
--- @param s present.State
--- @param slide present.Slide
--- @param range integer[] source range the image replaces
local function image_bounds(s, slide, range)
    local text = vim.api.nvim_buf_line_count(slide.buf) - (range[3] - range[1] + 1)
    return {
        max_width = math.max(10, vim.api.nvim_win_get_width(s.win) - 2 * MARGIN),
        max_height = math.max(5, vim.api.nvim_win_get_height(s.win) - 1 - text),
    }
end

--- Start converting a slide's images (mermaid included). Safe to call before the slide is visible.
--- @param s present.State
--- @param slide present.Slide
local function load_images(s, slide)
    local snacks = package.loaded["snacks"]
    if slide.images or not snacks or not snacks.image.config.enabled then
        return
    end
    slide.images = {}
    snacks.image.terminal.detect(vim.schedule_wrap(function()
        -- Without placeholders (e.g. inside Zellij) the source stays visible.
        if state ~= s or not snacks.image.terminal.env().placeholders then
            return
        end
        snacks.image.doc.find(slide.buf, function(found)
            if state ~= s then
                return
            end
            for _, img in ipairs(found) do
                local src = img.src
                if vim.fn.filereadable(src) == 0 then
                    -- Slide buffers are unnamed, so resolve relative paths against the source file.
                    src = snacks.image.doc.resolve(s.source, src)
                end
                local opts = vim.tbl_extend("error", image_bounds(s, slide, img.range), {
                    pos = img.pos,
                    range = img.range,
                    type = img.type,
                    inline = true,
                    conceal = true,
                    auto_resize = true,
                })
                table.insert(slide.images, snacks.image.placement.new(slide.buf, src, opts))
            end
        end)
    end))
end

--- @param s present.State
local function draw_header(s)
    local slide = s.slides[s.index]
    local counter = (" %d / %d "):format(s.index, #s.slides)
    -- Pad the left by the counter's width so the title is centered on the screen.
    vim.o.tabline = table.concat({
        "%#TabLineFill#",
        (" "):rep(#counter),
        "%=%#Title#",
        (slide.title:gsub("%%", "%%%%")),
        "%#TabLineFill#%=",
        counter,
    })
end

--- @param s present.State
local function apply_options(s)
    if s.saved then
        return
    end
    local options = {
        laststatus = 0,
        cmdheight = 0,
        showtabline = 2,
        tabline = "",
        guicursor = vim.o.guicursor .. ",n-v:PresentCursor",
    }
    s.saved = {}
    for name, value in pairs(options) do
        s.saved[name] = vim.o[name]
        vim.o[name] = value
    end
    vim.api.nvim_set_hl(0, "PresentCursor", { blend = 100, nocombine = true })
    draw_header(s)
end

--- @param s present.State
local function restore_options(s)
    for name, value in pairs(s.saved or {}) do
        vim.o[name] = value
    end
    s.saved = nil
end

--- @param s present.State
--- @param index integer
local function show(s, index)
    s.index = math.max(1, math.min(index, #s.slides))
    local slide = s.slides[s.index]
    vim.api.nvim_win_set_buf(s.win, slide.buf)
    vim.api.nvim_win_set_cursor(s.win, { 1, 0 })

    for name, value in pairs({
        winbar = " ", -- blank row under the header
        statuscolumn = (" "):rep(MARGIN),
        number = false,
        relativenumber = false,
        signcolumn = "no",
        cursorline = false,
        foldenable = false,
        list = false,
        spell = false,
        wrap = true,
        linebreak = true,
        breakindent = true,
        conceallevel = 3,
        concealcursor = "nvc",
    }) do
        vim.wo[s.win][0][name] = value
    end

    draw_header(s)
    load_images(s, slide)
    for _, image in ipairs(slide.images or {}) do
        -- snacks hides placements whose buffer is not in a window
        image:show()
        image:update()
    end
    if s.slides[s.index + 1] then
        load_images(s, s.slides[s.index + 1])
    end
end

M.next = function()
    if state then
        show(state, state.index + 1)
    end
end

M.prev = function()
    if state then
        show(state, state.index - 1)
    end
end

--- @param s present.State?
M.stop = function(s)
    s = s or state
    if not s or state ~= s then
        return
    end
    state = nil
    vim.api.nvim_clear_autocmds({ group = group })
    restore_options(s)

    if vim.api.nvim_win_is_valid(s.win) then
        if #vim.api.nvim_list_tabpages() == 1 then
            if vim.api.nvim_buf_is_valid(s.source) then
                vim.api.nvim_win_set_buf(s.win, s.source)
            else
                vim.cmd.enew()
            end
        else
            if vim.api.nvim_win_is_valid(s.source_win) then
                vim.api.nvim_set_current_win(s.source_win)
            end
            vim.cmd.tabclose(vim.api.nvim_tabpage_get_number(s.tab))
        end
    end

    for _, slide in ipairs(s.slides) do
        for _, image in ipairs(slide.images or {}) do
            image:close()
        end
        if vim.api.nvim_buf_is_valid(slide.buf) then
            vim.api.nvim_buf_delete(slide.buf, { force = true })
        end
    end
end

--- Present the current buffer, starting from the slide under the cursor.
M.start = function()
    M.stop()
    local source = vim.api.nvim_get_current_buf()
    local slides = M.parse(vim.api.nvim_buf_get_lines(source, 0, -1, false))
    if #slides == 0 then
        vim.notify("present: no slides in this buffer", vim.log.levels.WARN)
        return
    end

    local source_win = vim.api.nvim_get_current_win()
    local row = vim.api.nvim_win_get_cursor(source_win)[1]
    local index = 1
    for i, slide in ipairs(slides) do
        if slide.row <= row then
            index = i
        end
    end

    vim.cmd("tab split")
    local s = {
        source = source,
        source_win = source_win,
        slides = slides,
        index = index,
        win = vim.api.nvim_get_current_win(),
        tab = vim.api.nvim_get_current_tabpage(),
    }
    state = s
    for _, slide in ipairs(slides) do
        create_buf(s, slide)
    end
    apply_options(s)
    show(s, index)

    -- Other tabs keep their normal UI; floats such as pickers do not end the presentation.
    vim.api.nvim_create_autocmd({ "TabEnter", "TabLeave" }, {
        group = group,
        callback = function(event)
            if vim.api.nvim_get_current_tabpage() ~= s.tab then
                return
            end
            if event.event == "TabEnter" then
                apply_options(s)
            else
                restore_options(s)
            end
        end,
    })
    vim.api.nvim_create_autocmd("WinClosed", {
        group = group,
        pattern = tostring(s.win),
        callback = vim.schedule_wrap(function()
            M.stop(s)
        end),
    })
    vim.api.nvim_create_autocmd("VimResized", {
        group = group,
        callback = vim.schedule_wrap(function()
            if state ~= s or not vim.api.nvim_win_is_valid(s.win) then
                return
            end
            for _, slide in ipairs(s.slides) do
                for _, image in ipairs(slide.images or {}) do
                    for key, value in pairs(image_bounds(s, slide, image.opts.range)) do
                        image.opts[key] = value
                    end
                    image:update()
                end
            end
        end),
    })
end

return M
