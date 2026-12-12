--!strict
-- A fare on foot outside the cab: how they wait for it, and how they leave after the ride (to the door of the
-- destination, else off down the street).

local H = require("vise_helpers")
local U = require("ober_util")
local Walk = require("ober_walk")
local Nav = require("ober_nav")
local call, log, distance, position, exists, handle_buffer = U.call, U.log, U.distance, U.position, U.exists,
    U.handle_buffer

local M = {}

type Point = { x: number, y: number, z: number }

-- Passenger doors (0 front left, 1 front right, 2 rear left, 3 rear right).
M.PASSENGER_DOORS = { 1, 2, 3 }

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

-- How a fare waits once at the spot: faces the player, paces, or stands, and looks at the player. Returns its name.
function M.wait(ped: string): string
    local player = H.player_ped()
    local how = "still"
    local u = math.random()
    if player ~= nil and u < 0.4 then
        how = "faces the player"
        call("TASK::TASK_TURN_PED_TO_FACE_ENTITY", "h,h,i32,f32,f32,f32->", ped, player, -1, -1.0, -1.0, -1.0)
    elseif u < 0.75 then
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
-- A door farther than this from where the fare got out, or this much higher or lower: they walk off instead.
local DOOR_FAR, DOOR_RISE = 80, 4
-- Out of sight while walking to the door: gone in.
local SIGHT = 150
type Leaving = { ped: string, cab: string?, t: number, wandering: boolean, out_at: number?, door: Point?,
    walking: boolean, to: Point?, retried: boolean, asking: boolean, ask: number?, ask_t: number, missed: string? }
-- A door up a flight of stairs has no walkable spot beside it at its height: the game's foot path search is asked
-- for the way there, and its last point (on the nav mesh, at the door) is the goal when it lies this near the door.
-- Sent to the door frame itself, the fare stood still and then ran into the side of the stairs.
local PATH_END_NEAR, PATH_END_RISE, PATH_LONGEST, ASK_SECONDS = 4, 3, 120, 8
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

-- The fare gets out (if still seated) and leaves; to `door` when given.
function M.release(fare: string, cab: string?, door: Point?)
    if not exists(fare) then
        return
    end
    if cab ~= nil then
        local oks, seated = call("PED::IS_PED_SITTING_IN_VEHICLE", "h,h->b", fare, cab)
        if oks and seated then
            call("TASK::TASK_LEAVE_VEHICLE", "h,h,i32,u64,u64,u64,i32->", fare, cab, 0, 0, 0, 0, 0)
        end
    end
    table.insert(leaving, { ped = fare, cab = cab, t = 0, wandering = false, out_at = nil, door = door,
        walking = false, retried = false, asking = false, ask_t = 0 })
end

local function wander(e: Leaving)
    e.wandering = true
    call("TASK::TASK_WANDER_STANDARD", "h,f32,i32->", e.ped, 10.0, 0)
    call("PED::SET_PED_KEEP_TASK", "h,b->", e.ped, true)
end

-- To the door itself (no spot beside it, no walk found to it): near and level, else off down the street.
local function to_door_itself(e: Leaving, fp: Point, d: Point, why: string)
    local far = distance(fp, d)
    if far <= DOOR_FAR and math.abs(fp.z - d.z) <= DOOR_RISE and Walk.start(e.ped, d, 0.5) then
        e.walking = true
        e.to = d
        log(string.format("fare walks to the door, %.0f m (the door itself; %s)", far, why))
        return
    end
    log(string.format("door %.0f m away, %.1f m up: the fare walks off", far, d.z - fp.z))
    wander(e)
end

-- Out of the cab: to the door when it is near and level, else off down the street.
local function walk_off(e: Leaving)
    local fp = position(e.ped)
    local door = e.door
    if door == nil or fp == nil then
        wander(e)
        return
    end
    local d = door :: Point
    local spot, missed = Walk.door_spot(d, fp)
    if spot == nil then
        e.asking = true
        e.ask_t = 0
        e.missed = missed
        return
    end
    local to = spot :: Point
    local far = distance(fp, to)
    if far <= DOOR_FAR and math.abs(fp.z - to.z) <= DOOR_RISE and Walk.start(e.ped, to, 0.5) then
        e.walking = true
        e.to = to
        log(string.format("fare walks to the door, %.0f m (outside it)", far))
        return
    end
    log(string.format("door %.0f m away, %.1f m up: the fare walks off", far, to.z - fp.z))
    wander(e)
