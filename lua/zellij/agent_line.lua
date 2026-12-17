-- One virtual line above code handed to an agent: "<asterisk> claude · L12-18 · working".
-- The icon uses the status split's groups, which zellij.ui pulses while a tab is busy or blocked.
local M = {}
local api = vim.api

local ns = api.nvim_create_namespace("user.zellij.agent_line")
local ICON = "󰛄" -- nf-md-asterisk

--- @alias zellij.AgentStatus "working"|"needs input"|"completed"
local groups = { working = "ZellijWorking", ["needs input"] = "ZellijNeedsInput", completed = "ZellijDone" }

--- @class zellij.AgentLine
--- @field status zellij.AgentStatus
--- @field set_status fun(status: zellij.AgentStatus)
--- @field stop fun() remove the line (idempotent)
--- @field active fun(): boolean

--- Draw the line above `range[1]..range[2]` (1-based, inclusive); the range follows edits.
--- @param bufnr integer 0 for current
--- @param range { [1]: integer, [2]: integer }
--- @return zellij.AgentLine
function M.start(bufnr, range)
    bufnr = bufnr == 0 and api.nvim_get_current_buf() or bufnr
    --- @type zellij.AgentLine
    local line = { status = "working" }
    local id, autocmd

    local function render(first, last)
        local indent = 0
        for _, text in ipairs(api.nvim_buf_get_lines(bufnr, first, last + 1, false)) do
            if text:find("%S") then
                indent = vim.fn.strdisplaywidth(text:match("^%s*"))
                break
            end
        end
        local lines = first == last and ("L%d"):format(first + 1) or ("L%d-%d"):format(first + 1, last + 1)
        local group = groups[line.status]
        id = api.nvim_buf_set_extmark(bufnr, ns, first, 0, {
            id = id,
            end_row = last,
            end_col = 0,
            end_right_gravity = true,
            virt_lines = { {
                { string.rep(" ", indent) },
                { ICON .. " claude", group },
                { " · " .. lines .. " · ", "Comment" },
                { line.status, group },
            } },
            virt_lines_above = true,
        })
        -- Lines above the first buffer line only show when the window scrolls past the top.
        if first == 0 then
            for _, win in ipairs(vim.fn.win_findbuf(bufnr)) do
                api.nvim_win_call(win, function()
                    if vim.fn.line("w0") == 1 then
                        vim.fn.winrestview({ topfill = 1 })
                    end
                end)
            end
        end
    end

    local function redraw()
        local mark = api.nvim_buf_get_extmark_by_id(bufnr, ns, id, { details = true })
        if mark[1] then
            render(mark[1], math.max(mark[1], mark[3].end_row or mark[1]))
        end
    end

    function line.active()
        return id ~= nil and api.nvim_buf_is_valid(bufnr)
    end

    function line.set_status(status)
        if line.active() and status ~= line.status then
            line.status = status
            redraw()
        end
    end

    function line.stop()
        if line.active() then
            api.nvim_del_autocmd(autocmd)
            api.nvim_buf_del_extmark(bufnr, ns, id)
        end
        id = nil
    end

    local count = api.nvim_buf_line_count(bufnr)
    render(math.max(1, math.min(range[1], range[2])) - 1, math.min(count, math.max(range[1], range[2])) - 1)
    autocmd = api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, { buffer = bufnr, callback = redraw })
    return line
end

return M
