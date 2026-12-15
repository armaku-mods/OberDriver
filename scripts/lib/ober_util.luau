--!strict
-- Ober's helpers: native calls, the log, the objective line and HUD texts, positions. The main script advances
-- `M.clock` each tick (log lines and text timing read it).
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

-- Text without taking the controls (the hint box and the tip notice did): the title's own mission objective
-- line (UILOG, its subtitle at the bottom) and HUD message types 6 (pink mission title) and 11 (toast, as a cash
-- notice). An objective shows a text label's words, so our words go onto labels the game rarely shows (lent the
-- same way VISE's list menu lends them) and come off again once the line is gone.
local NO_TEXT = "0x" .. string.rep("0", 16) -- a u64 result of 0
local OBJECTIVE_LABELS = { vise.joaat("INTERACT_DEFUSE"), vise.joaat("INTERACT_INTIMIDATE") }
local objective_slot = 1
local labels_clear_at: number? = nil

local function clear_labels()
    for _, label in OBJECTIVE_LABELS do
        pcall(vise.native.call, "VISE::_CLEAR_TEXT_LABEL", "u32->b", label)
    end
    labels_clear_at = nil
end

local OBJECTIVE_SECONDS = 7
M.title_until = 0
M.pending_text = nil :: string?
local pending_seconds: number? = nil
local objective_clear_at: number? = nil

local function show_objective(text: string, seconds: number?)
    objective_slot = 3 - objective_slot
    local label = OBJECTIVE_LABELS[objective_slot]
    local okl, set = call("VISE::_SET_TEXT_LABEL", "u32,str->b", label, text)
    if not okl or not set then
        log("objective label not set")
        return
    end
    local okt, words = call("HUD::_CREATE_LOCALIZED_TEXT", "i32,u32,u64->u64", 0, label, 0)
    if not okt or words == NO_TEXT then
        log("objective text not made")
        return
    end
    call("UILOG::UILOG_SET_CACHED_OBJECTIVE", "u64->", words)
    call("UILOG::_UILOG_PRINT_CACHED_OBJECTIVE", "i32->", 0)
    labels_clear_at = nil
    objective_clear_at = M.clock + (seconds or OBJECTIVE_SECONDS)
end

-- The objective line shows one text for a few seconds (`seconds`, else OBJECTIVE_SECONDS), never while the pink
-- title is up: then `pending_text` holds it until the title is gone.
local function objective(text: string, seconds: number?)
    if M.clock < M.title_until then
        M.pending_text = text
        pending_seconds = seconds
    else
        M.pending_text = nil
        show_objective(text, seconds)
    end
end

-- The objective line off at once (and a text still waiting for the title dropped).
local function clear_objective()
    M.pending_text = nil
    if objective_clear_at ~= nil then
        objective_clear_at = nil
        call("UILOG::_CLEAR_CACHED_OBJECTIVE", "->")
        labels_clear_at = M.clock + 2
    end
end

local function objective_tick()
    if labels_clear_at ~= nil and M.clock > (labels_clear_at :: number) then
        clear_labels()
    end
    if M.pending_text ~= nil and M.clock >= M.title_until then
        local text = M.pending_text :: string
        M.pending_text = nil
        show_objective(text, pending_seconds)
    end
    if objective_clear_at ~= nil and M.clock >= (objective_clear_at :: number) then
        objective_clear_at = nil
        call("UILOG::_CLEAR_CACHED_OBJECTIVE", "->")
        labels_clear_at = M.clock + 2
    end
end

local function hud(kind: number, text: string, seconds: number)
    local gameui = (vise :: any).gameui
    if gameui ~= nil and gameui.hud ~= nil then
        local ok, id, err = pcall(gameui.hud, kind, "", text, 0, seconds)
        if not ok or not id then
            log(string.format("hud type %d: %s", kind, tostring(if ok then err else id)))
        end
    end
end

local function say(text: string, seconds: number?)
    log(text)
    objective(text, seconds)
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

M.call = call
M.log = log
M.paused = paused
M.clear_labels = clear_labels
M.objective = objective
M.objective_tick = objective_tick
M.clear_objective = clear_objective
M.hud = hud
M.say = say
M.handle_buffer = handle_buffer
M.distance = distance
M.position = position
M.speed = speed
M.exists = exists
M.model_of = model_of
M.game_clock_tick = game_clock_tick

return M
