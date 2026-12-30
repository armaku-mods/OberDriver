--!strict
-- A fare on foot outside the cab: how they wait for it, and how they leave after the ride.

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
local Voice = require("ober_voice")
local call, log, distance, position, exists, handle_buffer = U.call, U.log, U.distance, U.position, U.exists,
    U.handle_buffer

local M = {}

type Point = { x: number, y: number, z: number }

M.PASSENGER_DOORS = { 1, 2, 3 }

-- A task given into the scenario's exit cuts it; "using" ends before the exit does.
type Unwait = { since: number, used: number?, given_up: boolean?, fright: boolean? }
local unwaiting: { [string]: Unwait } = {}
local UNWAIT_LIMIT = 6
local yes = U.yes

local frights: { [string]: Point } = {}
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
    local from = frights[ped]
    if w == nil or (from ~= nil and not w.fright) then
        unwaiting[ped] = { since = if w ~= nil then w.since else U.clock, fright = from ~= nil }
        if from ~= nil then
            call("PED::SET_PED_SHOULD_PLAY_FLEE_SCENARIO_EXIT", "h,v3,i32->b", ped, from.x, from.y, from.z, 1)
        else
            call("PED::SET_PED_SHOULD_PLAY_NORMAL_SCENARIO_EXIT", "h->", ped)
        end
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

function M.frighten(ped: string, from: Point?)
    frights[ped] = from
end

function M.door_open(cab: string): boolean
    for _, d in M.PASSENGER_DOORS do
        local ok, ratio = call("VEHICLE::GET_VEHICLE_DOOR_ANGLE_RATIO", "h,i32->f32", cab, d)
        if ok and type(ratio) == "number" and ratio > 0.05 then
            return true
        end
    end
    return false
end

-- How a fare waits once at the spot: on the phone (about one in three), faces the player, paces, or stands.
-- `called`: the cab is here, they face it. `restless`: in a hurry, they pace until then. Returns its name.
M.ON_PHONE = "on the phone"
function M.wait(ped: string, called: boolean?, restless: boolean?): string
    local player = H.player_ped()
    local how = "still"
    local u = if called then 0.5 elseif restless then 0.7 else math.random()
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
    return how
end

-- Let go near the player, a fare attacks them: let go only once this far away, at the latest after this long.
local CALM_SECONDS, CALM_DISTANCE = 120, 25
-- Farther than this from the player and no longer shown by the game, a fare on the way is gone.
local SIGHT = 150
-- `phase`: "plan" (the walk to the door is searched, also while still getting out), "walk", "enter", "wait_plan",
-- "dragged" (the driver pulled them out of the cab: until they are on their feet), "car" (they fight the driver for the cab),
-- "wait_walk" (no walk to the door or the yard: to a place off the road; "no_way" until out of the car), "net" (there, or
-- at a door that stays shut: ober_net until out of view), "inside" (through the door: ober_inside), "wander" (walks off as a pedestrian), "confront" (the player
-- pushed or followed them too far: ober_mind), "strand" (the ride broke off on the way: the phone, then off as a pedestrian).
-- A house without a door (`yard`): "yard_plan" (the walk to a spot on the lot or behind the house is searched),
-- "yard_walk", "spot_start", "spot" (does what the spot is for), "behind" (at the back of the house).
-- `goals` in turn: the lot's spots in random order, then the back.
-- Several who rode together (ober_group): `lead`: the one the others go with (for that one themselves), `order`: 0 for the
-- lead, then up; `hold`: asked every tick once they are out of the cab, "stay" until they may go on, then "go" (their own way) or
-- "with" (where the lead goes).
export type Hold = (number) -> string
export type Way = { to: Point, length: number }
-- `beside`: something stands on the spot (or its action did not start): a standing one where the fare is.
type Goal = { p: Point, spot: Drops.Spot?, hand: boolean?, looked: boolean?, beside: boolean?, lot: Drops.Lot?, ways: { Way }? }
type Leaving = { ped: string, cab: string?, t: number, out_at: number?, door: Drops.Door?, phase: string,
    cands: { Point }, ci: number, ask: number?, ask_t: number, target: Point?, entering: Enter?, hidden: number,
    why: string?, base: Point?, nx: number, ny: number, near_end: Point?, goals: { Goal }?, goal: Goal?,
    spot: Drops.Spot?, coned: boolean?, pre: boolean?, from: Point?, ahead: boolean?, way: number?,
    clear_rounds: number?, cleared_ci: number?, open_way: Nav.Walk?, home: boolean?, spot_at: number?, path: { Point }?, net: Net.Net?,
    door_id: string?, hurried: boolean?, calm: number?, since: number?, was_open: boolean?, look_t: number?, other_tried: boolean?, beside: boolean?,
    inside: Inside.Inside?, no_way_in: boolean?, up: number?, wheel_at: number?, told_out: boolean?, idle: number?,
    tries: number?, stranded: boolean?, strand_t: number?, phone_at: number?, pace: number?, lead: string?, order: number?,
    hold: Hold?, yard: Drops.Yard?, n: number?, others_in: boolean?, queue_t: number?, leave_at: number?, told_at: number?,
    freed: boolean?,
    band_at: number?,
    danger: number? }
-- As the game's scripts do it: never a walk to a point off the nav mesh. The walk goes to the last point of a path from
-- the game's foot path search to points in front of the door: the search ends its path on the nav mesh by itself. Only
-- the last metres through the doorway go straight.
local APPROACH_STEPS = { 1.0, 0.0, 2.0 }
-- No walk to the door, but its path ends this near: flat doors lie on stairs and walkways the search does not climb.
local INSIDE_END = 12
local APPROACH_RISE, APPROACH_BEHIND = 1.5, -0.3
local PATH_END_DOOR, PATH_LONGEST, ASK_SECONDS = 4, 120, 8
local HIDDEN_SECONDS = 2
-- Occluded counts only near the back point, where the house stands between.
local SPOT_END, BACK_END, YARD_RISE, BACK_OCCLUDED = 1.5, 8, 3, 10
-- A hand-set point lies on the nav mesh: a path ending farther off ended at a wall or fence.
local HAND_END = 2
local WATCH_SECONDS = 600
type Watch = { ped: string, t: number, d: number, scenario: boolean?, spot: Drops.Spot }
local watched: { Watch } = {}
local leaving: { Leaving } = {}

function M.shut_doors(cab: string)
    for _, e in leaving do
        if e.cab == cab and e.out_at == nil and not yes("PED::IS_PED_SITTING_IN_VEHICLE", "h,h->b", e.ped, cab) then
            return
        end
    end
    for _, d in M.PASSENGER_DOORS do
        local ok, ratio = call("VEHICLE::GET_VEHICLE_DOOR_ANGLE_RATIO", "h,i32->f32", cab, d)
        if ok and type(ratio) == "number" and ratio > 0.05 then
            call("VEHICLE::SET_VEHICLE_DOOR_SHUT", "h,i32,b->", cab, d, false)
            log(string.format("door %d was open (%.2f), shut", d, ratio))
        end
    end
end

local function let_go(ped: string)
    Voice.drop(ped)
    Mind.loose(ped)
    Mind.forget(ped)
    unwaiting[ped] = nil
    call("ENTITY::SET_PED_AS_NO_LONGER_NEEDED", "buf->", handle_buffer(ped))
