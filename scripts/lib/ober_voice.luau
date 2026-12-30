--!strict
-- Spoken lines of the driver and the fare, from the game's own speech contexts. A line the voice lacks stays silent.

local U = require("ober_util")
local call, log, exists = U.call, U.log, U.exists

local M = {}

M.FARE_GREET = 0x9C023ECA
M.FARE_BYE = 0x9AE2B3FC
M.FARE_HAILS = { 0x9CC6B259, 0x9C023ECA }
M.FARE_CANCELLED = { 0x26EE6CFC, 0xD24FF087 }
M.FARE_FURIOUS = { 0x6EA1C6E4 }
M.FARE_FURIOUS_TOO = { 0x42EE62FA, 0x6EA1C6E4 }
M.DRIVER_GREETS = { 0x891C6839, 0x9123729A }
M.DRIVER_THANKS = 0x697B520F
M.DRIVER_THANKS_MEH = 0x3844C3A7
M.DRIVER_THANKS_BIG = 0x6BAB3DDF
M.DRIVER_THANKS_TOO = 0x5D3AF41E
M.DRIVER_BYE_MAN = 0x1EDC3A76
M.DRIVER_BYE_WOMAN = 0x7EED55F4
M.DRIVER_BYE_ANY = 0x18628258
M.DRIVER_BACK = 0x9AA401BA
M.DRIVER_CANCELLED = 0xD8A99553
-- Requests the game answers by its own speech rules. It keeps what the fare said to the player, but not what a script
-- had the player say: the fare's side is asked for, never left to the rules.
M.FARE_ASKS = 0x0E4F9AFF
M.DRIVER_ANSWERS = 0xE5698E4E
M.FARE_AGREES = 0x9ABD92CE

local PARAMS = 0xA7D938A5

local HELD_MAX = 20

type Line = { ped: string, context: number | { number }, at: number, to: string?, hand: boolean?, out: string?, wait: number,
    since: number }
local queue: { Line } = {}
local told = -1

export type Turn = { who: string, ped: string, context: number | { number }, to: string?, hand: boolean?, gap: number?,
    after: number?, out: string?, or_else: { Turn }? }
type Talk = { name: string, turns: { Turn }, at: number, phase: string, since: number, begun: number?, quiet: number,
    asked: number, plays: number }
local talk: Talk? = nil
local TALK_GAP, QUIET, BLIND, LINE_MAX = 0.6, 0.25, 3.0, 9

-- PLAY_PED_AMBIENT_SPEECH_NATIVE's struct as the game's scripts fill it (field fX at buffer 8 + X); `to`: the one
-- spoken to (f24), whom the game's speech rules pick the line by.
local function speech_struct(context: number, to: string?): buffer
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
    if to ~= nil and exists(to) then
        buffer.writestring(b, 8 + 0x24, to)
    end
    return b
end

-- The game's own gesture switch, turned off as its scripts do.
local function play(ped: string, context: number | { number }, to: string?, hand: boolean?): number?
    if not exists(ped) then
        return nil
    end
    if hand ~= nil then
        local on = hand
        if on then
            local okv, riding = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", ped, false, false, false)
            on = not (okv and riding == true)
        end
        call("PED::SET_PED_CAN_PLAY_GESTURE_ANIMS", "h,b,i32->", ped, on, 2)
    end
    for _, c in (if type(context) == "table" then context else { context }) :: { number } do
        local ok, said = call("AUDIO::PLAY_PED_AMBIENT_SPEECH_NATIVE", "h,sbuf->b", ped, speech_struct(c, to))
        log(string.format("speech %08X: %s", c, if ok and said then "said" else "not said"))
        if ok and said then
            return c
        end
    end
    return nil
end

function M.say(ped: string?, context: number | { number }, delay: number?, to: string?, hand: boolean?, out: string?)
    if ped == nil then
        return
    end
    local d = delay or 0
    if d <= 0 and out == nil then
        play(ped :: string, context, to, hand)
    else
        table.insert(queue, { ped = ped :: string, context = context, at = U.clock + d, to = to, hand = hand, out = out,
            wait = d, since = U.clock })
    end
end

