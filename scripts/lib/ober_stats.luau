--!strict
-- Ober's totals, kept as a blob in the story save: they belong to a save like the money.

local U = require("ober_util")

local M = {}

export type Stats = { rides: number, meters: number, money: number, day: number, day_rides: number, day_money: number,
    fare_m: number, fare_s: number, areas: { [number]: number } }

local function empty(): Stats
    return { rides = 0, meters = 0, money = 0, day = 0, day_rides = 0, day_money = 0, fare_m = 0, fare_s = 0, areas = {} }
end

M.now = empty()
local BLOB = "Ober Stats"
local save_gen: number? = nil
-- VISE did not read our blob at this load: the save keeps its old totals, this session's rides count only here.
local not_read = false

local AREAS_BYTES = 3500

local function text_of(s: Stats): string
    type Entry = { label: number, n: number }
    local ranked: { Entry } = {}
    for label, n in s.areas do
        table.insert(ranked, { label = label, n = n })
    end
    table.sort(ranked, function(a: Entry, b: Entry): boolean
        return a.n > b.n or (a.n == b.n and a.label < b.label)
    end)
    local areas, size = {}, 0
    for _, e in ranked do
        local item = string.format("%08X:%d", e.label, e.n)
        size += #item + 1
        if size > AREAS_BYTES then
            break
        end
        table.insert(areas, item)
    end
    return string.format('{"v":2,"rides":%d,"meters":%d,"money":%d,"day":%d,"day_rides":%d,"day_money":%d,"fare_m":%d,'
        .. '"fare_s":%d,"areas":"%s"}', s.rides, math.floor(s.meters + 0.5), s.money, s.day, s.day_rides, s.day_money,
        math.floor(s.fare_m + 0.5), math.floor(s.fare_s + 0.5), table.concat(areas, ","))
end

local function from_text(text: string?): Stats
    local s = empty()
    if text == nil then
        return s
    end
    local function num(key: string): number
        return tonumber(string.match(text, '"' .. key .. '":(%-?[%d%.]+)')) or 0
    end
    s.rides, s.meters, s.money = num("rides"), num("meters"), num("money")
    s.day, s.day_rides, s.day_money = num("day"), num("day_rides"), num("day_money")
    s.fare_m, s.fare_s = num("fare_m"), num("fare_s")
    for item in string.gmatch(string.match(text, '"areas":"([^"]*)"') or "", "[^,]+") do
        local label, n = string.match(item, "^(%x+):(%d+)$")
        local key, count = tonumber(label or "", 16), tonumber(n or "")
        if key ~= nil and count ~= nil then
            s.areas[key] = count
        end
    end
    return s
end

local function game_day(): number
    local oky, y = U.call("CLOCK::GET_CLOCK_YEAR", "->i32")
    local okm, m = U.call("CLOCK::GET_CLOCK_MONTH", "->i32")
    local okd, d = U.call("CLOCK::GET_CLOCK_DAY_OF_MONTH", "->i32")
    if not (oky and okm and okd and type(y) == "number" and type(m) == "number" and type(d) == "number") then
        return 0
    end
    return y * 10000 + m * 100 + d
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

local function save()
    local s = M.now
    local g = gameui()
    if save_gen == nil or not_read or g == nil or g.save_set == nil then
        return
    end
    local ok, done, err = pcall(g.save_set, BLOB, save_gen, text_of(s))
    if not (ok and done) then
        U.log("stats not handed to the save: " .. tostring(if ok then err else done))
    end
end

local function earned(s: Stats, money: number)
    s.money += money
    local day = game_day()
    if day ~= s.day then
        s.day, s.day_rides, s.day_money = day, 0, 0
    end
    s.day_money += money
end

-- Paid at a stop on the way: the ride itself counts at its last stop (`add`).
function M.earn(money: number)
    earned(M.now, money)
    save()
end

-- A finished ride (to a drop-off in the area of `area_label`, 0 for none; `fare_m` driven in `fare_s` with the fare
-- aboard): added and handed to the save.
function M.add(meters: number, money: number, area_label: number, fare_m: number, fare_s: number)
    local s = M.now
    earned(s, money)
    s.rides += 1
    s.meters += meters
    s.fare_m += fare_m
    s.fare_s += fare_s
    s.day_rides += 1
    if area_label ~= 0 then
        s.areas[area_label] = (s.areas[area_label] or 0) + 1
    end
    save()
end

function M.today(): (number, number)
    local s = M.now
    if s.day == 0 or s.day ~= game_day() then
        return 0, 0
    end
    return s.day_rides, s.day_money
end

-- In m/s; nil before the first ride.
function M.speed(): number?
    local s = M.now
    return if s.fare_s >= 1 then s.fare_m / s.fare_s else nil
end

function M.top_area(): number
    local best, most = 0, 0
    for label, n in M.now.areas do
        if n > most or (n == most and label < best) then
            best, most = label, n
        end
    end
    return best
end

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
    U.log(string.format("save generation %d%s: %d rides, %.1f km, %d $, with a fare aboard %.1f km in %.0f s", gen,
        if not_read then " (not read at this load: counted, not saved)" elseif data == nil then " (none)" else "",
        M.now.rides, M.now.meters / 1000, M.now.money, M.now.fare_m / 1000, M.now.fare_s))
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