end

local function gone_in(e: Leaving)
    Walk.forget(e.ped)
    Nav.drop(e.ask)
    Inside.drop(e.inside)
    Mind.forget(e.ped)
    call("ENTITY::DELETE_ENTITY", "buf->", handle_buffer(e.ped))
end

-- A locked door stays shut to a walking ped even once unlocked: the game opens it away from the fare.
-- Only at houses, where the fare has the key.
type Leaf = { id: string, unlocked: boolean }
type Enter = { leaves: { Leaf }, mid: Point, fx: number, fy: number, t: number, max_ratio: number, unlocked: boolean,
    indoor: boolean, room: number, target: Point, swings: number, again: boolean?, limit: number, beside: string?, ask_t: number,
    route: number?, routes: string, before: Point, nearest: number, halt: string? }
local ENTER_NEAR, PAIR_GAP, PAIR_ANGLE = 3.5, 3.2, math.rad(15)
local NAV_IN, NAV_SNAP, NAV_LIMIT = { 3, 5 }, 2.0, 15
-- The walk is "there" 1.3 m short of its point: one behind a door must lie this deep.
local NAV_DEEP = 2.2
-- The point straight in can lie in the furniture, and no route leads to it. Then the path search is asked for it once:
-- it ends at the nearest floor it reaches. `BESIDE`: those ends by the door's id, for whoever comes next.
local BESIDE: { [string]: Point } = {}
-- Someone else's planning takes the one request a second again and again (five points at most). A way this much longer than straight
-- through the doorway leads round the building. An end this near the point straight in: that one was no worse.
local BESIDE_WAIT, BESIDE_ROUND, BESIDE_SAME = 6, 6, 0.5
-- Unlocked but not moved by "away from the fare": swung by its ratio, one way, then the other.
local SWING, SWING_WAIT = { 1.0, -1.0 }, 1.0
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

local function leaves_of(doors: { Doors.Door }): { Leaf }
    local main = if #doors > 0 then leaf_of(doors[1]) else nil
    if main == nil then
        return {}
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
    return leaves
end

local function biggest_ratio(leaves: { Leaf }): number
    local most = 0
    for _, l in leaves do
        most = math.max(most, math.abs(Doors.ratio(l.id) or 0))
    end
    return most
end

local function deep_enough(p: Point, b: Point, fx: number, fy: number): boolean
    return (p.x - b.x) * fx + (p.y - b.y) * fy > NAV_DEEP and math.abs(p.z - b.z) < 2
end

local function inside_target(b: Point, fx: number, fy: number, id: string): Point
    local kept = BESIDE[id]
    -- a door has two sides
    if kept ~= nil and deep_enough(kept, b, fx, fy) then
        return kept
    end
    for _, d in NAV_IN do
        local q = { x = b.x + fx * d, y = b.y + fy * d, z = b.z }
        local ok, x, y, z = call("PATH::_FIND_CLOSEST_NAVMESH_POINT", "v3,f32,i32->v3", q.x, q.y, q.z, NAV_SNAP, 3)
        if ok and type(x) == "number" and type(y) == "number" and type(z) == "number" then
            local p = { x = x, y = y, z = z }
            -- it can name one far off
            if distance(p, q) <= NAV_SNAP and deep_enough(p, b, fx, fy) then
                return p
            end
        end
    end
    return { x = b.x + fx * NAV_IN[1], y = b.y + fy * NAV_IN[1], z = b.z }
end