end

-- The foot path search for a door with no spot beside it; true while it still runs.
local function ask_door(e: Leaving, dt: number): boolean
    local fp = position(e.ped)
    local d = e.door :: Point
    if fp == nil then
        return true
    end
    e.ask_t += dt
    if e.ask == nil then
        if e.ask_t > ASK_SECONDS then
            e.asking = false
            to_door_itself(e, fp, d, "no foot path search; spot search: " .. tostring(e.missed))
            return false
        end
        e.ask = Nav.ask(fp, d)
        return true
    end
    local state, walk = Nav.read(e.ask :: number)
    if state == "pending" then
        return true
    end
    e.ask = nil
    e.asking = false
    if state == "found" and walk ~= nil then
        local w = walk :: Nav.Walk
        local last = w.points[#w.points]
        if distance(last, d) <= PATH_END_NEAR and math.abs(last.z - d.z) <= PATH_END_RISE and w.length <= PATH_LONGEST
            and Walk.start(e.ped, last, 0.5, false, 1.5) then
            e.walking = true
            e.to = last
            log(string.format("fare walks to the door by the foot path, %.0f m, %.1f m up (%d points)", w.length,
                last.z - fp.z, #w.points))
            return false
        end
        to_door_itself(e, fp, d, string.format("foot path ends %.1f m off, %+.1f m", distance(last, d), last.z - d.z))
        return false
    end
    to_door_itself(e, fp, d, "no foot path; spot search: " .. tostring(e.missed))
    return false
end

function M.tick(dt: number)
    local player = H.player_ped()
    local here = if player ~= nil then position(player) else nil
    for i = #leaving, 1, -1 do
        local e = leaving[i]
        e.t += dt
        if not exists(e.ped) then
            Walk.forget(e.ped)
            Nav.drop(e.ask)
            table.remove(leaving, i)
            continue
        end
        -- out = no longer in the car at all (a task given during the exit animation would cut it off)
        local inside = false
        if e.cab ~= nil and exists(e.cab) then
            local oki, s = call("PED::IS_PED_IN_VEHICLE", "h,h,b->b", e.ped, e.cab :: string, false)
            inside = oki and s == true
        end
        -- out: the door they left open shuts and they walk off at once
        if not inside and e.out_at == nil then
            e.out_at = e.t
            if e.cab ~= nil and exists(e.cab) then
                M.shut_doors(e.cab :: string)
            end
            walk_off(e)
        end
        if e.asking and ask_door(e, dt) then
            continue
        end
        local fp = position(e.ped)
        local seen = here ~= nil and fp ~= nil and distance(here, fp) <= SIGHT
        if e.walking then
            local state, by_nav = Walk.tick(e.ped, dt)
            if state == "there" or not seen then
                log(string.format("fare went in after %.0f s (%s)", e.t, if seen then "at the door" else "out of sight"))
                gone_in(e.ped)
                table.remove(leaving, i)
            elseif state == "stuck" and by_nav and not e.retried and e.to ~= nil then
                -- does the nav mesh walk move them at all? the straight walk once, for the log
                e.retried = true
                if not Walk.start(e.ped, e.to :: Point, 0.5, true) then
                    e.walking = false
                    wander(e)
                end
            elseif state == "stuck" then
                log(string.format("fare stuck %.0f m from the door: walks off", if fp ~= nil and e.door ~= nil
                    then distance(fp, e.door :: Point) else -1))
                e.walking = false
                wander(e)
            end
            continue
        end
        local far = here ~= nil and fp ~= nil and distance(here, fp) > CALM_DISTANCE
        if (e.wandering and far) or e.t > CALM_SECONDS then
            local okc, fighting = call("PED::IS_PED_IN_COMBAT", "h,h->b", e.ped, player or e.ped)
            log(string.format("fare let go after %.0f s (in combat with the player: %s)", e.t, tostring(okc and fighting)))
            let_go(e.ped)
            table.remove(leaving, i)
        end
    end
end

-- Script unload: every fare still leaving becomes an ordinary ped.
function M.let_all_go()
    for _, e in leaving do
        Walk.forget(e.ped)
        Nav.drop(e.ask)
        pcall(let_go, e.ped)
    end
    leaving = {}
end

return M
