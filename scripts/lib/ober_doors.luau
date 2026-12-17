--!strict
-- The game's door objects: a survey for the log around a pickup's or drop-off's door (near first, then wider,
-- spread over ticks), and the door a fare goes in by (found, unlocked, opened and shut again). Headings are in
-- radians (GET_ENTITY_HEADING here).
local H = require("vise_helpers")
local U = require("ober_util")

local call, log, position, distance, exists = U.call, U.log, U.position, U.distance, U.exists

type Point = { x: number, y: number, z: number }
export type Door = { id: string?, ent: string, d: number, p: Point, model: string, heading: number, locked: boolean?,
    ratio: number?, front: number, back: number }
type Scan = { what: string, at: Point, stage: number, n: number, i: number, doors: { Door } }
type Watch = { id: string, t: number, unlocked: boolean, at: Point, seen: boolean }

local M = {}

-- A list of objects near a point holds at most 256 (a 20 m survey around a house came back with exactly 256 and no
-- door, the door 0 m from the point): near first, wider only when the near one finds none.
local RADII = { 6, 20 }
local FULL = 256
local PER_TICK = 20
local SHOWN = 8
local OBJECTS = 3 -- the entity type _GET_ENTITIES_NEAR_POINT lists objects by
local SIDE = 1.2
local WATCH_AFTER = 4
-- A door we unlocked is shut while the player is not in the doorway, and locked again only with them this far off:
-- they may have followed the fare in (user, 12-16).
local DOORWAY, LOCK_AWAY = 4, 40
local NONE = "0x" .. string.rep("0", 16)

local sets: { [string]: string } = {}
local scan: Scan? = nil
local queue: { Scan } = {}
local watched: { Watch } = {}

local function itemset(key: string): string?
    local set = sets[key]
    if set ~= nil then
        local ok, valid = call("ITEMSETS::IS_ITEMSET_VALID", "u64->b", set)
        if ok and valid then
            return set
        end
    end
    local ok, h = call("ITEMSETS::CREATE_ITEMSET", "b->u64", true)
    if ok and h ~= NONE then
        sets[key] = h :: string
        return h :: string
    end
    sets[key] = nil
    return nil
end

-- Fills the set with the objects within r of a point; how many it holds.
local function fill(set: string, at: Point, r: number): number
    call("ITEMSETS::_CLEAR_ITEMSET", "u64->", set)
    call("ENTITY::_GET_ENTITIES_NEAR_POINT", "v3,f32,u64,i32->i32", at.x, at.y, at.z, r, set, OBJECTS)
    local ok, size = call("ITEMSETS::GET_ITEMSET_SIZE", "u64->i32", set)
    return if ok and type(size) == "number" then math.min(size, 2000) else 0
end

local function entity_at(set: string, i: number): string?
    local ok, item = call("ITEMSETS::GET_INDEXED_ITEM_IN_ITEMSET", "i32,u64->u64", i, set)
    if not ok or item == NONE then
        return nil
    end
    local oke, ent = call("MISC::_GET_ENTITY_FROM_ITEM", "u64->h", item)
    return if oke and exists(ent) then ent :: string else nil
end

local function interior_at(x: number, y: number, z: number): number
    local ok, id = call("INTERIOR::GET_INTERIOR_AT_COORDS", "v3->i32", x, y, z)
    return if ok and type(id) == "number" then id else -1
end

function M.locked(id: string): boolean?
    local ok, l = call("OBJECT::_IS_LOCKED_DOOR", "u64->b", id)
    return if ok then l == true else nil
end

function M.ratio(id: string): number?
    local ok, r = call("OBJECT::_GET_DOOR_OPEN_RATIO", "u64->f32", id)
    return if ok and type(r) == "number" then r else nil
end

-- A door's state in words, for the log. "locked" reads false while the game has the door released (its shops release
-- theirs only with the player near: locked again behind a cab that drove off, 12-16).
function M.facts(id: string, at: Point): string
    local out = { id }
    for _, f in { { "locked", "OBJECT::_IS_LOCKED_DOOR" }, { "released", "OBJECT::_GET_ARE_DOOR_UNLOCK_OVERRIDE_SET" },
        { "barred", "OBJECT::_IS_BARRED_DOOR" }, { "stuck", "OBJECT::_IS_STUCK_DOOR" },
        { "broken", "OBJECT::_IS_BROKEN_DOOR" }, { "loaded", "OBJECT::DOOR_SYSTEM_GET_IS_PHYSICS_LOADED" } } do
        local ok, yes = call(f[2], "u64->b", id)
        table.insert(out, string.format("%s %s", f[1], if ok then tostring(yes) else "?"))
    end
    local r = M.ratio(id)
    table.insert(out, if r ~= nil then string.format("ratio %.2f", r) else "ratio ?")
    local inner = interior_at(at.x, at.y, at.z + 1)
    if inner > 0 then
        local ok, ready = call("INTERIOR::IS_INTERIOR_READY", "i32->b", inner)
        table.insert(out, string.format("interior %d ready %s", inner, if ok then tostring(ready) else "?"))
    end
    return table.concat(out, ", ")
