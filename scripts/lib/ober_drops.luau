--!strict
-- Ober's drop points (generated into ober_drops_1..n). Nothing is parsed at load: a loop over all points runs past
-- VISE's budget.

export type Point = { x: number, y: number, z: number }
export type Door = { x: number, y: number, z: number, outside: Point? }
export type Spot = { x: number, y: number, z: number, heading: number, scenario: number }
export type Yard = { back: Point, spots: { Spot }, hand: boolean, at: Point?, lots: { { number } }? }
export type Place = { x: number, y: number, z: number, heading: number, kind: number }
export type Lot = { Place }
export type Inside = { places: { Point }, door: Point, way: Point }
export type Drop = { home: boolean, mailbox: boolean, pickup_only: boolean, x: number, y: number, z: number,
    heading: number, door: Door, name: string, area: number, label: number, yard: Yard?, gate: Point?, gate_m: number,
    wait: Point?, long: number, traffic: number, no_way_in: boolean, rush: number, hangs: boolean, inside: Inside?,
    hideouts: { [string]: boolean }? }

local data = require("ober_drops_all") :: { count: number, homes: number, areas: { number },
    cells: { { [number]: { { any } } } } }

local M = {}

local CELL = 500
M.count = data.count
M.homes = data.homes

vise.log(string.format("ober: %d drop points (%d houses, %d places)", M.count, M.homes, M.count - M.homes))

local function is_home(kind: number): boolean
    return kind == 1 or kind == 2 or kind == 4 or kind == 5
end

function M.lots(yard: Yard, n: number): { Lot }
    local out: { Lot }, lot: Lot = {}, {}
    local at, q = yard.at, if yard.lots ~= nil then yard.lots[n - 1] else nil
    if at == nil or q == nil then
        return out
    end
    for i = 1, #q, 5 do
        if #out == 0 or #lot == n then
            lot = {}
            table.insert(out, lot)
        end
        table.insert(lot, { x = at.x + q[i] / 10, y = at.y + q[i + 1] / 10, z = at.z + q[i + 2] / 10, heading = q[i + 3], kind = q[i + 4] })
    end
    return out
end

local function yard_of(r: { any }): Yard?
    if r[1] ~= 5 then
        return nil
    end
    local b = r[12] :: { number }
    local spots: { Spot } = {}
    for _, s in r[13] :: { { number } } do
        table.insert(spots, { x = s[1] / 10, y = s[2] / 10, z = s[3] / 10, heading = s[4], scenario = s[5] })
    end
    return { back = { x = b[1] / 10, y = b[2] / 10, z = b[3] / 10 }, spots = spots, hand = r[14] == 1,
        at = { x = r[2] / 10, y = r[3] / 10, z = r[4] / 10 }, lots = if type(r[22]) == "table" then r[22] else nil }
end

local function door_of(r: { any }): Door
    local x, y, z, way = r[6] / 10, r[7] / 10, r[8] / 10, r[21] or 0
    if way == 0 then
        return { x = x, y = y, z = z }
    end
    local h = math.rad(way)
    return { x = x, y = y, z = z, outside = { x = x - math.sin(h), y = y + math.cos(h), z = z } }
end

local function inside_of(r: { any }): Inside?
    local q = r[24]
    if type(q) ~= "table" then
        return nil
    end
    local function at(i: number): Point
        return { x = (r[2] + q[i]) / 10, y = (r[3] + q[i + 1]) / 10, z = (r[4] + q[i + 2]) / 10 }
    end
    local h = math.rad(q[10])
    return { places = { at(1), at(4) }, door = at(7), way = { x = -math.sin(h), y = math.cos(h), z = 0 } }
end

function M.key(r: { any }): string
    return string.format("%d,%d", r[2], r[3])
end

local function hideouts_of(r: { any }): { [string]: boolean }?
    local q = r[25]
    if type(q) ~= "table" then
        return nil
    end
    local out: { [string]: boolean } = {}
    for i = 1, #q, 2 do
        out[string.format("%d,%d", q[i], q[i + 1])] = true
    end
    return out
end

local function drop_of(r: { any }): Drop
    local home = is_home(r[1])
    return {
        home = home,
        mailbox = r[1] == 2 or r[1] == 5,
        pickup_only = r[1] >= 2 and r[1] <= 4,
        x = r[2] / 10,
        y = r[3] / 10,
        z = r[4] / 10,
        heading = r[5],
        door = door_of(r),
        area = r[9] or 0,
        name = if home then "house" else string.format("place %08X", r[10] or 0),
        label = r[10] or 0,
        yard = yard_of(r),
        gate = if type(r[11]) == "table" then { x = r[11][1] / 10, y = r[11][2] / 10, z = r[11][3] / 10 } else nil,
        gate_m = if type(r[11]) == "table" then r[11][4] or 0 else 0,
        wait = if type(r[15]) == "table" then { x = r[15][1] / 10, y = r[15][2] / 10, z = r[15][3] / 10 } else nil,
        long = r[16] or 0,
        traffic = (r[17] or 2) - 1,
        no_way_in = r[18] == 1,
        rush = r[19] or 0,
        hangs = r[20] == 1,
        inside = inside_of(r),
        hideouts = hideouts_of(r),
    }
