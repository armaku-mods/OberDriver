--!strict
-- Ober's totals (rides, distance, money), kept in the story save: VISE writes them as a blob of the save, so they
-- belong to a save like the money, and a save without them starts at 0.

local U = require("ober_util")

local M = {}

export type Stats = { rides: number, meters: number, money: number }

M.now = { rides = 0, meters = 0, money = 0 } :: Stats
local BLOB = "Ober Stats"
-- the save generation the totals belong to; nil until first read
local save_gen: number? = nil
-- VISE did not read our blob at this load (first asked for after the load began): the save keeps its old totals and
-- this session's rides are only counted here.
local not_read = false

local function text_of(s: Stats): string
    return string.format('{"v":1,"rides":%d,"meters":%d,"money":%d}', s.rides, math.floor(s.meters + 0.5), s.money)
end

local function from_text(text: string?): Stats
    if text == nil then
        return { rides = 0, meters = 0, money = 0 }
    end
    local function num(key: string): number
        return tonumber(string.match(text, '"' .. key .. '":(%-?[%d%.]+)')) or 0
    end
    return { rides = num("rides"), meters = num("meters"), money = num("money") }
end

local function gameui(): any
    return (vise :: any).gameui
end

local failure_logged: string? = nil

local function log_failure(why: any)
    local text = tostring(why)
    if text ~= failure_logged then
        failure_logged = text
        U.log("save stats not read: " .. text)
    end
end

-- A finished ride: added and handed to the save.
function M.add(meters: number, money: number)
    local s = M.now
    s.rides += 1
    s.meters += meters
    s.money += money
    local g = gameui()
    if save_gen == nil or not_read or g == nil or g.save_set == nil then
        return
    end
    local ok, done, err = pcall(g.save_set, BLOB, save_gen, text_of(s))
    if not (ok and done) then
        U.log("stats not handed to the save: " .. tostring(if ok then err else done))
    end
end

-- Reads the totals of a story save the game loaded. True when another save was loaded after the first read.
function M.tick(): boolean
    local g = gameui()
    if g == nil or g.save_get == nil then
        return false
    end
    local ok, gen, data, why = pcall(g.save_get, BLOB)
    if not ok or type(gen) ~= "number" or gen == save_gen then
        if not ok or gen == false then
            log_failure(if ok then data else gen)
        end
        return false
    end
    local first = save_gen == nil
    save_gen = gen
    not_read = why == "not_read"
    M.now = from_text(if type(data) == "string" then data else nil)
    U.log(string.format("save generation %d%s: %d rides, %.1f km, %d $", gen,
        if not_read then " (not read at this load: counted, not saved)" elseif data == nil then " (none)" else "",
        M.now.rides, M.now.meters / 1000, M.now.money))
    return not first
end

-- Asked for at load, so VISE reads the blob at the first story save the game loads.
pcall(function()
    local g = gameui()
    if g ~= nil and g.save_get ~= nil then
        g.save_get(BLOB)
    end
end)

return M
