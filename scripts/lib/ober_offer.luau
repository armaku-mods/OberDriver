--!strict
-- The choice of a ride: its words on the line, its two marks on the map, Accept and Decline at the bottom right. All of it
-- is there or none: the buttons wait for the words (the title of a shift's start, a line of the game's own), and while
-- the driver does not sit at the wheel, has the phone in hand or stands at a petrol pump (the game's "refuel" has the
-- button) it is taken down, then starts over. The pause menu and the map only stop the ring.

local U = require("ober_util")
local Line = require("ober_line")
local Marks = require("ober_marks")
local Prompt = require("ober_prompt")
local Pump = require("ober_pump")
local log = U.log

local M = {}

-- The ring's run: doing nothing accepts, so it only has to be long enough to read the words and look at the map.
-- Back from the pause menu it runs at least RESUME_MIN.
local SECONDS, RESUME_MIN = 4, 2

type Point = { x: number, y: number, z: number }
type Choice = { words: string, pickup: Point, dest: Point, up: boolean, t: number, held: boolean, waits: string? }
local now: Choice? = nil

function M.start(words: string, pickup: Point, dest: Point)
    now = { words = words, pickup = pickup, dest = dest, up = false, t = 0, held = false }
end

local function take_down(c: Choice)
    Prompt.clear()
    Marks.clear()
    Marks.second(nil)
    c.up, c.held = false, false
end

-- Without an answer.
function M.stop()
    if now ~= nil then
        take_down(now :: Choice)
        Line.off("offer")
        now = nil
    end
end

local function phone_out(): boolean
    local gameui = (vise :: any).gameui
    if gameui == nil or gameui.phone == nil or gameui.phone.is_open == nil then
        return false
    end
    local ok, open = pcall(gameui.phone.is_open)
    return ok and open == true
end

local function put_up(c: Choice)
    c.up, c.t = true, 0
    Marks.spot(Marks.STYLE_PLACE, c.pickup, Marks.NAME_PICKUP)
    Marks.second(c.dest, Marks.NAME_DEST)
    Prompt.offer(SECONDS)
end

-- Once a tick while a ride is offered: "accept" or "decline", once.
function M.tick(dt: number, sits: boolean, cab: string): string?
    local c = now
    if c == nil then
        return nil
    end
    local why = if not sits then "the driver gets out" elseif phone_out() then "the phone"
        elseif Pump.at(cab) then "a petrol pump" else nil
    if why ~= nil then
        Line.off("offer")
        if c.up then
            take_down(c)
            log(string.format("offer taken down %.1f s into it: %s", c.t, why))
        elseif why ~= c.waits then
            log("the offer waits: " .. why)
        end
        c.waits = why
        return nil
    end
    c.waits = nil
    Line.set("offer", c.words)
    if not c.up then
        if Line.shows("offer") then
            put_up(c)
        end
        return nil
    end
    if U.paused() then
        if not c.held then
            c.held = true
            Prompt.clear()
            log(string.format("offer held: game paused %.1f s into it", c.t))
        end
        return nil
    end
    if U.stood > 0 and not c.held then
        -- the map was open without a tick of ours: the ring ran on there, its word does not count
        c.held = true
        log(string.format("offer held: the game stood still for %.1f s, %.1f s into it", U.stood, c.t))
    end
    if c.held then
        c.held = false
        local left = math.max(SECONDS - c.t, RESUME_MIN)
        c.t = SECONDS - left
        Prompt.offer(left)
        log(string.format("offer goes on: %.1f s left", left))
        return nil
    end
    c.t += dt
    local answer = Prompt.answer()
    if answer == nil then
        -- the ring reports its own end; this is the safety net
        if c.t < SECONDS + 1 then
            return nil
        end
        answer = "accept"
        log("no word from the ring")
    end
    log(string.format("offer %s after %.1f s", if answer == "decline" then "declined" else "accepted", c.t))
    Line.off("offer")
    now = nil
    if answer == "decline" then
        take_down(c)
    else
        -- the marks stay: the ride's own follow
        Prompt.clear()
    end
    return answer
end

return M
