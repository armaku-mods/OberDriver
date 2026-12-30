--!strict
-- What the map shows of the ride, as a mission does. The fare's blip is a coordinate blip moved along:
-- a blip on the ped outlives a fare that vanishes.

local U = require("ober_util")
local GameUI = require("game_ui")
local call, log, distance, position = U.call, U.log, U.distance, U.position

local M = {}

type Point = { x: number, y: number, z: number }

M.STYLE_FARE = 0x1857A152
M.STYLE_PLACE = 0x1857A152
M.STYLE_CAB = 0x1857A152
M.NAME_PICKUP = 0x681A418A
M.NAME_FARE = 0x5BBBAF27
M.NAME_DEST = 0xDCA49336
M.NAME_CAB = 0x013C62B2

-- The game draws the distance under a mark only at the blip that is the target of the route in GPS slot 1, the
-- missions' slot. VISE's route call builds no blip target, so the game's structs are built here, in a buffer whose
-- address counts only once a checked read there gave its own bytes back. Without that the route goes to the mark's
-- place in slot 0, and no distance shows.
local SLOT_BLIP, SLOT_POINT = 1, 0
local COLOR_OBJECTIVE = 0x0490DEB3
local ROUTE_FLAGS = 0
local NO_ENTITY = string.rep("\0", 16)
local REROUTE_M = 15
local REROUTE_EVERY = 3
-- The script object type of a route target that is a blip (low and high half). Its flags: the route's end follows the
-- blip, and the game is told when the blip is gone.
local BLIP_TARGET_LO, BLIP_TARGET_HI = 0x4726D556, 0x9AC0DF4C
local TARGET_FLAGS = 5
-- From a 16-byte boundary: the params, the target 8 past a boundary (as a script object sits), its type descriptor.
local ARENA = 0xC0
local PARAMS, TARGET, DESC = 0x00, 0x48, 0x60
local P_SLOT, P_COLOUR, P_FLAGS, P_SETTINGS, P_TARGET = 0x08, 0x1C, 0x20, 0x28, 0x30

-- The objective's sprite on the waypoint style, which hands its mark over from the compass to the world farther out
-- and keeps the distance there. Where VISE makes no style the objective style stands in, with a modifier that keeps
-- the distance on inside its hand-over.
local STYLE_WAYPOINT = 0x85C4987B
local SPRITE_OBJECTIVE = 0xDDFBA6AB
local MARK_STYLE_NAME = "ober_mark"
local MARK_COLOR = 0xFF74A6
local NO_RANGE = 0x11FE3AE6

-- The fare's mark has no distance in the world: the route's blip is left out of the world, and a second one without a
-- route stands there. Both modifiers are nothing but a list of views.
local NOT_IN_WORLD, WORLD_ONLY = 0x60E6E8EE, 0x7AE9C228

local SECOND_STYLE_NAME = "ober_next"
local SECOND_COLOR = 0x8E5CF7

type Target = { style: number, p: Point, entity: string?, no_route: boolean?, label: number?, bare: boolean? }

local ride: Target? = nil
local cab: string? = nil
local blip: number? = nil
local blip_style = 0
local blip_label: number? = nil
local blip_ranged = false
local in_world: number? = nil
local bare_refused = false
local routed: Point? = nil
local routed_blip: number? = nil
local routed_slot = SLOT_BLIP
local left_over = false
local since_route = 0
local route_ok = true
-- "blip": to the mark itself in slot 1; "point": to its place in slot 0 through VISE.
local way: string? = nil
local arena = buffer.create(ARENA)
local cell = buffer.create(8)
local origin = 0
local pad = 0
-- In slot 0 the player's waypoint takes the route and removing it drops ours: while it is set ours is only remembered.
-- No tick comes while the map is open, so after every stand-still the route is started again.
local WAYPOINT_CHECK_EVERY = 1
local since_check = 0
local waypoint = false

local second: number? = nil
local mark_style: number? = nil
local mark_style_tried = false
local second_style: number? = nil
local second_style_tried = false

local function drop(id: number)
    local b = buffer.create(4)
    buffer.writei32(b, 0, id)
    call("MAP::REMOVE_BLIP", "buf->", b)
end

local function remove_second()
    if second == nil then
        return
    end
    drop(second :: number)
    second = nil
end

local function style_of_mark(): number
    if not mark_style_tried then
        mark_style_tried = true
        local style, err = GameUI.map.style(MARK_STYLE_NAME, { parent = STYLE_WAYPOINT, sprite = SPRITE_OBJECTIVE,
            sprite_color = MARK_COLOR, frame_color = MARK_COLOR })
        mark_style = style
        log(if style ~= nil then string.format("mark style %08X (the waypoint style's ranges, colour %06X)", style :: number, MARK_COLOR)
            else "mark style not made, the objective style stands in: " .. tostring(err))
    end
    return mark_style or M.STYLE_PLACE
end

