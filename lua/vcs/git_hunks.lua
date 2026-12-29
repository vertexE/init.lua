--- Hunks for the Git status tray: parse one file's unified diff, build a single-hunk
--- patch for `git apply --cached`, name hunks by their enclosing function, and find the
--- words that changed between a removed and an added line.
local M = {}

--- @class git.TrayHunk
--- @field file git.TrayDiffFile section the hunk came from
--- @field header? string the `@@` line
--- @field old_start integer
--- @field new_start integer
--- @field lines string[] body lines, each starting with " ", "-", "+" or "\"
--- @field added integer
--- @field deleted integer
--- @field staged? boolean
--- @field name? string
--- @field line? integer new-side line of the first change, for naming and jumping

--- @class git.TrayDiffFile
--- @field header string[] lines from `diff --git` through `+++`
--- @field simple boolean only index/---/+++ headers: safe to apply one hunk at a time
--- @field hunks git.TrayHunk[]

--- Header lines that carry no change of their own (after `diff --git`).
local SIMPLE = { "index ", "--- ", "+++ " }

local function simple_header(line)
    for _, prefix in ipairs(SIMPLE) do
        if vim.startswith(line, prefix) then
            return true
        end
    end
    return false
end

--- @param text string output of `git diff` for one or more paths
--- @return git.TrayDiffFile[]
function M.parse(text)
    local files, file, hunk, new_line = {}, nil, nil, 0
    for line in vim.gsplit(text, "\n", { plain = true }) do
        if vim.startswith(line, "diff --git ") or vim.startswith(line, "diff --cc ") then
            file = { header = { line }, simple = vim.startswith(line, "diff --git "), hunks = {} }
            files[#files + 1] = file
            hunk = nil
        elseif file and not hunk and not vim.startswith(line, "@@") then
            if line ~= "" then
                file.header[#file.header + 1] = line
                file.simple = file.simple and simple_header(line)
            end
        elseif file and vim.startswith(line, "@@ ") then
            local old_start, new_start = line:match("^@@ %-(%d+)[,%d]* %+(%d+)[,%d]* @@")
            if not old_start then
                file.simple = false -- combined diff
                hunk = nil
            else
                hunk = {
                    file = file, header = line, old_start = tonumber(old_start), new_start = tonumber(new_start),
                    lines = {}, added = 0, deleted = 0,
                }
                new_line = hunk.new_start
                file.hunks[#file.hunks + 1] = hunk
            end
        elseif hunk then
            local mark = line:sub(1, 1)
            if (mark == "+" or mark == "-") and not hunk.line then
                hunk.line = math.max(1, new_line)
            end
            if mark == "+" then
                hunk.added = hunk.added + 1
            elseif mark == "-" then
                hunk.deleted = hunk.deleted + 1
            elseif mark == " " then
                new_line = new_line + 1
            elseif mark ~= "\\" then
                hunk = nil -- trailing blank line from the split
            end
            if hunk then
                hunk.lines[#hunk.lines + 1] = line
            end
        end
    end
    for _, parsed in ipairs(files) do
        parsed.simple = parsed.simple and #parsed.hunks > 0
        for _, h in ipairs(parsed.hunks) do
            h.line = h.line or math.max(1, h.new_start)
        end
    end
    return files
end

--- A whole new file as one hunk; it can't be applied, so staging it stages the file.
--- @param lines string[]
--- @return git.TrayHunk
function M.untracked(lines)
    local body = {}
    for i, line in ipairs(lines) do
        body[i] = "+" .. line
    end
    return { file = { simple = false }, old_start = 0, new_start = 1, lines = body, added = #body, deleted = 0, line = 1 }
end

--- @param hunk git.TrayHunk
--- @return string
function M.patch(hunk)
    local lines = vim.list_extend(vim.list_slice(hunk.file.header), { hunk.header })
    vim.list_extend(lines, hunk.lines)
    return table.concat(lines, "\n") .. "\n"
end

--- @param path string
--- @return string?
function M.lang(path)
    local filetype = vim.filetype.match({ filename = path })
    local lang = filetype and vim.treesitter.language.get_lang(filetype)
    if lang and pcall(vim.treesitter.language.add, lang) then
        return lang
    end
end

local NAMED = { "function", "method", "class", "struct", "impl", "interface", "trait", "enum", "module", "macro" }

local function is_scope(type)
    if type:find("call") or type:find("argument") or type:find("parameter") or type:find("type_") then
        return false
    end
    for _, kind in ipairs(NAMED) do
        if type:find(kind) then
            return true
        end
    end
end

local function first_line(text)
    return require("ui.text").truncate(vim.trim((text:match("^[^\n]*"))), 48)
end

--- Parse `text` once and return a lookup for the declaration enclosing a line
--- (1-indexed), e.g. "M.expire()". Returns a function that always gives nil when the
--- text can't be parsed.
--- @param text string?
--- @param lang string?
--- @return fun(line: integer): string?
function M.namer(text, lang)
    local none = function() end
    if not lang or not text or text == "" then
        return none
    end
    local ok, parser = pcall(vim.treesitter.get_string_parser, text, lang)
    local tree = ok and parser:parse()[1]
    if not tree then
        return none
    end
    local root = tree:root()
    local source = vim.split(text, "\n", { plain = true })
    return function(line)
        return M.enclosing(root, text, source, line)
    end
end

--- @param root TSNode
--- @param text string
--- @param source string[] text split into lines
--- @param line integer
--- @return string?
function M.enclosing(root, text, source, line)
    local row = line - 1
    local col = ((source[line] or ""):find("%S") or 1) - 1
    local node = root:named_descendant_for_range(row, col, row, col)
    while node do
        local type = node:type()
        if is_scope(type) then
            local name = node:field("name")[1]
            if not name then
                -- `M.x = function()` / `const x = () =>`: the name lives on the assignment.
                local parent = node:parent()
                for _ = 1, 3 do
                    if not parent then
                        break
                    end
                    local kind = parent:type()
                    if kind:find("assignment") or kind:find("declarat") or kind:find("pair") or kind:find("field") then
                        name = parent:field("name")[1] or parent:field("left")[1] or parent:field("key")[1]
                            or parent:named_child(0)
                        break
                    end
                    parent = parent:parent()
                end
            end
            if name and name ~= node then
                local label = first_line(vim.treesitter.get_node_text(name, text))
                if label ~= "" then
                    local callable = type:find("function") or type:find("method") or type:find("macro")
                    return callable and label .. "()" or label
                end
            end
        end
        node = node:parent()
    end
end

local function tokens(line)
    local result, at = {}, 1
    while at <= #line do
        local s, e = line:find("^[%w_]+", at)
        if not s then
            s, e = line:find("^%s+", at)
        end
        if not s then
            s, e = line:find("^[%z\1-\127\194-\244][\128-\191]*", at)
        end
        result[#result + 1] = { at - 1, e }
        at = e + 1
    end
    return result
end

--- Byte ranges ({ start_col, end_col }, 0-indexed, end exclusive) that differ between a
--- removed and an added line; nothing when the lines share too little to be worth it.
--- @return integer[][] removed, integer[][] added
function M.words(old, new)
    local a, b = tokens(old), tokens(new)
    if #a == 0 or #b == 0 then
        return {}, {}
    end
    local function joined(line, list)
        local parts = {}
        for i, token in ipairs(list) do
            parts[i] = line:sub(token[1] + 1, token[2])
        end
        return table.concat(parts, "\n") .. "\n"
    end
    local ok, diff = pcall(vim.text and vim.text.diff or vim.diff, joined(old, a), joined(new, b), { result_type = "indices" })
    if not ok then
        return {}, {}
    end
    local removed, added, changed = {}, {}, 0
    local function collect(list, out, start, count)
        if count > 0 and list[start] and list[start + count - 1] then
            out[#out + 1] = { list[start][1], list[start + count - 1][2] }
            for i = start, start + count - 1 do
                changed = changed + (list[i][2] - list[i][1])
            end
        end
    end
    for _, range in ipairs(diff) do
        collect(a, removed, range[1], range[2])
        collect(b, added, range[3], range[4])
    end
    if changed > 0.6 * (#old + #new) then
        return {}, {}
    end
    return removed, added
end

return M
