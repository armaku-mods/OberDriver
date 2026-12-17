--!strict
-- Loose objects in a fare's planned walk (bins, bikes, chairs, crates): the nav mesh holds none of them, so the
-- game's path runs straight through them and the fare gets caught (one walked into bins in a driveway for 21 s,
-- 12-14). Each one the path runs through is entered as a nav mesh blocking object, as the game's own scripts do, and
-- the walk is asked again: it goes round them, or there is no way past.
-- Only what the path crosses: fences, walls and planters beside it are in the nav mesh already, and blocking whatever
-- stood near the path shut side passages (12-15: every way to the back of a house closed, the fare stood by the cab).
-- 1.0.2.1: ADD_NAVMESH_BLOCKING_OBJECT v3,v3,f32,u64,i32->i32 (centre, size, heading, an unread slot, flags; a
-- handle), REMOVE_NAVMESH_BLOCKING_OBJECT takes a pointer to the handle (the game's scripts pass the variable's
-- address after DOES_..._EXIST on its value).

local U = require("ober_util")
local Doors = require("ober_doors")

local call, log, position = U.call, U.log, U.position

local M = {}

type Point = { x: number, y: number, z: number }
-- A block square to the axes (centre, size).
type Piece = { x: number, y: number, z: number, w: number, l: number, h: number }
export type Box = { pieces: { Piece }, what: string }
type Held = { handles: { number }, t: number, hold: number }