local function style_of_second(): number
    if not second_style_tried then
        second_style_tried = true
        local style, err = GameUI.map.style(SECOND_STYLE_NAME, { parent = if style_of_mark() == mark_style then STYLE_WAYPOINT else M.STYLE_PLACE,
            sprite = SPRITE_OBJECTIVE, sprite_color = SECOND_COLOR, frame_color = SECOND_COLOR })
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

local function limit(id: number, views: number): boolean
    local ok, r = call("MAP::BLIP_ADD_MODIFIER", "i32,u32->b", id, views)
    return ok and r == true
end

local function unbare()
    if in_world == nil then
        return
    end
    call("MAP::BLIP_REMOVE_MODIFIER", "i32,u32->b", in_world :: number, WORLD_ONLY)
    drop(in_world :: number)
    in_world = nil
    if blip ~= nil then
        call("MAP::BLIP_REMOVE_MODIFIER", "i32,u32->b", blip :: number, NOT_IN_WORLD)
    end
end

local function bare(p: Point)
    if in_world ~= nil then
        call("MAP::SET_BLIP_COORDS", "i32,v3->b", in_world, p.x, p.y, p.z)
        return
    end
    if blip == nil or way ~= "blip" or bare_refused then
        return
    end
    local ok, id = call("MAP::BLIP_ADD_FOR_COORDS", "u32,v3->i32", style_of_mark(), p.x, p.y, p.z)
    if not ok or type(id) ~= "number" or id == 0 then
        return
    end
    if limit(id, WORLD_ONLY) and limit(blip :: number, NOT_IN_WORLD) then
        in_world = id
        log("the fare's mark in the world without a distance, the route as it was")
        return
    end
    drop(id)
    bare_refused = true
    log("the fare's mark keeps its distance: the game refused a modifier")
end

local function put64(b: buffer, offset: number, n: number)
    buffer.writeu32(b, offset, n % 0x100000000)
    buffer.writeu32(b, offset + 4, math.floor(n / 0x100000000))
end

-- tostring() gives the object's address; how far behind it the bytes lie is found by a checked read, which costs
-- milliseconds: once at the load.
local function prove(): (boolean, string)
    local memory = (vise :: any).memory
    if memory == nil or memory.read == nil then
        return false, "this VISE has no checked read"
    end
    local hex = string.match(tostring(arena), "0x(%x+)")
    local object = if hex ~= nil then tonumber(hex, 16) else nil
    if object == nil then
        return false, "no address in '" .. tostring(arena) .. "'"
    end
    for i = 0, ARENA - 1 do
        buffer.writeu8(arena, i, math.random(0, 255))
    end
    local want = buffer.readstring(arena, 0, ARENA)
    for _, header in { 8, 16, 24, 32 } do
        local ok, got = pcall(memory.read, object + header, ARENA)
        if ok and got ~= nil and buffer.len(got) == ARENA and buffer.readstring(got, 0, ARENA) == want then
            local base = object + header
            pad = (16 - base % 16) % 16
            origin = base + pad
            return true, string.format("our buffer's bytes lie %d past its object", header)
        end
    end
    return false, "our buffer's bytes were not found by a checked read"
end

local function settle_way()
    local ok, why = prove()
    way = if ok then "blip" else "point"
    log(if ok then "the route goes to the mark itself in slot 1: " .. why
        else "the route goes to the mark's place in slot 0, no distance at the mark: " .. why)
end

-- False when the game's init did not write into our params.
local function route_to_blip(id: number): boolean
    buffer.fill(arena, 0, 0)
    put64(cell, 0, origin + PARAMS)
    local oki = call("PATH::_INIT_SCRIPTED_GPS_ROUTE_PARAMS", "buf->", cell)
    if not oki or buffer.readu32(arena, pad + PARAMS + P_FLAGS) == 0 then
        return false
    end
    buffer.writeu32(arena, pad + DESC + 0x10, BLIP_TARGET_LO)
    buffer.writeu32(arena, pad + DESC + 0x14, BLIP_TARGET_HI)
    put64(arena, pad + TARGET, origin + DESC)
    buffer.writei32(arena, pad + TARGET + 0x08, id)
    buffer.writei32(arena, pad + TARGET + 0x0C, TARGET_FLAGS)
    buffer.writeu32(arena, pad + PARAMS + P_SLOT, SLOT_BLIP)
    buffer.writeu32(arena, pad + PARAMS + P_COLOUR, COLOR_OBJECTIVE)
    put64(arena, pad + PARAMS + P_SETTINGS, 0)
    put64(arena, pad + PARAMS + P_TARGET, origin + TARGET)
    local oks = call("PATH::_START_SCRIPTED_GPS_ROUTE", "buf->", cell)
    return oks
end

local function stop_route()
    if routed ~= nil then
        if routed_slot == SLOT_BLIP or not waypoint then
            call("PATH::_STOP_ROUTE_IN_GPS_SLOT", "i32->", routed_slot)
        end
        routed, routed_blip = nil, nil
    end
end

local function remove_blip()
    if blip == nil then
        return
    end
    unbare()
    -- The route to it goes first: its target is this blip.
    if routed_blip == blip then
        stop_route()
    end
    if blip_ranged then
        call("MAP::BLIP_REMOVE_MODIFIER", "i32,u32->b", blip :: number, NO_RANGE)
        blip_ranged = false
    end
    drop(blip :: number)
    blip = nil
    blip_label = nil
