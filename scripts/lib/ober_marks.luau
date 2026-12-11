--!strict
-- What the map shows of the ride, as a mission shows its own: one blip on the current target and a route in the
-- mission colour in an own GPS slot (VISE::_START_GPS_ROUTE), never the player's waypoint. The fare's blip is a
-- coordinate blip moved along with the fare: a blip on the ped outlived a fare that vanished. While the player is
-- out of the car the cab is the target, after that the ride's target again.

local U = require("ober_util")
local call, log, distance, position = U.call, U.log, U.distance, U.position

local M = {}

type Point = { x: number, y: number, z: number }

M.STYLE_FARE = 0x1857A152 -- BLIP_STYLE_OBJECTIVE
M.STYLE_PLACE = 0x1857A152
M.STYLE_CAB = 0x1857A152

local SLOT = 2
local COLOR_OBJECTIVE = 0x0490DEB3
local ROUTE_FLAGS = 0
local NO_ENTITY = string.rep("\0", 16)
local REROUTE_M = 15
local REROUTE_EVERY = 3

type Target = { style: number, p: Point, entity: string? }

local ride: Target? = nil
local cab: string? = nil
local blip: number? = nil
local blip_style = 0
local routed: Point? = nil
local since_route = 0
local route_ok = true

local function remove_blip()
    if blip == nil then
        return
    end
    local b = buffer.create(4)
    buffer.writei32(b, 0, blip :: number)
    call("MAP::REMOVE_BLIP", "buf->", b)
    blip = nil
end

local function stop_route()
    if routed ~= nil then
        call("PATH::_STOP_ROUTE_IN_GPS_SLOT", "i32->", SLOT)
        routed = nil
    end
end

local function route(p: Point)
    if not route_ok then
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
    route(p)
end

local function current(): Target?
    if cab ~= nil then
        local p = position(cab :: string)
        if p ~= nil then
            return { style = M.STYLE_CAB, p = p, entity = cab }
        end
    end
    return ride
end

-- The ride's target: a point, or an entity (the fare) the blip and route follow.
function M.target(style: number, p: Point, entity: string?)
    ride = { style = style, p = p, entity = entity }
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

function M.clear()
    ride = nil
    if cab == nil then
        remove_blip()
        stop_route()
    end
end

function M.clear_all()
    ride = nil
    cab = nil
    remove_blip()
    stop_route()
end

-- Moves the blip along with a moving target, and the route once it lies far behind.
function M.tick(dt: number)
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
    if since_route > REROUTE_EVERY and (routed == nil or distance(routed :: Point, p) > REROUTE_M) then
        route(p)
    end
end

-- A reload leaves the last session's route in our slot.
function M.reset()
    call("PATH::_STOP_ROUTE_IN_GPS_SLOT", "i32->", SLOT)
end

return M
