--!strict
-- Behind the door. A fare used to be gone one step past the doorway, in plain view (user 12-16: never on the threshold). Now
-- they go on in and do what the place is for: a free seat first, else the bar, the counter, a shelf; failing that they just
-- go deeper. They are gone once nobody sees them; one who sits or stands at something stays until the player is off.
-- 1.0.2.1, read from the handlers: FIND_SCENARIO_OF_TYPE_HASH v3,u32,f32,b,b->h (a point of that type within the radius, of
-- the map or of a chair), _SCENARIO_POINT_GET_COORDS h,b->v3, _IS_SCENARIO_OCCUPIED h,b->b, TASK_USE_SCENARIO_POINT
-- h,h,i32,i32,b,b,u32,b,f32,b,b-> as the game's scripts give it (0, -1, 1, 0, 0, 0, -1.0, 0, 0). The list natives want an array
-- of the game's scripts.

local U = require("ober_util")
local Walk = require("ober_walk")
local Doors = require("ober_doors")
local Scen = require("ober_scen")
local Nav = require("ober_nav")
local call, log, distance = U.call, U.log, U.distance

local M = {}

type Point = { x: number, y: number, z: number }
-- `leaves`: the doorway's door ids; `mid`: its middle; f: the way in; `room`: the interior behind it, 0 none.
-- `cands`: the points farther in still to be asked of the path search; `ask`: its request; `why`: what became of the others.
export type Inside = { mid: Point, fx: number, fy: number, room: number, leaves: { string }, t: number, st: number, step: string,
    hidden: number, on: boolean, out: number, cands: { Point }, ask: number?, ask_t: number, why: { string } }

-- Tables, bars, benches, sofas.
local SEATS = {
    0x1D47D2B5, 0x1FE6514D, 0x15EA3162, 0xD86B0139, 0xA8D07DD7, 0x81769ACA, 0x3E5C6B0D, 0xA6268CB2, 0xA9947E59,
    0x016476CC, 0x900DBE8E, 0x757E6B1D, 0x1CDC344C, 0x4867E9C3, 0xB8C21A33, 0xFA6446E1, 0xDCB81ADD, 0x6E4D81EE,
    0xE401DEB2, 0x1EDC8D07,
}
-- Bars, counters, shelves, the card terminal, a wall.
local STANDS = {
    0x22244739, 0x95964261, 0xE713B2CA, 0xBCD362C5, 0xD09D982D, 0x7D7D1A98, 0x254CE80A, 0x8EFE1A7D, 0x1B0344F7,
    0x6C65611F, 0xFED8352F, 0x289A69E5, 0xA98783F1, 0x68AA60CB, 0xC6315488,
}
-- Looked for this far in and around there; a point counts this far past the doorway, level with it.
local MIDDLE, REACH, PAST, LEVEL = 5, 8, 1.5, 1.5
local GO_ON = 1.2
local DEEPER = { 9, 7, 5, 3.5 }
-- The path search takes one request a second from all of us: a point it does not take for this long falls.
local ASK_LIMIT = 5
-- On the way to a point or starting there at most this long.
local LIMIT = 40
-- Out of view this long with the player this far: gone (one at a place only once the player has left).
local HIDDEN, NOT_BESIDE, LEFT = 2, 10, 60

local function depth(n: Inside, p: Point): number
    return (p.x - n.mid.x) * n.fx + (p.y - n.mid.y) * n.fy
end

-- Asked a metre up, as ober_doors does: a path's points and the map's places lie on the floor.
local function room_at(p: Point): number
    local ok, id = call("INTERIOR::GET_INTERIOR_AT_COORDS", "v3->i32", p.x, p.y, p.z + 1)
    return if ok and type(id) == "number" then id else 0
end

local function shuffled(list: { number }): { number }
    local out = table.clone(list)
    for i = #out, 2, -1 do
        local k = math.random(i)
        out[i], out[k] = out[k], out[i]
    end
    return out
end

-- A free point of the room for a guest: its handle, type and place.
local function free_point(n: Inside): (string?, number, Point?)
    local c = { x = n.mid.x + n.fx * MIDDLE, y = n.mid.y + n.fy * MIDDLE, z = n.mid.z }
    for _, list in { SEATS, STANDS } do
        for _, kind in shuffled(list) do
            local ok, h = call("TASK::FIND_SCENARIO_OF_TYPE_HASH", "v3,u32,f32,b,b->h", c.x, c.y, c.z, kind, REACH, false, false)
            if ok and type(h) == "string" and vise.native.handle_valid(h) then
                local oke, there = call("TASK::DOES_SCENARIO_POINT_EXIST", "h->b", h)
                local okp, x, y, z = call("TASK::_SCENARIO_POINT_GET_COORDS", "h,b->v3", h, true)
                if oke and there and okp and type(x) == "number" then
                    local p = { x = x, y = y :: number, z = z :: number }
                    local oko, taken = call("TASK::_IS_SCENARIO_OCCUPIED", "h,b->b", h, false)
                    if depth(n, p) > PAST and math.abs(p.z - n.mid.z) < LEVEL and room_at(p) == n.room and not (oko and taken) then
                        return h, kind, p
                    end
                end
            end
        end
    end
    return nil, 0, nil
end

-- Farther in: the points straight in from the doorway that lie in the room, deepest first, are asked of the game's path search
-- from where the fare stands (`asks_tick`). _FIND_CLOSEST_NAVMESH_POINT finds a point 2 of 28 times: no fare ever went on by it.
local function deeper(n: Inside)
    n.step, n.st, n.ask, n.ask_t, n.cands, n.why = "asks", 0, nil, 0, {}, {}
    for _, d in DEEPER do
        local q = { x = n.mid.x + n.fx * d, y = n.mid.y + n.fy * d, z = n.mid.z }
        local room = room_at(q)
        if room == n.room then
            table.insert(n.cands, q)
        else
            table.insert(n.why, string.format("%.1f m: room %d", d, room))
        end
    end
