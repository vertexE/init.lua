--- Lane layout for a commit graph: feed commits newest first (children before parents) and
--- get rows of box-drawing cells. State carries over, so history can arrive in pages.
local M = {}

local Graph = {}
Graph.__index = Graph

local UP, DOWN, LEFT, RIGHT = 1, 2, 4, 8
local GLYPHS = {
    [UP] = "│", [DOWN] = "│", [UP + DOWN] = "│",
    [LEFT + RIGHT] = "─",
    [UP + LEFT] = "╯", [UP + RIGHT] = "╰", [DOWN + LEFT] = "╮", [DOWN + RIGHT] = "╭",
    [UP + DOWN + RIGHT] = "├", [UP + DOWN + LEFT] = "┤",
    [UP + LEFT + RIGHT] = "┴", [DOWN + LEFT + RIGHT] = "┬",
    [UP + DOWN + LEFT + RIGHT] = "┼",
}

--- @class GitGraphCommit
--- @field sha string
--- @field parents string[]

--- @class GitGraphRow
--- @field commit? GitGraphCommit nil on rows that only connect lanes
--- @field cells table<integer, { [1]: string, [2]: integer }> glyph and color; lane i is column 2i-1
--- @field lanes integer rightmost lane drawn
--- @field first integer lane of the dot, or leftmost lane a connector touches

--- @param head? string commit that always gets the first lane
function M.new(head)
    local graph = setmetatable({ lanes = {}, size = 0, colors = 0, width = 0 }, Graph)
    if head then
        -- Held but not drawn until something reaches HEAD.
        graph:claim(1, head).hidden = true
    end
    return graph
end

--- Put a line waiting for `sha` in lane `index`.
function Graph:claim(index, sha)
    self.colors = self.colors + 1
    self.lanes[index] = { sha = sha, color = self.colors }
    self.size = math.max(self.size, index)
    return self.lanes[index]
end

--- First free lane right of `after`.
function Graph:free(after)
    local index = after + 1
    while self.lanes[index] do
        index = index + 1
    end
    return index
end

--- Colors of the lanes currently drawn.
function Graph:drawn()
    local drawn = {}
    for i = 1, self.size do
        local lane = self.lanes[i]
        if lane and not lane.hidden then
            drawn[i] = lane.color
        end
    end
    return drawn
end

--- A row joining lane `target` to every lane in `ends`.
--- @param above table<integer, integer> lanes drawn above the row
--- @param below table<integer, integer> lanes drawn below it
local function connector(above, below, size, target, ends)
    local nodes, low, high = { [target] = true }, target, target
    for _, index in ipairs(ends) do
        nodes[index] = true
        low, high = math.min(low, index), math.max(high, index)
    end
    local function color(index)
        return below[index] or above[index]
    end
    --- Horizontal strokes take the color of the branch they lead to.
    local function stroke(column)
        local step = column > 2 * target - 1 and 1 or -1
        local index = step == 1 and math.ceil((column + 1) / 2) or math.floor((column + 1) / 2)
        while not nodes[index] do
            index = index + step
        end
        return color(index)
    end
    local cells, last = {}, 0
    for i = 1, size do
        local column = 2 * i - 1
        local bits = (above[i] and UP or 0) + (below[i] and DOWN or 0)
        if nodes[i] then
            bits = bits + (i > low and LEFT or 0) + (i < high and RIGHT or 0)
        end
        if bits > 0 then
            -- Lanes merely crossed stay a plain bar, so they don't read as joined.
            cells[column] = { GLYPHS[bits], color(i) }
            last = i
        elseif i > low and i < high then
            cells[column] = { "─", stroke(column) }
        end
        if i >= low and i < high then
            cells[column + 1] = { "─", stroke(column + 1) }
        end
    end
    return { cells = cells, lanes = last, first = low }
end

--- Rows for one commit: joins above it, the commit, and forks below a merge.
--- @param commit GitGraphCommit
--- @return GitGraphRow[]
function Graph:feed(commit)
    local rows = {}
    local function push(row)
        self.width = math.max(self.width, row.lanes)
        rows[#rows + 1] = row
    end

    local target, joined = nil, {}
    for i = 1, self.size do
        if self.lanes[i] and self.lanes[i].sha == commit.sha then
            if target then
                joined[#joined + 1] = i
            else
                target = i
            end
        end
    end
    if not target then
        target = self:free(0)
        self:claim(target, commit.sha)
    end
    local lane = self.lanes[target]
    if #joined > 0 then
        local above = self:drawn()
        lane.hidden = nil
        for _, index in ipairs(joined) do
            self.lanes[index] = nil
        end
        push(connector(above, self:drawn(), self.size, target, joined))
    end
    lane.hidden = nil

    local cells, last = {}, target
    for index, color in pairs(self:drawn()) do
        cells[2 * index - 1] = { "│", color }
        last = math.max(last, index)
    end
    cells[2 * target - 1] = { #commit.parents > 1 and "◉" or "●", lane.color }
    push({ commit = commit, cells = cells, lanes = last, first = target })

    if #commit.parents == 0 then
        self.lanes[target] = nil
        return rows
    end
    lane.sha = commit.parents[1]
    if #commit.parents > 1 then
        local above, ends = self:drawn(), {}
        for p = 2, #commit.parents do
            local parent, index = commit.parents[p], nil
            for i = 1, self.size do
                if self.lanes[i] and self.lanes[i].sha == parent then
                    index = i
                    break
                end
            end
            if index then
                self.lanes[index].hidden = nil
            else
                index = self:free(target)
                self:claim(index, parent)
            end
            if index ~= target then
                ends[#ends + 1] = index
            end
        end
        if #ends > 0 then
            push(connector(above, self:drawn(), self.size, target, ends))
        end
    end
    return rows
end

--- Display width of the graph when at most `cap` lanes are shown.
function Graph:columns(cap)
    return self.width > cap and 2 * cap or math.max(0, 2 * self.width - 1)
end

--- One { glyph, color } per column. Lanes past `cap` collapse into a last column, which
--- shows "…" or the commit's dot; returns nil for connectors that sit entirely past it.
--- @param row GitGraphRow
function Graph:draw(row, cap)
    if not row.commit and row.first > cap then
        return
    end
    local columns, result = self:columns(cap), {}
    for column = 1, columns do
        result[column] = row.cells[column] or { " " }
    end
    if self.width > cap then
        if row.commit and row.first > cap then
            result[columns] = row.cells[2 * row.first - 1]
        else
            result[columns] = { row.lanes > cap and "…" or " " }
        end
    end
    return result
end

return M
