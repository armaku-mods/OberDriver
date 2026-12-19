--!strict
-- What the map shows of the ride, as a mission shows its own: one blip on the current target and a route in the
-- mission colour in an own GPS slot (VISE::_START_GPS_ROUTE), never the player's waypoint. The fare's blip is a
-- coordinate blip moved along with the fare: a blip on the ped outlived a fare that vanished. While the player is
-- out of the car the cab is the target, after that the ride's target again.

local U = require("ober_util")
local GameUI = require("game_ui")
local call, log, distance, position = U.call, U.log, U.distance, U.position

local M = {}

type Point = { x: number, y: number, z: number }

M.STYLE_FARE = 0x1857A152 -- BLIP_STYLE_OBJECTIVE
M.STYLE_PLACE = 0x1857A152
M.STYLE_CAB = 0x1857A152
-- Blip names (global text block): "Pick-Up Location", "Customer", "Destination", "Vehicle".
M.NAME_PICKUP = 0x681A418A
M.NAME_FARE = 0x5BBBAF27
M.NAME_DEST = 0xDCA49336
M.NAME_CAB = 0x013C62B2

-- The game's turn indicators above the minimap follow a route in slot 0 only (probe 12-13: slot 0 with any flag word
-- showed them, slots 1-3 never). Missions route in slot 0 too: on a mission our route is dropped without a stop (it
-- may be theirs by then) and stopped once the mission is over.
local SLOT = 0
local COLOR_OBJECTIVE = 0x0490DEB3
local ROUTE_FLAGS = 0
local NO_ENTITY = string.rep("\0", 16)
local REROUTE_M = 15
local REROUTE_EVERY = 3

