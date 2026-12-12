--!strict
-- Ober's drop points: houses and places of the game's map data, each with a stop at the kerb of a mainland road and
-- its door (generated into ober_drops_1..n by 500 m cell). Draws candidates in a ring around a point. Nothing is
-- parsed at load: a loop over all points runs past VISE's execution budget of one run.

export type Point = { x: number, y: number, z: number }
-- `mailbox`: a house whose map data has only its mailbox, given as `door`.
export type Drop = { home: boolean, mailbox: boolean, x: number, y: number, z: number, heading: number, door: Point, name: string,
    area: number, label: number }

local data = require("ober_drops_all") :: { count: number, homes: number, areas: { number },
    cells: { { [number]: { { any } } } } }

local M = {}

local CELL = 500
M.count = data.count
M.homes = data.homes

vise.log(string.format("ober: %d drop points (%d houses, %d places)", M.count, M.homes, M.count - M.homes))

local function drop_of(r: { any }): Drop
    local home = r[1] ~= 0
    return {
        home = home,
        mailbox = r[1] == 2,
        x = r[2] / 10,
        y = r[3] / 10,
        z = r[4] / 10,
        heading = r[5],
        door = { x = r[6] / 10, y = r[7] / 10, z = r[8] / 10 },
        area = r[9] or 0,
        name = if home then "house" else string.format("place %08X", r[10] or 0),
        label = if home then 0 else r[10] or 0,
    }
end

-- The text label of an area index of a drop point (0 none).
function M.area_label(area: number): number
    return data.areas[area] or 0
end

-- The area of the drop point nearest to `p` within one cell around it (0 none): where the player is, by the map's
-- regions, without a region lookup in game.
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

-- Up to `count` drop points whose stop lies lo..hi metres (straight) from `from` and that pass `keep`, drawn at
-- random, a house with weight `home_weight` and a place with `place_weight`. Only the drawn ones are checked, so a
-- ring of a thousand points stays within one run's budget.
function M.sample(from: Point, lo: number, hi: number, count: number, home_weight: number, place_weight: number,
    keep: (Drop) -> boolean): ({ Drop }, number)
    local rows: { { any } } = {}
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
                        if d2 >= lo2 and d2 <= hi2 then
                            table.insert(rows, row)
                        end
                    end
                end
            end
        end
    end
    local out: { Drop } = {}
    local top = math.max(home_weight, place_weight)
    local tried: { [number]: boolean } = {}
    local tries = 0
    while #out < count and tries < count * 6 and tries < #rows * 2 do
        tries += 1
        local i = math.random(#rows)
        local row = rows[i]
        local w = if row[1] == 1 then home_weight else place_weight
        if not tried[i] and math.random() * top < w then
            tried[i] = true
            local drop = drop_of(row)
            if keep(drop) then
                table.insert(out, drop)
            end
        end
    end
    return out, #rows
end

return M