end

-- The walk goes to the end of the first path that ends in the room, past the doorway; with none, the walk in is the last one.
local function asks_tick(ped: string, n: Inside, fp: Point, dt: number)
    local q = n.cands[1]
    if q == nil then
        n.step = "deeper"
        log(string.format("inside: no way farther in (room %d; %s)", n.room, table.concat(n.why, "; ")))
        return
    end
    if n.ask == nil then
        n.ask_t += dt
        n.ask = Nav.ask(fp, q)
        if n.ask == nil and n.ask_t > ASK_LIMIT then
            table.insert(n.why, string.format("%.1f m: the path search took no request", depth(n, q)))
            table.remove(n.cands, 1)
            n.ask_t = 0
        end
        return
    end
    local state, walk = Nav.read(n.ask :: number)
    if state == "pending" then
        return
    end
    n.ask, n.ask_t = nil, 0
    table.remove(n.cands, 1)
    local why = state
    if walk ~= nil then
        local p = walk.points[#walk.points]
        why = if depth(n, p) <= PAST then string.format("its path ends %.1f m in", depth(n, p))
            elseif math.abs(p.z - n.mid.z) >= LEVEL then string.format("its path ends %+.1f m higher", p.z - n.mid.z)
            elseif room_at(p) ~= n.room then string.format("its path ends in room %d", room_at(p))
            elseif not Walk.start(ped, p, 0.5) then "no walk could be given"
            else ""
        if why == "" then
            n.step, n.st = "deeper", 0
            log(string.format("inside: goes on %.0f m in (a path of %.0f m, its end %.1f m from the point asked for)", depth(n, p),
                walk.length, distance(p, q)))
            return
        end
    end
    table.insert(n.why, string.format("%.1f m: %s", depth(n, q), why))
end

function M.begin(mid: Point, fx: number, fy: number, room: number, leaves: { string }): Inside
    return { mid = mid, fx = fx, fy = fy, room = room, leaves = leaves, t = 0, st = 0, step = "in", hidden = 0, on = false, out = 0,
        cands = {}, ask = nil, ask_t = 0, why = {} }
end

-- The fare is taken off our hands before the path search answered.
function M.drop(n: Inside?)
    if n ~= nil then
        Nav.drop(n.ask)
        n.ask = nil
    end
end

local function all_shut(n: Inside): boolean
    for _, id in n.leaves do
        if math.abs(Doors.ratio(id) or 0) > 0.05 then
            return false
        end
    end
    return true
end

-- Why the fare can go now, or nil. `hid`: not on the screen or behind something; `away`: how far the player is.
function M.tick(ped: string, n: Inside, fp: Point, dt: number, hid: boolean, away: number): string?
    n.t += dt
    n.st += dt
    n.hidden = if hid then n.hidden + dt else 0
    if n.room == 0 then
        -- nothing behind this door: it shuts behind them
        if n.step == "in" and (depth(n, fp) > GO_ON or n.t > 2) then
            n.step = "shuts"
            for _, id in n.leaves do
                Doors.open(id, 0)
            end
        end
        if n.step == "shuts" and all_shut(n) then
            return "the door shut behind them"
        end
        return if n.hidden >= HIDDEN then "out of view" else nil
    end
    if n.hidden >= HIDDEN and away >= (if n.on then LEFT else NOT_BESIDE) and n.step ~= "in" then
        M.drop(n)
        return if n.on then "the player is gone" else "out of view"
    end
    if n.step == "in" then
        if depth(n, fp) > GO_ON or n.t > 3 then
            local h, kind, p = free_point(n)
            if h == nil then
                deeper(n)
                return nil
            end
            Walk.forget(ped)
            n.step, n.st = "to a place", 0
            call("TASK::TASK_USE_SCENARIO_POINT", "h,h,i32,i32,b,b,u32,b,f32,b,b->", ped, h, 0, -1, true, false, 0, false, -1.0, false,
                false)
            call("PED::SET_PED_KEEP_TASK", "h,b->", ped, true)
            log(string.format("inside: to a free place %08X, %.0f m in, %.0f m away", kind, depth(n, p :: Point), distance(p :: Point, fp)))
        end
    elseif n.step == "to a place" then
        local yes, how = Scen.running(ped)
        if yes and not n.on then
            n.on = true
            log(string.format("inside: at the place after %.0f s (%s)", n.st, how))
        end
        n.out = if depth(n, fp) < -0.5 then n.out + dt else 0
        if (not yes and (n.on or n.st > LIMIT)) or n.out > 1 then
            log(string.format("inside: %s after %.0f s", if n.out > 1 then "on the way out again" elseif n.on then "done there" else "not there",
                n.st))
            n.on = false
            call("TASK::CLEAR_PED_TASKS", "h,b->", ped, false)
            deeper(n)
        end
    elseif n.step == "asks" then
        asks_tick(ped, n, fp, dt)
    elseif n.step == "deeper" then
        if Walk.tick(ped, dt) ~= "walking" then
            n.step = "stays"
            -- never in the doorway
            if depth(n, fp) > PAST then
                local ok, h = call("ENTITY::GET_ENTITY_HEADING", "h->f32", ped)
                Scen.here(ped, Scen.PHONE, if ok and type(h) == "number" then h else 0)
                log(string.format("inside: on the phone %.1f m in", depth(n, fp)))
            else
                log(string.format("inside: stands %.1f m in", depth(n, fp)))
            end
        end
    end
    return nil
end

return M
