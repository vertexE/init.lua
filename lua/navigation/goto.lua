local M = {}
local H = {}

-- TODO: extmark text over buffer to display file name, symbol, if it's edited, Comment hl on full path, file size, etc.
--       ^the above would also require an autocommand for when we switch modes to know when to show/hide tasks

local fs = require("fs")

local LOCATION = "~/.cache/nvim/user-goto"
local FILE = "_gotos.txt"

--- @class goto.File
--- @field path string
--- @field cl integer cursor line

--- @return string
local filepath = function()
    return vim.fn.expand(LOCATION .. "/" .. vim.fn.fnamemodify("", ":p:h"):gsub("/", "_") .. FILE)
end

--- @param line string
--- @return goto.File|nil
local parse_line = function(line)
    local path, cl = string.match(line, "^(.-):(%d+)$")
    if path and cl then
        return { path = path, cl = cl }
    end
end

local state = {
    should_refresh_cached_goto_list = true,
    cursor_pos_by_buf = {},
}

--- Saved files in quick-open order, scoped to current working directory.
M.list = function()
    local content = fs.read(filepath())
    local files = {}
    for line in (content or ""):gmatch("[^\n]+") do
        local file = parse_line(line)
        if file then
            table.insert(files, file)
        end
    end
    return files
end

local function changed()
    vim.api.nvim_exec_autocmds("User", { pattern = "GotoChanged" })
end

--- add the current buffer to the top of the file list; re-adding a file moves it there
M.add = function()
    local bufnr = vim.api.nvim_get_current_buf()
    if not H.is_supported_buf(bufnr) then
        vim.notify("cannot add invalid buffer", vim.log.levels.WARN, {})
        return
    end
    local name = vim.api.nvim_buf_get_name(bufnr)
    local fpath = vim.fn.fnamemodify(name, ":p:.")
    local cl = vim.fn.getpos(".")[2]
    local files = { { path = fpath, cl = cl } }
    for _, file in ipairs(M.list()) do
        if file.path ~= fpath then
            files[#files + 1] = file
        end
    end
    H.sync(files)
end

--- check if goto supports this buf type
--- @param bufnr integer
--- @return boolean
H.is_supported_buf = function(bufnr)
    return vim.api.nvim_buf_is_valid(bufnr) and vim.api.nvim_get_option_value("buftype", { buf = bufnr }) == ""
end

--- sync state of active goto file to the passed in state
--- @param files table<goto.File>
H.sync = function(files)
    local content = ""
    for _, file in ipairs(files) do
        content = content .. string.format("%s:%d\n", file.path, file.cl)
    end
    fs.write(filepath(), content)
    state.should_refresh_cached_goto_list = true
    changed()
end

--- goto the provided index and open in the corresponding window
--- @param file goto.File|nil
--- @param winr integer
H.open = function(file, winr)
    if file == nil then
        return
    end
    vim.api.nvim_set_current_win(winr)

    local bufs = vim.api.nvim_list_bufs()
    local bufnr = vim.iter(bufs):find(function(buf)
        local name = vim.api.nvim_buf_get_name(buf)
        local fpath = vim.fn.fnamemodify(name, ":p:.")
        return fpath == file.path
    end)

    if bufnr ~= nil then
        vim.api.nvim_win_set_buf(winr, bufnr)
    else
        vim.cmd("edit " .. file.path)
    end
    vim.cmd(string.format("normal! %dggzz", file.cl))
    state.should_refresh_cached_goto_list = false
end

--- @type string|nil
local cached_gotos = ""

--- quickly open a specific saved goto
--- @param i integer 1 based index
M.quick_open = function(i)
    if state.should_refresh_cached_goto_list then
        cached_gotos, _ = fs.read(filepath())
    end
    if cached_gotos ~= nil then
        local lines = vim.split(cached_gotos, "\n")
        local line = lines[i]
        if line ~= nil then
            local file = parse_line(line)
            H.open(file, 0)
        else
            vim.notify("invalid position", vim.log.levels.WARN, {})
        end
    end
end

--- Picker rows: file name, then its directory dimmed.
--- @param files goto.File[]
--- @param max_width integer
local function rows(files, max_width)
    local truncate = require("ui.text").truncate
    return vim.tbl_map(function(file)
        local name = vim.fn.fnamemodify(file.path, ":t")
        local dir = vim.fn.fnamemodify(file.path, ":h")
        local row = { { name } }
        if dir ~= "." then
            local room = max_width - vim.fn.strdisplaywidth(name) - 2
            row[2] = { "  " .. truncate(dir, room), "Comment" }
        end
        return { row = row, value = file, search = file.path }
    end, files)
end

--- pick a saved goto with the namu-style picker
M.menu = function()
    local files = M.list()
    if #files == 0 then
        vim.notify("No goto files; add one with <leader>fa", vim.log.levels.WARN)
        return
    end
    local winr = vim.api.nvim_get_current_win()
    local max_width = math.floor(0.7 * vim.o.columns)
    -- Start on the current file when it's saved.
    local current = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ":p:.")
    local initial = 1
    for i, file in ipairs(files) do
        if file.path == current then
            initial = i
            break
        end
    end
    require("ui.namu_picker").pick(rows(files, max_width), {
        title = " " .. vim.fn.fnamemodify(vim.fn.getcwd(), ":~") .. " ",
        title_prefix = "󰛢 ",
        width = 40,
        max_width = max_width,
        initial_index = initial,
        on_select = function(file) H.open(file, winr) end,
        actions = {
            remove = {
                keys = { "<C-x>" },
                desc = "Remove from goto list",
                handler = function(file)
                    H.sync(vim.tbl_filter(function(f) return f ~= file end, files))
                    vim.schedule(M.menu)
                    return true
                end,
            },
        },
    })
end

M.setup = function()
    local dir = vim.fn.expand(LOCATION)
    local stat = vim.uv.fs_stat(dir)
    if not stat or stat.type ~= "directory" then
        vim.fn.mkdir(dir, "p")
    end

    vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI" }, {
        group = vim.api.nvim_create_augroup("user.goto.sync_cursor_pos", { clear = true }),
        callback = function(ev)
            state.cursor_pos_by_buf[ev.buf] = vim.fn.getpos(".")[2]
        end,
    })

    vim.api.nvim_create_autocmd({ "BufLeave", "VimLeave" }, {
        group = vim.api.nvim_create_augroup("user.goto.sync_cursor", { clear = true }),
        callback = vim.schedule_wrap(function(ev)
            if not vim.api.nvim_buf_is_valid(ev.buf) then
                return
            end
            local content, _ = fs.read(filepath())
            local name = vim.api.nvim_buf_get_name(ev.buf)
            local fpath = vim.fn.fnamemodify(name, ":p:.")
            local files = vim.iter(vim.split(content or "", "\n"))
                :map(function(line)
                    local file = parse_line(line)
                    -- update the cursor pos in the active project file
                    if file and fpath == file.path and state.cursor_pos_by_buf[ev.buf] then
                        file.cl = state.cursor_pos_by_buf[ev.buf]
                    end

                    return file
                end)
                :totable()
            H.sync(files)
        end),
    })

    vim.api.nvim_create_autocmd({ "DirChanged" }, {
        group = vim.api.nvim_create_augroup("user.goto.dir", { clear = true }),
        callback = function()
            state.should_refresh_cached_goto_list = true
        end,
    })
end

return M
