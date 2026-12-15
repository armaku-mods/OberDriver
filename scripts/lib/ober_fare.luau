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
local call, log, distance, position, exists, handle_buffer = U.call, U.log, U.distance, U.position, U.exists,
    U.handle_buffer

local M = {}

type Point = { x: number, y: number, z: number }

-- Passenger doors (0 front left, 1 front right, 2 rear left, 3 rear right).
M.PASSENGER_DOORS = { 1, 2, 3 }

-- Out of a waiting scenario (the phone) before the walk or the enter task, its exit played out: a walk given at once
-- cut it (the fare put the phone away, took it out again and kept it into the car, 12-14). True once out.
local unwaiting: { [string]: number } = {}
local UNWAIT_LIMIT = 3
function M.unwait(ped: string): boolean
    local ok, using = call("PED::IS_PED_USING_ANY_SCENARIO", "h,b->b", ped, false)
    local since = unwaiting[ped]
    if not (ok and using) then
        if since ~= nil then
            unwaiting[ped] = nil
            log(string.format("fare out of the waiting scenario after %.1f s", U.clock - since))
        end
        return true
    end
    if since == nil then
        unwaiting[ped] = U.clock
        call("TASK::CLEAR_PED_TASKS", "h,b->", ped, false)
        return false
    end
    if U.clock - since > UNWAIT_LIMIT then
        unwaiting[ped] = nil
        log(string.format("fare still in the waiting scenario after %.0f s: on", UNWAIT_LIMIT))
        return true
    end
    return false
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
-- and looks at the player. Returns its name.
local PHONE = 0xA98783F1 -- stand_cellphone
function M.wait(ped: string): string
    local player = H.player_ped()
    local how = "still"
    local u = math.random()
    local at, pp = position(ped), if player ~= nil then position(player) else nil
    if u < 0.35 and at ~= nil then
        local h = if pp ~= nil then math.atan2(-((pp :: Point).x - (at :: Point).x), (pp :: Point).y - (at :: Point).y)
            else 0
        local ok = call("TASK::TASK_START_SCENARIO_IN_PLACE_HASH", "h,u32,i32,b,u32,f32,b->", ped, PHONE, -1, true, 0, h,
            false)
        if ok then
            return "on the phone"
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
-- "wait_walk", "waiting" (no walk to the door or the yard: waits at a place off the road until out of view; "no_way"
-- until out of the car), "wander" (no such place: walks off as a pedestrian).
-- A house without a door (`yard`): "yard_plan" (the walk to a spot on the lot or behind the house is searched),
-- "yard_walk", "behind" (at the back of the house). `goals` in turn: the lot's spots in random order, then the back.
type Goal = { p: Point, spot: Drops.Spot? }
type Leaving = { ped: string, cab: string?, t: number, out_at: number?, door: Point?, phase: string,
    cands: { Point }, ci: number, ask: number?, ask_t: number, target: Point?, entering: Enter?, hidden: number,
    why: string?, base: Point?, nx: number, ny: number, near_end: Point?, goals: { Goal }?, goal: Goal?,
    spot: Drops.Spot?, csides: { number }?, coned: boolean?, pre: boolean?, from: Point?, ahead: boolean?,
    clear_rounds: number?, cleared_ci: number? }
