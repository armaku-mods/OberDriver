--!strict
-- A fare on foot outside the cab: how they wait for it, and how they leave after the ride (to the door of the
-- destination, else off down the street).

local H = require("vise_helpers")
local U = require("ober_util")
local Walk = require("ober_walk")
local Nav = require("ober_nav")
local Doors = require("ober_doors")
local Drops = require("ober_drops")
local Clear = require("ober_clear")
local Peds = require("ober_peds")
local Scen = require("ober_scen")
local Mind = require("ober_mind")
local Net = require("ober_net")
local Inside = require("ober_inside")
local call, log, distance, position, exists, handle_buffer = U.call, U.log, U.distance, U.position, U.exists,
    U.handle_buffer

local M = {}

type Point = { x: number, y: number, z: number }

-- Passenger doors (0 front left, 1 front right, 2 rear left, 3 rear right).
M.PASSENGER_DOORS = { 1, 2, 3 }

-- Out of a waiting scenario (the phone) before the walk or the enter task, its exit played to the end: a task given into
-- it cut it (the fare put the phone away, took it out again and kept it into the car, 12-14 and 12-17). "Using" is over
-- while the exit still plays, the game's own scripts ask for the task and the exit. True once out.
type Unwait = { since: number, used: number?, given_up: boolean? }
local unwaiting: { [string]: Unwait } = {}
local UNWAIT_LIMIT = 6
local function yes(name: string, sig: string, ...: any): boolean
    local ok, v = call(name, sig, ...)
    return ok and v == true
end
function M.unwait(ped: string): boolean
    local using = yes("PED::IS_PED_USING_ANY_SCENARIO", "h,b->b", ped, false)
    local busy = using or yes("TASK::PED_HAS_USE_SCENARIO_TASK", "h->b", ped)
        or yes("TASK::IS_PED_EXITING_SCENARIO", "h,b->b", ped, true)
    local w = unwaiting[ped]
    if not busy then
        if w ~= nil and not w.given_up then
            log(string.format("fare out of the waiting scenario after %.1f s (no longer using it after %.1f s)",
                U.clock - w.since, (w.used or U.clock) - w.since))
        end
        unwaiting[ped] = nil
        return true
    end
    if w == nil then
        unwaiting[ped] = { since = U.clock }
        call("PED::SET_PED_SHOULD_PLAY_NORMAL_SCENARIO_EXIT", "h->", ped)
        call("TASK::CLEAR_PED_TASKS", "h,b->", ped, false)
        return false
    end
    if not using and w.used == nil then
        w.used = U.clock
    end
    if not w.given_up and U.clock - w.since > UNWAIT_LIMIT then
        w.given_up = true
        log(string.format("fare still in the waiting scenario after %.0f s (using %s): on", UNWAIT_LIMIT, tostring(using)))
    end
    return w.given_up == true
end

-- Doors the fare left open, shut (a moment after they sat down or got out).
function M.shut_doors(cab: string)
    for _, d in M.PASSENGER_DOORS do
        local ok, ratio = call("VEHICLE::GET_VEHICLE_DOOR_ANGLE_RATIO", "h,i32->f32", cab, d)
        if ok and type(ratio) == "number" and ratio > 0.05 then
            call("VEHICLE::SET_VEHICLE_DOOR_SHUT", "h,i32,b->", cab, d, false)
            log(string.format("door %d was open (%.2f), shut", d, ratio))
        end
    end
end

-- How a fare waits once at the spot: on the phone (as most do now, user 12-14), faces the player, paces, or stands
-- and looks at the player. `called`: the cab is here, they face it. Returns its name.
M.ON_PHONE = "on the phone"
function M.wait(ped: string, called: boolean?): string
    local player = H.player_ped()
    local how = "still"
    local u = if called then 0.5 else math.random()
    local at, pp = position(ped), if player ~= nil then position(player) else nil
    if u < 0.35 and at ~= nil then
        local h = if pp ~= nil then math.atan2(-((pp :: Point).x - (at :: Point).x), (pp :: Point).y - (at :: Point).y)
            else 0
        local ok = call("TASK::TASK_START_SCENARIO_IN_PLACE_HASH", "h,u32,i32,b,u32,f32,b->", ped, Scen.PHONE, -1, true, 0, h,
            false)
        if ok then
            return M.ON_PHONE
        end
    end
    if player ~= nil and u < 0.6 then
        how = "faces the player"
        call("TASK::TASK_TURN_PED_TO_FACE_ENTITY", "h,h,i32,f32,f32,f32->", ped, player, -1, -1.0, -1.0, -1.0)
    elseif u < 0.85 then
        how = "paces"
        local at = position(ped)
        if at ~= nil then
            -- centre, radius, shortest walk, seconds between walks
            call("TASK::TASK_WANDER_IN_AREA", "h,v3,f32,f32,f32,b->", ped, at.x, at.y, at.z, 3.0, 1.0, 5.0, false)
        end
    else
        call("TASK::TASK_STAND_STILL", "h,i32->", ped, -1)
    end
    if player ~= nil and how ~= "faces the player" then
        -- head only (a secondary task): duration, flags, priority
        call("TASK::TASK_LOOK_AT_ENTITY", "h,h,i32,i32,i32->", ped, player, -1, 0, 2)
    end
    return how
end

-- Every fare that got out attacked the player once let go: a fare that leaves stays calm (non-temporary events
-- blocked, still ours) until out of the car and 25 m away or 15 s on, then walks off as an ordinary ped.
-- A fare let go near the player attacked them (seen at a petrol station): let go only once 25 m away, at the
-- latest after two minutes. A fare with a door walks to it and goes in (is deleted there).
local CALM_SECONDS, CALM_DISTANCE = 120, 25
-- Out of sight while walking to the door: gone in.
local SIGHT = 150
-- `phase`: "plan" (the walk to the door is searched, also while still getting out), "walk", "enter", "wait_plan",
-- "dragged" (the driver pulled them out of the cab: until they are on their feet), "car" (they fight the driver for the cab),
-- "wait_walk" (no walk to the door or the yard: to a place off the road; "no_way" until out of the car), "net" (there, or
-- at a door that stays shut: ober_net until out of view), "inside" (through the door: ober_inside), "wander" (walks off as a pedestrian), "confront" (the player
-- pushed or followed them too far: ober_mind), "strand" (the ride broke off on the way: the phone, then off as a pedestrian).
-- A house without a door (`yard`): "yard_plan" (the walk to a spot on the lot or behind the house is searched),
-- "yard_walk", "spot_start", "spot" (does what the spot is for), "behind" (at the back of the house).
-- `goals` in turn: the lot's spots in random order, then the back.
-- `beside`: something stands on the spot (or its action did not start): a standing one where the fare is.
type Goal = { p: Point, spot: Drops.Spot?, hand: boolean?, looked: boolean?, beside: boolean? }
type Leaving = { ped: string, cab: string?, t: number, out_at: number?, door: Point?, phase: string,
    cands: { Point }, ci: number, ask: number?, ask_t: number, target: Point?, entering: Enter?, hidden: number,
    why: string?, base: Point?, nx: number, ny: number, near_end: Point?, goals: { Goal }?, goal: Goal?,
    spot: Drops.Spot?, csides: { number }?, coned: boolean?, pre: boolean?, from: Point?, ahead: boolean?,
    clear_rounds: number?, cleared_ci: number?, open_way: Nav.Walk?, home: boolean?, spot_at: number?, path: { Point }?, net: Net.Net?,
    door_id: string?, hurried: boolean?, calm: number?, since: number?, was_open: boolean?, look_t: number?, other_tried: boolean?, beside: boolean?,
    inside: Inside.Inside?, no_way_in: boolean?, up: number?, wheel_at: number?, told_out: boolean?, idle: number?,
    tries: number?, stranded: boolean?, strand_t: number?, phone_at: number? }
