--!strict
-- A ride with several stops: two or three people who are out together are driven home, each to a house of their own or two to the same.
-- Here: which rides are such, the stops planned one from the other, who gets out where, and which stop is next.

local Pick = require("ober_pick")
local U = require("ober_util")
local log, distance = U.log, Pick.distance

local M = {}

type Point = Pick.Point
type Place = Pick.Place
-- `m`: the route from the stop before (from the pickup for the first); `out`: how many get out; `gone`: the routes to the stops before it
-- that fell away since the offer.
export type Stop = { place: Place, m: number, out: number, gone: { number } }
-- `made`: the stops behind them, so the next one is `stops[made + 1]`. `best`, `misses`, `skip` belong to the planning.
export type Chain = { people: number, want: number, pair_first: boolean, stops: { Stop }, made: number, pickup: Place?, best: { Stop },
    misses: number, skip: { [string]: boolean } }

-- One finished ride in this many is followed by one, drawn when no rush ride was.
M.SHARE = 1 / 6
function M.draws(rush_share: number): boolean
    return math.random() < M.SHARE / math.max(0.01, 1 - rush_share)
end

-- By road: the first stop from the pickup, each next one from the stop before, the whole ride.
local FIRST_MIN, FIRST_MAX = 1500, 4000
local NEXT_MIN, NEXT_MAX = 400, 2000
local LONGEST = Pick.RIDE_MAX
-- In straight lines: this far from every other stop, and farther from the pickup than the stop before by this share of the leg (no
-- zigzag, never back past an earlier stop).
local APART, FARTHER = 150, 1 / 3
-- A stop from which none leads on is given up for another, so many times in all; then the longest chain found counts.
local MISSES = 4

-- Half the rides of three are to have three stops; for one in five of those wanted no third house is found.
local THREE = 0.6

function M.new(people: number): Chain
    return { people = people, want = if people >= 3 and math.random() < THREE then 3 else 2, pair_first = math.random() < 0.5, stops = {}, made = 0,
        pickup = nil, best = {}, misses = 0, skip = {} }
end

-- A house given up is so only as that stop of the ride: the first leading nowhere may well be the second.
local function key(i: number, p: Point): string
    return string.format("%d:%.0f,%.0f", i, p.x, p.y)
end

function M.length(c: Chain): number
    local sum = 0
    for _, s in c.stops do
        sum += s.m
        for _, m in s.gone do
            sum += m
        end
    end
    return sum
end

-- The search for the next stop: a house with a door, from the last one found or from the pickup.
function M.search(c: Chain, pickup: Place): Pick.Choice
    c.pickup = pickup
    local last = c.stops[#c.stops]
    local had: { Point } = { pickup }
    for _, s in c.stops do
        table.insert(had, s.place)
    end
    local from = had[#had]
    local out = if last ~= nil then distance(pickup, from) else 0
    local function fits(p: Point): boolean
        if c.skip[key(#had, p)] or (last ~= nil and distance(pickup, p) < out + distance(from, p) * FARTHER) then
            return false
        end
        for _, q in had do
            if distance(p, q) < APART then
                return false
            end
        end
        return true
    end
    if last == nil then
        return Pick.stop_choice(from, FIRST_MIN, FIRST_MAX, fits)
    end
    return Pick.stop_choice(from, NEXT_MIN, math.min(NEXT_MAX, LONGEST - M.length(c)), fits)
end

-- Who gets out where: one at each stop, and of three with two stops two together, at the first or at the last.
local function share_out(c: Chain, people: number)
    local first = c.made + 1
    for i = first, #c.stops do
        c.stops[i].out = 1
    end
    local more = people - (#c.stops - c.made)
    if more > 0 and #c.stops >= first then
        c.stops[if c.pair_first then first else #c.stops].out += more
    end
end

-- What a finished search brought: "more" (the next one is to be searched), "done", or "none" (no two stops from this pickup).
function M.take(c: Chain, q: Pick.Choice): string
    if q.result ~= nil and q.length ~= nil then
        table.insert(c.stops, { place = q.result, m = q.length, out = 1, gone = {} })
        if #c.stops > #c.best then
            c.best = table.clone(c.stops)
        end
        if #c.stops < c.want then
            return "more"
        end
    else
        c.misses += 1
        local dead = table.remove(c.stops)
        if dead ~= nil and c.misses < MISSES then
            c.skip[key(#c.stops + 1, dead.place)] = true
            return "more"
        end
    end
    c.stops = c.best
    if #c.stops < 2 then
        return "none"
    end
    share_out(c, c.people)
    log(string.format("%d stops planned for %d people%s", #c.stops, c.people,
        if c.misses > 0 then string.format(" (%d wanted, %d searches found none)", c.want, c.misses) else ""))
    return "done"
end

function M.last(c: Chain): Stop
    return c.stops[#c.stops]
end

function M.now(c: Chain): Stop
    return c.stops[c.made + 1]
end

function M.after(c: Chain): Stop?
    return c.stops[c.made + 2]
end

function M.go_on(c: Chain)
    c.made += 1
end

-- Fewer seats are free when the ride is to be offered: nobody was told of it yet, so its end is cut off and every way left is a planned one.
function M.seats(c: Chain, free: number)
    if free >= c.people then
        return
    end
    c.people = math.max(1, free)
    while #c.stops > c.people do
        table.remove(c.stops)
    end
    share_out(c, c.people)
    log(string.format("%d seats are free for a ride with several stops: %d people, %d stops", free, c.people, #c.stops))
end

-- `people` are aboard, fewer than get out at the stops still to come: two who go together are split up first, then the
-- next stops fall away, the last stays. What a stop that fell away would have paid comes with the next one.
function M.fit(c: Chain, people: number)
    local planned = 0
    for i = c.made + 1, #c.stops do
        planned += c.stops[i].out
    end
    if people >= planned then
        return
    end
    c.people = people
    while #c.stops - c.made > math.max(1, people) do
        local gone = table.remove(c.stops, c.made + 1) :: Stop
        local list = M.now(c).gone
        for _, m in gone.gone do
            table.insert(list, m)
        end
        table.insert(list, gone.m)
    end
    share_out(c, people)
    log(string.format("%d instead of %d people for the stops ahead: %s", people, planned, M.words(c)))
end

-- The route to the next stop, over those that fell away before it.
function M.way(s: Stop): number
    local sum = s.m
    for _, m in s.gone do
        sum += m
    end
    return sum
end

-- The stops still to come, for the log.
function M.words(c: Chain): string
    local list: { string } = {}
    for i = c.made + 1, #c.stops do
        local s = c.stops[i]
        table.insert(list, string.format("%.1f km to %.1f %.1f (%d out%s)", M.way(s) / 1000, s.place.x, s.place.y, s.out,
            if #s.gone > 0 then string.format(", %d fell away", #s.gone) else ""))
    end
    return table.concat(list, ", ")
end

return M
