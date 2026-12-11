--!strict
-- Spoken lines of the driver and the fare, from the game's own speech contexts (each a set of variations the game
-- chooses from). A line the voice lacks is refused by the game and stays silent (one protagonist has no "let's go").

local U = require("ober_util")
local call, log, exists = U.call, U.log, U.exists

local M = {}

M.FARE_GREET = 0xDA68DAB1 -- the person's own greeting, partly with a raised hand
M.FARE_THANKS = 0x697B520F -- "appreciate it"
M.FARE_THANKS_MEH = 0x3844C3A7 -- "so, thanks I guess"
M.FARE_CANCELLED = { 0x26EE6CFC, 0xE49E566B, 0xD24FF087 } -- angry muttering; else a curse (not every voice has it)
M.DRIVER_GREET = 0x01C388B2 -- "hey", "what's up", "you good"
M.DRIVER_THANKS = 0x697B520F -- "thanks", "appreciate it"
M.DRIVER_THANKS_MEH = 0x3844C3A7 -- "eh thanks", "thanks I guess"
M.DRIVER_THANKS_BIG = 0x6BAB3DDF -- "thank you", "appreciate it"
M.DRIVER_BACK = 0xD9530DD7 -- "I'm coming", "let's go" (one protagonist only)
M.DRIVER_CANCELLED = 0xD8A99553 -- "oh man", "that sucks"

local PARAMS = 0xA7D938A5 -- the struct's default (SPEECH_PARAMS_BEAT)

type Line = { ped: string, context: number | { number }, at: number }
local queue: { Line } = {}

-- PLAY_PED_AMBIENT_SPEECH_NATIVE's struct as the game's scripts fill it (field fX at buffer 8 + X).
local function speech_struct(context: number): buffer
    local b = buffer.create(0x80)
    buffer.writeu32(b, 8 + 0x08, context)
    buffer.writeu32(b, 8 + 0x10, 0xFFFFFFFF)
    buffer.writeu32(b, 8 + 0x14, PARAMS)
    buffer.writeu32(b, 8 + 0x1C, 4)
    buffer.writeu32(b, 8 + 0x20, 2)
    buffer.writeu32(b, 8 + 0x34, 2)
    buffer.writeu32(b, 8 + 0x38, 2)
    buffer.writeu8(b, 8 + 0x3C, 1)
    buffer.writeu8(b, 8 + 0x3D, 1)
    buffer.writeu8(b, 8 + 0x3E, 1)
    return b
end

local function play(ped: string, context: number | { number })
    if not exists(ped) then
        return
    end
    for _, c in (if type(context) == "table" then context else { context }) :: { number } do
        local ok, said = call("AUDIO::PLAY_PED_AMBIENT_SPEECH_NATIVE", "h,sbuf->b", ped, speech_struct(c))
        log(string.format("speech %08X: %s", c, if ok and said then "said" else "not said"))
        if ok and said then
            return
        end
    end
end

-- Says `context` on `ped` after `delay` seconds (0: now); of a list, the first one the voice has.
function M.say(ped: string?, context: number | { number }, delay: number?)
    if ped == nil then
        return
    end
    local d = delay or 0
    if d <= 0 then
        play(ped :: string, context)
    else
        table.insert(queue, { ped = ped :: string, context = context, at = U.clock + d })
    end
end

function M.tick()
    local i = 1
    while i <= #queue do
        local line = queue[i]
        if U.clock >= line.at then
            table.remove(queue, i)
            play(line.ped, line.context)
        else
            i += 1
        end
    end
end

function M.clear()
    table.clear(queue)
end

return M
