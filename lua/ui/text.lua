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

return M
