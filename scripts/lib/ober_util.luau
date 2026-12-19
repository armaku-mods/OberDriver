--!strict
-- Ober's helpers: native calls, the log, HUD texts, positions. The main script advances `M.clock` each tick (log lines
-- and text timing read it).
local H = require("vise_helpers")

local M = {}
M.clock = 0

type Point = { x: number, y: number, z: number }

local failures: { [string]: boolean } = {}


local function call(name: string, sig: string, ...: any): (boolean, ...any)
    local result = table.pack(pcall(vise.native.call, name, sig, ...))
    if not result[1] then
        local key = name .. ": " .. tostring(result[2])
        if not failures[key] then
            failures[key] = true
            vise.log("ober: " .. key)
        end
    end
    return table.unpack(result, 1, result.n)
end

local function log(text: string)
    vise.log(string.format("ober: [%.1f] %s", M.clock, text))
end

-- Text without taking the controls (the hint box and the tip notice did): HUD message types 6 (pink mission title) and
-- 11 (toast, as a cash notice); the line at the bottom is ober_line's.
local function hud(kind: number, text: string, seconds: number)
    local gameui = (vise :: any).gameui
    if gameui ~= nil and gameui.hud ~= nil then
        local ok, id, err = pcall(gameui.hud, kind, "", text, 0, seconds)
        if not ok or not id then
            log(string.format("hud type %d: %s", kind, tostring(if ok then err else id)))
        end
    end
end

local function handle_buffer(handle: string): buffer
    local b = buffer.create(16)
    buffer.writestring(b, 0, handle)
    return b
end

local function distance(a: Point, b: Point): number
    local dx, dy = a.x - b.x, a.y - b.y
    return math.sqrt(dx * dx + dy * dy)
end

-- Game minutes since the script loaded, from the game's clock (read every few seconds; a day turning over, or a
-- night slept through, counts on). A game day lasts about 2 h of real time (5000 ms a game minute by the game,
-- about 7 s measured, 12-13).
M.game_minutes = 0
local last_minute: number? = nil
local game_clock_at = 0

local function game_clock_tick()
    if M.clock < game_clock_at then
        return
    end
    game_clock_at = M.clock + 5
    local okh, h = call("CLOCK::GET_CLOCK_HOURS", "->i32")
    local okm, m = call("CLOCK::GET_CLOCK_MINUTES", "->i32")
    if not (okh and okm and type(h) == "number" and type(m) == "number") then
        return
    end
    local now = h * 60 + m
    if last_minute ~= nil then
        M.game_minutes += (now - (last_minute :: number)) % 1440
    end
    last_minute = now
end

local function position(entity: string): Point?
    local ok, x, y, z = H.entity_coords(entity)
    if not ok then
        return nil
    end
    return { x = x, y = y, z = z }
end

local function speed(entity: string): number
    local ok, v = call("ENTITY::GET_ENTITY_SPEED", "h->f32", entity)
    return if ok then v :: number else 99
end

local function exists(entity: string?): boolean
    return entity ~= nil and H.entity_exists(entity)
end

local function model_of(entity: string): string?
    local ok, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", entity)
    return if ok then model :: string else nil
end

-- The pause menu or the map is open. The flags are a byte of bits (0, 1, 2 and 7 from different sources), not a bool:
-- the game's scripts test bits 0-1 (& 3).
local function paused(): boolean
    local ok, flags = call("MISC::_GET_PAUSE_STATE_FLAGS", "->i32")
    return ok and type(flags) == "number" and bit32.band(flags, 3) ~= 0
end

-- VISE runs scripts once per game frame (since 0.6.0), and the game counts no frames while it is paused: no tick comes in
-- the pause menu or the map, and `paused` never sees them. The real clock tells afterwards how long we stood still.
-- Long frames are no standstill: four of 0.7 to 1.1 s in a row started the route four times (12-18).
local STOOD_MIN = 1.5
local real_last: number? = nil
M.stood = 0
local function real_tick()
    local now = vise.time.clock()
    local gap = if real_last ~= nil then now - (real_last :: number) else 0
    real_last = now
    M.stood = if gap >= STOOD_MIN then gap else 0
end

M.call = call
M.log = log
M.paused = paused
M.real_tick = real_tick
M.hud = hud
M.handle_buffer = handle_buffer
M.distance = distance
M.position = position
M.speed = speed
M.exists = exists
M.model_of = model_of
M.game_clock_tick = game_clock_tick

return M