end

local function route(p: Point)
    if not route_ok then
        return
    end
    if way == nil then
        settle_way()
    end
    if way == "blip" and blip ~= nil then
        -- The game takes the route's end from the blip: one that moves needs no new route.
        if routed ~= nil and routed_blip == blip then
            routed = p
            return
        end
        stop_route()
        if route_to_blip(blip :: number) then
            routed, routed_blip, routed_slot = p, blip, SLOT_BLIP
            since_route = 0
            return
        end
        way = "point"
        log("the game's init left our route params empty: the route goes to the mark's place in slot 0 from here on")
    end
    if waypoint then
        routed, routed_slot = p, SLOT_POINT
        return
    end
    -- Stopped first: a new route in the slot may leave the old one's end mark on the minimap.
    if routed ~= nil and distance(routed :: Point, p) > 1 then
        stop_route()
    end
    local ok, started = call("VISE::_START_GPS_ROUTE", "i32,u32,u32,v3,h->i32", SLOT_POINT, COLOR_OBJECTIVE, ROUTE_FLAGS,
        p.x, p.y, p.z, NO_ENTITY)
    if not ok then
        route_ok = false
        log("no route: VISE::_START_GPS_ROUTE unavailable")
        return
    end
    if started ~= 1 then
        log(string.format("route to %.1f %.1f refused", p.x, p.y))
    end
    routed, routed_slot = p, SLOT_POINT
    since_route = 0
end

local function watch_waypoint(dt: number)
    if way ~= "point" then
        return
    end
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
        local okh, has = call("PATH::_HAS_ROUTE_IN_GPS_SLOT", "i32->b", SLOT_POINT)
        log(string.format("player's waypoint %s (route in slot %d: %s)", if on then "set" else "removed", SLOT_POINT,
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
        local style = style_of_mark()
        local ok, id = call("MAP::BLIP_ADD_FOR_COORDS", "u32,v3->i32", style, p.x, p.y, p.z)
        if ok then
            blip = id
            blip_style = t.style
            if blip ~= nil and style ~= mark_style then
                local okm, r = call("MAP::BLIP_ADD_MODIFIER", "i32,u32->b", blip :: number, NO_RANGE)
                blip_ranged = okm and r == true
            end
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
    if t.bare then
        bare(p)
    else
        unbare()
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

function M.target(style: number, p: Point, entity: string?, label: number?)
    ride = { style = style, p = p, entity = entity, label = label, bare = entity ~= nil }
    if cab == nil then
        show(ride :: Target)
    end
end

function M.spot(style: number, p: Point, label: number?)
    ride = { style = style, p = p, no_route = true, label = label }
    if cab == nil then
        show(ride :: Target)
    end
end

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

function M.way_left(): number?
    if routed == nil then
        return nil
    end
    local ok, left = call("PATH::_GET_ROUTE_LENGTH_IN_GPS_SLOT", "i32->f32", routed_slot)
    return if ok and type(left) == "number" and left > 0 then left else nil
end

function M.end_route()
    if ride ~= nil then
        (ride :: Target).no_route = true
        if cab == nil then
            stop_route()
        end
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
    remove_second()
    ride = nil
    cab = nil
    remove_blip()
    stop_route()
end

-- A save was loaded: the old world's blips and route went with it, and their numbers may be the new world's.
function M.forget()
    second, blip, blip_label, routed, routed_blip = nil, nil, nil, nil, nil
    blip_ranged, in_world = false, nil
    ride, cab = nil, nil
end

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
    if in_world ~= nil then
        call("MAP::SET_BLIP_COORDS", "i32,v3->b", in_world, p.x, p.y, p.z)
    end
    since_route += dt
    if not t.no_route and way == "point" and since_route > REROUTE_EVERY
        and (routed == nil or distance(routed :: Point, p) > REROUTE_M) then
        route(p)
    end
end

-- A reload leaves the last session's route in slot 0 (not stopped while a mission runs or the player's waypoint holds
-- it). Slot 1 is the missions' own: a route of ours there goes with its blip.
function M.reset(mission: boolean)
    settle_way()
    local okw, w = call("MAP::IS_WAYPOINT_ACTIVE", "->b")
    if mission then
        left_over = true
    elseif not (okw and w == true) then
        call("PATH::_STOP_ROUTE_IN_GPS_SLOT", "i32->", SLOT_POINT)
    end
end

-- A mission started: our marks off, a route in slot 0 only forgotten (the mission may have set its own there).
function M.mission_started()
    if routed ~= nil then
        left_over = left_over or routed_slot == SLOT_POINT
        routed, routed_blip = nil, nil
    end
    M.clear_all()
end

function M.mission_over()
    if left_over then
        left_over = false
        call("PATH::_STOP_ROUTE_IN_GPS_SLOT", "i32->", SLOT_POINT)
        log("route slot cleared after the mission")
    end
end

return M
