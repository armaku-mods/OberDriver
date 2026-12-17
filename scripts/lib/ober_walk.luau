--!strict
-- Fares on foot: to the door after the ride, out of a house's door to the kerb at a pickup. The game's own walk
-- along the nav mesh (round fences and walls) needs VISE's sbuf argument; without it a straight walk.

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
-- No step closer and standing still for this long: stuck (a locked gate, a wall the straight walk ran into). A ped
-- going round the cab is not closer but moving (a fare brushed the cab and its door walk was given up, 12-14).
local STALL_SECONDS = 5
local STILL_MOVE = 0.5
-- After a walk was asked again: longer, as peds in the way move on (a fare held up by people at a mall's doors was
-- given up after 5 s, 12-14); one more ask once it got AGAIN_GAIN closer.
local STALL_ASKED = 10
local AGAIN_GAIN = 2
local NOROUTE_SECONDS = 1
local THERE_RISE = 3

-- TASK_FOLLOW_NAV_MESH_TO_COORD takes a script struct (fields 16-byte aligned after an 8-byte header; impl
-- 0x56DCF50 reads the target with vmovaps). Fields and defaults as the game's scripts fill them: +0x08 target,
-- +0x18 move blend ratio, +0x20 timeout ms (0 aborts), +0x24 stop radius, +0x28 flags, +0x2C and +0x58 headings
-- (40000 = none), +0x34 and +0x5C entity handles, +0x48 look-at point, +0x70 a pointer.
local function dist3(a: Point, b: Point): number
    local dz = a.z - b.z
    local h = distance(a, b)
    return math.sqrt(h * h + dz * dz)
end

-- Timeout -1 as the game's scripts give it: a timeout that runs out puts the ped onto the target (into the wall).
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

-- TASK_GO_STRAIGHT_TO_COORD takes a packed struct over ten cells (VISE docs, re-deep 5.3): coord, walk speed and
-- timeout in one cell, stop at the end, slide distance, heading.
function M.straight(ped: string, p: Point, ms: number): boolean
    local b = buffer.create(80)
    buffer.writef32(b, 0x00, p.x)
    buffer.writef32(b, 0x04, p.y)
    buffer.writef32(b, 0x08, p.z)
    buffer.writef32(b, 0x10, 1.0)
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

-- Sends a ped to a point at walking pace (`straight`: no nav mesh); `M.tick` says when they are there. False when no
-- walk could be given. With `rise` the ped is there only within that height of the point, and progress counts in
-- 3D (a walk down from an upper floor starts right above the point). `pace`: 1 a walk (default), 2 a run.
function M.start(ped: string, to: Point, radius: number, straight: boolean?, rise: number?, pace: number?): boolean
    local from = position(ped)
    local d = if from ~= nil then (if rise ~= nil then dist3(from, to) else distance(from, to)) else 20
    local limit = 10 + d * 2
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

-- "walking", "there" or "stuck" (no closer for a while, or out of time); "none" without a walk. With "stuck", whether
-- it was a nav mesh walk.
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

-- Where a ped stands outside a door: the nearest walkable spot off the interior (the door of the map data is its
-- frame), close to the door and at its height, searched at the door and a few steps out toward `outside` (where the
-- fare is); nil when there is none, and then what the searches found.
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
