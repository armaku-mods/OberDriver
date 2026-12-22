--!strict
-- A rush ride's clock on the line: the time left, counted down by the second, then "Too late".

local U = require("ober_util")
local Line = require("ober_line")
local Text = require("ober_text")
local log = U.log

local M = {}

local shown: number? = nil
local late = false

function M.tick(left: number)
    if left <= 0 then
        if not late then
            late, shown = true, nil
            Line.off("clock")
            Line.note(Text.get(Text.TOO_LATE))
            log("the rush ride's time is up")
        end
        return
    end
    local s = math.ceil(left)
    if s ~= shown then
        shown = s
        Line.set("clock", Text.time_left(left), nil, true)
    end
end

function M.stop()
    Line.off("clock")
    shown, late = nil, false
end

return M