-- As the game's scripts do it: never a walk to a point off the nav mesh (the map's door point lies in the wall, and
-- the walk then never starts). The walk goes to the last point of a path from the game's foot path search to points
-- in front of the door (from its door object, else from the map's door toward the kerb): the search ends its path
-- on the nav mesh by itself (the nearest nav mesh point query found nothing at 6 of 8 doors). Only the last metres
-- through the doorway go straight. Barrels or crates on the doorstep take the points in front off the mesh: when
-- none of the first APPROACH_FRONT finds a path at all, points beside them and farther out (metres out, to the side).
-- A path that ends short of the door ends there for every point (one request a second: the fare would only stand).
-- The far side right after the front: a door can face away from the street (session 67: the house's door opened to
-- its yard, the points toward the fare lay indoors, the waiting walk then reached the yard side at once).
-- No points beside these or farther out: six more were asked until 12-18, a second each with the fare standing by the
-- cab, and none of 81 logged walks came from them (78 from the first, 3 from the third and fourth).
local APPROACH_STEPS = { { 1.0, 0 }, { 0.0, 0 }, { 2.0, 0 }, { 1.0, 0, -1 }, { 2.0, 0, -1 } }
local APPROACH_FRONT = 3
-- No walk to the door, but its path ends this near it, level and off the road (in the courtyard of a block whose flat
-- doors lie on stairs and walkways the search does not climb): the fare goes there as behind a house, gone out of view.
local INSIDE_END = 12
local APPROACH_RISE, APPROACH_BEHIND = 1.5, -0.3
-- A path's end this near the door (on the nav mesh in front of it) is the goal.
local PATH_END_DOOR, PATH_LONGEST, ASK_SECONDS = 4, 120, 8
-- Nothing more to come (the net, behind the house): gone once out of view this long.
local HIDDEN_SECONDS = 2
-- A house without a door: a path ending this near a spot (it sits on the nav mesh) or the back point (behind the
-- house, off the mesh where the lot's box ends) is the walk's goal; out of view behind the house, the fare is gone
-- (the player following finds nobody in the garden). Hidden counts as "occluded" only this near the back point.
local SPOT_END, BACK_END, YARD_RISE, BACK_OCCLUDED = 1.5, 8, 3, 10
-- A walk-to point set by hand lies on the nav mesh: a path ending farther off ended at a wall or fence (a fare stood
-- at a garden wall behind a house, 12-15).
local HAND_END = 2
-- A fare left to the game at a spot: whether and when the game clears them away, for the log only.
local WATCH_SECONDS = 600
type Watch = { ped: string, t: number, d: number, scenario: boolean?, spot: Drops.Spot }
local watched: { Watch } = {}
local leaving: { Leaving } = {}

local function let_go(ped: string)
    Mind.loose(ped)
    Mind.forget(ped)
    call("ENTITY::SET_PED_AS_NO_LONGER_NEEDED", "buf->", handle_buffer(ped))
end

local function gone_in(e: Leaving)
    Walk.forget(e.ped)
    Nav.drop(e.ask)
    Inside.drop(e.inside)
    Mind.forget(e.ped)
    call("ENTITY::DELETE_ENTITY", "buf->", handle_buffer(e.ped))
end

-- At the door: the door objects of the doorway (one leaf, or both of a double door). The game's own walk takes the
-- fare in, as any ped (they push a swing door open as they walk; the game knows the doorway on its nav mesh). Ours is
-- only which side is inside: away from the side the walk came from. Our own reading of the door (hinge, heading, leaf
-- width, which way it swings) put fares beside the doorway and swung doors toward them, again and again (12-14).
-- A locked door stays shut to a walking ped even once unlocked (12-13, 12-14): unlocked, the game opens it away from
-- the fare; shut and locked again after. Only at houses, where the fare has the key: a shop's locked door is left alone
-- (closed, or one the player breaks in by), and the fare waits in front of it.
type Leaf = { id: string, unlocked: boolean }
type Enter = { leaves: { Leaf }, mid: Point, fx: number, fy: number, t: number, max_ratio: number, unlocked: boolean,
    indoor: boolean, room: number, target: Point, swings: number, again: boolean? }
local ENTER_NEAR, PAIR_GAP, PAIR_ANGLE = 3.5, 3.2, math.rad(15)
local NAV_IN, NAV_SNAP, NAV_LIMIT = { 3, 5 }, 2.0, 15
-- A nav mesh point the game names behind the door counts from this depth on: the walk is "there" 1.3 m before its point, and
-- one named 1.7 m in ended 0.5 m past the line, in the doorway (12-18).
local NAV_DEEP = 2.2
-- Unlocked but not moved by "away from the fare" (12-16, one of three): swung by its ratio, one way, then the other.
local SWING, SWING_WAIT = { 1.0, -1.0 }, 1.0
-- Through: this far past the doorway, with the door moved this far or the game's word that the fare is inside.
local PASSED_DEPTH, PUSHED = 0.8, 0.2

local function leaf_of(d: Doors.Door): Leaf?
    if d.id == nil then
        return nil
    end
    return { id = d.id :: string, unlocked = false }
end

local function same_axis(a: number, b: number): boolean
    local diff = math.abs(a - b) % math.pi
    return math.min(diff, math.pi - diff) < PAIR_ANGLE
end

local function biggest_ratio(leaves: { Leaf }): number
    local most = 0
    for _, l in leaves do
        most = math.max(most, math.abs(Doors.ratio(l.id) or 0))
    end
    return most
end

local function inside_target(b: Point, fx: number, fy: number): Point
    for _, d in NAV_IN do
        local q = { x = b.x + fx * d, y = b.y + fy * d, z = b.z }
        local ok, x, y, z = call("PATH::_FIND_CLOSEST_NAVMESH_POINT", "v3,f32,i32->v3", q.x, q.y, q.z, NAV_SNAP, 3)
        if ok and type(x) == "number" and type(y) == "number" and type(z) == "number" then
            local p = { x = x, y = y, z = z }
            if (p.x - b.x) * fx + (p.y - b.y) * fy > NAV_DEEP and math.abs(p.z - b.z) < 2 then
                return p
            end
        end
    end
    return { x = b.x + fx * NAV_IN[1], y = b.y + fy * NAV_IN[1], z = b.z }
end

-- A shop open when the cab stops may be shut by the game before the fare is there (seen 18 s later, the cab gone or not):
-- it still lets them in, opened as they stand before it. One locked from the start stays so.
local SHOP_LOOK = 1
local function shop_look(e: Leaving, dt: number)
    if e.home or e.door == nil or e.was_open then
        return
    end
    e.look_t = (e.look_t or 0) - dt
    if (e.look_t :: number) > 0 then
        return
    end
    e.look_t = SHOP_LOOK
    local d = Doors.near(e.door :: Point, ENTER_NEAR)[1]
    if d ~= nil and d.id ~= nil and d.locked == false then
        e.was_open = true
        log(string.format("shop open %.0f s after the halt: door %s, ratio %.2f", e.t, d.id :: string, d.ratio or 0))
    end
end

local function begin_enter(e: Leaving, fp: Point): boolean
    local b = e.base
    if b == nil then
        return false
    end
    if e.no_way_in then
        e.why = "no way in by the nav mesh"
        return false
    end
    local doors, objects = Doors.near(e.door :: Point, ENTER_NEAR)
    local main = if #doors > 0 then leaf_of(doors[1]) else nil
    if main == nil then
        log(if #doors == 0 then string.format("no door object at the door (%d objects within %.1f m)", objects,
            ENTER_NEAR) else "door " .. doors[1].model .. " without a door id")
        return false
    end
    local leaves = { main :: Leaf }
    e.door_id = (main :: Leaf).id
    for i = 2, #doors do
        local o = doors[i]
        local second = leaf_of(o)
        if second ~= nil and distance(o.p, doors[1].p) <= PAIR_GAP and same_axis(o.heading, doors[1].heading) then
            table.insert(leaves, second :: Leaf)
            break
        end
    end
    local unlocked = false
    for _, l in leaves do
        if Doors.locked(l.id) then
            if not e.home and not e.was_open then
                e.door_id = l.id
                e.why = "shop door locked"
                return false
            end
            l.unlocked = Doors.unlock(l.id)
            if not l.unlocked then
                e.door_id = l.id
                e.why = (if e.home then "house" else "shop") .. " door stays locked"
                return false
            end
            unlocked = true
            call("OBJECT::_SET_DOOR_RATIO_AWAY_FROM_POSITION", "u64,f32,b,v3,i32->", l.id, 1.0, false, fp.x, fp.y, fp.z,
                2)
        end
    end
    local fx, fy = -e.nx, -e.ny
    local target = inside_target(b :: Point, fx, fy)
    Walk.forget(e.ped)
    if not Walk.start(e.ped, target, 0.5) then
        return false
    end
    e.entering = { leaves = leaves, mid = { x = b.x, y = b.y, z = b.z }, fx = fx, fy = fy, t = 0,
        max_ratio = biggest_ratio(leaves), unlocked = unlocked,
        indoor = (doors[1].front or 0) ~= 0 or (doors[1].back or 0) ~= 0,
        room = if (doors[1].front or 0) > 0 then doors[1].front :: number else math.max(doors[1].back or 0, 0), target = target, swings = 0 }
    log(string.format("fare goes in by the game's own walk (%s; %s, %d of %d objects doors), to %.1f m inside",
        leaves[1].id, if unlocked then "unlocked by us, opened by the game away from the fare" else "not locked",
        #doors, objects, (target.x - b.x) * fx + (target.y - b.y) * fy))
    return true
end

-- Set once `wait_there` is defined (below): a fare at a door that did not let them in waits there.
local wait_at: (Leaving) -> () = nil :: any

-- Through the doorway: on inside (ober_inside). Not through: waits at the door until out of view, as someone waiting to be let in (a
-- fare that vanished at a shut door was seen).
local function enter_done(e: Leaving, n: Enter, how: string, through: boolean?)
    log(string.format("fare %s after %.1f s (door ratio max %.2f)", how, n.t, n.max_ratio))
    if through then
        if e.net ~= nil then
            Net.ended(e.net :: Net.Net, "went in after all")
        end
        local ids: { string } = {}
        for _, l in n.leaves do
            table.insert(ids, l.id)
        end
        e.inside = Inside.begin(n.mid, n.fx, n.fy, n.room, ids)
        e.phase, e.entering = "inside", nil
    else
        e.why = string.format("not through the door (%s, ratio %.2f)", if n.unlocked then "unlocked by us" else "not locked",
            n.max_ratio)
        wait_at(e)
    end
    if n.unlocked then
        for _, l in n.leaves do
            Doors.after(l.id, l.unlocked, n.mid)
        end
    end
end

-- Whether the game has the fare in an interior (none behind a door with no interior). Just past a doorway the game may
-- not have them in it yet: a fare 0.8 m inside an open door counted as outside and walked back out (12-14).
local function inside_now(e: Leaving, n: Enter): boolean
    if not n.indoor then
        return true
    end
    local ok, id = call("INTERIOR::GET_INTERIOR_FROM_ENTITY", "h->i32", e.ped)
    return not ok or (type(id) == "number" and id ~= 0)
end

-- True once the fare is in or waits at the door.
local function enter_tick(e: Leaving, fp: Point?, dt: number): boolean
    local n = e.entering :: Enter
    n.t += dt
    n.max_ratio = math.max(n.max_ratio, biggest_ratio(n.leaves))
    local state = Walk.tick(e.ped, dt)
    if n.unlocked and n.max_ratio < 0.05 and n.t < SWING_WAIT * (#SWING + 1) then
        if n.swings < #SWING and n.t >= SWING_WAIT * (n.swings + 1) then
            n.swings += 1
            for _, l in n.leaves do
                Doors.open(l.id, SWING[n.swings])
            end
            log(string.format("door did not move: swung by its ratio (%.0f)", SWING[n.swings]))
        end
        return false
    end
    if n.swings > 0 and not n.again then
        -- the game's walk gives up on a shut door: from here again
        n.again = true
        state = if Walk.start(e.ped, n.target, 0.5) then "walking" else "stuck"
    end
    local depth = if fp ~= nil then ((fp :: Point).x - n.mid.x) * n.fx + ((fp :: Point).y - n.mid.y) * n.fy
        else -math.huge
    -- past the doorway: through a door that moved, or by the game's word that the fare is inside (a walk that went
    -- round the building's corner is past the line too)
    if depth > PASSED_DEPTH and (n.max_ratio >= PUSHED or inside_now(e, n)) then
        enter_done(e, n, "went in by the game's own walk", true)
        return true
    end
    if state == "there" and depth > PASSED_DEPTH then
        enter_done(e, n, "went in by the game's own walk (there)", true)
        return true
    end
    if state == "stuck" or state == "there" or n.t > NAV_LIMIT then
        enter_done(e, n, string.format("not taken in by the game's walk (%s, %.1f m past the line): waits at the door",
            state, depth))
        return true
    end
    return false
end

-- Where the fare walks to before going in: points on the nav mesh in front of the doorway, nearest first.
local function approach_points(door: Point, outside: Point): ({ Point }, Point, number, number, { number })
    local base = door
    local nx: number, ny: number = outside.x - door.x, outside.y - door.y
    local doors = Doors.near(door, ENTER_NEAR)
    local d = doors[1]
    if d ~= nil and d.id ~= nil and math.abs(Doors.ratio(d.id :: string) or 0) < 0.1 then
        local m, mx, my = Doors.middle(d)
        if m ~= nil then
            base, nx, ny = m :: Point, mx, my
            if nx * (outside.x - base.x) + ny * (outside.y - base.y) < 0 then
                nx, ny = -nx, -ny
            end
        end
    end
    local len = math.sqrt(nx * nx + ny * ny)
    if len < 0.01 then
        nx, ny, len = 1, 0, 1
    end
    nx, ny = nx / len, ny / len
    local out: { Point }, sides: { number } = {}, {}
    for _, step in APPROACH_STEPS do
        local o, s = step[1] * (step[3] or 1), step[2]
        table.insert(out, { x = base.x + nx * o - ny * s, y = base.y + ny * o + nx * s, z = base.z })
        table.insert(sides, step[3] or 1)
    end
    log(string.format("door approach from the %s, %.1f m from the map's door", if base ~= door then "door object"
        else "map's door", distance(base, door)))
    return out, base, nx, ny, sides
end

local function leaving_of(fare: string): (Leaving?, number)
    for i, e in leaving do
        if e.ped == fare then
            return e, i
        end
    end
    return nil, 0
end

local function new_leaving(fare: string, cab: string?, door: Point?, yard: Drops.Yard?, fp: Point?, home: boolean?): Leaving
    local e: Leaving = { ped = fare, cab = cab, t = 0, out_at = nil, door = door,
        phase = if door ~= nil then "plan" else "no_way", cands = {}, ci = 1, ask_t = 0, hidden = 0,
        why = if door ~= nil then nil else "no door to go in by", nx = 0, ny = 0, home = home }
    if door ~= nil and fp ~= nil then
        e.cands, e.base, e.nx, e.ny, e.csides = approach_points(door :: Point, fp :: Point)
    elseif yard ~= nil then
        local goals: { Goal } = {}
        for _, s in (yard :: Drops.Yard).spots do
            local does: Drops.Spot = { x = s.x, y = s.y, z = s.z, heading = s.heading, scenario = Scen.like(s.scenario) }
            table.insert(goals, math.random(1, #goals + 1), { p = { x = s.x, y = s.y, z = s.z }, spot = does })
        end
        table.insert(goals, { p = (yard :: Drops.Yard).back, hand = (yard :: Drops.Yard).hand })
        e.goals, e.phase, e.why = goals, "yard_plan", nil
    end
    return e
end

-- The walk to the door (or the yard) planned on the way in, from the stop, while the fare still rides: the game
-- answers one foot path search a second, and a fare stood 12 s by the cab while eleven points were asked (12-14).
function M.plan_ahead(fare: string, stop: Point, door: Point?, yard: Drops.Yard?, home: boolean?)
    if leaving_of(fare) ~= nil or (door == nil and yard == nil) then
        return
    end
    local e = new_leaving(fare, nil, door, yard, stop, home)
    e.pre, e.from, e.ahead = true, stop, true
    table.insert(leaving, e)
    log("walk after the ride planned ahead from the stop")
end

-- The fare gets out (if still seated) and leaves; to `door` when given, else to the `yard` of a house without a
-- door when given. The walk is planned while they get out, unless it was planned ahead for the same door.
-- `stranded`: the ride broke off on the way, so with no door or yard of theirs here they take the phone and walk off.
function M.release(fare: string, cab: string?, door: Point?, yard: Drops.Yard?, home: boolean?, no_way_in: boolean?,
    stranded: boolean?)
    if not exists(fare) then
        return
    end
    if stranded then
        Scen.ahead(fare, Scen.PHONE)
    end
    if cab ~= nil then
        local oks, seated = call("PED::IS_PED_SITTING_IN_VEHICLE", "h,h->b", fare, cab)
        if oks and seated then
            call("TASK::TASK_LEAVE_VEHICLE", "h,h,i32,u64,u64,u64,i32->", fare, cab, 0, 0, 0, 0, 0)
        end
    end
    local ahead, at = leaving_of(fare)
    if ahead ~= nil then
        local a = ahead :: Leaving
        if a.pre and (door ~= nil or yard ~= nil) and (if door ~= nil then a.door ~= nil
            and distance(a.door :: Point, door :: Point) < 0.5 else a.door == nil) then
            a.pre, a.cab, a.t, a.no_way_in = nil, cab, 0, no_way_in
            log("walk planned ahead: " .. a.phase)
            return
        end
        Walk.forget(fare)
        Nav.drop(a.ask)
        Inside.drop(a.inside)
        table.remove(leaving, at)
    end
    local e = new_leaving(fare, cab, door, yard, position(fare), home)
    e.no_way_in, e.stranded = no_way_in, stranded
    table.insert(leaving, e)
end

-- No door, or no walk to the door or the yard: the fare goes to a walkable point off the road, toward the house
-- when one is found, and waits there doing something (phone, smoke, a drink) until out of view; never pacing
-- (pacing around a point by the kerb took fares onto the street). Candidates in turn: where the path toward the door
-- ended, a walkable point near the house, pavement near the fare; none reachable -> walks off as a pedestrian.
local WAIT_END = 3
local off_road = Nav.off_road

local function safe_near(p: Point, pavement: boolean, flags: number): Point?
    local out = buffer.create(16)
    local ok, found = call("PATH::GET_SAFE_COORD_FOR_PED", "v3,b,buf,i32->b", p.x, p.y, p.z, pavement, out, flags)
    if not (ok and found) then
        return nil
    end
    return { x = buffer.readf32(out, 0), y = buffer.readf32(out, 4), z = buffer.readf32(out, 8) }
end

local function house_point(e: Leaving): Point?
    if e.base ~= nil then
        return e.base
    end
    if e.door ~= nil then
        return e.door
    end
    local goals = e.goals
    if goals ~= nil and #goals > 0 then
        return goals[#goals].p
    end
    return nil
end

-- 40000: no heading of ours, as the game's scripts give it.
local function wander(e: Leaving)
    e.phase = "wander"
    call("TASK::TASK_WANDER_STANDARD", "h,f32,i32->", e.ped, 40000.0, 0)
    call("PED::SET_PED_KEEP_TASK", "h,b->", e.ped, true)
end

-- The point a fall is known by: the house's or shop's door, else the spot or back they were to go to.
local function known_by(e: Leaving, fp: Point): Point
    local goals = e.goals
    return e.door or (if goals ~= nil and #goals > 0 then goals[#goals].p else fp)
end

-- Nowhere to wait at all: off as a pedestrian at once, kept as a fall too.
local function net_off(e: Leaving, why: string)
    local fp, player = position(e.ped), H.player_ped()
    if fp ~= nil then
        local n = Net.begin(e.ped, string.format("%s, %s", e.why or "?", why), known_by(e, fp), e.door_id, nil, 0,
            if player ~= nil then position(player) else nil)
        Net.ended(n, "walks off")
    end
    wander(e)
end

-- A ride that broke off on the way (user 12-18): nowhere of theirs to go to here. The phone, in use for a few seconds,
-- and off as a pedestrian with it (let go into a walk from the phone it stays in the hand, 12-18); standing on the road
-- both at once. No place off the road is looked for and no fall is kept: no point of the list is at fault.
local STRAND_USE, STRAND_LIMIT = 4, 14
local function strand(e: Leaving, fp: Point)
    local okh, h = call("ENTITY::GET_ENTITY_HEADING", "h->f32", e.ped)
    Scen.ahead(e.ped, Scen.PHONE)
    Scen.here(e.ped, Scen.PHONE, if okh and type(h) == "number" then h else 0)
    if not off_road(fp) then
        log("the ride broke off on the road: the fare takes the phone and walks off")
        wander(e)
        return
    end
    e.phase, e.strand_t, e.phone_at = "strand", 0, nil
    log("the ride broke off: the fare takes the phone, then walks off")
end

local function strand_tick(e: Leaving, dt: number)
    local t = (e.strand_t or 0) + dt
    e.strand_t = t
    if e.phone_at == nil and Scen.running(e.ped) then
        e.phone_at = t
    end
    local at = e.phone_at
    if (at ~= nil and t - at >= STRAND_USE) or t > STRAND_LIMIT then
        log(string.format("fare off as a pedestrian after %.0f s (%s)", t,
            if at ~= nil then string.format("phone in use for %.0f s", t - at) else "the phone never came"))
        wander(e)
    end
end

local function linger(e: Leaving, why: string)
    e.why = why
    if e.out_at == nil then
        -- a task given during the exit animation would cut it off
        e.phase = "no_way"
        return
    end
    Walk.forget(e.ped)
    local fp = position(e.ped)
    if fp == nil then
        wander(e)
        return
    end
    if e.stranded then
        strand(e, fp :: Point)
        return
    end
    local cands: { Point } = {}
    local tried: { string } = {}
    local ne = e.near_end
    if ne ~= nil then
        if off_road(ne :: Point) then
            table.insert(cands, ne :: Point)
        else
            table.insert(tried, "path's end on the road")
        end
    end
    local hp = house_point(e)
    if hp ~= nil then
        local q = safe_near(hp :: Point, false, 4 + 8)
        if q ~= nil and off_road(q :: Point) and distance(q :: Point, fp :: Point) <= PATH_LONGEST then
            table.insert(cands, q :: Point)
        else
            table.insert(tried, if q == nil then "none near the house" else "near the house: on the road or far")
        end
    end
    local pv = safe_near(fp :: Point, true, 1)
    if pv ~= nil and off_road(pv :: Point) and distance(pv :: Point, fp :: Point) <= 30 then
        table.insert(cands, pv :: Point)
    else
        table.insert(tried, if pv == nil then "no pavement near" else "pavement on the road or far")
    end
    log(string.format("%s: the fare waits off the road (%d places to try%s%s)", why, #cands,
        if #tried > 0 then "; " else "", table.concat(tried, ", ")))
    if #cands == 0 then
        net_off(e, "no place off the road to wait")
        return
    end
    e.cands, e.ci, e.ask, e.ask_t, e.target, e.cleared_ci = cands, 1, nil, 0, nil, nil
    e.phase = "wait_plan"
    e.hidden = 0
end

-- A planned walk is looked along for loose objects first: with some in its path they are blocked for this fare and
-- the same goal is asked again (false); the path then goes round them, or there is none where they close the way.
local CLEAR_ROUNDS = 2
local function clear_way(e: Leaving, w: Nav.Walk, what: string): boolean
    if e.cleared_ci ~= e.ci then
        e.clear_rounds, e.open_way = 0, nil
    end
    if (e.clear_rounds or 0) >= CLEAR_ROUNDS or not Clear.look(e.ped, what, w.points) then
        return true
    end
    e.clear_rounds = (e.clear_rounds or 0) + 1
    e.cleared_ci = e.ci
    e.open_way = e.open_way or w
    return false
end

-- The blocks shut the way they were to lead round (12-17: a sofa on a deck and two bushes under a house on stilts, the fare
-- stood by the cab through every other point; so in 23 of 94 logged walks): the way as the game found it first, without
-- them. Caught on the way, the fare is "stuck" as on any walk.
local function way_as_found(e: Leaving, what: string): Nav.Walk?
    local w = e.open_way
    if e.cleared_ci ~= e.ci or w == nil then
        return nil
    end
    log(what .. ": the objects in the way shut it, the fare takes the way as the game found it")
    Clear.release(e.ped)
    e.cleared_ci, e.open_way = nil, nil
    return w
end

-- On to the next goal. When the objects blocked for this one closed its way, their blocks go first: kept, they shut
-- the ways to every later goal and waiting place too (12-15, the fare stood by the cab).
local function next_goal(e: Leaving, what: string)
    if e.cleared_ci == e.ci then
        log(what .. ": closed by the objects in the way, their blocks removed")
        Clear.release(e.ped)
        e.cleared_ci = nil
    end
    e.ci += 1
end

-- The walk to the first waiting place a path reaches (its end off the road).
local function wait_plan_tick(e: Leaving, dt: number)
    local fp = position(e.ped)
    if fp == nil then
        return
    end
    if e.ask == nil then
        if e.ci > #e.cands then
            net_off(e, "no walk to a place off the road")
            return
        end
        e.ask_t += dt
        e.ask = Nav.ask(fp :: Point, e.cands[e.ci])
        if e.ask == nil and e.ask_t > ASK_SECONDS then
            wander(e)
        end
        return
    end
    local state, walk = Nav.read(e.ask :: number)
    if state == "pending" then
        return
    end
    e.ask = nil
    e.ask_t = 0
    local c = e.cands[e.ci]
    local found = if state == "found" then walk else nil
    local fits = false
    if found ~= nil then
        local last = found.points[#found.points]
        fits = distance(last, c) <= WAIT_END and found.length <= PATH_LONGEST and off_road(last)
    end
    local as_found = if fits then nil else way_as_found(e, "waiting place")
    if fits or as_found ~= nil then
        local w = (as_found or found) :: Nav.Walk
        local last = w.points[#w.points]
        do
            if as_found == nil and not clear_way(e, w, "waiting place") then
                return
            end
            e.target = last
            if Walk.start(e.ped, last, 0.5, false, APPROACH_RISE) then
                e.phase = "wait_walk"
                log(string.format("the fare walks %.0f m to wait at %.1f %.1f", w.length, last.x, last.y))
                return
            end
        end
    end
    next_goal(e, "waiting place")
end

-- Into the net: from a door that stays shut (`door`) they step aside first, else they stand where they can stay.
-- Aside is back along the walk as far as the pavement goes: 3.5 m back was the road at a door a few metres from the kerb,
-- and the fare took the phone in front of the door (12-18).
local ASIDE = { 3.5, 2.5, 1.5 }
local function into_net(e: Leaving, door: boolean)
    local fp = position(e.ped)
    if fp == nil then
        return
    end
    local player = H.player_ped()
    local tries = if e.net ~= nil then (e.net :: Net.Net).tries else nil
    -- the back to the house, as someone who turned away from the door
    local hp, h = house_point(e), 0
    if hp ~= nil then
        h = math.atan2(-((fp :: Point).x - (hp :: Point).x), (fp :: Point).y - (hp :: Point).y)
    end
    local from = e.base or e.door or (if e.goal ~= nil then (e.goal :: Goal).p else nil)
    local aside: Point? = nil
    local stepped = "no place aside off the road"
    if door and from ~= nil then
        for _, back in ASIDE do
            local q = Net.aside(e.path, from :: Point, back)
            if q ~= nil and off_road(q :: Point) then
                aside, stepped = q, string.format("steps aside %.1f m back", back)
                break
            end
        end
    end
    e.phase, e.hidden = "net", 0
    local n = Net.begin(e.ped, e.why or "?", known_by(e, fp), if door then e.door_id else nil, aside, h,
        if player ~= nil then position(player) else nil)
    if door then
        log("NET " .. stepped)
    end
    if tries ~= nil then
        n.tries = math.min(n.tries, tries)
    end
    e.net = n
end
wait_at = function(e: Leaving)
    into_net(e, true)
end

local function start_walk(e: Leaving)
    local t = e.target :: Point
    if Walk.start(e.ped, t, 0.5, false, APPROACH_RISE) then
        e.phase = "walk"
    else
        linger(e, "no walk could be given")
    end
end

-- The foot path search to the approach points in turn; the first with a path that ends at it is the walk's goal.
-- Planned ahead (`pre`): from the stop, the fare still riding.
local function plan_tick(e: Leaving, dt: number)
    local fp = if e.pre then e.from else position(e.ped)
    if fp == nil then
        return
    end
    if e.ask == nil then
        if e.ci > #e.cands then
            local ne, b = e.near_end, e.base
            if ne ~= nil and b ~= nil and distance(ne :: Point, b :: Point) <= INSIDE_END
                and math.abs((ne :: Point).z - (b :: Point).z) <= APPROACH_RISE and off_road(ne :: Point) then
                log(string.format("no walk to the door: its path ends %.1f m from it, off the road: the fare goes there",
                    distance(ne :: Point, b :: Point)))
                e.goals, e.ci, e.ask, e.ask_t, e.phase = { { p = ne :: Point } }, 1, nil, 0, "yard_plan"
                e.cleared_ci = nil
                return
            end
            linger(e, "no walk to the door")
            return
        end
        e.ask_t += dt
        e.ask = Nav.ask(fp :: Point, e.cands[e.ci])
        if e.ask == nil and e.ask_t > ASK_SECONDS then
            linger(e, "no foot path search")
        end
        return
    end
    local state, walk = Nav.read(e.ask :: number)
    if state == "pending" then
        return
    end
    e.ask = nil
    e.ask_t = 0
    local b = e.base or e.cands[e.ci]
    local side = if e.csides ~= nil then (e.csides :: { number })[e.ci] or 1 else 1
    local function fits(w: Nav.Walk): (boolean, number)
        local last = w.points[#w.points]
        local ahead = ((last.x - b.x) * e.nx + (last.y - b.y) * e.ny) * side
        return distance(last, b) <= PATH_END_DOOR and math.abs(last.z - b.z) <= APPROACH_RISE and ahead >= APPROACH_BEHIND
            and w.length <= PATH_LONGEST, ahead
    end
    local what = string.format("approach point %d", e.ci)
    local found = if state == "found" then walk else nil
    local as_found = if found ~= nil and fits(found :: Nav.Walk) then nil else way_as_found(e, what)
    if as_found ~= nil or found ~= nil then
        local w = (as_found or found) :: Nav.Walk
        local last = w.points[#w.points]
        local good, ahead = fits(w)
        if good then
            if as_found == nil and not clear_way(e, w, what) then
                return
            end
            e.target, e.path = last, w.points
            e.nx, e.ny = e.nx * side, e.ny * side
            log(string.format("walk to the door: %.0f m, %+.1f m (%d points, approach point %d)", w.length,
                last.z - (fp :: Point).z, #w.points, e.ci))
            if e.out_at ~= nil then
                start_walk(e)
            else
                e.phase = "ready"
            end
            return
        end
        log(string.format("approach point %d: path ends %.1f m from the door, %+.1f m, %.1f m out, %.0f m long", e.ci,
            distance(last, b), last.z - b.z, ahead, w.length))
        if w.length <= PATH_LONGEST and (e.near_end == nil or distance(last, b) < distance(e.near_end :: Point, b)) then
            e.near_end = last
        end
    else
        log(string.format("approach point %d: %s", e.ci, state))
    end
    next_goal(e, what)
    if e.ci > APPROACH_FRONT and e.near_end ~= nil then
        e.ci = #e.cands + 1
    end
end

-- The goal's spot is someone else's: another spot of the lot that is free, else the net (phone, then what the game has free
-- near by). The point behind the house is no way out here: on open grounds it is the taken spot itself.
local SPOT_LOOK, SPOT_ASIDE = 6, 3
local function spot_taken(e: Leaving, fp: Point): boolean
    local goals = e.goals :: { Goal }
    local g = goals[e.ci]
    local s = if g ~= nil then g.spot else nil
    if s == nil or not Scen.taken(e.ped, s :: Drops.Spot) then
        return false
    end
    table.remove(goals, e.ci)
    Walk.forget(e.ped)
    if e.phase == "spot_start" then
        call("TASK::CLEAR_PED_TASKS", "h,b->", e.ped, false)
    end
    for i, o in goals do
        if o.spot ~= nil and not Scen.taken(e.ped, o.spot :: Drops.Spot) then
            log(string.format("spot %08X is taken: to another one", (s :: Drops.Spot).scenario))
            e.ci, e.ask, e.ask_t, e.cleared_ci, e.phase = i, nil, 0, nil, "yard_plan"
            return true
        end
    end
    e.why = string.format("spot %08X taken", (s :: Drops.Spot).scenario)
    into_net(e, distance(fp, s :: Drops.Spot) < SPOT_ASIDE)
    return true
end

-- A house without a door: the foot path search to each goal in turn (spots, then the back); the first path that ends
-- at its goal is the walk.
local function yard_plan_tick(e: Leaving, dt: number)
    local fp = if e.pre then e.from else position(e.ped)
    local goals = e.goals :: { Goal }
    if fp == nil then
        return
    end
    if e.ask == nil then
        if e.ci > #goals then
            linger(e, "no walk to a spot on the lot or behind the house")
            return
        end
        local g = goals[e.ci]
        if g.spot ~= nil and not g.looked then
            g.looked = true
            local s = g.spot :: Drops.Spot
            local on = if Scen.on_foot(s.scenario) then Clear.stands_on(s) else nil
            if on ~= nil then
                local other = #goals > e.ci + 1
                log(string.format("spot %08X: %s stands on it, %s", s.scenario, on :: string,
                    if other then "another one first" else "the fare stands beside it"))
                s.scenario, g.beside = Scen.standing(), true
                if other then
                    -- the back stays the last
                    table.remove(goals, e.ci)
                    table.insert(goals, #goals, g)
                    return
                end
            end
        end
        e.ask_t += dt
        e.ask = Nav.ask(fp :: Point, g.p)
        if e.ask == nil and e.ask_t > ASK_SECONDS then
            linger(e, "no foot path search")
        end
        return
    end
    local state, walk = Nav.read(e.ask :: number)
    if state == "pending" then
        return
    end
    e.ask = nil
    e.ask_t = 0
    local g = goals[e.ci]
    local what = if g.spot ~= nil then string.format("spot %08X", (g.spot :: Drops.Spot).scenario) else "back"
    local function fits(w: Nav.Walk): boolean
        local last = w.points[#w.points]
        return distance(last, g.p) <= (if g.spot ~= nil then SPOT_END elseif g.hand then HAND_END else BACK_END)
            and math.abs(last.z - g.p.z) <= YARD_RISE and w.length <= PATH_LONGEST
    end
    local found = if state == "found" then walk else nil
    local as_found = if found ~= nil and fits(found :: Nav.Walk) then nil else way_as_found(e, "house without a door, " .. what)
    if as_found ~= nil or found ~= nil then
        local w = (as_found or found) :: Nav.Walk
        local last = w.points[#w.points]
        local d = distance(last, g.p)
        if fits(w) then
            if as_found == nil and not clear_way(e, w, "house without a door, " .. what) then
                return
            end
            e.goal, e.target, e.path = g, last, w.points
            if g.spot ~= nil then
                Scen.ahead(e.ped, (g.spot :: Drops.Spot).scenario)
            end
            log(string.format("house without a door: walk to the %s, %.0f m (%d points, ends %.1f m from it)", what,
                w.length, #w.points, d))
            if e.out_at ~= nil then
                if Walk.start(e.ped, last, 0.5, false, APPROACH_RISE) then
                    e.phase = "yard_walk"
                else
                    linger(e, "no walk could be given")
                end
            else
                e.phase = "yard_ready"
            end
            return
        end
        log(string.format("house without a door, %s: path ends %.1f m from it, %+.1f m, %.0f m long", what, d,
            last.z - g.p.z, w.length))
        if e.near_end == nil or d < distance(e.near_end :: Point, g.p) then
            e.near_end = last
        end
    else
        log(string.format("house without a door, %s: %s", what, state))
    end
    next_goal(e, "house without a door, " .. what)
end

-- Out of the player's view: off screen, or (only near the back point, where the house stands between) occluded.
-- On the way (not yet behind the house or waiting), a fare out of view is gone only this far from the player: one
-- vanished mid car park when the camera turned away for a moment.
local WALK_GONE_DISTANCE = 60
local function far_off(here: Point?, fp: Point?): boolean
    return here ~= nil and fp ~= nil and distance(here :: Point, fp :: Point) >= WALK_GONE_DISTANCE
end

-- Within SIGHT and inside the rendered camera's view (a cone over the picture's diagonal, 16:9, VIEW_MARGIN wider).
-- IS_ENTITY_ON_SCREEN alone said "off screen" for a fare waiting in plain view (Grassrivers Center, 12-14).
local VIEW_MARGIN = math.rad(10)
local function in_view_cone(p: Point): boolean
    local okc, cx, cy, cz = call("CAMERA::GET_FINAL_RENDERED_CAM_COORD", "->v3")
    local okr, rx, _, rz = call("CAMERA::GET_FINAL_RENDERED_CAM_ROT", "i32->v3", 2)
    local okf, fov = call("CAMERA::GET_FINAL_RENDERED_CAM_FOV", "->f32")
    if not (okc and okr and okf) or type(cx) ~= "number" or type(cy) ~= "number" or type(cz) ~= "number"
        or type(rx) ~= "number" or type(rz) ~= "number" or type(fov) ~= "number" then
        return false
    end
    local dx, dy, dz = p.x - cx, p.y - cy, p.z - cz
    local d = math.sqrt(dx * dx + dy * dy + dz * dz)
    if d > SIGHT then
        return false
    end
    if d < 2 then
        return true
    end
    local fx, fy, fz = -math.sin(rz) * math.cos(rx), math.cos(rz) * math.cos(rx), math.sin(rx)
    local tv = math.tan(math.rad(fov) / 2)
    local half = math.atan(math.sqrt(tv * tv * (1 + (16 / 9) ^ 2))) + VIEW_MARGIN
    return (dx * fx + dy * fy + dz * fz) / d >= math.cos(half)
end

local function off_screen(e: Leaving, fp: Point?): boolean
    local oks, on = call("ENTITY::IS_ENTITY_ON_SCREEN", "h->b", e.ped)
    if not (oks and on == false) then
        return false
    end
    if fp ~= nil and in_view_cone(fp :: Point) then
        if not e.coned then
            e.coned = true
            log("fare off screen by the game but in the camera's view: stays")
        end
        return false
    end
    return true
end

local function out_of_view(e: Leaving, fp: Point?): (boolean, string)
    if off_screen(e, fp) then
        return true, "off screen"
    end
    local goal = e.goal
    if fp ~= nil and goal ~= nil and distance(fp :: Point, goal.p) <= BACK_OCCLUDED then
        local oko, occ = call("ENTITY::IS_ENTITY_OCCLUDED", "h->b", e.ped)
        if oko and occ == true then
            return true, "occluded"
        end
    end
    return false, ""
end

-- At a spot: its scenario, checked for SPOT_CHECK seconds before it counts as not started (the game takes 5-7).
local SPOT_CHECK, SPOT_POLL = 15, 0.5
local function spot_scenario(e: Leaving)
    local s = e.spot :: Drops.Spot
    local ok: boolean
    if e.beside then
        call("TASK::CLEAR_PED_TASKS", "h,b->", e.ped, false)
        ok = Scen.here(e.ped, s.scenario, math.rad(s.heading))
    else
        ok = Scen.at(e.ped, s.scenario, s, math.rad(s.heading))
    end
    log(string.format("fare %s the spot: scenario %08X started (%s, %s)", if e.beside then "beside" else "at", s.scenario, tostring(ok),
        Scen.state(e.ped, s.scenario)))
    e.phase, e.hidden, e.ask_t = "spot_start", 0, 0
end

local function at_spot(e: Leaving, s: Drops.Spot)
    Walk.forget(e.ped)
    e.spot = s
    e.beside = e.goal ~= nil and (e.goal :: Goal).beside
    spot_scenario(e)
end

-- Where the fare stands and faces against the spot (GET_ENTITY_HEADING is in radians): checks the spot data's heading.
local function on_spot(ped: string, s: Drops.Spot): string
    local p = position(ped)
    local okh, h = call("ENTITY::GET_ENTITY_HEADING", "h->f32", ped)
    local deg = if okh and type(h) == "number" then math.deg(h) % 360 else -1
    return string.format("%.1f m from the spot, facing %.0f deg, spot %d deg", if p ~= nil then distance(p, s) else -1,
        deg, s.heading)
end

local function spot_check(e: Leaving, dt: number)
    e.hidden += dt
    e.ask_t += dt
    if e.ask_t < SPOT_POLL then
        return
    end
    e.ask_t = 0
    local yes, how = Scen.running(e.ped)
    if yes then
        local s = e.spot :: Drops.Spot
        log(string.format("fare in the scenario after %.1f s (%s); %s", e.hidden, how, on_spot(e.ped, s)))
        e.phase, e.hidden, e.ask_t, e.spot_at = "spot", 0, 0, e.t
        return
    end
    if e.hidden < SPOT_CHECK then
        return
    end
    -- no scenario: something to do standing right there, then behind the house instead (the back is the last goal)
    local s = e.spot :: Drops.Spot
    if not e.other_tried then
        e.other_tried, e.beside = true, true
        local other = Scen.standing(s.scenario)
        log(string.format("scenario %08X did not start: %08X where they stand", s.scenario, other))
        s.scenario = other
        spot_scenario(e)
        return
    end
    local goals = e.goals :: { Goal }
    log(string.format("fare not in the scenario after %.1f s (%s): goes behind the house", e.hidden, how))
    e.ci, e.ask, e.ask_t, e.hidden = #goals, nil, 0, 0
    e.phase = "yard_plan"
end

-- At the spot, doing what it is for: ours until the player is gone (left to the game at once, one had walked 27 m off
-- within 30 s), then the game's like any walker. True once let go.
local function spot_tick(e: Leaving, dt: number, gone: boolean): boolean
    e.hidden = if gone then e.hidden + dt else 0
    if e.hidden >= HIDDEN_SECONDS then
        log(string.format("fare left at the spot %.0f s after the start, the player is gone", e.t - (e.spot_at or e.t)))
        let_go(e.ped)
        table.insert(watched, { ped = e.ped, t = 0, d = -1, spot = e.spot :: Drops.Spot })
        return true
    end
    e.ask_t += dt
    if e.ask_t >= SPOT_CHECK then
        e.ask_t = 0
        local yes, how = Scen.running(e.ped)
        if not yes then
            log(string.format("the scenario ended %.0f s after the start (%s): again", e.t - (e.spot_at or e.t), how))
            spot_scenario(e)
        end
    end
    return false
end

-- Fares left to the game at a spot: logs whether the scenario runs and when the game clears them away.
local watch_t = 0
local function watch_tick(dt: number)
    if #watched == 0 then
        watch_t = 0
        return
    end
    watch_t += dt
    if watch_t < 1 then
        return
    end
    local step = watch_t
    watch_t = 0
    local player = H.player_ped()
    local pp = if player ~= nil then position(player) else nil
    for i = #watched, 1, -1 do
        local w = watched[i]
        w.t += step
        if not exists(w.ped) then
            log(string.format("fare left at a spot: cleared away by the game after %.0f s, %.0f m from the player",
                w.t, w.d))
            table.remove(watched, i)
            continue
        end
        local fp = position(w.ped)
        if fp ~= nil and pp ~= nil then
            w.d = distance(fp, pp)
        end
        if w.scenario == nil and w.t >= 30 then
            local ok, using = call("PED::IS_PED_USING_ANY_SCENARIO", "h,b->b", w.ped, false)
            w.scenario = ok and using == true
            log(string.format("fare left at a spot: still in the scenario after 30 s: %s; %s", tostring(w.scenario),
                on_spot(w.ped, w.spot)))
        end
        if w.t >= WATCH_SECONDS then
            log(string.format("fare left at a spot: still there after %.0f s, %.0f m from the player", w.t, w.d))
            table.remove(watched, i)
        end
    end
end

-- Danger near a fare on foot after the ride (user 12-15: one walked on unmoved through a shoot-out and was run over):
-- shots, an explosion, a fight, read off the people around. Someone who only runs away is none (user 12-18: that ended
-- three rides in some 25, seconds after the fare appeared). The fare is then let go and reacts as any passer-by; the
-- calm they keep while leaving is only against attacking the player (12-10).
local DANGER_RANGE = 40
M.DANGER_EVERY = 0.5
-- IS_PED_IN_COMBAT with nobody named: in combat with anyone, as the game's scripts ask it (131 of 135 calls)
local NOBODY = string.rep("\0", 16)
local danger_t = 0
function M.danger(p: Point, player: string?): string?
    local okx, boom = call("FIRE::IS_EXPLOSION_IN_SPHERE", "i32,v3,f32->b", -1, p.x, p.y, p.z, DANGER_RANGE)
    if okx and boom == true then
        return "an explosion"
    end
    local pp = if player ~= nil then position(player :: string) else nil
    if pp ~= nil and distance(pp :: Point, p) <= DANGER_RANGE then
        local oks, shooting = call("PED::IS_PED_SHOOTING", "h->b", player)
        if oks and shooting == true then
            return "the player shooting"
        end
        local okm, melee = call("PED::IS_PED_IN_MELEE_COMBAT", "h->b", player)
        if okm and melee == true then
            return "the player fighting"
        end
    end
    -- asked twice a second: two calls a person, who it is only of the few who shoot or fight
    for _, ped in Peds.scan(p.x, p.y, p.z, DANGER_RANGE, Peds.PED_TYPE).handles do
        local oks, shooting = call("PED::IS_PED_SHOOTING", "h->b", ped)
        local okc, fighting = call("PED::IS_PED_IN_COMBAT", "h,h->b", ped, NOBODY)
        if ((oks and shooting == true) or (okc and fighting == true)) and Peds.ordinary(ped, true) then
            return if oks and shooting == true then "someone shooting" else "someone fighting"
        end
    end
    return nil
end

-- What was planned for a fare who leaves in another way.
local function unplan(ped: string)
    local e, at = leaving_of(ped)
    if e ~= nil then
        Nav.drop(e.ask)
        Inside.drop(e.inside)
        table.remove(leaving, at)
    end
    Walk.forget(ped)
    unwaiting[ped] = nil
end

-- Out of our hands, to react to the danger as the game's people do.
function M.flee(ped: string)
    unplan(ped)
    call("TASK::CLEAR_PED_TASKS", "h,b->", ped, false)
    let_go(ped)
end

-- Dead, or gone from the world: the body is the game's again (kept as ours it lay there for good).
function M.lost(ped: string)
    unplan(ped)
    if exists(ped) then
        let_go(ped)
    else
        Mind.forget(ped)
    end
end

-- Dragged out of the cab by the driver (user 12-18: such a fare stood by, their events blocked, and got in again 16 s
-- later as if nothing had happened). Never a passenger again: once on their feet they get away, face the driver, or
-- fight for the car and drive off in it (ober_mind).
function M.dragged(ped: string, cab: string?)
    if not exists(ped) then
        return
    end
    unplan(ped)
    local e = new_leaving(ped, cab, nil, nil, nil, false)
    e.phase, e.why, e.stranded = "dragged", nil, true
    table.insert(leaving, e)
end

-- On their feet this long before they act (a task given while they are pulled or lie there is lost); acted on at the
-- latest after DRAGGED_LIMIT, and a pull that never ended outside ends by their own getting out then.
local DRAGGED_UP, DRAGGED_LIMIT = 0.5, 10
local function dragged_tick(e: Leaving, dt: number): boolean
    local okj, pulled = call("PED::IS_PED_BEING_JACKED", "h->b", e.ped)
    local okr, down = call("PED::IS_PED_RAGDOLL", "h->b", e.ped)
    e.up = if (okj and pulled == true) or (okr and down == true) then 0 else (e.up or 0) + dt
    if (e.up :: number) < DRAGGED_UP and e.t - (e.out_at or e.t) < DRAGGED_LIMIT then
        return false
    end
    Mind.itself(e.ped)
    local answer = Mind.dragged(e.ped)
    if answer == "confront" and Mind.confront(e.ped) then
        e.phase, e.calm, e.since = "confront", 0, e.t
        return false
    end
    if answer == "car" and e.cab ~= nil and exists(e.cab) then
        Mind.fight(e.ped)
        e.phase, e.since, e.wheel_at = "car", e.t, nil
        log("fare fights the driver for the cab")
        return false
    end
    Mind.flee(e.ped)
    log(string.format("fare gets away from the driver %.0f s after being dragged out: the game's from now on", e.t))
    let_go(e.ped)
    return true
end

-- They fight this long, then go for the wheel; at once when the driver sits there (they pull them out in turn) or is
-- this far from the cab. With the cab this far away, or after CAR_LIMIT, there is nothing to fight for. The drive is
-- the game's own pair of speed and flags for someone who takes a car at the roadside.
local CAR_FIGHT, CAR_FREE, CAR_LOST, CAR_LIMIT = 8, 6, 40, 45
-- Beaten off (knocked down, pushed from the door) their task is gone: one stood by the cab for 33 s until the limit
-- (user 12-18). Standing still, not fighting and not getting in for this long, they make their next move: the wheel
-- once more, and beaten off again they run.
local CAR_IDLE, CAR_TRIES = 1.5, 2
local function to_the_wheel(e: Leaving, cab: string)
    e.wheel_at, e.tries, e.idle = e.t, (e.tries or 0) + 1, 0
    call("TASK::TASK_ENTER_VEHICLE", "h,h,i32,i32,f32,i32->", e.ped, cab, 20000, -1, 2.0, 0)
    call("PED::SET_PED_KEEP_TASK", "h,b->", e.ped, true)
end

local function car_tick(e: Leaving, fp: Point?, here: Point?, dt: number): boolean
    local cab = e.cab :: string
    local cp = if exists(cab) then position(cab) else nil
    local fought = e.t - (e.since or e.t)
    if fp == nil or cp == nil or distance(fp :: Point, cp :: Point) > CAR_LOST or fought > CAR_LIMIT then
        log(string.format("fare without the cab after %.0f s (%s): the game's from now on", fought,
            if fought > CAR_LIMIT then "never at the wheel" else "it is gone"))
        let_go(e.ped)
        return true
    end
    local okd, driver = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", cab, -1)
    if okd and driver == e.ped then
        call("TASK::TASK_VEHICLE_DRIVE_WANDER", "h,h,f32,i32,b->", e.ped, cab, 50.0, 1065091, false)
        call("PED::SET_PED_KEEP_TASK", "h,b->", e.ped, true)
        log(string.format("fare drives off in the cab %.0f s after being dragged out: the game's from now on", e.t))
        let_go(e.ped)
        return true
    end
    local player = H.player_ped()
    local okr, down = call("PED::IS_PED_RAGDOLL", "h->b", e.ped)
    local okc, fighting = call("PED::IS_PED_IN_COMBAT", "h,h->b", e.ped, player or e.ped)
    local okb, boarding = call("PED::IS_PED_IN_VEHICLE", "h,h,b,b,b->b", e.ped, cab, true, false, false)
    local okv, v = call("ENTITY::GET_ENTITY_SPEED", "h->f32", e.ped)
    local busy = (okr and down == true) or (okc and fighting == true) or (okb and boarding == true)
        or (okv and type(v) == "number" and v > 0.5)
    e.idle = if busy then 0 else (e.idle or 0) + dt
    if e.wheel_at == nil then
        local at_wheel = okd and player ~= nil and driver == player
        local away = here == nil or distance(here :: Point, cp :: Point) > CAR_FREE
        local over = (e.idle :: number) >= CAR_IDLE
        if at_wheel or away or over or fought > CAR_FIGHT then
            to_the_wheel(e, cab)
            log(string.format("fare goes for the wheel after %.0f s of the fight (%s)", fought,
                if at_wheel then "the driver sits there" elseif away then "the driver is away from the cab"
                elseif over then "the fight is over" else "long enough"))
        end
    elseif (e.idle :: number) >= CAR_IDLE then
        if (e.tries or 1) < CAR_TRIES then
            to_the_wheel(e, cab)
            log(string.format("fare goes for the wheel again (try %d), beaten off the first time", e.tries or 0))
        else
            Mind.flee(e.ped)
            log(string.format("fare beaten off the cab %d times, %.0f s after being dragged out: gets away, the game's from now on",
                e.tries or 0, e.t))
            let_go(e.ped)
            return true
        end
    end
    return false
end

local function net_end(e: Leaving, how: string)
    if e.net ~= nil and e.phase == "net" then
        Net.ended(e.net :: Net.Net, how)
    end
    e.net = nil
end

-- A fare planned anew from where they stand: to the door, or to a spot of the lot.
local function from_here(e: Leaving, fp: Point)
    e.ci, e.ask, e.ask_t, e.target, e.near_end, e.cleared_ci = 1, nil, 0, nil, nil, nil
    if e.door ~= nil then
        e.cands, e.base, e.nx, e.ny, e.csides = approach_points(e.door :: Point, fp)
        e.phase = "plan"
    elseif e.goals ~= nil then
        e.phase = "yard_plan"
    else
        linger(e, e.why or "no door to go in by")
    end
end

-- The player pushed them or stays at their heels. True when they are the game's from now on.
local function pressed(e: Leaving, how: string): boolean
    local own = e.home == true
    if e.net ~= nil and e.phase == "net" then
        Net.nudge(e.net :: Net.Net)
    end
    -- already hurrying in: only a push stops them
    if not Mind.enough(e.ped, how, own) or (e.hurried and how == "followed") then
        return false
    end
    local answer = Mind.answer(e.ped, own)
    if answer == "avoid" and own and e.phase == "walk" and not e.hurried and e.target ~= nil then
        e.hurried = true
        log("fare hurries in")
        Walk.start(e.ped, e.target :: Point, 0.5, false, APPROACH_RISE, 2)
        return false
    end
    Walk.forget(e.ped)
    Nav.drop(e.ask)
    Inside.drop(e.inside)
    e.ask = nil
    net_end(e, answer)
    call("TASK::CLEAR_PED_TASKS", "h,b->", e.ped, false)
    if answer == "confront" and Mind.confront(e.ped) then
        e.phase, e.calm, e.since = "confront", 0, e.t
        return false
    end
    Mind.flee(e.ped)
    log(string.format("fare gets away from the player after %.0f s: the game's from now on", e.t))
    let_go(e.ped)
    return true
end

-- Face to face with the player until they leave them alone, then on where they were going. True when let go.
local CONFRONT_FAR, CONFRONT_CALM, CONFRONT_LIMIT = 15, 3, 60
local function confront_tick(e: Leaving, fp: Point?, here: Point?, dt: number): boolean
    local far = fp == nil or here == nil or distance(here :: Point, fp :: Point) > CONFRONT_FAR
    e.calm = if far then (e.calm or 0) + dt else 0
    if (e.calm :: number) > CONFRONT_CALM and fp ~= nil then
        log(string.format("fare left alone after %.0f s: on their way again", e.t - (e.since or e.t)))
        call("TASK::CLEAR_PED_TASKS", "h,b->", e.ped, false)
        from_here(e, fp :: Point)
        return false
    end
    if e.t - (e.since or e.t) > CONFRONT_LIMIT then
        log("fare still at it with the player: the game's from now on")
        let_go(e.ped)
        return true
    end
    return false
end

function M.tick(dt: number)
    local player = H.player_ped()
    local here = if player ~= nil then position(player) else nil
    watch_tick(dt)
    Scen.tick()
    danger_t += dt
    local look = danger_t >= M.DANGER_EVERY
    if look then
        danger_t = 0
    end
    for i = #leaving, 1, -1 do
        local e = leaving[i]
        e.t += dt
        if not exists(e.ped) then
            Walk.forget(e.ped)
            Nav.drop(e.ask)
            Inside.drop(e.inside)
            table.remove(leaving, i)
            continue
        end
        if e.pre then
            if e.phase == "plan" then
                plan_tick(e, dt)
            elseif e.phase == "yard_plan" then
                yard_plan_tick(e, dt)
            end
            continue
        end
        shop_look(e, dt)
        -- out = no longer in the car at all (a task given during the exit animation would cut it off)
        local inside = false
        if e.cab ~= nil and exists(e.cab) then
            local oki, s = call("PED::IS_PED_IN_VEHICLE", "h,h,b,b,b->b", e.ped, e.cab :: string, false, false, false)
            inside = oki and s == true
        end
        if not inside and e.out_at == nil then
            e.out_at = e.t
            Mind.loose(e.ped)
            if e.cab ~= nil and exists(e.cab) then
                M.shut_doors(e.cab :: string)
            end
            if e.phase == "ready" then
                start_walk(e)
            elseif e.phase == "yard_ready" then
                if Walk.start(e.ped, e.target :: Point, 0.5, false, APPROACH_RISE) then
                    e.phase = "yard_walk"
                else
                    linger(e, "no walk could be given")
                end
            elseif e.phase == "no_way" then
                linger(e, e.why or "no walk to the door")
            end
        end
        if e.phase == "dragged" and e.out_at == nil and e.t > DRAGGED_LIMIT and not e.told_out and e.cab ~= nil then
            e.told_out = true
            log(string.format("dragged, but still in the cab after %d s: told to get out", DRAGGED_LIMIT))
            call("TASK::TASK_LEAVE_VEHICLE", "h,h,i32,u64,u64,u64,i32->", e.ped, e.cab :: string, 0, 0, 0, 0, 0)
        end
        local theirs = e.phase == "dragged" or e.phase == "car"
        if e.out_at ~= nil and not theirs and e.phase ~= "enter" and e.phase ~= "confront" and e.phase ~= "wander" then
            local pp = position(e.ped)
            local how = if pp ~= nil then Mind.pressed(e.ped, pp :: Point, dt, e.home == true) else nil
            if how ~= nil and pressed(e, how :: string) then
                table.remove(leaving, i)
                continue
            end
        end
        if look and e.out_at ~= nil and not theirs then
            local busy = Mind.busy(e.ped)
            if busy ~= nil then
                log(string.format("fare %s by themselves (%s after %.0f s): the game's from now on", busy :: string, e.phase,
                    e.t))
                net_end(e, busy :: string)
                Walk.forget(e.ped)
                Nav.drop(e.ask)
                Inside.drop(e.inside)
                let_go(e.ped)
                table.remove(leaving, i)
                continue
            end
            local dp = position(e.ped)
            local why = if dp ~= nil then M.danger(dp :: Point, player) else nil
            if why ~= nil then
                log(string.format("danger near the fare (%s, %s after %.0f s): let go, reacts as any passer-by", why,
                    e.phase, e.t))
                M.flee(e.ped)
                continue
            end
        end
        if e.phase == "plan" then
            plan_tick(e, dt)
            continue
        end
        if e.phase == "yard_plan" then
            yard_plan_tick(e, dt)
            continue
        end
        if e.out_at == nil then
            continue
        end
        local fp = position(e.ped)
        local seen = here ~= nil and fp ~= nil and distance(here, fp) <= SIGHT
        if e.phase == "confront" then
            if confront_tick(e, fp, here, dt) then
                table.remove(leaving, i)
            end
            continue
        end
        if e.phase == "dragged" or e.phase == "car" then
            if (if e.phase == "dragged" then dragged_tick(e, dt) else car_tick(e, fp, here, dt)) then
                table.remove(leaving, i)
            end
            continue
        end
        if e.phase == "strand" then
            strand_tick(e, dt)
            continue
        end
        if e.phase == "spot_start" then
            -- the action takes 5 to 10 s to start: someone of the game's may step onto the spot meanwhile (12-17, Fort Acid)
            if fp ~= nil and not e.beside and e.ask_t + dt >= SPOT_POLL and not Scen.running(e.ped) and spot_taken(e, fp :: Point) then
                continue
            end
            spot_check(e, dt)
            continue
        end
        if e.phase == "spot" then
            if spot_tick(e, dt, not seen or (off_screen(e, fp) and far_off(here, fp))) then
                table.remove(leaving, i)
            end
            continue
        end
        if e.phase == "yard_walk" or e.phase == "behind" then
            local g = e.goal :: Goal
            if g.spot == nil then
                local hid, how = out_of_view(e, fp)
                e.hidden = if hid then e.hidden + dt else 0
                if (e.hidden >= HIDDEN_SECONDS and (e.phase == "behind" or far_off(here, fp))) or not seen then
                    log(string.format("fare gone behind the house after %.0f s (%s, %s)", e.t,
                        if seen then how else "far from the player", e.phase))
                    gone_in(e)
                    table.remove(leaving, i)
                    continue
                end
            elseif not seen then
                log(string.format("fare gone on the way to the spot after %.0f s (far from the player)", e.t))
                gone_in(e)
                table.remove(leaving, i)
                continue
            end
            if e.phase == "yard_walk" then
                e.ask_t += dt
                if g.spot ~= nil and fp ~= nil and e.ask_t >= SPOT_POLL and distance(fp :: Point, g.p) <= SPOT_LOOK then
                    e.ask_t = 0
                    if spot_taken(e, fp :: Point) then
                        continue
                    end
                end
                local state = Walk.tick(e.ped, dt)
                if state == "there" or state == "stuck" then
                    local short = if fp ~= nil then distance(fp :: Point, g.p) else -1
                    if g.spot ~= nil then
                        log(string.format("walk to the spot: %s, %.1f m from it", state, short))
                        if fp ~= nil and spot_taken(e, fp :: Point) then
                            continue
                        end
                        at_spot(e, g.spot :: Drops.Spot)
                    else
                        e.phase = "behind"
                        -- doing something there, as fares waiting by the road do (pacing looked like standing about)
                        local okh, h = call("ENTITY::GET_ENTITY_HEADING", "h->f32", e.ped)
                        local sc = Scen.standing()
                        local ok = Scen.here(e.ped, sc, if okh and type(h) == "number" then h else 0)
                        log(string.format("fare behind the house (%s, %.1f m from the back point, scenario %08X: %s): "
                            .. "stays until out of view", state, short, sc, tostring(ok)))
                    end
                end
            end
            continue
        end
        if e.phase == "enter" then
            enter_tick(e, fp, dt)
            continue
        end
        if e.phase == "inside" then
            local oko, occ = call("ENTITY::IS_ENTITY_OCCLUDED", "h->b", e.ped)
            local how = if not seen or fp == nil then "far from the player"
                else Inside.tick(e.ped, e.inside :: Inside.Inside, fp :: Point, dt, (oko and occ == true) or off_screen(e, fp),
                    if here ~= nil then distance(here, fp) else SIGHT)
            if how ~= nil then
                log(string.format("fare gone inside after %.0f s (%s)", e.t, how))
                gone_in(e)
                table.remove(leaving, i)
            end
            continue
        end
        if e.phase == "walk" then
            local state = Walk.tick(e.ped, dt)
            if state == "there" and seen and fp ~= nil and e.door ~= nil and begin_enter(e, fp :: Point) then
                e.phase = "enter"
                continue
            end
            if state == "there" and seen then
                log(string.format("fare at the door after %.0f s, does not go in", e.t))
                e.why = e.why or "no door object to go in by"
                wait_at(e)
            elseif not seen then
                log(string.format("fare went in after %.0f s (out of sight)", e.t))
                gone_in(e)
                table.remove(leaving, i)
            elseif state == "stuck" and e.ahead and fp ~= nil and e.door ~= nil then
                -- planned from the stop, not from where the fare got out: once more from here
                e.ahead = nil
                from_here(e, fp :: Point)
                log("walk planned ahead does not go from here: planned again from the fare")
            elseif state == "stuck" then
                linger(e, string.format("walk to the door ended %.0f m short", if fp ~= nil and e.target ~= nil
                    then distance(fp :: Point, e.target :: Point) else -1))
            end
            continue
        end
        if e.phase == "wait_plan" then
            wait_plan_tick(e, dt)
        end
        if e.phase == "net" and fp ~= nil then
            local n = e.net :: Net.Net
            local what = Net.tick(e.ped, n, fp :: Point, dt, here)
            if what == "door" then
                Walk.forget(e.ped)
                call("TASK::CLEAR_PED_TASKS", "h,b->", e.ped, false)
                if begin_enter(e, fp :: Point) then
                    e.phase = "enter"
                    continue
                end
                wait_at(e)
            elseif what == "walk off" then
                Net.ended(n, "walks off")
                wander(e)
                continue
            end
        end
        if e.phase == "wait_plan" or e.phase == "wait_walk" or e.phase == "net" then
            if e.phase == "wait_walk" then
                local state = Walk.tick(e.ped, dt)
                if state == "there" or state == "stuck" then
                    into_net(e, false)
                end
            end
            e.hidden = if off_screen(e, fp) then e.hidden + dt else 0
            if (e.hidden >= HIDDEN_SECONDS and (e.phase == "net" or far_off(here, fp))) or not seen then
                if e.phase == "net" and e.net ~= nil then
                    Net.ended(e.net :: Net.Net, "out of view, " .. (e.net :: Net.Net).step)
                end
                log(string.format("fare gone out of view after %.0f s (%s)", e.t, e.phase))
                gone_in(e)
                table.remove(leaving, i)
            end
            continue
        end
        local far = here ~= nil and fp ~= nil and distance(here, fp) > CALM_DISTANCE
        if far or e.t > CALM_SECONDS then
            local okc, fighting = call("PED::IS_PED_IN_COMBAT", "h,h->b", e.ped, player or e.ped)
            log(string.format("fare let go after %.0f s (in combat with the player: %s)", e.t, tostring(okc and fighting)))
            let_go(e.ped)
            table.remove(leaving, i)
        end
    end
    Clear.prune(function(owner: string): boolean
        return leaving_of(owner) ~= nil or string.sub(owner, 1, 7) == "pickup "
    end)
end

-- How many fares are on foot after their ride, for the log.
function M.on_foot(): number
    return #leaving
end

-- Script unload: every fare still leaving becomes an ordinary ped.
function M.let_all_go()
    for _, e in leaving do
        Walk.forget(e.ped)
        Nav.drop(e.ask)
        Inside.drop(e.inside)
        pcall(let_go, e.ped)
    end
    leaving = {}
    watched = {}
    Clear.release_all()
    Scen.release()
end

return M