function M.talk(name: string, turns: { Turn })
    if talk ~= nil then
        log(string.format("talk %s: dropped at line %d of %d for the talk %s", talk.name, talk.at, #talk.turns, name))
    end
    talk = { name = name, turns = turns, at = 1, phase = "wait", since = U.clock, quiet = -1, asked = 0, plays = 0 }
end

local function next_turn(t: Talk)
    t.at += 1
    t.phase, t.since, t.begun, t.quiet, t.plays = "wait", U.clock, nil, -1, 0
end

local function talk_tick()
    local t = talk
    if t == nil then
        return
    end
    local turn = t.turns[t.at]
    if turn == nil then
        log(string.format("talk %s: over", t.name))
        talk = nil
        return
    end
    if not exists(turn.ped) then
        log(string.format("talk %s: the %s is gone at line %d of %d", t.name, turn.who, t.at, #t.turns))
        talk = nil
        return
    end
    if t.phase == "wait" then
        local out = turn.out
        if out ~= nil then
            if not exists(out) or U.clock - t.since > HELD_MAX then
                log(string.format("talk %s: dropped, nobody got out of the car within %d s", t.name, HELD_MAX))
                talk = nil
                return
            end
            local ok, riding = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", out, false, false, false)
            if not ok or riding ~= false then
                return
            end
            turn.out = nil
            t.since = U.clock
        end
        if U.clock - t.since < (if t.at == 1 then 0 else turn.gap or TALK_GAP) or U.clock < (turn.after or 0) then
            return
        end
        local said = play(turn.ped, turn.context, turn.to, turn.hand)
        if said == nil then
            local rest = turn.or_else
            log(string.format("talk %s: line %d of %d, the %s: refused%s", t.name, t.at, #t.turns, turn.who,
                if rest ~= nil then ", the other lines instead" else ""))
            if rest ~= nil then
                t.turns, t.at = rest, 0
            end
            next_turn(t)
            t.since = U.clock - TALK_GAP
            return
        end
        t.phase, t.since, t.asked = "listen", U.clock, said
        return
    end
    local oks, speaking = call("AUDIO::IS_ANY_SPEECH_PLAYING", "h->b", turn.ped)
    local heard = oks and speaking == true
    local waited = U.clock - t.since
    if heard then
        t.begun = t.begun or waited
        t.quiet = -1
        if t.plays == 0 then
            local okc, now = call("AUDIO::_GET_PLAYING_SPEECH_CONTEXT", "h->u32", turn.ped)
            t.plays = if okc and type(now) == "number" then bit32.band(now, 0xFFFFFFFF) else 0
        end
    elseif t.begun ~= nil and t.quiet < 0 then
        t.quiet = U.clock
    end
    if (t.begun == nil and waited >= BLIND) or (t.begun ~= nil and not heard and U.clock - t.quiet >= QUIET) or waited >= LINE_MAX then
        -- `plays` is the full joaat of the line the game made of the request
        log(string.format("talk %s: line %d of %d, the %s: asked %08X, plays %08X, %.1f s%s", t.name, t.at, #t.turns, turn.who, t.asked,
            t.plays, waited, if t.begun == nil then " (no reader saw it)" else ""))
        next_turn(t)
    end
end

function M.tick()
    talk_tick()
    local i = 1
    while i <= #queue do
        local line = queue[i]
        local out = line.out
        if out ~= nil then
            if not exists(out) or U.clock - line.since > HELD_MAX then
                log(string.format("speech %s: dropped, nobody got out of the car within %d s",
                    if type(line.context) == "number" then string.format("%08X", line.context) else "list", HELD_MAX))
                table.remove(queue, i)
                continue
            end
            local ok, riding = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", out, false, false, false)
            if ok and riding == false then
                if told ~= U.clock then
                    told = U.clock
                    log(string.format("out of the car after %.1f s: the lines held for it", U.clock - line.since))
                end
                line.out = nil
                line.at = U.clock + line.wait
            end
        end
        if line.out == nil and U.clock >= line.at then
            table.remove(queue, i)
            play(line.ped, line.context, line.to, line.hand)
        else
            i += 1
        end
    end
end

function M.clear()
    table.clear(queue)
    talk = nil
end

function M.drop(ped: string)
    for i = #queue, 1, -1 do
        if queue[i].ped == ped or queue[i].to == ped then
            table.remove(queue, i)
        end
    end
    if talk == nil then
        return
    end
    for _, turn in (talk :: Talk).turns do
        if turn.ped == ped or turn.to == ped then
            log(string.format("talk %s: over at line %d, one of the two is let go", (talk :: Talk).name, (talk :: Talk).at))
            talk = nil
            return
        end
    end
end

function M.busy(): boolean
    return talk ~= nil or #queue > 0
end

return M
