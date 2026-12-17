--!strict
-- A fare's own mind on foot after the ride. From the moment they are out of the cab they can be pushed about and react
-- to what happens, as anyone (no ragdoll and no events belong to the ride only: kept on, they stood like a rock in a
-- doorway, 12-16). Pushed, or followed on their own lot, they do what the game has its residents do: by their
-- personality they confront the player or get away.
local H = require("vise_helpers")
local U = require("ober_util")
local call, log, distance, position = U.call, U.log, U.distance, U.position

local M = {}

type Point = { x: number, y: number, z: number }
type Mind = { group: number?, touch: number, near: number, pushes: number, pushed_at: number, answer: string? }
local minds: { [string]: Mind } = {}

-- Personalities by what the game's scripts have them do with a player who comes too close (one script's own list;
-- names where the hash is known).
local BRAVE: { [number]: boolean } = {
    [0x351A4985] = true, [0x66C3E3CF] = true, [0x086183CD] = true, [0xFB35B1FD] = true, [0xF5296BE7] = true,
    [0xE5B63ECF] = true, [0xD2D5FB26] = true, [0xD581B0E8] = true, [0xDF1D7468] = true, [0xC60B1C82] = true,
}
local TIMID: { [number]: string } = {
    [0xE26B1202] = "tourist_timid", [0xF03CD918] = "redneck_timid", [0x69C96A9E] = "hipster_timid",
    [0xE6DADC41] = "surfer_timid", [0x6E69C84C] = "influencer_timid", [0x282B445D] = "standard_ped_timid",
    [0x9A99322B] = "nerd_timid", [0x82BBA511] = "criminal_timid", [0x18BC332B] = "timid", [0x07CEFD9B] = "timid",
    [0x674A4A31] = "timid",
}
local AGGRESSIVE = 0xC91D8B07 -- "aggressive", an interaction personality
-- Anyone else: how often they stand their ground, at their own house and elsewhere.
local BRAVE_HOME, BRAVE_AWAY = 0.65, 0.3

local SHOVE_MS = 500
local TOUCH_NEAR, TOUCH_SECONDS, PUSH_GAP = 1.8, 0.5, 1.0
local PUSHES_FORGOTTEN, PUSHES_AWAY = 20, 2
local FOLLOW_NEAR, FOLLOW_SECONDS = 5, 6

local function mind_of(ped: string): Mind
    local m = minds[ped]
    if m == nil then
        m = { touch = 0, near = 0, pushes = 0, pushed_at = -math.huge }
        minds[ped] = m
    end
    return m
end

-- The relationship group a fare had before it joined the player's.
function M.remember(ped: string, group: number?)
    mind_of(ped).group = group
end

function M.forget(ped: string)
    minds[ped] = nil
end

-- Out of the cab.
function M.loose(ped: string)
    call("PED::SET_PED_CAN_RAGDOLL", "h,b->", ped, true)
    call("PED::SET_PED_CAN_RAGDOLL_FROM_PLAYER_IMPACT", "h,b->", ped, true)
    call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", ped, false)
end

-- Their own relationship group again: in the player's they take everything from them.
local function itself(ped: string)
    local group = mind_of(ped).group
    if group ~= nil then
        call("PED::SET_PED_RELATIONSHIP_GROUP_DEFAULT_HASH", "h,u32->", ped, group)
        call("PED::SET_PED_RELATIONSHIP_GROUP_HASH", "h,u32->", ped, group)
    end
end

local function on_foot(ped: string): boolean
    local ok, riding = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", ped, false, false, false)
    return ok and riding == false
end

