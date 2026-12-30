--!strict
-- Behind the door: the fare goes on in and does what the place is for (a seat, the bar, a shelf), else just goes
-- deeper. Gone once nobody sees them, never on the threshold.

local U = require("ober_util")
local Walk = require("ober_walk")
local Doors = require("ober_doors")
local Scen = require("ober_scen")
local Nav = require("ober_nav")
local call, log, distance = U.call, U.log, U.distance

local M = {}

type Point = { x: number, y: number, z: number }
-- `leaves`: the doorway's door ids; `mid`: its middle; f: the way in; `room`: the interior behind it, 0 none.
-- `does`: what they do where the way in ends (the phone unless given); `aside`: so far to the side of the others who came along.
-- `cands`: the points farther in still to be asked of the path search; `ask`: its request; `why`: what became of the others.
-- `outside`: seen in front of the doorway since (`M.still`).
export type Inside = { mid: Point, fx: number, fy: number, room: number, leaves: { string }, t: number, st: number, step: string,
    hidden: number, on: boolean, out: number, cands: { Point }, ask: number?, ask_t: number, why: { string }, does: number?, aside: number?,
    outside: boolean? }

local SEATS = {
    0x1D47D2B5, 0x1FE6514D, 0x15EA3162, 0xD86B0139, 0xA8D07DD7, 0x81769ACA, 0x3E5C6B0D, 0xA6268CB2, 0xA9947E59,
    0x016476CC, 0x900DBE8E, 0x757E6B1D, 0x1CDC344C, 0x4867E9C3, 0xB8C21A33, 0xFA6446E1, 0xDCB81ADD, 0x6E4D81EE,
    0xE401DEB2, 0x1EDC8D07,
}
local STANDS = {
    0x22244739, 0x95964261, 0xE713B2CA, 0xBCD362C5, 0xD09D982D, 0x7D7D1A98, 0x254CE80A, 0x8EFE1A7D, 0x1B0344F7,
    0x6C65611F, 0xFED8352F, 0x289A69E5, 0xA98783F1, 0x68AA60CB, 0xC6315488,
}
local MIDDLE, REACH, PAST, LEVEL = 5, 8, 1.5, 1.5
local GO_ON = 1.2
local DEEPER = { 9, 7, 5, 3.5 }
-- The path search takes one request a second from all of us: a point it does not take for this long falls.
local ASK_LIMIT = 5
local LIMIT = 40
local HIDDEN, NOT_BESIDE, LEFT = 2, 10, 60
-- Just before and just behind the doorway: whoever comes out or goes in is seen there.
local STEP_FROM, STEP_TO, STEP_WIDE = 0.5, 3, 1.5

local function depth(n: Inside, p: Point): number
    return (p.x - n.mid.x) * n.fx + (p.y - n.mid.y) * n.fy
end

-- Asked a metre up: a path's points and the map's places lie on the floor.
local function room_at(p: Point): number
    local ok, id = call("INTERIOR::GET_INTERIOR_AT_COORDS", "v3->i32", p.x, p.y, p.z + 1)
    return if ok and type(id) == "number" then id else 0
end
M.room_at = room_at

local function shuffled(list: { number }): { number }
    local out = table.clone(list)
    for i = #out, 2, -1 do
        local k = math.random(i)
        out[i], out[k] = out[k], out[i]
    end
    return out
end

-- The points someone of ours is on the way to or at: the game counts one as taken only once they are there.
local given: { [string]: { ped: string, t: number } } = {}
local GIVEN = 60
local function is_given(h: string, ped: string): boolean
    local g = given[h]
    return g ~= nil and g.ped ~= ped and U.clock - g.t < GIVEN and U.exists(g.ped)
end

-- A free point of the room for a guest: its handle, type and place.
local function free_point(ped: string, n: Inside): (string?, number, Point?)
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
                    if depth(n, p) > PAST and math.abs(p.z - n.mid.z) < LEVEL and room_at(p) == n.room and not (oko and taken)
                        and not is_given(h, ped) then
                        return h, kind, p
                    end
                end
            end
        end
    end
    return nil, 0, nil
end

-- Farther in by the path search: _FIND_CLOSEST_NAVMESH_POINT hardly ever finds a point.
local function deeper(n: Inside)
    n.step, n.st, n.ask, n.ask_t, n.cands, n.why = "asks", 0, nil, 0, {}, {}
    for _, s in if n.aside ~= nil then { n.aside :: number, 0 } else { 0 } do
        if #n.cands > 0 then
            break
        end
        for _, d in DEEPER do
            local q = { x = n.mid.x + n.fx * d - n.fy * s, y = n.mid.y + n.fy * d + n.fx * s, z = n.mid.z }
            local room = room_at(q)
            if room == n.room then
                table.insert(n.cands, q)
            else
                table.insert(n.why, string.format("%.1f m: room %d", d, room))
            end
        end
    end
end

local function leads_out(n: Inside, points: { Point }): boolean
    for i = 2, #points do
        if depth(n, points[i]) < 0 then
            return true
        end
    end
    return false
end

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
            elseif leads_out(n, walk.points) then string.format("its path of %.0f m leads out again", walk.length)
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

function M.drop(n: Inside?)
    if n ~= nil then
        Nav.drop(n.ask)
        n.ask = nil
    end
end

-- Whether someone who went in is in there still, for as long as they face the player (asked every tick). Not by where
-- they stand: a room can reach out beside the doorstep.
function M.still(n: Inside, p: Point): boolean
    local d, side = depth(n, p), (p.y - n.mid.y) * n.fx - (p.x - n.mid.x) * n.fy
    if math.abs(side) < STEP_WIDE and math.abs(d) > STEP_FROM and math.abs(d) < STEP_TO then
        n.outside = d < 0
    end
    return not n.outside
end

-- The player stopped them in there and is gone: a place is looked for anew, from where they stand.
function M.again(n: Inside, fp: Point)
    M.drop(n)
    n.step, n.t, n.st, n.hidden, n.on, n.out = "in", 4, 0, 0, false, 0
    log(string.format("inside: left alone %.1f m in, goes on in there", depth(n, fp)))
end

local function all_shut(n: Inside): boolean
    for _, id in n.leaves do
        if math.abs(Doors.ratio(id) or 0) > 0.05 then
            return false
        end
    end
    return true
end

function M.tick(ped: string, n: Inside, fp: Point, dt: number, hid: boolean, away: number): string?
    n.t += dt
    n.st += dt
    n.hidden = if hid then n.hidden + dt else 0
    if n.room == 0 then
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
            local h, kind, p = free_point(ped, n)
            if h == nil then
                deeper(n)
                return nil
            end
            Walk.forget(ped)
            n.step, n.st = "to a place", 0
            given[h] = { ped = ped, t = U.clock }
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
                Scen.here(ped, n.does or Scen.PHONE, if ok and type(h) == "number" then h else 0)
                log(string.format("inside: %s %.1f m in", if n.does ~= nil then string.format("does %08X", n.does) else "on the phone", depth(n, fp)))
            else
                log(string.format("inside: stands %.1f m in", depth(n, fp)))
            end
        end
    end
    return nil
end

return M