-- The next objective beside the current one (a ride's destination until the fare sits): the objective blip in a
-- second purple (an own style of VISE's map styles: parent's shape, own colours).
local SECOND_STYLE_NAME = "ober_next"
local SECOND_COLOR = 0x8E5CF7

type Target = { style: number, p: Point, entity: string?, no_route: boolean?, label: number? }

local ride: Target? = nil
local cab: string? = nil
local blip: number? = nil
local blip_style = 0
local blip_label: number? = nil
local routed: Point? = nil
local left_over = false
local since_route = 0
local route_ok = true
-- The player's blue waypoint takes the route display from slot 0, and removing it left our route gone (session 52):
-- while the waypoint is set ours is only remembered (the slot is neither started nor stopped), and started once it
-- is removed. No tick comes while the map is open (VISE 0.6.0): a waypoint set and removed in one visit is never
-- seen, so after every stand-still of the game the route is started again as well.
local WAYPOINT_CHECK_EVERY = 1
local since_check = 0
local waypoint = false

local second: number? = nil
local second_style: number? = nil
local second_style_tried = false

local function remove_second()
    if second == nil then
        return
    end
    local b = buffer.create(4)
    buffer.writei32(b, 0, second :: number)
    call("MAP::REMOVE_BLIP", "buf->", b)
    second = nil
end

local function style_of_second(): number
    if not second_style_tried then
        second_style_tried = true
        local style, err = GameUI.map.style(SECOND_STYLE_NAME, { parent = M.STYLE_PLACE,
            sprite_color = SECOND_COLOR, frame_color = SECOND_COLOR })
        second_style = style
        log(if style ~= nil then string.format("second mark style %08X (colour %06X)", style :: number, SECOND_COLOR)
            else "second mark style not made: " .. tostring(err))
    end
    return second_style or M.STYLE_PLACE
end

local function name(id: number, label: number?)
    if label ~= nil then
        call("MAP::_BLIP_SET_TEXT_BY_HASH", "i32,u32->", id, label)
    end
end

-- A second point on the map in the second purple, no route, named by a label; nil removes it.
function M.second(p: Point?, label: number?)
    if p == nil then
        remove_second()
        return
    end
    local q = p :: Point
    if second ~= nil then
        call("MAP::SET_BLIP_COORDS", "i32,v3->b", second, q.x, q.y, q.z)
        name(second :: number, label)
        return
    end
    local ok, id = call("MAP::BLIP_ADD_FOR_COORDS", "u32,v3->i32", style_of_second(), q.x, q.y, q.z)
    if ok and type(id) == "number" and id ~= 0 then
        second = id
        name(id, label)
    end
end

local function remove_blip()
    if blip == nil then
        return
    end
    local b = buffer.create(4)
    buffer.writei32(b, 0, blip :: number)
    call("MAP::REMOVE_BLIP", "buf->", b)
    blip = nil
    blip_label = nil
end

local function stop_route()
    if routed ~= nil then
        if not waypoint then
            call("PATH::_STOP_ROUTE_IN_GPS_SLOT", "i32->", SLOT)
        end
        routed = nil
    end
end

local function route(p: Point)
    if not route_ok then
        return
    end
    if waypoint then
        routed = p
        return
    end
    -- Stopped first: a new route in the slot may leave the old one's end mark on the minimap.
    if routed ~= nil and distance(routed :: Point, p) > 1 then
        stop_route()
    end
    local ok, started = call("VISE::_START_GPS_ROUTE", "i32,u32,u32,v3,h->i32", SLOT, COLOR_OBJECTIVE, ROUTE_FLAGS,
        p.x, p.y, p.z, NO_ENTITY)
    if not ok then
        route_ok = false
        log("no route: VISE::_START_GPS_ROUTE unavailable")
        return
    end
    if started ~= 1 then
        log(string.format("route to %.1f %.1f refused", p.x, p.y))
    end
    routed = p
    since_route = 0
end

local function watch_waypoint(dt: number)
    local back = U.stood > 0
    since_check += dt
    if since_check < WAYPOINT_CHECK_EVERY and not back then
        return
    end
    since_check = 0
    local okw, w = call("MAP::IS_WAYPOINT_ACTIVE", "->b")
    local on = okw and w == true
    if on ~= waypoint then
        waypoint = on
        local okh, has = call("PATH::_HAS_ROUTE_IN_GPS_SLOT", "i32->b", SLOT)
        log(string.format("player's waypoint %s (route in slot %d: %s)", if on then "set" else "removed", SLOT,
            if okh then tostring(has) else "?"))
    elseif not back or on or routed == nil then
        return
    else
        log(string.format("the game stood still for %.1f s: our route started again", U.stood))
    end
    if not on and routed ~= nil then
        local p = routed :: Point
        routed = nil
        route(p)
    end
end

local function show(t: Target)
    local p = t.p
    if t.entity ~= nil then
        p = position(t.entity :: string) or p
    end
    if blip ~= nil and blip_style == t.style then
        call("MAP::SET_BLIP_COORDS", "i32,v3->b", blip, p.x, p.y, p.z)
    else
        remove_blip()
        local ok, id = call("MAP::BLIP_ADD_FOR_COORDS", "u32,v3->i32", t.style, p.x, p.y, p.z)
        if ok then
            blip = id
            blip_style = t.style
        end
    end
    if blip ~= nil and t.label ~= blip_label then
        name(blip :: number, t.label)
        blip_label = t.label
    end
    if t.no_route then
        stop_route()
    else
        route(p)
    end
end

local function current(): Target?
    if cab ~= nil then
        local p = position(cab :: string)
        if p ~= nil then
            return { style = M.STYLE_CAB, p = p, entity = cab, label = M.NAME_CAB }
        end
    end
    return ride
end

-- The ride's target: a point, or an entity (the fare) the blip and route follow.
function M.target(style: number, p: Point, entity: string?, label: number?)
    ride = { style = style, p = p, entity = entity, label = label }
    if cab == nil then
        show(ride :: Target)
    end
end

-- A point marked on the map without a route to it (an offered ride's destination).
function M.spot(style: number, p: Point, label: number?)
    ride = { style = style, p = p, no_route = true, label = label }
    if cab == nil then
        show(ride :: Target)
    end
end

-- Player out of the car: the cab is the target until `cab_back` (nil) is called.
function M.away(the_cab: string?)
    if the_cab == cab then
        return
    end
    cab = the_cab
    local t = current()
    if t ~= nil then
        show(t)
    else
        remove_blip()
        stop_route()
    end
end

-- The route off, the point on the map stays with its target: the cab has stopped for the fare.
function M.end_route()
    if ride ~= nil then
        (ride :: Target).no_route = true
        if cab == nil then
            stop_route()
        end
    end
end

-- The current target off (the second point stays).
function M.clear()
    ride = nil
    if cab == nil then
        remove_blip()
        stop_route()
    end
end

function M.clear_all()
    remove_second()
    ride = nil
    cab = nil
    remove_blip()
    stop_route()
end

-- Moves the blip along with a moving target, and the route once it lies far behind.
function M.tick(dt: number)
    watch_waypoint(dt)
    local t = current()
    if t == nil or t.entity == nil or blip == nil then
        return
    end
    local p = position(t.entity :: string)
    if p == nil then
        return
    end
    call("MAP::SET_BLIP_COORDS", "i32,v3->b", blip, p.x, p.y, p.z)
    since_route += dt
    if not t.no_route and since_route > REROUTE_EVERY and (routed == nil or distance(routed :: Point, p) > REROUTE_M) then
        route(p)
    end
end

-- A reload leaves the last session's route in our slot (not stopped while a mission holds the slot).
function M.reset(mission: boolean)
    local okw, w = call("MAP::IS_WAYPOINT_ACTIVE", "->b")
    if mission then
        left_over = true
    elseif not (okw and w == true) then
        call("PATH::_STOP_ROUTE_IN_GPS_SLOT", "i32->", SLOT)
    end
end

-- A mission started: our marks off, our route only forgotten (the mission may have set its own in the slot).
function M.mission_started()
    if routed ~= nil then
        left_over = true
        routed = nil
    end
    M.clear_all()
end

-- The mission is over: a route of ours it never replaced goes now.
function M.mission_over()
    if left_over then
        left_over = false
        call("PATH::_STOP_ROUTE_IN_GPS_SLOT", "i32->", SLOT)
        log("route slot cleared after the mission")
    end
end

return M