end

-- _GET_DOOR_FROM_ENTITY faults on an object that is not a door, so only a door prop is asked; it also registers
-- the door with the game's door list.
local function door_of(ent: string, at: Point): Door?
    local oko, obj = call("ENTITY::IS_ENTITY_AN_OBJECT", "h->b", ent)
    if not (oko and obj) then
        return nil
    end
    local okd, isdoor = call("OBJECT::_IS_PROP_A_DOOR", "h->b", ent)
    if not (okd and isdoor) then
        return nil
    end
    local p = position(ent)
    if p == nil then
        return nil
    end
    local okm, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", ent)
    local okh, heading = call("ENTITY::GET_ENTITY_HEADING", "h->f32", ent)
    local h = if okh and type(heading) == "number" then heading else 0
    local okg, gid = call("OBJECT::_GET_DOOR_FROM_ENTITY", "h->u64", ent)
    local id: string? = if okg and gid ~= NONE then gid :: string else nil
    local fx, fy = -math.sin(h) * SIDE, math.cos(h) * SIDE
    return {
        id = id, ent = ent, d = distance(p, at), p = p, model = if okm then tostring(model) else "?", heading = h,
        locked = if id ~= nil then M.locked(id :: string) else nil,
        ratio = if id ~= nil then M.ratio(id :: string) else nil,
        front = interior_at(p.x + fx, p.y + fy, p.z + 1), back = interior_at(p.x - fx, p.y - fy, p.z + 1),
    }
end

local function by_distance(a: Door, b: Door): boolean
    return a.d < b.d
end