-- The path's line this wide to each side is where a walker's body goes.
local CORRIDOR = 0.3
-- Objects asked for in circles of SAMPLE_R every SAMPLE_GAP along the path (wide enough for an object of side BIG
-- whose footprint reaches the path between two circles). Lower than LOW: stepped over; a side over BIG: a building
-- part the nav mesh already has.
local SAMPLE_GAP, SAMPLE_R = 3, 4.5
local LOW, BIG = 0.35, 4
-- Nothing this near the walk's goal is blocked: a lot's spot is often the object itself (a fare's walk to a rocking
-- chair's spot was shut by the chair, 12-15), and a door's frame stands at the doorway.
local GOAL_KEEP = 1.5
-- An object counts when it stands no higher than this over the path's ground (a walker's height).
local ABOVE = 2
local MARGIN = 0.15
-- A long object is blocked as up to this many pieces along its length, each square to the axes (a heading's unit
-- for the native is not known); one box for a long bench turned 45 deg covered twice its ground.
local MOST_PIECES = 4
local MOST_OBJECTS, MOST_BLOCKS = 200, 24
-- Blocks every kind of path (as BLOCKING_OBJECT_ALLPATHS of GTA V's scripts).
local FLAGS = 7
-- A fare's blocks go with its walk, at the latest after this long.
local HOLD_SECONDS = 180
-- The walks at a pickup are planned before the fare is made, as the cab comes near: their blocks are held until the
-- fare sits in the cab (owners "pickup ..."), at the latest after this long.
M.PICKUP_HOLD = 600
local NAMED = 4

local held: { [string]: Held } = {}

local function point_segment(x: number, y: number, ax: number, ay: number, bx: number, by: number): number
    local vx, vy = bx - ax, by - ay
    local l2 = vx * vx + vy * vy
    local t = if l2 > 0 then math.clamp(((x - ax) * vx + (y - ay) * vy) / l2, 0, 1) else 0
    return math.sqrt((x - ax - vx * t) ^ 2 + (y - ay - vy * t) ^ 2)
end

local function cross(ax: number, ay: number, bx: number, by: number, cx: number, cy: number): number
    return (bx - ax) * (cy - ay) - (by - ay) * (cx - ax)
end

local function segments(a: Point, b: Point, c: Point, d: Point): number
    local d1, d2 = cross(c.x, c.y, d.x, d.y, a.x, a.y), cross(c.x, c.y, d.x, d.y, b.x, b.y)
    local d3, d4 = cross(a.x, a.y, b.x, b.y, c.x, c.y), cross(a.x, a.y, b.x, b.y, d.x, d.y)
    if ((d1 > 0) ~= (d2 > 0)) and ((d3 > 0) ~= (d4 > 0)) then
        return 0
    end
    return math.min(point_segment(a.x, a.y, c.x, c.y, d.x, d.y), point_segment(b.x, b.y, c.x, c.y, d.x, d.y),
        point_segment(c.x, c.y, a.x, a.y, b.x, b.y), point_segment(d.x, d.y, a.x, a.y, b.x, b.y))
end

local function inside(p: Point, q: { Point }): boolean
    local sign = 0
    for i = 1, 4 do
        local a, b = q[i], q[i % 4 + 1]
        local c = cross(a.x, a.y, b.x, b.y, p.x, p.y)
        local s = if c > 0 then 1 elseif c < 0 then -1 else 0
        if s ~= 0 then
            if sign ~= 0 and s ~= sign then
                return false
            end
            sign = s
        end
    end
    return true
end

-- How near the path's segment a..b comes to the footprint q (0 when it runs through it).
local function to_footprint(a: Point, b: Point, q: { Point }): number
    if inside(a, q) or inside(b, q) then
        return 0
    end
    local most = math.huge
    for i = 1, 4 do
        most = math.min(most, segments(a, b, q[i], q[i % 4 + 1]))
    end
    return most
end

local function flag(name: string, ent: string): string
    local ok, v = call(name, "h->b", ent)
    return if not ok then "?" elseif v == true then "y" else "n"
end

-- The object as blocks when the path runs through its footprint, else nil (not a free-standing object, too low or
-- too big, beside the path, above or below it).
local function box_of(ent: string, points: { Point }): Box?
    local oko, obj = call("ENTITY::IS_ENTITY_AN_OBJECT", "h->b", ent)
    if not (oko and obj) then
        return nil
    end
    local okd, door = call("OBJECT::_IS_PROP_A_DOOR", "h->b", ent)
    if okd and door then
        return nil
    end
    local oka, attached = call("ENTITY::IS_ENTITY_ATTACHED", "h->b", ent)
    if oka and attached then
        return nil
    end
    local p = position(ent)
    local okm, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", ent)
    if p == nil or not okm then
        return nil
    end
    local s = Doors.dimensions(tostring(model))
    if s == nil then
        return nil
    end
    local w, l, h = s[4] - s[1], s[5] - s[2], s[6] - s[3]
    if h < LOW or w <= 0 or l <= 0 or math.max(w, l) > BIG then
        return nil
    end
    -- cheap first: the object's origin near enough the path for its footprint to reach the corridor
    local q0 = p :: Point
    local reach = math.sqrt(math.max(-s[1], s[4]) ^ 2 + math.max(-s[2], s[5]) ^ 2) + CORRIDOR
    local near = false
    for i = 1, #points - 1 do
        local a, b = points[i], points[i + 1]
        if point_segment(q0.x, q0.y, a.x, a.y, b.x, b.y) <= reach then
            near = true
            break
        end
    end
    if not near then
        return nil
    end
    local c1, c2 = Doors.offset(ent, s[1], s[2], s[3]), Doors.offset(ent, s[4], s[2], s[3])
    local c3, c4 = Doors.offset(ent, s[4], s[5], s[3]), Doors.offset(ent, s[1], s[5], s[3])
    if c1 == nil or c2 == nil or c3 == nil or c4 == nil then
        return nil
    end
    local q = { c1 :: Point, c2 :: Point, c3 :: Point, c4 :: Point }
    local zlo = math.min(c1.z, c2.z, c3.z, c4.z)
    local crossed = false
    for i = 1, #points - 1 do
        local a, b = points[i], points[i + 1]
        local level = zlo <= math.max(a.z, b.z) + ABOVE and zlo + h >= math.min(a.z, b.z) + LOW
        if level and to_footprint(a, b, q) <= CORRIDOR then
            crossed = true
            break
        end
    end
    if not crossed then
        return nil
    end
    local goal = points[#points]
    for i = 1, 4 do
        local a, b = q[i], q[i % 4 + 1]
        if point_segment(goal.x, goal.y, a.x, a.y, b.x, b.y) <= GOAL_KEEP or inside(goal, q) then
            return nil
        end
    end
    -- pieces along the long side, each square to the axes
    local ux, uy = c2.x - c1.x, c2.y - c1.y
    local vx, vy = c4.x - c1.x, c4.y - c1.y
    local lu, lv = math.sqrt(ux * ux + uy * uy), math.sqrt(vx * vx + vy * vy)
    if lu < lv then
        ux, uy, vx, vy, lu, lv = vx, vy, ux, uy, lv, lu
    end
    local n = math.clamp(math.ceil(lu / math.max(lv, 0.1)), 1, MOST_PIECES)
    local Lx, Ly = ux / math.max(lu, 0.01), uy / math.max(lu, 0.01)
    local Sx, Sy = vx / math.max(lv, 0.01), vy / math.max(lv, 0.01)
    local a = lu / n
    local pieces: { Piece } = {}
    for i = 1, n do
        local t = (i - 0.5) * a
        table.insert(pieces, {
            x = c1.x + Lx * t + vx / 2, y = c1.y + Ly * t + vy / 2, z = zlo + h / 2,
            w = math.abs(Lx) * a + math.abs(Sx) * lv + 2 * MARGIN,
            l = math.abs(Ly) * a + math.abs(Sy) * lv + 2 * MARGIN,
            h = h,
        })
    end
    -- static/dynamic said "static" for bin bags and bushes alike (12-15); physics and collision under test
    return { pieces = pieces, what = string.format("%s %.1fx%.1fx%.1f physics %s collision off %s", tostring(model), w, l,
        h, flag("ENTITY::DOES_ENTITY_HAVE_PHYSICS", ent), flag("ENTITY::GET_ENTITY_COLLISION_DISABLED", ent)) }
end

-- The objects a walk along `points` runs through.
-- A loose object standing where a body is to stand (crates on a spot, a bin, a grill: no action ever starts there), by its
-- model. Up to TALL: one stands under a parasol, not in it.
local TALL = 1.7
function M.stands_on(p: Point): string?
    for _, ent in Doors.objects(p, 3) do
        local okd, door = call("OBJECT::_IS_PROP_A_DOOR", "h->b", ent)
        local oka, attached = call("ENTITY::IS_ENTITY_ATTACHED", "h->b", ent)
        local okm, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", ent)
        local s = if okm then Doors.dimensions(tostring(model)) else nil
        if s ~= nil and not (okd and door) and not (oka and attached) then
            local w, l, h = s[4] - s[1], s[5] - s[2], s[6] - s[3]
            local at = position(ent)
            if h >= LOW and h <= TALL and w > 0 and l > 0 and math.max(w, l) <= BIG and at ~= nil
                and at.z + s[3] <= p.z + 1 and at.z + s[6] >= p.z + LOW then
                local c1, c2 = Doors.offset(ent, s[1], s[2], s[3]), Doors.offset(ent, s[4], s[2], s[3])
                local c3, c4 = Doors.offset(ent, s[4], s[5], s[3]), Doors.offset(ent, s[1], s[5], s[3])
                if c1 ~= nil and c2 ~= nil and c3 ~= nil and c4 ~= nil
                    and to_footprint(p, p, { c1 :: Point, c2 :: Point, c3 :: Point, c4 :: Point }) <= MARGIN then
                    return tostring(model)
                end
            end
        end
    end
    return nil
end

function M.along(points: { Point }): { Box }
    local samples: { Point } = {}
    for i = 1, #points - 1 do
        local a, b = points[i], points[i + 1]
        local n = math.max(1, math.ceil(U.distance(a, b) / SAMPLE_GAP))
        for k = 0, n - 1 do
            local t = k / n
            table.insert(samples, { x = a.x + (b.x - a.x) * t, y = a.y + (b.y - a.y) * t, z = a.z + (b.z - a.z) * t })
        end
    end
    table.insert(samples, points[#points])
    local seen: { [string]: boolean } = {}
    local boxes: { Box } = {}
    local looked = 0
    for _, at in samples do
        for _, ent in Doors.objects(at, SAMPLE_R) do
            if not seen[ent] and looked < MOST_OBJECTS then
                seen[ent] = true
                looked += 1
                local b = box_of(ent, points)
                if b ~= nil then
                    table.insert(boxes, b :: Box)
                end
            end
        end
    end
    return boxes
end

-- Blocks the boxes for `owner`'s walk; how many objects were blocked.
function M.block(owner: string, boxes: { Box }, hold: number?): number
    local h = held[owner]
    if h == nil then
        h = { handles = {}, t = U.clock, hold = hold or HOLD_SECONDS }
        held[owner] = h
    end
    local entry = h :: Held
    local added = 0
    for _, b in boxes do
        if #entry.handles + #b.pieces > MOST_BLOCKS then
            break
        end
        local any = false
        for _, p in b.pieces do
            local ok, id = call("PATH::ADD_NAVMESH_BLOCKING_OBJECT", "v3,v3,f32,u64,i32->i32", p.x, p.y, p.z, p.w, p.l,
                p.h, 0, 0, FLAGS)
            if ok and type(id) == "number" and id ~= -1 then
                table.insert(entry.handles, id)
                any = true
            end
        end
        if any then
            added += 1
        end
    end
    return added
end

-- Looks along a planned walk and blocks the objects it runs through for `owner`; true when some were blocked (the
-- walk is then asked again: it goes round them, or finds no way where they close it).
function M.look(owner: string, what: string, points: { Point }, hold: number?): boolean
    local boxes = M.along(points)
    local added = if #boxes > 0 then M.block(owner, boxes, hold) else 0
    if added == 0 then
        return false
    end
    local named = {}
    for i = 1, math.min(#boxes, NAMED) do
        table.insert(named, boxes[i].what)
    end
    log(string.format("%s: %d objects in the way blocked (%s%s), the walk asked again", what, added,
        table.concat(named, "; "), if #boxes > NAMED then "; ..." else ""))
    return true
end

local function remove(id: number)
    local okx, exists = call("PATH::DOES_NAVMESH_BLOCKING_OBJECT_EXIST", "i32->b", id)
    if okx and exists then
        local cell = buffer.create(8)
        buffer.writei32(cell, 0, id)
        call("PATH::REMOVE_NAVMESH_BLOCKING_OBJECT", "buf->", cell)
    end
end

function M.release(owner: string)
    local h = held[owner]
    if h == nil then
        return
    end
    for _, id in h.handles do
        remove(id)
    end
    held[owner] = nil
end

-- Releases the blocks of every owner `keep` no longer has, and of any held too long.
function M.prune(keep: (string) -> boolean)
    for owner, h in held do
        if not keep(owner) or U.clock - h.t > h.hold then
            M.release(owner)
        end
    end
end

function M.release_all()
    for owner in held do
        M.release(owner)
    end
    held = {}
end

return M