-- As the game's scripts do it: never a walk to a point off the nav mesh (the map's door point lies in the wall, and
-- the walk then never starts). The walk goes to the last point of a path from the game's foot path search to points
-- in front of the door (from its door object, else from the map's door toward the kerb): the search ends its path
-- on the nav mesh by itself (the nearest nav mesh point query found nothing at 6 of 8 doors). Only the last metres
-- through the doorway go straight. Barrels or crates on the doorstep take the points in front off the mesh: when
-- none of the first APPROACH_FRONT finds a path at all, points beside them and farther out (metres out, to the side).
-- A path that ends short of the door ends there for every point (one request a second: the fare would only stand).
-- The far side right after the front: a door can face away from the street (session 67: the house's door opened to
-- its yard, the points toward the fare lay indoors, the waiting walk then reached the yard side at once).
local APPROACH_STEPS = { { 1.0, 0 }, { 0.0, 0 }, { 2.0, 0 }, { 1.0, 0, -1 }, { 2.0, 0, -1 }, { 1.0, -1.5 }, { 1.0, 1.5 },
    { 3.0, 0 }, { 2.0, -1.5 }, { 2.0, 1.5 }, { 4.0, 0 } }
local APPROACH_FRONT = 3
-- No walk to the door, but its path ends this near it, level and off the road (in the courtyard of a block whose flat
-- doors lie on stairs and walkways the search does not climb): the fare goes there as behind a house, gone out of view.
local INSIDE_END = 12
local APPROACH_RISE, APPROACH_BEHIND = 1.5, -0.3
-- A path's end this near the door (on the nav mesh in front of it) is the goal.
local PATH_END_DOOR, PATH_LONGEST, ASK_SECONDS = 4, 120, 8
-- Waiting off the road (no walk to the door): gone once out of view this long.
local HIDDEN_SECONDS = 2
-- A house without a door: a path ending this near a spot (it sits on the nav mesh) or the back point (behind the
-- house, off the mesh where the lot's box ends) is the walk's goal; out of view behind the house, the fare is gone
-- (the player following finds nobody in the garden). Hidden counts as "occluded" only this near the back point.
local SPOT_END, BACK_END, YARD_RISE, BACK_OCCLUDED = 1.5, 8, 3, 10
-- A fare left to the game at a spot: whether and when the game clears them away, for the log only.
local WATCH_SECONDS = 600
type Watch = { ped: string, t: number, d: number, scenario: boolean?, spot: Drops.Spot }
local watched: { Watch } = {}
local leaving: { Leaving } = {}

local function let_go(ped: string)
    call("PED::SET_PED_CAN_RAGDOLL", "h,b->", ped, true)
    call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", ped, false)
    call("ENTITY::SET_PED_AS_NO_LONGER_NEEDED", "buf->", handle_buffer(ped))
end

local function gone_in(ped: string)
    Walk.forget(ped)
    call("ENTITY::DELETE_ENTITY", "buf->", handle_buffer(ped))
end

-- At the door: the door objects of the doorway (one leaf, or both of a double door). The game's own walk takes the
-- fare in, as any ped (they push a swing door open as they walk; the game knows the doorway on its nav mesh). Ours is
-- only which side is inside: away from the side the walk came from. Our own reading of the door (hinge, heading, leaf
-- width, which way it swings) put fares beside the doorway and swung doors toward them, again and again (12-14).
-- A locked door stays shut to a walking ped even once unlocked (12-13, 12-14): unlocked, the game opens it away from
-- the fare; shut and locked again after.
type Leaf = { id: string, unlocked: boolean }
type Enter = { leaves: { Leaf }, mid: Point, fx: number, fy: number, t: number, max_ratio: number, unlocked: boolean,
    indoor: boolean }
local ENTER_NEAR, PAIR_GAP, PAIR_ANGLE = 3.5, 3.2, math.rad(15)
local NAV_IN, NAV_SNAP, NAV_LIMIT = { 3, 5 }, 2.0, 15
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
            if (p.x - b.x) * fx + (p.y - b.y) * fy > 1.0 and math.abs(p.z - b.z) < 2 then
                return p
            end
        end
    end
    return { x = b.x + fx * NAV_IN[1], y = b.y + fy * NAV_IN[1], z = b.z }
end

local function begin_enter(e: Leaving, fp: Point): boolean
    local b = e.base
    if b == nil then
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
            l.unlocked = Doors.unlock(l.id)
            if not l.unlocked then
                log(string.format("door %s stays locked", l.id))
                return false
            end
            unlocked = true
            call("OBJECT::_SET_DOOR_RATIO_AWAY_FROM_POSITION", "u64,f32,b,v3,u8->", l.id, 1.0, false, fp.x, fp.y, fp.z,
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
        indoor = (doors[1].front or 0) ~= 0 or (doors[1].back or 0) ~= 0 }
    log(string.format("fare goes in by the game's own walk (%s; %s, %d of %d objects doors), to %.1f m inside",
        leaves[1].id, if unlocked then "unlocked by us, opened by the game away from the fare" else "not locked",
        #doors, objects, (target.x - b.x) * fx + (target.y - b.y) * fy))
    return true
end

-- Set once `wait_there` is defined (below): a fare at a door that did not let them in waits there.
local wait_at: (Leaving) -> () = nil :: any

-- Through the doorway: gone. Not through: waits at the door until out of view, as someone waiting to be let in (a
-- fare that vanished at a shut door was seen).
local function enter_done(e: Leaving, n: Enter, how: string, through: boolean?)
    log(string.format("fare %s after %.1f s (door ratio max %.2f)", how, n.t, n.max_ratio))
    if through then
        gone_in(e.ped)
    else
        wait_at(e)
    end
    if n.unlocked then
        for _, l in n.leaves do
            Doors.after(l.id, l.unlocked)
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

-- True once the fare is gone or waits at the door.
local function enter_tick(e: Leaving, fp: Point?, dt: number): boolean
    local n = e.entering :: Enter
    n.t += dt
    n.max_ratio = math.max(n.max_ratio, biggest_ratio(n.leaves))
    local state = Walk.tick(e.ped, dt)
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

local function new_leaving(fare: string, cab: string?, door: Point?, yard: Drops.Yard?, fp: Point?): Leaving
    local e: Leaving = { ped = fare, cab = cab, t = 0, out_at = nil, door = door,
        phase = if door ~= nil then "plan" else "no_way", cands = {}, ci = 1, ask_t = 0, hidden = 0,
        why = if door ~= nil then nil else "no door to go in by", nx = 0, ny = 0 }
    if door ~= nil and fp ~= nil then
        e.cands, e.base, e.nx, e.ny, e.csides = approach_points(door :: Point, fp :: Point)
    elseif yard ~= nil then
        local goals: { Goal } = {}
        for _, s in (yard :: Drops.Yard).spots do
            table.insert(goals, math.random(1, #goals + 1), { p = { x = s.x, y = s.y, z = s.z }, spot = s })
        end
        table.insert(goals, { p = (yard :: Drops.Yard).back })
        e.goals, e.phase, e.why = goals, "yard_plan", nil
    end
    return e
end

-- The walk to the door (or the yard) planned on the way in, from the stop, while the fare still rides: the game
-- answers one foot path search a second, and a fare stood 12 s by the cab while eleven points were asked (12-14).
function M.plan_ahead(fare: string, stop: Point, door: Point?, yard: Drops.Yard?)
    if leaving_of(fare) ~= nil or (door == nil and yard == nil) then
        return
    end
    local e = new_leaving(fare, nil, door, yard, stop)
    e.pre, e.from, e.ahead = true, stop, true
    table.insert(leaving, e)
    log("walk after the ride planned ahead from the stop")
end

-- The fare gets out (if still seated) and leaves; to `door` when given, else to the `yard` of a house without a
-- door when given. The walk is planned while they get out, unless it was planned ahead for the same door.
function M.release(fare: string, cab: string?, door: Point?, yard: Drops.Yard?)
    if not exists(fare) then
        return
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
            a.pre, a.cab, a.t = nil, cab, 0
            log("walk planned ahead: " .. a.phase)
            return
        end
        Walk.forget(fare)
        Nav.drop(a.ask)
        table.remove(leaving, at)
    end
    table.insert(leaving, new_leaving(fare, cab, door, yard, position(fare)))
end

-- No door, or no walk to the door or the yard: the fare goes to a walkable point off the road, toward the house
-- when one is found, and waits there doing something (phone, smoke, arms crossed) until out of view; never pacing
-- (pacing around a point by the kerb took fares onto the street). Candidates in turn: where the path toward the door
-- ended, a walkable point near the house, pavement near the fare; none reachable -> walks off as a pedestrian.
local WAITS = { 0xA98783F1, 0x53C5566F, 0x240964F6, 0xC6315488 } -- stand_cellphone, stand_smoke, armscrossed, wait
local WAIT_END = 3

local function off_road(q: Point): boolean
    local okr, road = call("PATH::IS_POINT_ON_ROAD", "v3->b", q.x, q.y, q.z)
    return not (okr and road == true)
end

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

local function wander(e: Leaving)
    e.phase = "wander"
    call("TASK::TASK_WANDER_STANDARD", "h,f32,i32->", e.ped, 10.0, 0)
    call("PED::SET_PED_KEEP_TASK", "h,b->", e.ped, true)
end

local function linger(e: Leaving, why: string)
    if e.out_at == nil then
        -- a task given during the exit animation would cut it off
        e.phase, e.why = "no_way", why
        return
    end
    Walk.forget(e.ped)
    local fp = position(e.ped)
    if fp == nil then
        wander(e)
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
        log("no place off the road to wait: the fare walks off")
        wander(e)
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
        e.clear_rounds = 0
    end
    if (e.clear_rounds or 0) >= CLEAR_ROUNDS or not Clear.look(e.ped, what, w.points) then
        return true
    end
    e.clear_rounds = (e.clear_rounds or 0) + 1
    e.cleared_ci = e.ci
    return false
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
            log("no walk to a place off the road: the fare walks off")
            wander(e)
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
    if state == "found" and walk ~= nil then
        local w = walk :: Nav.Walk
        local last = w.points[#w.points]
        if distance(last, c) <= WAIT_END and w.length <= PATH_LONGEST and off_road(last) then
            if not clear_way(e, w, "waiting place") then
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

-- Stands where they walked to, facing the house when known, doing something.
local function wait_there(e: Leaving)
    e.phase = "waiting"
    local fp, hp = position(e.ped), house_point(e)
    local h = 0
    if fp ~= nil and hp ~= nil then
        h = math.atan2(-((hp :: Point).x - (fp :: Point).x), (hp :: Point).y - (fp :: Point).y)
    end
    local s = WAITS[math.random(1, #WAITS)]
    local ok = call("TASK::TASK_START_SCENARIO_IN_PLACE_HASH", "h,u32,i32,b,u32,f32,b->", e.ped, s, -1, true, 0, h, false)
    call("PED::SET_PED_KEEP_TASK", "h,b->", e.ped, true)
    log(string.format("the fare waits there (scenario %08X: %s) until out of view", s, tostring(ok)))
end
wait_at = function(e: Leaving)
    e.hidden = 0
    wait_there(e)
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
    if state == "found" and walk ~= nil then
        local w = walk :: Nav.Walk
        local last = w.points[#w.points]
        local side = if e.csides ~= nil then (e.csides :: { number })[e.ci] or 1 else 1
        local ahead = ((last.x - b.x) * e.nx + (last.y - b.y) * e.ny) * side
        if distance(last, b) <= PATH_END_DOOR and math.abs(last.z - b.z) <= APPROACH_RISE and ahead >= APPROACH_BEHIND
            and w.length <= PATH_LONGEST then
            if not clear_way(e, w, string.format("approach point %d", e.ci)) then
                return
            end
            e.target = last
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
    next_goal(e, string.format("approach point %d", e.ci))
    if e.ci > APPROACH_FRONT and e.near_end ~= nil then
        e.ci = #e.cands + 1
    end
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
        e.ask_t += dt
        e.ask = Nav.ask(fp :: Point, goals[e.ci].p)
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
    if state == "found" and walk ~= nil then
        local w = walk :: Nav.Walk
        local last = w.points[#w.points]
        local d = distance(last, g.p)
        if d <= (if g.spot ~= nil then SPOT_END else BACK_END) and math.abs(last.z - g.p.z) <= YARD_RISE
            and w.length <= PATH_LONGEST then
            if not clear_way(e, w, "house without a door, " .. what) then
                return
            end
            e.goal, e.target = g, last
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

-- At a spot: the game's scenario on the spot itself, facing the spot's heading (VISE natives.hpp: ped, scenario
-- hash, position, heading in radians, ms -1 for good, sit, teleport, condition, p7 -1.0, p8); the fare is the game's
-- like any walker once the scenario runs. IN_PLACE played it where the walk ended (1.3 m off) facing the way it came:
-- a fence lean faced the fence. Tasks cleared first, as VISE's menu does (a held nav walk kept any scenario off).
local SPOT_CHECK, SPOT_POLL = 5, 0.5
-- The spot's scenario in place, facing the spot's heading (radians), after a straight last step onto the spot (the
-- foot path ends up to 1.5 m off). TASK_START_SCENARIO_AT_POSITION was refused nearly always (0 of 19 on 12-14, the
-- fare went behind the house); IN_PLACE_HASH runs where fares wait by the road.
local SPOT_STEP, SPOT_STEP_LIMIT = 0.4, 3
local function spot_scenario(e: Leaving)
    local s = e.spot :: Drops.Spot
    local ok = call("TASK::TASK_START_SCENARIO_IN_PLACE_HASH", "h,u32,i32,b,u32,f32,b->", e.ped, s.scenario, -1, true, 0,
        math.rad(s.heading), false)
    call("PED::SET_PED_KEEP_TASK", "h,b->", e.ped, true)
    log(string.format("fare at the spot: scenario %08X started (%s)", s.scenario, tostring(ok)))
    e.phase, e.hidden, e.ask_t = "spot_start", 0, 0
end

local function at_spot(e: Leaving, s: Drops.Spot)
    Walk.forget(e.ped)
    e.spot = s
    local fp = position(e.ped)
    if fp ~= nil and distance(fp :: Point, s) > SPOT_STEP and Walk.straight(e.ped, s, SPOT_STEP_LIMIT * 1000) then
        e.phase, e.ask_t = "spot_step", 0
        return
    end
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

local function in_scenario(ped: string): (boolean, string)
    local oku, using = call("PED::IS_PED_USING_ANY_SCENARIO", "h,b->b", ped, false)
    local oka, active = call("TASK::IS_PED_ACTIVE_IN_SCENARIO", "h,b->b", ped, false)
    return (oku and using == true) or (oka and active == true),
        string.format("using %s, active %s", tostring(oku and using), tostring(oka and active))
end

local function spot_check(e: Leaving, dt: number): boolean
    e.hidden += dt
    e.ask_t += dt
    if e.ask_t < SPOT_POLL then
        return false
    end
    e.ask_t = 0
    local yes, how = in_scenario(e.ped)
    if yes then
        local s = e.spot :: Drops.Spot
        log(string.format("fare in the scenario after %.1f s (%s): left to the game; %s", e.hidden, how,
            on_spot(e.ped, s)))
        local player = H.player_ped()
        local fp, pp = position(e.ped), if player ~= nil then position(player) else nil
        let_go(e.ped)
        table.insert(watched, { ped = e.ped, t = 0, d = if fp ~= nil and pp ~= nil then distance(fp, pp) else -1,
            spot = s })
        return true
    end
    if e.hidden < SPOT_CHECK then
        return false
    end
    -- no scenario: behind the house instead (the back is the last goal)
    local goals = e.goals :: { Goal }
    log(string.format("fare not in the scenario after %.1f s (%s): goes behind the house", e.hidden, how))
    e.ci, e.ask, e.ask_t, e.hidden = #goals, nil, 0, 0
    e.phase = "yard_plan"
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
-- the game's own judgement, read off the people around (fleeing, shooting) and explosions. The fare is then let go and
-- reacts as any passer-by; the calm they keep while leaving is only against attacking the player (12-10).
local DANGER_RANGE = 40
M.DANGER_EVERY = 0.5
local danger_t = 0
function M.danger(p: Point, player: string?): string?
    local okx, boom = call("FIRE::IS_EXPLOSION_IN_SPHERE", "i32,v3,f32->b", -1, p.x, p.y, p.z, DANGER_RANGE)
    if okx and boom == true then
        return "an explosion"
    end
    if player ~= nil then
        local pp = position(player)
        local oks, shooting = call("PED::IS_PED_SHOOTING", "h->b", player)
        if oks and shooting == true and pp ~= nil and distance(pp :: Point, p) <= DANGER_RANGE then
            return "the player shooting"
        end
    end
    for _, ped in Peds.walkers(p.x, p.y, p.z, DANGER_RANGE, true) do
        local oks, shooting = call("PED::IS_PED_SHOOTING", "h->b", ped)
        if oks and shooting == true then
            return "someone shooting"
        end
        local okf, fleeing = call("PED::IS_PED_FLEEING", "h->b", ped)
        if okf and fleeing == true then
            return "someone fleeing"
        end
    end
    return nil
end

-- Out of our hands, to react to the danger as the game's people do.
function M.flee(ped: string)
    Walk.forget(ped)
    call("TASK::CLEAR_PED_TASKS", "h,b->", ped, false)
    let_go(ped)
end

function M.tick(dt: number)
    local player = H.player_ped()
    local here = if player ~= nil then position(player) else nil
    watch_tick(dt)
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
        -- out = no longer in the car at all (a task given during the exit animation would cut it off)
        local inside = false
        if e.cab ~= nil and exists(e.cab) then
            local oki, s = call("PED::IS_PED_IN_VEHICLE", "h,h,b->b", e.ped, e.cab :: string, false)
            inside = oki and s == true
        end
        if not inside and e.out_at == nil then
            e.out_at = e.t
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
        if look and e.out_at ~= nil then
            local dp = position(e.ped)
            local why = if dp ~= nil then M.danger(dp :: Point, player) else nil
            if why ~= nil then
                log(string.format("danger near the fare (%s, %s after %.0f s): let go, reacts as any passer-by", why,
                    e.phase, e.t))
                Nav.drop(e.ask)
                M.flee(e.ped)
                table.remove(leaving, i)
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
        if e.phase == "spot_step" then
            e.ask_t += dt
            if e.ask_t > SPOT_STEP_LIMIT or (fp ~= nil and distance(fp :: Point, e.spot :: Point) <= SPOT_STEP) then
                spot_scenario(e)
            end
            continue
        end
        if e.phase == "spot_start" then
            if spot_check(e, dt) then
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
                    gone_in(e.ped)
                    table.remove(leaving, i)
                    continue
                end
            elseif not seen then
                log(string.format("fare gone on the way to the spot after %.0f s (far from the player)", e.t))
                gone_in(e.ped)
                table.remove(leaving, i)
                continue
            end
            if e.phase == "yard_walk" then
                local state = Walk.tick(e.ped, dt)
                if state == "there" or state == "stuck" then
                    local short = if fp ~= nil then distance(fp :: Point, g.p) else -1
                    if g.spot ~= nil then
                        log(string.format("walk to the spot: %s, %.1f m from it", state, short))
                        at_spot(e, g.spot :: Drops.Spot)
                    else
                        e.phase = "behind"
                        -- doing something there, as fares waiting by the road do (pacing looked like standing about)
                        local okh, h = call("ENTITY::GET_ENTITY_HEADING", "h->f32", e.ped)
                        local sc = WAITS[math.random(1, #WAITS)]
                        local ok = call("TASK::TASK_START_SCENARIO_IN_PLACE_HASH", "h,u32,i32,b,u32,f32,b->", e.ped, sc,
                            -1, true, 0, if okh and type(h) == "number" then h else 0, false)
                        call("PED::SET_PED_KEEP_TASK", "h,b->", e.ped, true)
                        log(string.format("fare behind the house (%s, %.1f m from the back point, scenario %08X: %s): "
                            .. "stays until out of view", state, short, sc, tostring(ok)))
                    end
                end
            end
            continue
        end
        if e.phase == "enter" then
            if enter_tick(e, fp, dt) and e.phase ~= "waiting" then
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
                log(string.format("fare at the door after %.0f s, no door object to go in by", e.t))
                wait_at(e)
            elseif not seen then
                log(string.format("fare went in after %.0f s (out of sight)", e.t))
                gone_in(e.ped)
                table.remove(leaving, i)
            elseif state == "stuck" and e.ahead and fp ~= nil and e.door ~= nil then
                -- planned from the stop, not from where the fare got out: once more from here
                e.ahead = nil
                e.cands, e.base, e.nx, e.ny, e.csides = approach_points(e.door :: Point, fp :: Point)
                e.ci, e.ask, e.ask_t, e.target, e.near_end, e.phase = 1, nil, 0, nil, nil, "plan"
                e.cleared_ci = nil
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
        if e.phase == "wait_plan" or e.phase == "wait_walk" or e.phase == "waiting" then
            if e.phase == "wait_walk" then
                local state = Walk.tick(e.ped, dt)
                if state == "there" or state == "stuck" then
                    wait_there(e)
                end
            end
            e.hidden = if off_screen(e, fp) then e.hidden + dt else 0
            if (e.hidden >= HIDDEN_SECONDS and (e.phase == "waiting" or far_off(here, fp))) or not seen then
                log(string.format("fare gone out of view after %.0f s (%s)", e.t, e.phase))
                gone_in(e.ped)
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

-- Script unload: every fare still leaving becomes an ordinary ped.
function M.let_all_go()
    for _, e in leaving do
        Walk.forget(e.ped)
        Nav.drop(e.ask)
        pcall(let_go, e.ped)
    end
    leaving = {}
    watched = {}
    Clear.release_all()
end

return M