end

function M.area_label(area: number): number
    return data.areas[area] or 0
end

function M.area_at(p: Point): number
    local cx, cy = math.floor(p.x / CELL), math.floor(p.y / CELL)
    local fx, fy = p.x * 10, p.y * 10
    local best, best_d2 = 0, math.huge
    for _, cells in data.cells do
        for ix = cx - 1, cx + 1 do
            for iy = cy - 1, cy + 1 do
                local list = cells[ix * 100000 + iy]
                if list ~= nil then
                    for _, row in list do
                        local dx, dy = row[2] - fx, row[3] - fy
                        local d2 = dx * dx + dy * dy
                        if d2 < best_d2 then
                            best, best_d2 = row[9] or 0, d2
                        end
                    end
                end
            end
        end
    end
    return best
end

-- Whether a row of the data belongs into a draw.
export type Only = ({ any }) -> boolean

-- A place where people who come together stand about.
function M.hangs(row: { any }): boolean
    return row[20] == 1
end

function M.hideout(row: { any }): boolean
    return row[23] == 1
end

function M.robbed(row: { any }): boolean
    return row[23] == 2
end

-- A house whose own door one can go in by.
function M.home_with_door(row: { any }): boolean
    return row[1] == 1 and row[18] ~= 1
end

-- Up to `count` drop points whose stop lies lo..hi metres (straight) from `from`, drawn at random, a house with weight
-- `home_weight` and a place with `place_weight` (a kind of weight 0 is not in the ring). `fresh` gives each drawn one 0
-- (never) to 1: a point below 1 is taken with that chance, else kept aside and only taken, freshest first, when too few
-- others are left. Only the drawn ones are checked, so a ring of a thousand points stays within one run's budget. Also
-- how many lay in the ring and how many drawn ones were set aside. `rush`: only the places a rush ride goes to are in
-- the ring. `only`: tells of a row whether it is in the ring at all.
type Aside = { drop: Drop, f: number }
function M.sample(from: Point, lo: number, hi: number, count: number, home_weight: number, place_weight: number,
    fresh: (Drop) -> number, rush: boolean?, only: Only?): ({ Drop }, number, number)
    local rows: { { any } } = {}
    local weights: { number } = {}
    local sum = 0
    local r = math.ceil(hi / CELL)
    local cx, cy = math.floor(from.x / CELL), math.floor(from.y / CELL)
    local lo2, hi2 = (lo * 10) ^ 2, (hi * 10) ^ 2
    local fx, fy = from.x * 10, from.y * 10
    for _, cells in data.cells do
        for ix = cx - r, cx + r do
            for iy = cy - r, cy + r do
                local list = cells[ix * 100000 + iy]
                if list ~= nil then
                    for _, row in list do
                        local dx, dy = row[2] - fx, row[3] - fy
                        local d2 = dx * dx + dy * dy
                        local w = if rush and (row[19] or 0) == 0 then 0 elseif is_home(row[1]) then home_weight else place_weight
                        if d2 >= lo2 and d2 <= hi2 and w > 0 and (only == nil or (only :: Only)(row)) then
                            table.insert(rows, row)
                            table.insert(weights, w)
                            sum += w
                        end
                    end
                end
            end
        end
    end
    local out: { Drop } = {}
    local aside: { Aside } = {}
    local tries = 0
    while #out < count and tries < count * 6 and tries < #rows do
        tries += 1
        local at = math.random() * sum
        local i = 0
        repeat
            i += 1
            at -= weights[i]
        until (at <= 0 and weights[i] > 0) or i == #rows
        if weights[i] > 0 then
            sum -= weights[i]
            weights[i] = 0
            local drop = drop_of(rows[i])
            local f = fresh(drop)
            if f >= 1 or (f > 0 and math.random() < f) then
                table.insert(out, drop)
            elseif f > 0 then
                table.insert(aside, { drop = drop, f = f })
            end
        end
    end
    local set_aside = #aside
    table.sort(aside, function(a: Aside, b: Aside): boolean
        return a.f > b.f
    end)
    for _, a in aside do
        if #out >= count then
            break
        end
        table.insert(out, a.drop)
    end
    return out, #rows, set_aside
end

return M
