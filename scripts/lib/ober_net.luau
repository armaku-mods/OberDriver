--!strict
-- The net under a fare whose way ended short: the door stays shut, no walk leads to it. They never stand in a doorway:
-- aside (a few metres back the way they came), a while on the phone (the door tried again meanwhile), then something
-- to do at the nearest free scenario point of the map, at last off as a pedestrian (user 12-16).
-- Every fall is kept for the one who makes the drop points: a "NET" line in the log with the state of the door, and
-- the same in the storage (`ober_net`, by the door's or stop's position), since the log goes at the next start.
local U = require("ober_util")
local Walk = require("ober_walk")
local Doors = require("ober_doors")
local Scen = require("ober_scen")
local call, log, distance = U.call, U.log, U.distance

local M = {}

type Point = { x: number, y: number, z: number }
export type Net = { key: string, why: string, facts: string, step: string, t: number, st: number, phone: number,
    facing: number, door: string?, door_t: number, tries: number, near: number, on: boolean, anchor: Point?, moved: number }
type Fall = { n: number, why: string, facts: string, ended: string }

local PHONE = 0xA98783F1 -- stand_cellphone
local ASIDE, ASIDE_LIMIT = 3.5, 10
local PHONE_LO, PHONE_HI = 8, 14
local DOOR_EVERY, DOOR_TRIES = 1, 2
-- The player this near for this long: the fare is in their way and goes on.
local CLOSE, CLOSE_SECONDS = 1.8, 1.5
local ACTIVITY_RANGE, ACTIVITY_LIMIT, STILL_SECONDS = 30, 40, 4
local PUT_AWAY = 4
local KEY, KEPT = "ober_net", 200

local falls: { [string]: Fall }? = nil
local function all_falls(): { [string]: Fall }
    if falls == nil then
        local ok, saved = pcall(vise.storage.get, KEY)
        falls = if ok and type(saved) == "table" then saved :: any else {}
    end
    return falls :: { [string]: Fall }
end

local function keep(n: Net, ended: string)
    local list = all_falls()
    local f = list[n.key]
    if f == nil then
        local count = 0
        for _ in list do
            count += 1
        end
        if count >= KEPT then
            return
        end
        f = { n = 0, why = "", facts = "", ended = "" }
        list[n.key] = f
    end
    if ended == "" then
        f.n += 1
    end
    f.why, f.facts, f.ended = n.why, n.facts, ended
    pcall(vise.storage.set, KEY, list)
end

-- How a fall ended, in the log and the storage.
function M.ended(n: Net, how: string)
    log(string.format("NET end: %s after %.0f s (%s)", how, n.t, n.key))
    keep(n, how)
end

-- Where to wait clear of the door: ASIDE metres back along the walk that led to it, not down its stairs.
function M.aside(path: { Point }?, door: Point): Point?
    if path == nil or #path < 2 then
        return nil
    end
    local left = ASIDE
    local best: Point? = nil
    for i = #path, 2, -1 do
        local a, b = path[i], path[i - 1]
        if math.abs(a.z - door.z) > 0.8 then
            break
        end
        local d = distance(a, b)
        if math.abs(b.z - door.z) > 0.8 then
            return if distance(a, door) > 1.5 then a else best
        end
        if d >= left then
            local s = left / d
            return { x = a.x + (b.x - a.x) * s, y = a.y + (b.y - a.y) * s, z = a.z + (b.z - a.z) * s }
        end
        left -= d
        best = b
    end
    return best
end

local function take_phone(ped: string, n: Net)
    n.step, n.st, n.near = "phone", 0, 0
    Scen.here(ped, PHONE, n.facing)
end

-- `at`: the door (or the stop) the point is known by; `aside`: where they step to first, when a door is to be kept free.
function M.begin(ped: string, why: string, at: Point, door: string?, aside: Point?, facing: number, player: Point?): Net
    local n: Net = { key = string.format("%.1f,%.1f", at.x, at.y), why = why, facts = "", step = "", t = 0, st = 0,
        phone = math.random(PHONE_LO, PHONE_HI), facing = facing, door = door, door_t = 0,
        -- tried again only when the lock was in the way: one that just does not move stays so
        tries = if door ~= nil and Doors.locked(door) == true then DOOR_TRIES else 0, near = 0,
        on = false, anchor = nil, moved = 0 }
    n.facts = string.format("%s, player %s off, %02d h", if door ~= nil then Doors.facts(door, at) else "no door object",
        if player ~= nil then string.format("%.0f m", distance(player, at)) else "?", M.hour())
    log(string.format("NET %s at %s: %s", why, n.key, n.facts))
    keep(n, "")
    Scen.ahead(ped, PHONE)
    if aside ~= nil and Walk.start(ped, aside, 0.5) then
        n.step = "aside"
    else
        take_phone(ped, n)
    end
    return n
end

function M.hour(): number
    local ok, h = call("CLOCK::GET_CLOCK_HOURS", "->i32")
    return if ok and type(h) == "number" then h else 0
end

-- Pushed: on at once.
function M.nudge(n: Net)
    n.near = CLOSE_SECONDS
end

local function to_activity(ped: string, n: Net)
    n.step, n.st = "put away", 0
    call("TASK::CLEAR_PED_TASKS", "h,b->", ped, false)
end

-- "stay", "door" (it opens now: go in), or "walk off" (nothing to do here).
function M.tick(ped: string, n: Net, fp: Point, dt: number, player: Point?): string
    n.t += dt
    n.st += dt
    if n.step == "aside" then
        if Walk.tick(ped, dt) ~= "walking" or n.st > ASIDE_LIMIT then
            Walk.forget(ped)
            take_phone(ped, n)
        end
        return "stay"
    end
    local close = player ~= nil and distance(player :: Point, fp) < CLOSE and math.abs((player :: Point).z - fp.z) < 1.5
    if n.near < CLOSE_SECONDS then
        n.near = if close then n.near + dt else 0
    end
    if n.step == "phone" then
        n.door_t += dt
        if n.door ~= nil and n.tries > 0 and n.door_t >= DOOR_EVERY then
            n.door_t = 0
            if Doors.locked(n.door :: string) == false then
                n.tries -= 1
                log(string.format("NET the door opens now (%s, player %s off): goes in", Doors.facts(n.door :: string, fp),
                    if player ~= nil then string.format("%.0f m", distance(player :: Point, fp)) else "?"))
                return "door"
            end
        end
        if n.st >= n.phone or n.near >= CLOSE_SECONDS then
            to_activity(ped, n)
        end
        return "stay"
    end
    if n.step == "put away" then
        if n.st > PUT_AWAY or not (Scen.running(ped)) then
            n.step, n.st, n.anchor, n.moved = "activity", 0, fp, 0
            Scen.nearest(ped, fp, ACTIVITY_RANGE)
        end
        return "stay"
    end
    -- activity: on the way to a point, or at it
    local running, how = Scen.running(ped)
    if running then
        if not n.on then
            n.on = true
            log(string.format("NET does something %.0f m on after %.0f s (%s)", distance(n.anchor :: Point, fp), n.st, how))
        end
        return "stay"
    end
    if distance(n.anchor :: Point, fp) > 0.7 then
        n.anchor, n.moved = fp, n.st
    end
    if n.on or n.st > ACTIVITY_LIMIT or n.st - n.moved > STILL_SECONDS then
        log(string.format("NET %s after %.0f s (task %s)", if n.on then "the activity ended" else "nothing to do here",
            n.st, tostring(Scen.has_task(ped))))
        return "walk off"
    end
    return "stay"
end

return M
