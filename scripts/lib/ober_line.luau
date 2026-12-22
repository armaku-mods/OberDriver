--!strict
-- The line at the bottom, one owner for all of Ober's words there: each part puts up and takes off only its own.

local U = require("ober_util")
local call, log = U.call, U.log

local M = {}

export type Part = "note" | "seat" | "full" | "offer" | "stop" | "leg" | "clock" | "search"
local ORDER: { Part } = { "note", "seat", "full", "offer", "stop", "leg", "clock", "search" }
local GOES_ON = { offer = true, stop = true, leg = true } :: { [string]: boolean }

type Words = { text: string, left: number? }
local up: { [string]: Words } = {}
local SECONDS = 7

local shown: { part: string, text: string, id: number }? = nil
local held_until = 0
local retry_at, waits = 0, false
local RETRY = 0.5

-- `quiet`: not into the log, a clock's words change every second.
function M.set(part: Part, text: string, seconds: number?, quiet: boolean?)
    local w = up[part]
    if w ~= nil and w.text == text then
        w.left = seconds
        return
    end
    if not quiet then
        log(text)
    end
    up[part] = { text = text, left = seconds }
    if GOES_ON[part] then
        up.note = nil
    end
end

function M.off(part: Part)
    up[part] = nil
end

function M.note(text: string, ended: boolean?)
    M.set("note", text, if ended then SECONDS + 1 else SECONDS)
end

function M.leg(text: string)
    M.set("leg", text, SECONDS)
end

function M.clear()
    table.clear(up)
end

function M.hold(seconds: number)
    held_until = U.clock + seconds
end

function M.shows(part: Part): boolean
    return shown ~= nil and (shown :: any).part == part
end

local function take_off()
    if shown ~= nil then
        call("VISE::_CLEAR_OBJECTIVE", "u32->b", (shown :: any).id)
        shown = nil
    end
end

local function put(text: string): number
    local ok, id = call("VISE::_SHOW_OBJECTIVE", "str,i32->u32", text, 0)
    return if ok and type(id) == "number" then id else 0
end

local function show(part: string, text: string)
    if U.clock < retry_at then
        return
    end
    local id = put(text)
    if id == 0 then
        -- Refused: a line of the game's own, on the screen or only left in its memory.
        local ok, seen = call("UILOG::UILOG_HAS_DISPLAYED_CACHED_OBJECTIVE", "->b")
        if ok and not seen then
            call("UILOG::_CLEAR_CACHED_OBJECTIVE", "->")
            id = put(text)
        end
    end
    if id == 0 then
        shown = nil
        retry_at = U.clock + RETRY
        if not waits then
            waits = true
            log("the line is the game's: ours waits")
        end
        return
    end
    waits = false
    shown = { part = part, text = text, id = id }
end

function M.tick(dt: number)
    local s = shown
    if s ~= nil then
        local w = up[s.part]
        if w ~= nil and w.left ~= nil then
            w.left -= dt
            if w.left <= 0 then
                up[s.part] = nil
            end
        end
    end
    if U.clock >= held_until then
        for _, part in ORDER do
            local w = up[part]
            if w ~= nil then
                if s == nil or s.part ~= part or s.text ~= w.text then
                    show(part, w.text)
                end
                return
            end
        end
    end
    take_off()
end

function M.unload()
    M.clear()
    take_off()
end

return M
