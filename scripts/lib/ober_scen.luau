--!strict
-- The game's scenarios for a fare on foot: a type loaded ahead of its start (started unloaded, the game takes 5-7 s
-- and the fare stands about), the nearest free point of the map, and whether one runs.
-- 1.0.2.1, read from the handlers: _REQUEST_SCENARIO_TYPE_FOR_PED h,u32,i32,i32->i32 (ped, type, the parts to load as
-- bits, condition; the request's id, 0 refused), _HAS_SCENARIO_TYPE_LOADED and _REMOVE_SCENARIO_ASSET take that id.
local U = require("ober_util")
local Peds = require("ober_peds")
local call, log, exists, position, distance = U.call, U.log, U.exists, U.position, U.distance

local M = {}

type Point = { x: number, y: number, z: number }
type Request = { ped: string, scenario: number, id: number, at: number, loaded: number? }
-- Actions of one posture fit the same spot: which of them a fare does there is drawn anew each time (user 12-16: at a place one
-- knows it must not be the same every time). `idle`: types that only stand or lean, drawn away from, never drawn.
type Posture = { does: { number }, idle: { number } }
local POSTURES: { Posture } = {
    -- stand: smoke, cellphone, drink, drink_cellphone, eat_handheldfood
    { does = { 0x53C5566F, 0xA98783F1, 0x68AA60CB, 0xF65E45FB, 0xA399EA23 }, idle = { 0xC6315488, 0x219B88D6 } },
    -- lean_wall_back: smoke, cellphone, smoke_cellphone, drink, eat_handheldfood
    { does = { 0x4226A092, 0x289A69E5, 0xB0941CD8, 0xBB02456C, 0xA0BAD646 }, idle = { 0xC5B2C76A, 0xBCCE7A16 } },
    -- lean_wall_onleft: smoke, cellphone, drink
    { does = { 0xE7ECB39A, 0x7187F3F7, 0x1DC1B33D }, idle = { 0x8B90CC21 } },
    -- lean_wall_onright: smoke, cellphone, drink
    { does = { 0xC5B83646, 0x48E3E85C, 0x23D33338 }, idle = { 0xCFCF7AA5 } },
    -- lean_railing_front: smoke, cellphone, drink, cellphone_camera
    { does = { 0x2DBAD9FC, 0xF3343A59, 0xA1397A50, 0x7CCD8C4E }, idle = { 0xE947F606 } },
    -- lean_railing_onback: smoke, drink
    { does = { 0x215F6001, 0xC18DCFB7 }, idle = { 0xDA9A5D5D } },
    -- lean_railing_onleft: smoke, cellphone, drink
    { does = { 0x8AA25F61, 0x84C72295, 0xA27F81B8 }, idle = { 0x9543A08E } },
    -- lean_railing_onright: smoke, cellphone, drink
    { does = { 0x205E9E41, 0x5E34CE62, 0x128F2064 }, idle = { 0xA45F2C99 } },
    -- sit_steps: smoke, cellphone, drink, read
    { does = { 0xAB1DF317, 0x878CF877, 0x73596214, 0xDEFE3FE2 }, idle = { 0xC0364B35 } },
    -- sit_curb: smoke, cellphone, drink, eat_handheldfood
    { does = { 0xD7D5DC84, 0xA2141127, 0x43D7AD1C, 0xA0D0E293 }, idle = { 0x780C425A } },
    -- sit_ground: smoke, cellphone, drink, eat_handheldfood
    { does = { 0x5ECF315D, 0x0567F8BF, 0xCC094284, 0xADC6AB66 }, idle = { 0x74A70E3A } },
    -- sit_ground_backonwall: smoke, cellphone, drink
    { does = { 0xB5C3659E, 0x302E67D2, 0x76E04655 }, idle = {} },
}

M.PHONE = 0xA98783F1 -- stand_cellphone

local requests: { Request } = {}
local ALL_PARTS = 15
local KEEP = 180

-- Standing or leaning on their feet there: what is in the way is in the way (a chair is not).
local ON_FOOT = 8 -- the first postures
function M.on_foot(scenario: number): boolean
    for i, p in POSTURES do
        if table.find(p.does, scenario) ~= nil or table.find(p.idle, scenario) ~= nil then
            return i <= ON_FOOT
        end
    end
    return false
end

-- Something to do standing, anywhere.
function M.standing(not_this: number?): number
    return M.like(POSTURES[1].idle[1], not_this)
end

-- An action of the same posture as `scenario`, other than `not_this`; itself when it has no kin.
function M.like(scenario: number, not_this: number?): number
    for _, p in POSTURES do
        if table.find(p.does, scenario) ~= nil or table.find(p.idle, scenario) ~= nil then
            local list: { number } = {}
            for _, h in p.does do
                if h ~= not_this then
                    table.insert(list, h)
                end
            end
            return list[math.random(1, #list)]
        end
    end
    return scenario
end

function M.ahead(ped: string, scenario: number)
    for _, r in requests do
        if r.ped == ped and r.scenario == scenario then
            return
        end
    end
    local ok, id = call("STREAMING::_REQUEST_SCENARIO_TYPE_FOR_PED", "h,u32,i32,i32->i32", ped, scenario, ALL_PARTS, 0)
    if ok and type(id) == "number" and id ~= 0 then
        table.insert(requests, { ped = ped, scenario = scenario, id = id, at = U.clock })
    else
        log(string.format("scenario %08X not loaded ahead (%s)", scenario, tostring(id)))
    end
end

function M.state(ped: string, scenario: number): string
    for _, r in requests do
        if r.ped == ped and r.scenario == scenario then
            return if r.loaded ~= nil then string.format("loaded ahead in %.1f s", r.loaded :: number)
                else string.format("still loading after %.1f s", U.clock - r.at)
        end
    end
    return "not loaded ahead"
end

local function remove(r: Request)
    call("STREAMING::_REMOVE_SCENARIO_ASSET", "u32->b", r.id)
end

function M.tick()
    for i = #requests, 1, -1 do
        local r = requests[i]
        if not exists(r.ped) or U.clock - r.at > KEEP then
            remove(r)
            table.remove(requests, i)
        elseif r.loaded == nil then
            local ok, yes = call("STREAMING::_HAS_SCENARIO_TYPE_LOADED", "u32->b", r.id)
            if ok and yes == true then
                r.loaded = U.clock - r.at
            end
        end
    end
end

function M.release()
    for _, r in requests do
        remove(r)
    end
    requests = {}
end

function M.running(ped: string): (boolean, string)
    local oku, using = call("PED::IS_PED_USING_ANY_SCENARIO", "h,b->b", ped, false)
    local oka, active = call("TASK::IS_PED_ACTIVE_IN_SCENARIO", "h,b->b", ped, false)
    return (oku and using == true) or (oka and active == true),
        string.format("using %s, active %s", tostring(oku and using), tostring(oka and active))
end

function M.here(ped: string, scenario: number, heading: number): boolean
    local ok = call("TASK::TASK_START_SCENARIO_IN_PLACE_HASH", "h,u32,i32,b,u32,f32,b->", ped, scenario, -1, true, 0,
        heading, false)
    call("PED::SET_PED_KEEP_TASK", "h,b->", ped, true)
    return ok
end

-- On the spot itself and facing as it does (radians): the game takes the last steps and the turn. It needs 5-7 s; given
-- up after 5 it looked refused (12-14), and `here` in its place kept the way the fare came: leaning with no railing.
function M.at(ped: string, scenario: number, s: Point, heading: number): boolean
    call("TASK::CLEAR_PED_TASKS_IMMEDIATELY", "h,b,b->", ped, false, false)
    local ok = call("TASK::TASK_START_SCENARIO_AT_POSITION", "h,u32,v3,f32,i32,b,b,u32,f32,b->", ped, scenario, s.x, s.y,
        s.z, heading, -1, false, false, 0, -1.0, false)
    call("PED::SET_PED_KEEP_TASK", "h,b->", ped, true)
    return ok
end

-- Whether someone else stands at a spot: the game's own people use the same points. Anyone on their feet counts, the
-- game's script people and the player too (until 12-18 only passers-by, asked for within 1 m of the spot's point: that
-- lies on the ground, a body's place a metre over it).
local ROOM, LOOK, LEVEL = 1.0, 3, 2
function M.taken(ped: string, s: Point): boolean
    for _, o in Peds.scan(s.x, s.y, s.z + 1, LOOK, Peds.PED_TYPE).handles do
        local p = if o ~= ped then position(o) else nil
        if p ~= nil and distance(p :: Point, s) <= ROOM and math.abs((p :: Point).z - s.z - 1) <= LEVEL then
            local okv, visible = call("ENTITY::IS_ENTITY_VISIBLE", "h->b", o)
            local okc, seated = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", o, false, false, false)
            if not (okv and visible == false) and not (okc and seated == true) then
                return true
            end
        end
    end
    return false
end

-- The game picks the free point nearest to `p` that suits this ped, walks them there and starts it; nothing is
-- reported when it has none (the ped then just stands).
function M.nearest(ped: string, p: Point, radius: number): boolean
    local ok = call("TASK::TASK_USE_NEAREST_SCENARIO_TO_COORD", "h,v3,f32,i32,b,b,b,b->", ped, p.x, p.y, p.z, radius, -1,
        false, false, false, false)
    call("PED::SET_PED_KEEP_TASK", "h,b->", ped, true)
    return ok
end

function M.has_task(ped: string): boolean
    local ok, yes = call("TASK::PED_HAS_USE_SCENARIO_TASK", "h->b", ped)
    return ok and yes == true
end

return M
