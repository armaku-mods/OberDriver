--!strict
-- Fares on foot. The game's walk along the nav mesh needs VISE's sbuf argument; without it a straight walk.

local U = require("ober_util")
local call, log, distance, position = U.call, U.log, U.distance, U.position

local M = {}

type Point = { x: number, y: number, z: number }
type Walk = {
    to: Point,
    radius: number,
    t: number,
    limit: number,
    best: number,
    since: number,
    nav: boolean,
    pace: number,
    rise: number?,
    noroute: number,
    anchor: Point?,
    still: number,
    asked: boolean,
    asked_at: number,
}

local walks: { [string]: Walk } = {}
local nav_ok = true
-- Stuck: no step closer and standing still this long. A ped going round the cab is not closer but moving.
local STALL_SECONDS = 5
local STILL_MOVE = 0.5
-- Longer once asked again: people in the way move on.
local STALL_ASKED = 10
local AGAIN_GAIN = 2
local NOROUTE_SECONDS = 1
local THERE_RISE = 3

local function dist3(a: Point, b: Point): number
    local dz = a.z - b.z
    local h = distance(a, b)
    return math.sqrt(h * h + dz * dz)
end

-- Timeout -1: one that runs out puts the ped onto the target. Headings 40000: none, as the game's scripts give it.
local function nav(ped: string, p: Point, radius: number, pace: number): boolean
    local b = buffer.create(0x80)
    buffer.writef32(b, 0x08, p.x)
    buffer.writef32(b, 0x0C, p.y)
    buffer.writef32(b, 0x10, p.z)
    buffer.writef32(b, 0x18, pace)
    buffer.writei32(b, 0x20, -1)
    buffer.writef32(b, 0x24, radius)
    buffer.writef32(b, 0x2C, 40000)
    buffer.writef32(b, 0x58, 40000)
    local ok = call("TASK::TASK_FOLLOW_NAV_MESH_TO_COORD", "h,sbuf->", ped, b) -- vise-validate: ignore
    return ok
end

-- A packed struct over ten cells: coord, walk speed (1 a walk, 2 a run) and timeout in one cell, stop at the end,
-- slide distance, heading.
function M.straight(ped: string, p: Point, ms: number, pace: number?): boolean
    local b = buffer.create(80)
    buffer.writef32(b, 0x00, p.x)
    buffer.writef32(b, 0x04, p.y)
    buffer.writef32(b, 0x08, p.z)
    buffer.writef32(b, 0x10, pace or 1.0)
    buffer.writei32(b, 0x14, ms)
    buffer.writeu8(b, 0x18, 1)
    buffer.writef32(b, 0x1C, 0.5)
    local cells = {}
    for i = 0, 9 do
        table.insert(cells, string.format("0x%08X%08X", buffer.readu32(b, i * 8 + 4), buffer.readu32(b, i * 8)))
    end
    local ok = pcall(vise.native.call, "TASK::TASK_GO_STRAIGHT_TO_COORD", "h,u64,u64,u64,u64,u64,u64,u64,u64,u64,u64->", -- vise-validate: ignore
        ped, table.unpack(cells))
    return ok
end

-- With `rise` progress counts in 3D: a walk down from an upper floor starts right above the point. With `way`, the
-- length of the path planned for it, the walk's time goes by that and not by the straight line.
function M.start(ped: string, to: Point, radius: number, straight: boolean?, rise: number?, pace: number?, way: number?): boolean
    local from = position(ped)
    local d = if from ~= nil then (if rise ~= nil then dist3(from, to) else distance(from, to)) else 20
    local limit = 10 + math.max(d, way or 0) * 2
    local ms = math.floor(limit * 1000)
    local ok = false
    local by_nav = false
    if nav_ok and not straight then
        ok = nav(ped, to, radius, pace or 1)
        by_nav = ok
        if not ok then
            nav_ok = false
            log("nav mesh walk not offered (VISE without sbuf): straight walks")
        end
    end
    if not ok then
        ok = M.straight(ped, to, ms)
    end
    if ok then
        walks[ped] = { to = to, radius = radius, t = 0, limit = limit, best = d, since = 0, nav = by_nav,
            pace = pace or 1, rise = rise,
            noroute = 0, anchor = from, still = 0, asked = false, asked_at = 0 }
    end
    return ok