-- What the player does to the fare just now: "pushed" (the game's shove, or walking into them), "followed" (on foot
-- close behind them for a while, at their own house only), else nil.
function M.pressed(ped: string, fp: Point, dt: number, own: boolean): string?
    local player = H.player_ped()
    local pp = if player ~= nil then position(player) else nil
    local m = mind_of(ped)
    if player == nil or pp == nil or distance(pp, fp) > FOLLOW_NEAR or math.abs(pp.z - fp.z) > 2.5 or not on_foot(player) then
        m.touch = 0
        m.near = math.max(0, m.near - dt)
        return nil
    end
    if U.clock - m.pushed_at > PUSH_GAP then
        local oks, shoved = call("PED::_HAS_PED_BEEN_SHOVED_RECENTLY", "h,i32->b", ped, SHOVE_MS)
        local touching = false
        if distance(pp, fp) < TOUCH_NEAR then
            local okt, t = call("ENTITY::IS_ENTITY_TOUCHING_ENTITY", "h,h->b", player, ped)
            touching = okt and t == true
        end
        m.touch = if touching then m.touch + dt else 0
        if (oks and shoved == true) or m.touch >= TOUCH_SECONDS then
            m.pushes = if U.clock - m.pushed_at > PUSHES_FORGOTTEN then 1 else m.pushes + 1
            m.pushed_at = U.clock
            m.touch = 0
            log(string.format("fare pushed by the player (%s, %d)", if oks and shoved == true then "shove" else "walked into",
                m.pushes))
            return "pushed"
        end
    end
    if own then
        m.near += dt
        if m.near >= FOLLOW_SECONDS then
            m.near = 0
            return "followed"
        end
    end
    return nil
end

-- Whether it is too much for them: at their own house at once, elsewhere only when pushed again.
function M.enough(ped: string, how: string, own: boolean): boolean
    return own or (how == "pushed" and mind_of(ped).pushes >= PUSHES_AWAY)
end

-- "confront" or "avoid", by the ped's personality as the game gave it.
function M.answer(ped: string, own: boolean): string
    local m = mind_of(ped)
    if m.answer ~= nil then
        return m.answer :: string
    end
    local okp, who = call("PED::_GET_PED_PERSONALITY", "h->u32", ped)
    local oki, inter = call("PED::_GET_PED_INTERACTION_PERSONALITY", "h->u32", ped)
    local p = if okp and type(who) == "number" then who else 0
    local i = if oki and type(inter) == "number" then inter else 0
    local answer: string, why: string
    if BRAVE[p] or i == AGGRESSIVE then
        answer, why = "confront", "brave"
    elseif TIMID[p] ~= nil then
        answer, why = "avoid", TIMID[p]
    else
        answer = if math.random() < (if own then BRAVE_HOME else BRAVE_AWAY) then "confront" else "avoid"
        why = "by chance"
    end
    m.answer = answer
    log(string.format("fare had enough%s: %s (personality %08X, interaction %08X, %s)", if own then " at their house"
        else "", answer, p, i, why))
    return answer
end

-- TASK_CONFRONT h,buf->b: the target's handle, +0x10 flags (2 in most of the scripts' calls), +0x18 an optional list,
-- +0x20 a distance (-1: the task's own).
function M.confront(ped: string): boolean
    local player = H.player_ped()
    if player == nil then
        return false
    end
    itself(ped)
    local b = buffer.create(0x30)
    buffer.writestring(b, 0, player)
    buffer.writeu32(b, 0x10, 2)
    buffer.writef32(b, 0x20, -1)
    local ok, taken = call("TASK::TASK_CONFRONT", "h,buf->b", ped, b)
    call("PED::SET_PED_KEEP_TASK", "h,b->", ped, true)
    return ok and taken == true
end

-- Away from the player (13 is what the scripts give the timid ones).
function M.flee(ped: string)
    local player = H.player_ped()
    itself(ped)
    if player ~= nil then
        call("TASK::TASK_FLEE_PED", "h,h,i32,u64->", ped, player, 13, 0)
        call("PED::SET_PED_KEEP_TASK", "h,b->", ped, true)
    end
end

-- "fighting" or "fleeing", when the game has them at it.
function M.busy(ped: string): string?
    local player = H.player_ped()
    if player ~= nil then
        local okc, fighting = call("PED::IS_PED_IN_COMBAT", "h,h->b", ped, player)
        if okc and fighting == true then
            return "fighting"
        end
    end
    local okf, fleeing = call("PED::IS_PED_FLEEING", "h->b", ped)
    return if okf and fleeing == true then "fleeing" else nil
end

return M
