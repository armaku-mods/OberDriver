--!strict
-- People near a point. GET_CLOSEST_PED with guessed flags found nobody in game, so this goes the RDR2 way: an item
-- set filled by ENTITY::_GET_ENTITIES_NEAR_POINT, each item turned into a ped by MISC::_GET_PED_FROM_INDEXED_ITEM.

local H = require("vise_helpers")
local Passers = require("ober_passers")

local M = {}

-- Entity type for _GET_ENTITIES_NEAR_POINT: 1 peds (seen in game: 30 people and animals), 2 vehicles.
M.PED_TYPE = 1

-- The protagonists' kits (player_story000_00 and _01, MurmurHash of the kit names).
M.PLAYER_MODELS = {
    ["0x6B13B6B43F959856"] = true, -- vise-validate: model-hash (player_story000_00)
    ["0xFBF1DAE41545B75D"] = true, -- vise-validate: model-hash (player_story000_01)
} :: { [string]: boolean }

export type Scan = { handles: { string }, count: number, size: number, err: string? }

function M.scan(x: number, y: number, z: number, radius: number, kind: number, convert: string?): Scan
    local scan: Scan = { handles = {}, count = -1, size = -1, err = nil }
    local okc, set = pcall(vise.native.call, "ITEMSETS::CREATE_ITEMSET", "b->i32", true)
    if not okc then
        scan.err = "create: " .. tostring(set)
        return scan
    end
    local okn, n = pcall(vise.native.call, "ENTITY::_GET_ENTITIES_NEAR_POINT", "v3,f32,i32,i32->i32", x, y, z, radius,
        set, kind)
    if okn then
        scan.count = n
        local oks, size = pcall(vise.native.call, "ITEMSETS::GET_ITEMSET_SIZE", "i32->i32", set)
        if oks then
            scan.size = size
            for i = 0, math.min(size, 64) - 1 do
                local oki, item = pcall(vise.native.call, "ITEMSETS::GET_INDEXED_ITEM_IN_ITEMSET", "i32,i32->i32", i,
                    set)
                if oki then
                    local okp, ped = pcall(vise.native.call, convert or "MISC::_GET_PED_FROM_INDEXED_ITEM", "i32->h", item)
                    if okp and vise.native.handle_valid(ped) then
                        table.insert(scan.handles, ped)
                    end
                end
            end
        else
            scan.err = "size: " .. tostring(size)
        end
    else
        scan.err = "near: " .. tostring(n)
    end
    pcall(vise.native.call, "ITEMSETS::DESTROY_ITEMSET", "i32->", set)
    return scan
end

local function flag(name: string, sig: string, ...: any): boolean
    local ok, yes = pcall(vise.native.call, name, sig, ...)
    return ok and yes == true
end

-- One of the living, visible people the game put there: human, no protagonist, no mission entity; with `cars` also
-- someone in a vehicle. Up to nine calls: asked of as few as can be (a scan of a street in town with these tests on
-- everybody took 17 to 21 ms in one frame, at every fare, 12-18).
function M.ordinary(ped: string, cars: boolean?): boolean
    local okm, model = pcall(vise.native.call, "ENTITY::GET_ENTITY_MODEL", "h->u64", ped)
    return ped ~= H.player_ped() and okm and not M.PLAYER_MODELS[model :: string]
        and flag("ENTITY::IS_ENTITY_A_PED", "h->b", ped)
        and flag("PED::IS_PED_HUMAN", "h->b", ped)
        and flag("ENTITY::IS_ENTITY_VISIBLE", "h->b", ped)
        and not flag("ENTITY::IS_ENTITY_A_MISSION_ENTITY", "h->b", ped)
        and not flag("PED::IS_PED_A_PLAYER", "h->b", ped)
        and (cars == true or not flag("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", ped, false, false, false))
        and not flag("PED::IS_PED_DEAD_OR_DYING", "h,b->b", ped, true)
end

-- Everybody within `radius`, nearest first, untested.
local function nearest(x: number, y: number, z: number, radius: number): { string }
    local list: { { ped: string, d: number } } = {}
    for _, ped in M.scan(x, y, z, radius, M.PED_TYPE).handles do
        local ok, px, py = H.entity_coords(ped)
        if ok then
            local dx, dy = px - x, py - y
            table.insert(list, { ped = ped, d = dx * dx + dy * dy })
        end
    end
    table.sort(list, function(a, b)
        return a.d < b.d
    end)
    local out = {}
    for _, e in list do
        table.insert(out, e.ped)
    end
    return out
end

-- Living, visible people on foot within `radius`, nearest first (`M.ordinary`).
function M.walkers(x: number, y: number, z: number, radius: number, cars: boolean?): { string }
    local out = {}
    for _, ped in nearest(x, y, z, radius) do
        if M.ordinary(ped, cars) then
            table.insert(out, ped)
        end
    end
    return out
end

-- Every ped within `radius` of the given model, unfiltered (a fresh spawn has no clothes yet and may fail the walker
-- tests).
function M.of_model(x: number, y: number, z: number, radius: number, model: string): { string }
    local out = {}
    for _, ped in M.scan(x, y, z, radius, M.PED_TYPE).handles do
        local okm, m = pcall(vise.native.call, "ENTITY::GET_ENTITY_MODEL", "h->u64", ped)
        if okm and m == model then
            table.insert(out, ped)
        end
    end
    return out
end

-- Our spawn: a mission entity (VISE::_CREATE_PED) on foot. A passer-by of the same model who came by meanwhile is
-- neither (12-14: a driver was taken as the fare, drove off and was warped onto the bike later).
function M.ours(ped: string): boolean
    return flag("ENTITY::IS_ENTITY_A_MISSION_ENTITY", "h->b", ped) == true
        and not flag("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", ped, false, false, false)
end

-- What the walker tests say about a ped, for the log.
function M.describe(ped: string): string
    return string.format("human=%s visible=%s mission=%s", tostring(flag("PED::IS_PED_HUMAN", "h->b", ped)),
        tostring(flag("ENTITY::IS_ENTITY_VISIBLE", "h->b", ped)),
        tostring(flag("ENTITY::IS_ENTITY_A_MISSION_ENTITY", "h->b", ped)))
end

local NEAR = 40
-- The nearest ordinary passer-by, whose model and clothes a fare may have: nobody at work, no police, no gang (33 of 178
-- fares had come in a worker's or policeman's clothes). `cars`: also someone in a vehicle.
function M.passer_by(x: number, y: number, z: number, radius: number, cars: boolean?): string?
    -- close by first: in town that is a handful of people, and the first who fits ends the search
    for _, r in { math.min(radius, NEAR), radius } do
        for _, ped in nearest(x, y, z, r) do
            local ok, model = pcall(vise.native.call, "ENTITY::GET_ENTITY_MODEL", "h->u64", ped)
            if ok and Passers[model :: string] and M.ordinary(ped, cars) then
                return ped
            end
        end
        if r == radius then
            break
        end
    end
    return nil
end

-- Vehicles within `radius` (type 2, VISE's cookbook).
function M.vehicles(x: number, y: number, z: number, radius: number): { string }
    return M.scan(x, y, z, radius, 2, "MISC::_GET_VEHICLE_FROM_INDEXED_ITEM").handles
end

return M