-- The game may shut an open shop before the fare is there: it is opened for them all the same.
local SHOP_LOOK = 1
local function shop_look(e: Leaving, dt: number)
    if e.home or e.door == nil or e.was_open or (e.order or 0) > 0 then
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
    local leaves = leaves_of(doors)
    if #leaves == 0 then
        log(if #doors == 0 then string.format("no door object at the door (%d objects within %.1f m)", objects,
            ENTER_NEAR) else "door " .. doors[1].model .. " without a door id")
        return false
    end
    e.door_id = leaves[1].id
    local unlocked = false
    for _, l in leaves do
        local ours = (e.others_in == true or e.freed == true) and Doors.ours(l.id)
        if ours or Doors.locked(l.id) then
            if not ours and not e.home and not e.was_open then
                e.door_id = l.id
                e.why = "shop door locked"
                return false
            end
            l.unlocked = Doors.ahead(l.id, b :: Point, function()
                return e.phase == "enter" and table.find(leaving, e) ~= nil
            end)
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
    local target = inside_target(b :: Point, fx, fy, leaves[1].id)
    Walk.forget(e.ped)
    if not Walk.start(e.ped, target, 0.5) then
        return false
    end
    e.entering = { leaves = leaves, mid = { x = b.x, y = b.y, z = b.z }, fx = fx, fy = fy, t = 0,
        max_ratio = biggest_ratio(leaves), unlocked = unlocked,
        indoor = (doors[1].front or 0) ~= 0 or (doors[1].back or 0) ~= 0,
        room = if (doors[1].front or 0) > 0 then doors[1].front :: number else math.max(doors[1].back or 0, 0), target = target, swings = 0,
        limit = NAV_LIMIT, ask_t = 0, routes = "", before = e.target or fp, nearest = math.huge }
    log(string.format("fare goes in by the game's own walk (%s; %s, %d of %d objects doors), to %.1f m inside",
        leaves[1].id, if unlocked then "unlocked by us, opened by the game away from the fare" else "not locked",
        #doors, objects, (target.x - b.x) * fx + (target.y - b.y) * fy))
    return true
end

-- Assigned once `wait_at` is defined below.
local wait_at: (Leaving) -> () = nil :: any

-- Who comes in after the first: to the left and the right of them.
local BESIDES = { { does = 0x240964F6, aside = 1.2 }, { does = 0x68AA60CB, aside = -1.2 } } :: { [number]: { does: number, aside: number } }

-- Through the doorway: on inside (ober_inside). Not through: waits at the door until out of view, as someone waiting to be let in (a
-- fare that vanished at a shut door was seen).
local function enter_done(e: Leaving, n: Enter, how: string, through: boolean?)
    log(string.format("fare %s after %.1f s (door ratio max %.2f, route%s)", how, n.t, n.max_ratio, n.routes))
    Nav.drop(e.ask)
    e.ask = nil
    if through then
        if n.beside == "walks" then
            BESIDE[n.leaves[1].id] = n.target
        end
        if e.net ~= nil then
            Net.ended(e.net :: Net.Net, "went in after all")
        end
        local ids: { string } = {}
        for _, l in n.leaves do
            table.insert(ids, l.id)
        end
        local inside = Inside.begin(n.mid, n.fx, n.fy, n.room, ids)
        e.inside = inside
        if e.order ~= nil then
            local own = BESIDES[e.order :: number]
            if own ~= nil then
                inside.does, inside.aside = own.does, own.aside
            end
            for _, o in leaving do
                o.others_in = o.others_in or o.lead == e.lead
            end
        end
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

-- Just past a doorway the game may not have them in the interior yet.
local function inside_now(e: Leaving, n: Enter): boolean
    if not n.indoor then
        return true
    end
    local ok, id = call("INTERIOR::GET_INTERIOR_FROM_ENTITY", "h->i32", e.ped)
    return not ok or (type(id) == "number" and id ~= 0)
end

-- The game's word on the walk's route, when it changes: 1 none yet, 2 not found, 3 on it.
local function note_route(e: Leaving, n: Enter)
    local ok, route = call("TASK::GET_NAVMESH_ROUTE_RESULT", "h->u32", e.ped)
    if ok and type(route) == "number" and route ~= n.route then
        n.route = route
        n.routes ..= string.format("%s %d at %.1f s", if n.routes == "" then "" else ",", route, n.t)
    end
end

local WALKS = 0.15
local function halts(e: Leaving, n: Enter, fp: Point): boolean
    if n.halt == "stops" then
        if U.speed(e.ped) < WALKS then
            n.halt = "stood"
            Walk.start(e.ped, n.target, 0.5)
        end
        return true
    end
    if n.halt ~= nil or n.route ~= 1 or U.speed(e.ped) < WALKS then
        return false
    end
    local d = distance(fp, n.before)
    if d < n.nearest then
        n.nearest = d
        return false
    end
    Walk.forget(e.ped)
    call("TASK::CLEAR_PED_TASKS", "h,b->", e.ped, false)
    call("TASK::TASK_STAND_STILL", "h,i32->", e.ped, -1)
    n.halt = "stops"
    log(string.format("no way through the door after %.1f s: stands before the door", n.t))
    return true
end

-- The other way in: "walking" while it is asked for and walked, "stuck" when there is none.
local function beside(e: Leaving, n: Enter, fp: Point, dt: number): string
    n.ask_t += dt
    local straight = { x = n.mid.x + n.fx * NAV_IN[1], y = n.mid.y + n.fy * NAV_IN[1], z = n.mid.z }
    if e.ask == nil then
        e.ask = Nav.ask(fp, straight)
        if e.ask ~= nil or n.ask_t <= BESIDE_WAIT then
            return "walking"
        end
        n.beside = "none"
        log(string.format("the path search took no request for %d s", BESIDE_WAIT))
        return "stuck"
    end
    local state, walk = Nav.read(e.ask :: number)
    if state == "pending" then
        return "walking"
    end
    e.ask, n.beside = nil, "none"
    if walk == nil then
        log("the path search through the door: " .. state)
        return "stuck"
    end
    local p = walk.points[#walk.points]
    local deep = (p.x - n.mid.x) * n.fx + (p.y - n.mid.y) * n.fy
    local near = (fp.x - n.mid.x) * n.fx + (fp.y - n.mid.y) * n.fy
    local off = distance(p, straight)
    local why = if not deep_enough(p, n.mid, n.fx, n.fy) then "not in"
        elseif n.max_ratio < PUSHED and off < BESIDE_SAME then "the door does not give way"
        elseif walk.length > deep - near + BESIDE_ROUND then "round the building"
        elseif n.room > 0 and Inside.room_at(p) == 0 then "outdoors"
        elseif not Walk.start(e.ped, p, 0.5) then "no walk could be given"
        else nil
    log(string.format("the path search through the door: %.1f m, its end %.1f m in, %.1f m from the point straight in%s", walk.length, deep,
        off, if why ~= nil then ": " .. why else ", the fare goes there"))
    if why ~= nil then
        return "stuck"
    end
    n.beside, n.target, n.limit = "walks", p, n.t + NAV_LIMIT
    return "walking"
end

-- True once the fare is in or waits at the door.
local function enter_tick(e: Leaving, fp: Point?, dt: number): boolean
    local n = e.entering :: Enter
    n.t += dt
    n.max_ratio = math.max(n.max_ratio, biggest_ratio(n.leaves))
    if n.halt ~= "stops" then
        note_route(e, n)
    end
    if fp ~= nil and halts(e, n, fp :: Point) then
        return false
    end
    local state = if n.beside ~= "asks" then Walk.tick(e.ped, dt) elseif fp ~= nil then beside(e, n, fp :: Point, dt) else "walking"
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
    -- a walk that went round the building's corner is past the line too
    if depth > PASSED_DEPTH and (n.max_ratio >= PUSHED or inside_now(e, n)) then
        enter_done(e, n, "went in by the game's own walk", true)
        return true
    end
    if state == "there" and depth > PASSED_DEPTH then
        enter_done(e, n, "went in by the game's own walk (there)", true)
        return true
    end
    if state == "stuck" and n.beside == nil then
        local blocks, near = Clear.nearest(n.mid)
        log(string.format("no way straight in (route%s), blocks of ours on the nav mesh: %d%s", n.routes, blocks,
            if blocks > 0 then string.format(", the nearest %.1f m from the doorway", near) else ""))
        BESIDE[n.leaves[1].id] = nil
        -- one that is not locked is still shut: they push it as they walk, and they had no way to walk
        if n.max_ratio >= PUSHED or not n.unlocked then
            n.beside, n.limit = "asks", math.huge
            return false
        end
    end
    if state == "stuck" or state == "there" or n.t > n.limit then
        enter_done(e, n, string.format("not taken in by the game's walk (%s, %.1f m past the line): waits at the door",
            state, depth))
        return true
    end
    return false
end

local function approach_points(door: Drops.Door, from: Point): ({ Point }, Point, number, number)
    local outside = door.outside or from
    local base: Point = door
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
    local out: { Point } = {}
    for _, o in APPROACH_STEPS do
        table.insert(out, { x = base.x + nx * o, y = base.y + ny * o, z = base.z })
    end
    log(string.format("door approach from the %s, %.1f m from the map's door", if base ~= door then "door object"
        else "map's door", distance(base, door)))
    return out, base, nx, ny
end

local function leaving_of(fare: string): (Leaving?, number)
    for i, e in leaving do
        if e.ped == fare then
            return e, i
        end
    end
    return nil, 0
end

local function goals_of(yard: Drops.Yard, n: number?): { Goal }
    local goals: { Goal } = {}
    for _, s in yard.spots do
        local does: Drops.Spot = { x = s.x, y = s.y, z = s.z, heading = s.heading, scenario = Scen.like(s.scenario) }
        table.insert(goals, math.random(1, #goals + 1), { p = { x = s.x, y = s.y, z = s.z }, spot = does })
    end
    table.insert(goals, { p = yard.back, hand = yard.hand })
    local maps = 0
    for i, lot in if n ~= nil then Drops.lots(yard, n) else {} do
        local own, q = lot[2].kind == 0, lot[#lot]
        table.insert(goals, math.random(if own then maps + 1 else 1, i), { p = { x = q.x, y = q.y, z = q.z }, lot = lot, ways = {} })
        maps += if own then 0 else 1
    end
    return goals
end

local function new_leaving(fare: string, cab: string?, door: Drops.Door?, yard: Drops.Yard?, fp: Point?, home: boolean?, n: number?): Leaving
    local e: Leaving = { ped = fare, cab = cab, t = 0, out_at = nil, door = door,
        phase = if door ~= nil then "plan" else "no_way", cands = {}, ci = 1, ask_t = 0, hidden = 0,
        why = if door ~= nil then nil else "no door to go in by", nx = 0, ny = 0, home = home, yard = yard }
    if door ~= nil and fp ~= nil then
        e.cands, e.base, e.nx, e.ny = approach_points(door :: Drops.Door, fp :: Point)
    elseif yard ~= nil then
        e.goals, e.n, e.phase, e.why = goals_of(yard :: Drops.Yard, n), n, "yard_plan", nil
    end
    return e
end

-- Planned while the fare still rides: the path search takes one request a second.
function M.plan_ahead(fare: string, stop: Point, door: Drops.Door?, yard: Drops.Yard?, home: boolean?, n: number?)
    if leaving_of(fare) ~= nil or (door == nil and yard == nil) then
        return
    end
    local e = new_leaving(fare, nil, door, yard, stop, home, if n ~= nil and n > 1 then n else nil)
    e.pre, e.from, e.ahead = true, stop, true
    table.insert(leaving, e)
    log("walk after the ride planned ahead from the stop")
end

-- The fare gets out (if still seated) and leaves; to `door` when given, else to the `yard` of a house without a
-- door when given. The walk is planned while they get out, unless it was planned ahead for the same door.
-- `stranded`: the ride broke off on the way, so with no door or yard of theirs here they take the phone and walk off.
-- `runs`: in a hurry, the walk to the door or the lot at a run.
-- The word to get out is given once the cab stands.
local STANDS = 1.0
function M.release(fare: string, cab: string?, door: Drops.Door?, yard: Drops.Yard?, home: boolean?, no_way_in: boolean?,
    stranded: boolean?, runs: boolean?, wait: number?)
    if not exists(fare) then
        return
    end
    if stranded then
        Scen.ahead(fare, Scen.PHONE)
    end
    local leave_at: number? = nil
    if cab ~= nil then
        local oks, seated = call("PED::IS_PED_SITTING_IN_VEHICLE", "h,h->b", fare, cab)
        if oks and seated and (wait or 0) == 0 and U.speed(cab) < STANDS then
            call("TASK::TASK_LEAVE_VEHICLE", "h,h,i32,u64,u64,u64,i32->", fare, cab, 0, 0, 0, 0, 0)
        elseif oks and seated then
            leave_at = U.clock + (wait or 0)
        end
    end
    local ahead, at = leaving_of(fare)
    if ahead ~= nil then
        local a = ahead :: Leaving
        if a.pre and (door ~= nil or yard ~= nil) and (if door ~= nil then a.door ~= nil
            and distance(a.door :: Point, door :: Point) < 0.5 else a.door == nil) then
            a.pre, a.cab, a.t, a.no_way_in, a.leave_at = nil, cab, 0, no_way_in, leave_at
            a.told_at = if cab ~= nil then U.clock else nil
            a.pace = if runs then 2 else nil
            log("walk planned ahead: " .. a.phase)
            return
        end
        Walk.forget(fare)
        Nav.drop(a.ask)
        Inside.drop(a.inside)
        table.remove(leaving, at)
    end
    local e = new_leaving(fare, cab, door, yard, position(fare), home)
    e.no_way_in, e.stranded, e.leave_at = no_way_in, stranded, leave_at
    e.told_at = if cab ~= nil then U.clock else nil
    e.pace = if runs then 2 else nil
    table.insert(leaving, e)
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

-- Let out at a stop on the way of a ride with several: told again every TOLD_AGAIN seconds they still sit in the standing cab (the word is
-- lost in a rolling cab and at a blocked door), whether that ride is still on or not.
local TOLD_AGAIN = 5

-- Someone who rode along with `lead` gets out (after `wait` seconds) and leaves, held by `hold` until it lets them go on.
export type Goal_of = { door: Drops.Door?, yard: Drops.Yard?, home: boolean?, no_way_in: boolean?, stranded: boolean? }
function M.join(ped: string, cab: string?, lead: string, order: number, hold: Hold, to: Goal_of, wait: number)
    if not exists(ped) then
        return
    end
    if leaving_of(ped) ~= nil then
        -- planned ahead for a stop the ride never came to
        unplan(ped)
    end
    local e = new_leaving(ped, cab, nil, nil, nil, to.home)
    e.phase, e.why, e.door, e.yard, e.no_way_in, e.stranded = "held", nil, to.door, to.yard, to.no_way_in, to.stranded
    e.lead, e.order, e.hold = lead, order, hold
    local oks, seated = false, false
    if cab ~= nil then
        oks, seated = call("PED::IS_PED_SITTING_IN_VEHICLE", "h,h->b", ped, cab)
    end
    e.leave_at = if oks and seated then U.clock + wait else nil
    e.told_at = if cab ~= nil then U.clock else nil
    table.insert(leaving, e)
end

-- The one just released leaves with others.
function M.lead(ped: string, hold: Hold)
    local e = leaving_of(ped)
    if e ~= nil then
        e.lead, e.order, e.hold = ped, 0, hold
    end
end

-- What someone on foot after the ride is at (nil: no longer ours), and whether they are out of the cab.
function M.phase(ped: string): (string?, boolean)
    local e = leaving_of(ped)
    if e == nil or e.pre then
        return nil, false
    end
    return e.phase, e.out_at ~= nil
end

function M.held(ped: string): boolean
    local e = leaving_of(ped)
    return e ~= nil and e.hold ~= nil
end

-- The way planned for them, once it is.
function M.path(ped: string): { Point }?
    local e = leaving_of(ped)
    return if e ~= nil and e.target ~= nil then e.path else nil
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

local NO_HEADING = 40000.0
local function wander(e: Leaving)
    e.phase = "wander"
    call("TASK::TASK_WANDER_STANDARD", "h,f32,i32->", e.ped, NO_HEADING, 0)
    call("PED::SET_PED_KEEP_TASK", "h,b->", e.ped, true)
end

local PAIRS = "0xF4E1CC968F0BF09E" -- vise-validate: ignore
type Band = { group: string, people: { string } }
local bands: { Band } = {}
local band_t = 0

local function is_group(group: any): boolean
    return type(group) == "string" and yes("PED::DOES_GROUP_EXIST", "h->b", group)
end

local function disband(b: Band)
    if is_group(b.group) then
        call("PED::REMOVE_GROUP", "h->", b.group)
    end
end

local function bands_tick(dt: number)
    band_t += dt
    if #bands == 0 or band_t < 1 then
        return
    end
    band_t = 0
    for i = #bands, 1, -1 do
        local left = false
        for _, ped in bands[i].people do
            left = left or exists(ped)
        end
        if not left then
            disband(bands[i])
            table.remove(bands, i)
        end
    end
end

local function band(all: { Leaving }): boolean
    local ok, group = call("PED::_CREATE_PED_GROUP_WITH_FORMATION", "u64,b->h", PAIRS, false)
    if not ok or not is_group(group) then
        return false
    end
    local people: { string } = {}
    table.insert(bands, { group = group, people = people })
    local theirs = 0
    for i, e in all do
        if i == 1 then
            call("PED::SET_PED_AS_GROUP_LEADER", "h,h,b->", e.ped, group, true)
            call("TASK::_TASK_WANDER_WITH_FLAGS", "h,f32,i32->", e.ped, NO_HEADING, 0)
        else
            call("PED::SET_PED_AS_GROUP_MEMBER", "h,h->", e.ped, group)
            call("TASK::_TASK_UNALERTED", "h->", e.ped)
        end
        call("PED::SET_PED_KEEP_TASK", "h,b->", e.ped, true)
        e.phase = "wander"
        table.insert(people, e.ped)
        local okg, g = call("PED::GET_PED_GROUP_INDEX", "h->h", e.ped)
        theirs += if okg and g == group then 1 else 0
    end
    log(string.format("%d set off as a group of the game's (%d in it)", #all, theirs))
    return true
end

local HELD_LIMIT, BAND_EVERY = 12, 1
local function with_tick(e: Leaving, dt: number)
    e.queue_t = (e.queue_t or 0) + dt
    local l = leaving_of(e.lead :: string)
    if l == nil or l.phase ~= "with" or (l.out_at == nil and l ~= e and (e.queue_t :: number) > HELD_LIMIT) then
        local was = e.lead
        for _, o in leaving do
            if o.lead == was and (o.phase == "with" or o.hold ~= nil) then
                o.lead = e.ped
            end
        end
    elseif l ~= e then
        return
    end
    local all, free = { e }, M.unwait(e.ped)
    for _, o in leaving do
        if o ~= e and o.lead == e.ped then
            if o.out_at == nil then
                free = free and (e.queue_t :: number) > HELD_LIMIT
            elseif o.phase == "with" and o.hold == nil then
                free = M.unwait(o.ped) and free
                table.insert(all, o)
            elseif o.hold ~= nil then
                free = free and (e.queue_t :: number) > HELD_LIMIT
            end
        end
    end
    if not free then
        return
    end
    if e.danger ~= nil and e.cab ~= nil and exists(e.cab) then
        M.shut_doors(e.cab :: string)
    end
    if #all == 1 then
        wander(e)
    elseif U.clock >= (e.band_at or 0) and not band(all) then
        if e.band_at == nil then
            log("no group of the game's is free: they stay together where they are until one is")
            for _, o in all do
                call("TASK::TASK_STAND_STILL", "h,i32->", o.ped, -1)
            end
        end
        e.band_at = U.clock + BAND_EVERY
    end
end

local function known_by(e: Leaving, fp: Point): Point
    local goals = e.goals
    return e.door or (if goals ~= nil and #goals > 0 then goals[#goals].p else fp)
end

local function keep_fall(e: Leaving, why: string)
    local fp, player = position(e.ped), H.player_ped()
    if fp ~= nil then
        local n = Net.begin(e.ped, string.format("%s, %s", e.why or "?", why), known_by(e, fp), e.door_id, nil, 0,
            if player ~= nil then position(player) else nil)
        Net.ended(n, "walks off")
    end
end

local function net_off(e: Leaving, why: string)
    keep_fall(e, why)
    wander(e)
end

local function all_off(h: Leaving, all: { Leaving }, why: string, fall: boolean)
    h.why = why
    local all_out = true
    for _, o in all do
        all_out = all_out and o.out_at ~= nil
    end
    for _, o in all do
        Walk.forget(o.ped)
        Nav.drop(o.ask)
        o.ask, o.entering, o.hold, o.n = nil, nil, nil, nil
        -- (an action they were at is played to its end first, "with" waits for it)
        if o.out_at ~= nil and M.unwait(o.ped) and all_out then
            call("TASK::CLEAR_PED_TASKS", "h,b->", o.ped, false)
        end
        o.lead, o.phase, o.queue_t, o.hidden = h.ped, "with", 0, 0
    end
    log(why .. ": they go off together")
    if fall and not h.stranded then
        keep_fall(h, "with others")
    end
end

-- Several who rode together and nobody of them got in: off together, the fall kept once. False when the lead has a place of
-- their own already (`e` is alone with it).
local TOGETHER = { walk = true, queue = true, enter = true, plan = true, ready = true, no_way = true }
local function off_together(e: Leaving, why: string): boolean
    local head: Leaving? = if e.lead == e.ped or leaving_of(e.lead :: string) == nil then e else nil
    local all: { Leaving } = {}
    for _, o in leaving do
        if o == e or (o.lead == e.lead and o.hold == nil and o.out_at ~= nil and TOGETHER[o.phase]) then
            table.insert(all, o)
            head = head or (if o.ped == e.lead then o else nil)
        end
    end
    if head == nil then
        return false
    end
    all_off(head :: Leaving, all, why, true)
    return true
end

function M.off(people: { string }, why: string, fall: boolean)
    local all: { Leaving } = {}
    for _, ped in people do
        local e = leaving_of(ped)
        if e ~= nil then
            table.insert(all, e)
        end
    end
    if #all > 0 then
        all_off(all[1], all, why, fall)
    end
end

local RELEASE_AFTER = 1
local APART = { inside = true, confront = true, dragged = true, car = true }
local function off_in_danger(e: Leaving, why: string): boolean
    local all: { Leaving }, rest: { Leaving } = {}, {}
    for _, o in leaving do
        if e.lead ~= nil and o.lead == e.lead and not APART[o.phase] then
            table.insert(all, o)
        end
    end
    if #all < 2 or APART[e.phase] then
        return false
    end
    table.sort(all, function(a: Leaving, b: Leaving): boolean
        return (a.order or 0) < (b.order or 0)
    end)
    for _, o in all do
        o.danger = if o.phase == "wander" then RELEASE_AFTER else 0
        if o.phase ~= "wander" then
            table.insert(rest, o)
        end
    end
    if #rest > 0 then
        all_off(rest[1], rest, why, false)
    else
        log(why .. ": the game's as they are, together")
    end
    return true
end

-- A ride that broke off on the way: nowhere of theirs to go to here. The phone, in use for a few seconds, and off as a
-- pedestrian with it (let go into a walk from the phone it stays in the hand); standing on the road both at once.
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
    if e.out_at == nil or e.hold ~= nil then
        -- a task given during the exit animation would cut it off
        e.phase = "no_way"
        return
    end
    if e.order ~= nil and not e.others_in and off_together(e, why) then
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

-- The blocks can close the way they were to lead round: then the way as the game found it.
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

-- Kept, the blocks of a closed goal shut the ways to every later goal too.
local function next_goal(e: Leaving, what: string)
    if e.cleared_ci == e.ci then
        log(what .. ": closed by the objects in the way, their blocks removed")
        Clear.release(e.ped)
        e.cleared_ci = nil
    end
    e.ci += 1
end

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
            if Walk.start(e.ped, last, 0.5, false, APPROACH_RISE, nil, w.length) then
                e.phase = "wait_walk"
                log(string.format("the fare walks %.0f m to wait at %.1f %.1f", w.length, last.x, last.y))
                return
            end
        end
    end
    next_goal(e, "waiting place")
end

-- Aside only as far back as the pavement goes.
local ASIDE = { 3.5, 2.5, 1.5 }
local function into_net(e: Leaving, door: boolean)
    local fp = position(e.ped)
    if fp == nil then
        return
    end
    local player = H.player_ped()
    local tries = if e.net ~= nil then (e.net :: Net.Net).tries else nil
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
    if e.order ~= nil and not e.others_in and off_together(e, e.why or "?") then
        return
    end
    into_net(e, true)
end

local TO_THE_DOOR = { walk = true, queue = true, enter = true }
local function unlock_ahead(e: Leaving)
    local b = e.base
    if e.door == nil or b == nil or e.no_way_in or not (e.home or e.was_open) then
        return
    end
    for _, l in leaves_of((Doors.near(e.door :: Point, ENTER_NEAR))) do
        if (Doors.ours(l.id) or Doors.locked(l.id)) and Doors.ahead(l.id, b :: Point, function()
            return (leaving_of(e.ped)) == e and TO_THE_DOOR[e.phase] == true
        end) then
            e.freed = true
            log(string.format("door %s unlocked as they set out", l.id))
        end
    end
end

local function start_walk(e: Leaving)
    local t = e.target :: Point
    if Walk.start(e.ped, t, 0.5, false, APPROACH_RISE, e.pace, e.way) then
        e.phase = "walk"
        unlock_ahead(e)
    else
        linger(e, "no walk could be given")
    end
end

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
    local function fits(w: Nav.Walk): (boolean, number)
        local last = w.points[#w.points]
        local ahead = (last.x - b.x) * e.nx + (last.y - b.y) * e.ny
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
            e.target, e.path, e.way = last, w.points, w.length
            log(string.format("walk to the door: %.0f m, %+.1f m (%d points, approach point %d)", w.length,
                last.z - (fp :: Point).z, #w.points, e.ci))
            if e.out_at ~= nil and e.hold == nil then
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
end

-- The goal's spot is someone else's: another spot of the lot that is free, else the net (phone, then what the game has free
-- near by). The point behind the house is no way out here: on open grounds it is the taken spot itself.
-- One of their own beside them takes nothing from anybody.
local SPOT_LOOK, SPOT_ASIDE = 6, 3
local function taken(e: Leaving, s: Drops.Spot): boolean
    local theirs: { string } = {}
    for _, o in if e.order ~= nil then leaving else {} do
        if o.lead == e.lead then
            table.insert(theirs, o.ped)
        end
    end
    return Scen.taken(e.ped, s, theirs)
end

local function spot_taken(e: Leaving, fp: Point): boolean
    local goals = e.goals :: { Goal }
    local g = goals[e.ci]
    local s = if g ~= nil then g.spot else nil
    if s == nil or not taken(e, s :: Drops.Spot) then
        return false
    end
    table.remove(goals, e.ci)
    Walk.forget(e.ped)
    if e.phase == "spot_start" then
        call("TASK::CLEAR_PED_TASKS", "h,b->", e.ped, false)
    end
    for i, o in goals do
        if o.spot ~= nil and not taken(e, o.spot :: Drops.Spot) then
            log(string.format("spot %08X is taken: to another one", (s :: Drops.Spot).scenario))
            e.goal, e.ci, e.ask, e.ask_t, e.cleared_ci, e.phase = nil, i, nil, 0, nil, "yard_plan"
            return true
        end
    end
    e.why = string.format("spot %08X taken", (s :: Drops.Spot).scenario)
    into_net(e, distance(fp, s :: Drops.Spot) < SPOT_ASIDE)
    return true
end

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
    local what = if g.spot ~= nil then string.format("spot %08X", (g.spot :: Drops.Spot).scenario)
        elseif g.lot ~= nil then string.format("places for %d", #(g.lot :: Drops.Lot)) else "back"
    local function fits(w: Nav.Walk): boolean
        local last = w.points[#w.points]
        return distance(last, g.p) <= (if g.spot ~= nil or g.lot ~= nil then SPOT_END elseif g.hand then HAND_END else BACK_END)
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
            if g.lot ~= nil then
                local lot, ways = g.lot :: Drops.Lot, g.ways :: { Way }
                table.insert(ways, 1, { to = last, length = w.length })
                local q = lot[#lot - #ways]
                if q ~= nil then
                    g.p, e.open_way, e.clear_rounds = { x = q.x, y = q.y, z = q.z }, nil, 0
                    return
                end
            end
            e.goal, e.target, e.path, e.way = g, last, w.points, w.length
            if g.spot ~= nil then
                Scen.ahead(e.ped, (g.spot :: Drops.Spot).scenario)
            end
            log(string.format("house without a door: walk to the %s, %.0f m (%d points, ends %.1f m from it)", what,
                w.length, #w.points, d))
            if e.out_at ~= nil and e.hold == nil then
                if Walk.start(e.ped, last, if g.beside then 1.1 else 0.5, false, APPROACH_RISE, e.pace, w.length) then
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

-- On the way a fare out of view is gone only this far from the player: the camera may turn away for a moment.
local WALK_GONE_DISTANCE = 60
local function far_off(here: Point?, fp: Point?): boolean
    return here ~= nil and fp ~= nil and distance(here :: Point, fp :: Point) >= WALK_GONE_DISTANCE
end

-- IS_ENTITY_ON_SCREEN can say "off screen" for a fare in plain view.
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

-- A scenario takes seconds to start.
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

-- Left to the game at once, a fare at a spot walks off.
local function left_there(e: Leaving)
    log(string.format("fare left at the spot %.0f s after the start, the player is gone", e.t - (e.spot_at or e.t)))
    let_go(e.ped)
    table.insert(watched, { ped = e.ped, t = 0, d = -1, spot = e.spot :: Drops.Spot })
end

local function spot_tick(e: Leaving, dt: number, gone: boolean): boolean
    e.hidden = if gone then e.hidden + dt else 0
    if e.hidden >= HIDDEN_SECONDS then
        left_there(e)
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

-- Someone who only runs away is no danger.
local DANGER_RANGE = 40
M.DANGER_EVERY = 0.5
-- IS_PED_IN_COMBAT with an empty handle: in combat with anyone.
local NOBODY = string.rep("\0", 16)
local ROBBERY = 129
local danger_t = 0
function M.danger(p: Point, player: string?): (string?, Point?, boolean?)
    local okx, boom = call("FIRE::IS_EXPLOSION_IN_SPHERE", "i32,v3,f32->b", -1, p.x, p.y, p.z, DANGER_RANGE)
    if okx and boom == true then
        return "an explosion", nil, false
    end
    local pp = if player ~= nil then position(player :: string) else nil
    if pp ~= nil and distance(pp :: Point, p) <= DANGER_RANGE then
        local oks, shooting = call("PED::IS_PED_SHOOTING", "h->b", player)
        if oks and shooting == true then
            return "the player shooting", pp, true
        end
        local okm, melee = call("PED::IS_PED_IN_MELEE_COMBAT", "h->b", player)
        if okm and melee == true then
            return "the player fighting", pp, true
        end
    end
    -- asked twice a second: two calls a person, who it is only of the few who shoot or fight
    for _, ped in Peds.scan(p.x, p.y, p.z, DANGER_RANGE, Peds.PED_TYPE).handles do
        local oks, shooting = call("PED::IS_PED_SHOOTING", "h->b", ped)
        local okc, fighting = call("PED::IS_PED_IN_COMBAT", "h,h->b", ped, NOBODY)
        if ((oks and shooting == true) or (okc and fighting == true)) and Peds.ordinary(ped, true, true) then
            local at = position(ped)
            return string.format("someone %s, %.0f m off, %s", if oks and shooting == true then "shooting" else "fighting",
                if at ~= nil then distance(at :: Point, p) else -1,
                if yes("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", ped, false, false, false) then "in a car" else "on foot"), at, false
        end
    end
    local okr, robbery = call("EVENT::IS_SHOCKING_EVENT_IN_SPHERE", "i32,v3,f32->b", ROBBERY, p.x, p.y, p.z, DANGER_RANGE)
    if okr and robbery == true then
        return "a robbery", nil, false
    end
    return nil, nil, nil
end

-- Out of our hands, to react to the danger as the game's people do.
function M.flee(ped: string)
    unplan(ped)
    call("TASK::CLEAR_PED_TASKS", "h,b->", ped, false)
    let_go(ped)
end

function M.own(ped: string)
    unplan(ped)
    let_go(ped)
end

function M.back(ped: string)
    unplan(ped)
end

-- Kept as ours, a body lies there for good.
function M.lost(ped: string)
    unplan(ped)
    if exists(ped) then
        let_go(ped)
    else
        Mind.forget(ped)
    end
end

function M.dragged(ped: string, cab: string?)
    if not exists(ped) then
        return
    end
    unplan(ped)
    local e = new_leaving(ped, cab, nil, nil, nil, false)
    e.phase, e.why, e.stranded = "dragged", nil, true
    table.insert(leaving, e)
end

-- A task given while they are pulled or lie there is lost.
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

-- The drive is the game's own for someone who takes a car at the roadside.
local CAR_FIGHT, CAR_FREE, CAR_LOST, CAR_LIMIT = 8, 6, 40, 45
-- Beaten off (knocked down, pushed from the door), their task is gone.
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

local function from_here(e: Leaving, fp: Point, n: number?)
    Nav.drop(e.ask)
    e.ci, e.ask, e.ask_t, e.target, e.near_end, e.cleared_ci = 1, nil, 0, nil, nil, nil
    if e.yard ~= nil and (e.goals == nil or e.n ~= n) then
        e.goals, e.n = goals_of(e.yard :: Drops.Yard, n), n
    end
    if e.door ~= nil then
        e.cands, e.base, e.nx, e.ny = approach_points(e.door :: Drops.Door, fp)
        e.phase = "plan"
    elseif e.goals ~= nil then
        e.phase = "yard_plan"
    else
        linger(e, e.why or "no door to go in by")
    end
end

local function set_off(e: Leaving, fp: Point?)
    if e.n ~= nil and fp ~= nil then
        from_here(e, fp)
    elseif e.phase == "ready" then
        start_walk(e)
    elseif e.phase == "yard_ready" then
        -- a walk ends some 0.7 m past its word
        local short = e.goal ~= nil and (e.goal :: Goal).beside == true
        if Walk.start(e.ped, e.target :: Point, if short then 1.1 else 0.5, false, APPROACH_RISE, e.pace, e.way) then
            e.phase = "yard_walk"
        else
            linger(e, "no walk could be given")
        end
    elseif e.phase == "no_way" then
        linger(e, e.why or "no walk to the door")
    elseif e.phase == "held" and fp ~= nil then
        from_here(e, fp)
    end
end

function M.plan_for(ped: string, n: number)
    local e = leaving_of(ped)
    if e == nil or e.yard == nil or e.n == n then
        return
    end
    local fp = position(ped)
    if fp ~= nil then
        from_here(e, fp :: Point, n)
    end
end

function M.lot(ped: string): (Drops.Lot?, { Way }, boolean)
    local e = leaving_of(ped)
    local g = if e ~= nil and e.goals ~= nil then (e.goals :: { Goal })[e.ci] else nil
    if e == nil or g == nil or g.lot == nil or (e.phase ~= "yard_plan" and e.phase ~= "yard_ready") then
        return nil, {}, false
    end
    return if e.phase == "yard_ready" then g.lot else nil, g.ways or {}, true
end

function M.next_lot(ped: string)
    local e = leaving_of(ped)
    if e ~= nil and e.phase == "yard_ready" then
        next_goal(e, "places for several")
        e.goal, e.target, e.ask_t, e.phase = nil, nil, 0, "yard_plan"
    end
end

function M.to_place(ped: string, way: Way, q: Point, h: number, does: number)
    local e = leaving_of(ped)
    if e == nil then
        return
    end
    local goals: { Goal } = { { p = { x = q.x, y = q.y, z = q.z }, looked = true, spot = { x = q.x, y = q.y, z = q.z, heading = math.round(math.deg(h)) % 360, scenario = does } } }
    if e.yard ~= nil then
        table.insert(goals, { p = (e.yard :: Drops.Yard).back, hand = (e.yard :: Drops.Yard).hand })
    end
    Walk.start(ped, way.to, 0.5, false, APPROACH_RISE, nil, way.length)
    e.goals, e.goal, e.ci, e.n, e.phase = goals, goals[1], 1, nil, "held"
end

function M.at_place(ped: string, does: number)
    local e = leaving_of(ped)
    local s = if e ~= nil and e.goal ~= nil then (e.goal :: Goal).spot else nil
    if e == nil or e.hold == nil or s == nil then
        return
    end
    if e.phase ~= "spot" then
        e.phase, e.spot, e.spot_at = "spot", s, e.t
    end
    s.scenario = does
end

local function go_with(e: Leaving, fp: Point)
    local l = leaving_of(e.lead :: string)
    if l ~= nil and l.phase == "with" then
        e.phase, e.queue_t = "with", 0
    elseif l == nil or l.phase == "wander" then
        from_here(e, fp)
    elseif l.goals ~= nil then
        local goals: { Goal } = {}
        for _, g in l.goals :: { Goal } do
            if g.spot == nil and g.lot == nil then
                table.insert(goals, { p = g.p, hand = g.hand })
            end
        end
        e.goals, e.ci, e.ask, e.ask_t, e.cleared_ci, e.phase = goals, 1, nil, 0, nil, "yard_plan"
    elseif e.door ~= nil and l.target ~= nil then
        e.cands, e.base, e.nx, e.ny = l.cands, l.base, l.nx, l.ny
        e.target, e.path, e.way, e.was_open, e.ahead = l.target, l.path, l.way, l.was_open, true
        start_walk(e)
    else
        from_here(e, fp)
    end
end

-- Someone of theirs is in the doorway: the next one waits a few steps off.
local QUEUE_AT, QUEUE_LIMIT = 3.2, 15
local function door_busy(e: Leaving): boolean
    for _, o in leaving do
        if o ~= e and o.lead == e.lead and o.phase == "enter" then
            return true
        end
    end
    return false
end

-- The player pushed them or stays at their heels. True when they are the game's from now on.
local function pressed(e: Leaving, how: string): boolean
    local own = e.home == true
    if e.net ~= nil and e.phase == "net" then
        Net.nudge(e.net :: Net.Net)
    end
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
    e.ask, e.hold = nil, nil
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

-- Face to face with the player until they leave them alone, then on where they were going: who was in already goes on
-- in there. True when let go.
local CONFRONT_FAR, CONFRONT_CALM, CONFRONT_LIMIT = 15, 3, 60
local function confront_tick(e: Leaving, fp: Point?, here: Point?, dt: number): boolean
    local far = fp == nil or here == nil or distance(here :: Point, fp :: Point) > CONFRONT_FAR
    e.calm = if far then (e.calm or 0) + dt else 0
    local n = e.inside
    local still = n ~= nil and fp ~= nil and Inside.still(n :: Inside.Inside, fp :: Point)
    if (e.calm :: number) > CONFRONT_CALM and fp ~= nil then
        log(string.format("fare left alone after %.0f s: on their way again", e.t - (e.since or e.t)))
        call("TASK::CLEAR_PED_TASKS", "h,b->", e.ped, false)
        if still then
            e.phase = "inside"
            Inside.again(n :: Inside.Inside, fp :: Point)
        else
            if n ~= nil then
                log("came out after the player: in by the door again")
                e.inside = nil
            end
            from_here(e, fp :: Point)
        end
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
    bands_tick(dt)
    Scen.tick()
    danger_t += dt
    local look = danger_t >= M.DANGER_EVERY
    if look then
        danger_t = 0
    end
    -- several people together are asked about once
    local asked: { { p: Point, why: string? } } = {}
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
        if e.leave_at ~= nil and e.out_at == nil and U.clock >= (e.leave_at :: number) and U.speed(e.cab :: string) < STANDS then
            e.leave_at, e.told_at = nil, U.clock
            call("TASK::TASK_LEAVE_VEHICLE", "h,h,i32,u64,u64,u64,i32->", e.ped, e.cab :: string, 0, 0, 0, 0, 0)
        end
        -- out = no longer in the car at all (a task given during the exit animation would cut it off)
        local inside = false
        if e.out_at == nil and e.cab ~= nil and exists(e.cab) then
            local oki, s = call("PED::IS_PED_IN_VEHICLE", "h,h,b,b,b->b", e.ped, e.cab :: string, false, false, false)
            inside = oki and s == true
        end
        if not inside and e.out_at == nil then
            e.out_at = e.t
            Mind.loose(e.ped)
            if e.hold == nil then
                if e.cab ~= nil and exists(e.cab) then
                    M.shut_doors(e.cab :: string)
                end
                set_off(e, position(e.ped))
            end
        end
        if e.told_at ~= nil and e.out_at == nil and U.clock - (e.told_at :: number) > TOLD_AGAIN and U.speed(e.cab :: string) < 0.5 then
            e.told_at = U.clock
            log(string.format("still in the cab %.0f s after the word: told to get out again", e.t))
            call("TASK::TASK_LEAVE_VEHICLE", "h,h,i32,u64,u64,u64,i32->", e.ped, e.cab :: string, 0, 0, 0, 0, 0)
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
            local dp = if e.danger == nil then position(e.ped) else nil
            local why: string?, known = nil, false
            for _, a in asked do
                if e.order ~= nil and dp ~= nil and distance(a.p, dp :: Point) < 10 then
                    why, known = a.why, true
                end
            end
            if dp ~= nil and not known then
                why = M.danger(dp :: Point, player)
                table.insert(asked, { p = dp :: Point, why = why })
            end
            if why ~= nil then
                local how = string.format("danger near the fare (%s, %s after %.0f s)", why, e.phase, e.t)
                if not off_in_danger(e, how) then
                    log(how .. ": let go, reacts as any passer-by")
                    M.flee(e.ped)
                end
                continue
            end
        end
        if e.phase == "plan" or e.phase == "yard_plan" then
            if e.phase == "plan" then
                plan_tick(e, dt)
            else
                yard_plan_tick(e, dt)
            end
            if e.hold == nil then
                continue
            end
        end
        if e.out_at == nil then
            continue
        end
        local fp = position(e.ped)
        -- Far from the player is not out of the picture: beyond SIGHT a fare still counts as seen while the game shows them.
        local seen = here ~= nil and fp ~= nil and (distance(here, fp) <= SIGHT or not off_screen(e, fp))
        local hold = e.hold
        if hold ~= nil and e.phase ~= "confront" then
            e.hidden = if off_screen(e, fp) and far_off(here, fp) then e.hidden + dt else 0
            if not seen or e.hidden >= HIDDEN_SECONDS then
                if e.phase == "spot" then
                    left_there(e)
                else
                    log(string.format("one of several gone after %.0f s, the player is gone (%s)", e.t, e.phase))
                    gone_in(e)
                end
                table.remove(leaving, i)
                continue
            end
            local what = hold(dt)
            if what ~= "stay" and fp ~= nil then
                e.hold, e.hidden = nil, 0
                if what == "with" then
                    go_with(e, fp :: Point)
                else
                    set_off(e, fp)
                end
            end
            continue
        end
        if e.phase == "with" then
            e.hidden = if off_screen(e, fp) and far_off(here, fp) then e.hidden + dt else 0
            if not seen or e.hidden >= HIDDEN_SECONDS then
                log(string.format("one of several gone after %.0f s, the player is gone (%s)", e.t, e.phase))
                gone_in(e)
                table.remove(leaving, i)
                continue
            end
            with_tick(e, dt)
            continue
        end
        if e.phase == "queue" then
            e.queue_t = (e.queue_t or 0) + dt
            if not door_busy(e) or (e.queue_t :: number) > QUEUE_LIMIT then
                start_walk(e)
            end
            continue
        end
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
            -- someone of the game's may step onto the spot before the action starts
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
            if e.order ~= nil and fp ~= nil and distance(fp :: Point, e.target :: Point) < QUEUE_AT and door_busy(e) then
                Walk.forget(e.ped)
                call("TASK::CLEAR_PED_TASKS", "h,b->", e.ped, false)
                call("TASK::TASK_STAND_STILL", "h,i32->", e.ped, -1)
                e.phase, e.queue_t = "queue", 0
                log("someone of theirs is in the doorway: waits")
                continue
            end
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
        e.danger = if e.danger ~= nil and e.phase == "wander" then e.danger + dt else e.danger
        if far or e.t > CALM_SECONDS or (e.danger or 0) >= RELEASE_AFTER then
            local okc, fighting = call("PED::IS_PED_IN_COMBAT", "h,h->b", e.ped, player or e.ped)
            local first = if e.lead ~= nil and e.lead ~= e.ped and exists(e.lead :: string) then position(e.lead :: string) else nil
            log(string.format("fare let go after %.0f s (in combat with the player: %s)%s", e.t, tostring(okc and fighting),
                if first ~= nil and fp ~= nil then string.format(", %.1f m from the first of them", distance(first :: Point, fp :: Point)) else ""))
            let_go(e.ped)
            table.remove(leaving, i)
        end
    end
    Clear.prune(function(owner: string): boolean
        return leaving_of(owner) ~= nil or string.sub(owner, 1, 7) == "pickup "
    end)
end

function M.on_foot(): number
    return #leaving
end

function M.let_all_go()
    for _, e in leaving do
        Walk.forget(e.ped)
        Nav.drop(e.ask)
        Inside.drop(e.inside)
        pcall(let_go, e.ped)
    end
    leaving = {}
    watched = {}
    for _, b in bands do
        disband(b)
    end
    bands = {}
    Clear.release_all()
    Scen.release()
end

return M