local function report(s: Scan)
    table.sort(s.doors, by_distance)
    local r = RADII[s.stage]
    log(string.format("doors near %s at %.1f %.1f %.1f: %d of %d objects within %d m%s%s", s.what, s.at.x, s.at.y,
        s.at.z, #s.doors, s.n, r, if s.n >= FULL then " (list full)" else "",
        if #s.doors > 0 then string.format(", nearest %.1f m", s.doors[1].d) else ""))
    for i = 1, math.min(#s.doors, SHOWN) do
        local d = s.doors[i]
        log(string.format("  door %.1f m at %.1f %.1f %.1f, model %s, heading %.0f, locked %s, ratio %s, "
            .. "interior %d/%d", d.d, d.p.x, d.p.y, d.p.z, d.model, math.deg(d.heading), tostring(d.locked),
            if d.ratio ~= nil then string.format("%.2f", d.ratio :: number) else "?", d.front, d.back))
    end
end

function M.survey(what: string, at: Point)
    if #queue < 2 then
        local s: Scan = { what = what, at = { x = at.x, y = at.y, z = at.z }, stage = 1, n = 0, i = 0, doors = {} }
        table.insert(queue, s)
    end
end

-- The door objects within r of `at`, nearest first, asked at once (a few objects that near), and how many objects
-- were there.
function M.near(at: Point, r: number): ({ Door }, number)
    local set = itemset("near")
    if set == nil then
        return {}, 0
    end
    local doors: { Door } = {}
    local n = fill(set, at, r)
    for i = 0, n - 1 do
        local ent = entity_at(set, i)
        if ent ~= nil then
            local d = door_of(ent, at)
            if d ~= nil and d.d <= r then
                table.insert(doors, d)
            end
        end
    end
    table.sort(doors, by_distance)
    return doors, n
end

-- Every object within r of `at` (at most FULL), as entity handles.
function M.objects(at: Point, r: number): { string }
    local set = itemset("objects")
    local out: { string } = {}
    if set == nil then
        return out
    end
    local n = fill(set, at, r)
    for i = 0, n - 1 do
        local ent = entity_at(set, i)
        if ent ~= nil then
            table.insert(out, ent)
        end
    end
    return out
end

function M.heading(ent: string): number?
    local ok, h = call("ENTITY::GET_ENTITY_HEADING", "h->f32", ent)
    return if ok and type(h) == "number" then h else nil
end

-- A model's box (min x, y, z, max x, y, z; GET_MODEL_DIMENSIONS u64,buf,buf->, 16-byte vectors), asked once a model.
local sizes: { [string]: { number } } = {}
function M.dimensions(model: string): { number }?
    local known = sizes[model]
    if known ~= nil then
        return known
    end
    local lo, hi = buffer.create(16), buffer.create(16)
    local ok = call("MISC::GET_MODEL_DIMENSIONS", "u64,buf,buf->", model, lo, hi)
    if not ok then
        return nil
    end
    local s = { buffer.readf32(lo, 0), buffer.readf32(lo, 4), buffer.readf32(lo, 8), buffer.readf32(hi, 0),
        buffer.readf32(hi, 4), buffer.readf32(hi, 8) }
    sizes[model] = s
    return s
end

-- A point given in the entity's own axes, in the world (the game turns it: no heading reckoning of ours).
function M.offset(ent: string, x: number, y: number, z: number): Point?
    local ok, wx, wy, wz = call("ENTITY::GET_OFFSET_FROM_ENTITY_IN_WORLD_COORDS", "h,v3->v3", ent, x, y, z)
    if ok and type(wx) == "number" and type(wy) == "number" and type(wz) == "number" then
        return { x = wx, y = wy, z = wz }
    end
    return nil
end

-- The middle of a door's leaf at its origin's height and the leaf's normal (the model's y axis; a door's leaf spans
-- its x axis), as the game places the door now.
function M.middle(d: Door): (Point?, number, number)
    local s = M.dimensions(d.model)
    if s == nil then
        return nil, 0, 0
    end
    local cx, cy = (s[1] + s[4]) / 2, (s[2] + s[5]) / 2
    local m, f = M.offset(d.ent, cx, cy, 0), M.offset(d.ent, cx, cy + 1, 0)
    if m == nil or f == nil then
        return nil, 0, 0
    end
    local nx, ny = f.x - m.x, f.y - m.y
    local len = math.sqrt(nx * nx + ny * ny)
    if len < 0.01 then
        return nil, 0, 0
    end
    return m, nx / len, ny / len
end

-- The scripts' own lock and unlock: a flags request, mask 1, value 0 (unlock) or 1 (lock).
function M.unlock(id: string): boolean
    call("OBJECT::_REQUEST_SET_DOOR_FLAGS", "u64,b,i32,i32,i32->", id, true, 1, 0, 0)
    return M.locked(id) == false
end

-- Back to the game: our request goes and its own lock counts again; a door it does not lock by itself is locked by ours.
function M.hand_back(id: string)
    call("OBJECT::_CLEAR_DOOR_FLAGS_REQUEST", "u64,b->", id, true)
    if M.locked(id) ~= true then
        call("OBJECT::_REQUEST_SET_DOOR_FLAGS", "u64,b,i32,i32,i32->", id, true, 1, 1, 0)
    end
end

function M.open(id: string, ratio: number)
    call("OBJECT::_SET_DOOR_OPEN_RATIO", "u64,f32,b,i32->", id, ratio, false, 2)
end

-- After a fare went in by the door at `at`: a few seconds on, the door's state in the log, shut if still open; locked
-- again if we unlocked it, once the player is LOCK_AWAY from it.
function M.after(id: string, unlocked: boolean, at: Point)
    table.insert(watched, { id = id, t = 0, unlocked = unlocked, at = at, seen = false })
end

local function shut(id: string): boolean
    local r = M.ratio(id)
    if r == nil or math.abs(r :: number) < 0.05 then
        return false
    end
    M.open(id, 0)
    return true
end

local function watch_tick(dt: number)
    for i = #watched, 1, -1 do
        local w = watched[i]
        w.t += dt
        local ped = H.player_ped()
        local player = if ped ~= nil then position(ped) else nil
        local off = if player ~= nil then distance(player :: Point, w.at) else 0
        if w.t >= WATCH_AFTER and not w.seen and off > DOORWAY then
            w.seen = true
            local r = M.ratio(w.id)
            log(string.format("door %s %.0f s after: ratio %s%s", w.id, w.t,
                if r ~= nil then string.format("%.2f", r :: number) else "?", if shut(w.id) then ", shut by us" else ""))
        end
        if w.seen and (not w.unlocked or off > LOCK_AWAY) then
            table.remove(watched, i)
            if w.unlocked then
                shut(w.id)
                M.hand_back(w.id)
                log(string.format("door %s locked again %.0f s after, player %.0f m off: %s", w.id, w.t, off,
                    tostring(M.locked(w.id))))
            end
        end
    end
end

function M.tick(dt: number)
    watch_tick(dt)
    if scan == nil then
        local s = table.remove(queue, 1)
        if s == nil then
            return
        end
        local set = itemset("survey")
        if set == nil then
            log("doors near " .. s.what .. ": no item set")
            return
        end
        s.n = fill(set, s.at, RADII[s.stage])
        scan = s
    end
    local s = scan :: Scan
    local set = sets["survey"]
    if set == nil then
        scan = nil
        return
    end
    for _ = 1, PER_TICK do
        if s.i >= s.n then
            if #s.doors == 0 and s.stage < #RADII then
                s.stage += 1
                s.i = 0
                s.n = fill(set :: string, s.at, RADII[s.stage])
                return
            end
            report(s)
            scan = nil
            return
        end
        local ent = entity_at(set :: string, s.i)
        s.i += 1
        if ent ~= nil then
            local d = door_of(ent :: string, s.at)
            if d ~= nil and d.d <= RADII[s.stage] then
                table.insert(s.doors, d)
            end
        end
    end
end

function M.release()
    for _, set in sets do
        call("ITEMSETS::DESTROY_ITEMSET", "u64->", set)
    end
    sets = {}
    scan = nil
    queue = {}
    watched = {}
end

return M
