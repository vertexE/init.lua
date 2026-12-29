local M = {}

--- Truncate to `width` display cells, ending in "…" when cut. Wide characters are measured.
function M.truncate(text, width)
    text = vim.fn.strtrans(text or "")
    if vim.fn.strdisplaywidth(text) <= width then
        return text
    end
    local result = ""
    for _, char in ipairs(vim.fn.split(text, "\\zs")) do
        if vim.fn.strdisplaywidth(result .. char) > width - 1 then
            break
        end
        result = result .. char
    end
    return result .. "…"
end

--- Fit a directory into `width` cells fish-style: shorten leading folders to their first
--- character, then keep only the last folder, then cut it. Returns "" when nothing fits.
function M.fish(dir, width)
    dir = vim.fn.strtrans(((dir or ""):gsub("/$", "")))
    if width < 1 or dir == "" then
        return ""
    end
    local parts = vim.split(dir, "/", { plain = true })
    for i = 1, #parts do
        local candidate = table.concat(parts, "/")
        if vim.fn.strdisplaywidth(candidate) <= width then
            return candidate
        end
        if i < #parts then
            parts[i] = vim.fn.strcharpart(parts[i], 0, parts[i]:sub(1, 1) == "." and 2 or 1)
        end
    end
    local last = parts[#parts]
    return width >= 3 and M.truncate(last, width) or ""
end

return M