end

function M.tick(ped: string, dt: number): (string, boolean)
    local w = walks[ped]
    if w == nil then
        return "none", false
    end
    w.t += dt
    local p = position(ped)
    if p == nil then
        return "walking", w.nav
    end
    local d = if w.rise ~= nil then dist3(p, w.to) else distance(p, w.to)
    if distance(p, w.to) <= w.radius + 0.8 and math.abs(p.z - w.to.z) < (w.rise or THERE_RISE) then
        walks[ped] = nil
        return "there", w.nav
    end
    -- the game's scripts give up on a nav mesh walk once it reports "no route" (2)
    if w.nav then
        local okr, result = call("TASK::GET_NAVMESH_ROUTE_RESULT", "h->u32", ped)
        w.noroute = if okr and result == 2 then w.noroute + dt else 0
        if w.noroute >= NOROUTE_SECONDS then
            walks[ped] = nil
            log(string.format("nav mesh walk has no route (%.1f m short after %.0f s)", d, w.t))
            return "stuck", true
        end
    end
    if d < w.best - 0.5 then
        w.best = d
        w.since = 0
        if w.asked and d < w.asked_at - AGAIN_GAIN then
            w.asked = false
        end
    else
        w.since += dt
    end
    if w.anchor == nil or distance(p, w.anchor :: Point) > STILL_MOVE then
        w.anchor = p
        w.still = 0
    else
        w.still += dt
    end
    -- a nav mesh walk that came to a halt (a bump knocks a ped out of its walk) is asked once more from where it stands
    if w.nav and not w.asked and w.since > STALL_SECONDS and w.still > STALL_SECONDS then
        w.asked = true
        if nav(ped, w.to, w.radius, w.pace) then
            log(string.format("nav mesh walk halted %.1f m short after %.0f s: asked again from here", d, w.t))
            w.since, w.still, w.best, w.asked_at = 0, 0, d, d
            w.limit = w.t + 10 + d * 2
            return "walking", true
        end
    end
    local stall = if w.asked then STALL_ASKED else STALL_SECONDS
    if (w.since > stall and w.still > stall) or w.t > w.limit then
        walks[ped] = nil
        log(string.format("%s walk stuck %.1f m short after %.0f s", if w.nav then "nav mesh" else "straight", d, w.t))
        return "stuck", w.nav
    end
    return "walking", w.nav
end

function M.forget(ped: string)
    walks[ped] = nil
end

-- The map data's door is its frame: outside is the nearest walkable spot off the interior.
local DOOR_NEAR = 4
local DOOR_STEPS = { 0, 1.5, 3 }
function M.door_spot(door: Point, outside: Point?): (Point?, string)
    local missed = {}
    for _, step in DOOR_STEPS do
        local aim = door
        if step > 0 then
            if outside == nil then
                break
            end
            local o = outside :: Point
            local d = distance(door, o)
            if d <= step then
                break
            end
            aim = { x = door.x + (o.x - door.x) * step / d, y = door.y + (o.y - door.y) * step / d, z = door.z }
        end
        local out = buffer.create(16)
        local ok, found = call("PATH::GET_SAFE_COORD_FOR_PED", "v3,b,buf,i32->b", aim.x, aim.y, aim.z, true, out, 4 + 8)
        if ok and found then
            local q = { x = buffer.readf32(out, 0), y = buffer.readf32(out, 4), z = buffer.readf32(out, 8) }
            if distance(q, door) <= DOOR_NEAR and math.abs(q.z - door.z) <= THERE_RISE then
                return q, ""
            end
            table.insert(missed, string.format("%.1f m off %+.1f m", distance(q, door), q.z - door.z))
        else
            table.insert(missed, "nothing")
        end
    end
    return nil, table.concat(missed, ", ")
end

return M
