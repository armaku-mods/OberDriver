--!strict
-- Ober's drop points (generated into ober_drops_1..n). Nothing is parsed at load: a loop over all points runs past
-- VISE's budget.

export type Point = { x: number, y: number, z: number }
export type Spot = { x: number, y: number, z: number, heading: number, scenario: number }
export type Yard = { back: Point, spots: { Spot }, hand: boolean }
-- `mailbox`: a house whose map data has only its mailbox, given as `door`. `pickup_only`: no door to go in by near
-- enough (a mailbox house with no house found behind it, a place known by its centre, a door farther than a fare
-- walks): never a destination. `yard`: a house without a door; its fare goes to a spot on the lot or behind it.
-- `gate`: a stop on a lane, lot or service road has the point of a public road the route planner starts or ends at
-- (simulated routes find nothing over those roads; the GPS route does), `gate_m` the metres a cab drives between the two.
-- `traffic` at the stop: 0 car park or lane, 1 street, 2 main road. `no_way_in`: floor behind the door that the nav mesh does not
-- join to the ground in front (the game's walk finds no route through): the fare does something outside. `rush`: a
-- place someone can be in a hurry to get to, by its kind (0 none): only these are destinations of a rush ride.
-- `hangs`: a place where people who come together stand about first (a bar, a park, a beach).
export type Drop = { home: boolean, mailbox: boolean, pickup_only: boolean, x: number, y: number, z: number,
    heading: number, door: Point, name: string, area: number, label: number, yard: Yard?, gate: Point?, gate_m: number,
    wait: Point?, long: number, traffic: number, no_way_in: boolean, rush: number, hangs: boolean }

local data = require("ober_drops_all") :: { count: number, homes: number, areas: { number },
    cells: { { [number]: { { any } } } } }

local M = {}

local CELL = 500
M.count = data.count
M.homes = data.homes

vise.log(string.format("ober: %d drop points (%d houses, %d places)", M.count, M.homes, M.count - M.homes))

-- Kinds: 0 place, 1 house, 2 house with only a mailbox, 3 place and 4 house without a door near enough, 5 house
-- without a door (spots on its lot, a point behind it). Fields after the area: name label (0 for a house), gate,
-- back, spots, 1 when the back point was set by hand, where a fare waits at a pickup, the label of the game's longer
-- name for the place, the stop's traffic + 1 (left out for a street), 1 for no way in by the door, the kind of place a
-- rush ride goes to (1 hospital or doctor, 2 police or fire station, 3 office, 4 station, terminal, ferry or airfield,
-- 5 bar, 6 theatre, stadium or casino, 7 church, 8 hotel, 9 bank), 1 where a group stands about first. Open grounds (the mud club) are of kind 5 with a name.
local function is_home(kind: number): boolean
    return kind == 1 or kind == 2 or kind == 4 or kind == 5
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
    return { back = { x = b[1] / 10, y = b[2] / 10, z = b[3] / 10 }, spots = spots, hand = r[14] == 1 }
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
        door = { x = r[6] / 10, y = r[7] / 10, z = r[8] / 10 },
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
