--!strict
-- People near a point, by an item set of _GET_ENTITIES_NEAR_POINT: GET_CLOSEST_PED finds nobody.

local H = require("vise_helpers")
local Passers = require("ober_passers")

local M = {}

M.PED_TYPE = 1

-- The protagonists' kits.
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

-- Up to nine calls: asked of as few as can be.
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

function M.walkers(x: number, y: number, z: number, radius: number, cars: boolean?): { string }
    local out = {}
    for _, ped in nearest(x, y, z, radius) do
        if M.ordinary(ped, cars) then
            table.insert(out, ped)
        end
    end
    return out
end

-- Unfiltered: a fresh spawn has no clothes yet and may fail the walker tests.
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

-- Our spawn: a mission entity on foot. A passer-by of the same model is neither.
function M.ours(ped: string): boolean
    return flag("ENTITY::IS_ENTITY_A_MISSION_ENTITY", "h->b", ped) == true
        and not flag("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", ped, false, false, false)
end

function M.describe(ped: string): string
    return string.format("human=%s visible=%s mission=%s", tostring(flag("PED::IS_PED_HUMAN", "h->b", ped)),
        tostring(flag("ENTITY::IS_ENTITY_VISIBLE", "h->b", ped)),
        tostring(flag("ENTITY::IS_ENTITY_A_MISSION_ENTITY", "h->b", ped)))
end

-- Who was a fare of ours, by handle: let go they are ordinary people again, but nobody comes in their clothes.
local served: { [string]: boolean } = {}
function M.serve(ped: string)
    for h in served do
        if not H.entity_exists(h) then
            served[h] = nil
        end
    end
    served[ped] = true
end

function M.served(ped: string): boolean
    return served[ped] == true
end

local NEAR = 40
-- The nearest ordinary passer-by, whose model and clothes a fare may have: nobody at work, no police, no gang (33 of 178
-- fares had come in a worker's or policeman's clothes). `cars`: also someone in a vehicle. `but`: models not wanted. Never a former fare.
function M.passer_by(x: number, y: number, z: number, radius: number, cars: boolean?, but: { [string]: boolean }?): string?
    -- close by first: in town that is a handful of people, and the first who fits ends the search
    for _, r in { math.min(radius, NEAR), radius } do
        for _, ped in nearest(x, y, z, r) do
            local ok, model = pcall(vise.native.call, "ENTITY::GET_ENTITY_MODEL", "h->u64", ped)
            if ok and Passers[model :: string] and not (but ~= nil and but[model :: string]) and not served[ped] and M.ordinary(ped, cars) then
                return ped
            end
        end
        if r == radius then
            break
        end
    end
    return nil
end

function M.vehicles(x: number, y: number, z: number, radius: number): { string }
    return M.scan(x, y, z, radius, 2, "MISC::_GET_VEHICLE_FROM_INDEXED_ITEM").handles
end

return M
