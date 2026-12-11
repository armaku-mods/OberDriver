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
local objective_clear_at: number? = nil

local function show_objective(text: string)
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
    objective_clear_at = M.clock + OBJECTIVE_SECONDS
end

-- The objective line shows one text for a few seconds, never while the pink title is up.
local function objective(text: string)
    if M.clock < M.title_until then
        M.pending_text = text
    else
        M.pending_text = nil
        show_objective(text)
    end
end

local function objective_tick()
    if labels_clear_at ~= nil and M.clock > (labels_clear_at :: number) then
        clear_labels()
    end
    if M.pending_text ~= nil and M.clock >= M.title_until then
        local text = M.pending_text :: string
        M.pending_text = nil
        show_objective(text)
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

local function say(text: string)
    log(text)
    objective(text)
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


M.call = call
M.log = log
M.clear_labels = clear_labels
M.objective = objective
M.objective_tick = objective_tick
M.hud = hud
M.say = say
M.handle_buffer = handle_buffer
M.distance = distance
M.position = position
M.speed = speed
M.exists = exists
M.model_of = model_of

return M
