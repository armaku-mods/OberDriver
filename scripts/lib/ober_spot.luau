--!strict
-- Where a fare waits at a pickup, settled by the game's foot path search before the fare is made.

local U = require("ober_util")
local Pick = require("ober_pick")
local Nav = require("ober_nav")
local Clear = require("ober_clear")
local call, log, distance = U.call, U.log, U.distance

local M = {}

type Point = { x: number, y: number, z: number }
export type Settling = { pickup: Pick.Place, spot: Point?, spot_cand: Point?, spot_ask: number?, spot_said: boolean?,
    spot_cleared: string?, timer: number }

-- The last try this far off, so the fare stands there before the cab does.
local SPOT_LAST, SPOT_RETRY = 100, 1
-- On an upper floor the enter task alone runs into the railing: down by the nav mesh first.
M.UPPER_FLOOR = 2.0
local UPPER_FLOOR = M.UPPER_FLOOR

-- A spawn this close would appear in front of the cab.
M.SPAWN_GAP = 35
local SPAWN_GAP, SPAWN_AWAY = M.SPAWN_GAP, 30
function M.away_spawn(spot: Point, cab_at: Point): Point?
    local dx, dy = spot.x - cab_at.x, spot.y - cab_at.y
    local len = math.sqrt(dx * dx + dy * dy)
    if len < 1 then
        dx, dy, len = 1, 0, 1
    end
    local aim = { x = spot.x + dx / len * SPAWN_AWAY, y = spot.y + dy / len * SPAWN_AWAY, z = spot.z }
    local q = Pick.pavement(aim)
    if q ~= nil and distance(q, cab_at) >= SPAWN_GAP and math.abs(q.z - spot.z) <= UPPER_FLOOR then
        log(string.format("cab %.0f m from the spot: the fare comes from %.0f m beyond it", distance(cab_at, spot),
            distance(q, spot)))
        return q
    end
    log("no spawn point away from the cab: the fare comes at the spot")
    return nil
end

local function interior_at(p: Point): number
    local ok, id = call("INTERIOR::GET_INTERIOR_AT_COORDS", "v3->i32", p.x, p.y, p.z)
    return if ok and type(id) == "number" then id else 0
end

-- Asked near the pickup only: far off the nav mesh is not loaded and every walk reads "none".
function M.settle(j: Settling, d: number): string
    local p = j.pickup
    local kerb: Point = { x = p.x, y = p.y, z = p.z }
    if j.spot_ask == nil then
        if j.spot_cand == nil then
            local last = d <= SPOT_LAST
            local cand = p.wait or Pick.fare_spot(p, last)
            if cand == nil then
                if not last then
                    -- the pavement round the pickup may not be loaded yet: again closer
                    if not j.spot_said then
                        j.spot_said = true
                        log(string.format("no spot for the fare yet, %.0f m away: again closer", d))
                    end
                    j.timer = -SPOT_RETRY
                    return "busy"
                end
                log("no spot at the street: the fare waits at the kerb")
                cand = kerb
            end
            j.spot_cand = cand
        end
        j.spot_ask = Nav.ask(kerb, j.spot_cand :: Point)
        return "busy"
    end
    local state, walk = Nav.read(j.spot_ask :: number)
    if state == "pending" then
        return "busy"
    end
    j.spot_ask = nil
    local cand = j.spot_cand :: Point
    if j.spot_cleared == "blocked" and (state ~= "found" or walk == nil) then
        log("walk from the kerb: closed by the objects in the way, their blocks removed")
        Clear.release("pickup spot")
    end
    if (state ~= "found" or walk == nil) and p.wait ~= nil then
        -- the data's own place beside the cab, on the nav mesh: never the stop itself, that is the road
        log("no walk from the kerb to the waiting place: the fare waits there all the same")
        j.spot = cand
        return "done"
    end
    if state ~= "found" or walk == nil then
        if distance(cand, kerb) > 0.5 then
            log(string.format("no walk from the kerb to %.1f %.1f %.1f: the fare waits at the kerb", cand.x, cand.y,
                cand.z))
            j.spot_cand = kerb
            return "busy"
        end
        log("no walk at the kerb either")
        return "failed"
    end
    local w = walk :: Nav.Walk
    if j.spot_cleared == nil and distance(cand, kerb) > 0.5 then
        local blocked = Clear.look("pickup spot", "walk from the kerb", w.points, Clear.PICKUP_HOLD)
        j.spot_cleared = if blocked then "blocked" else "looked"
        if j.spot_cleared == "blocked" then
            return "busy"
        end
    end
    local spot = w.points[#w.points]
    -- the search walks through shop doors: a spot in another interior may lie behind a door the game keeps locked
    if p.wait == nil and distance(cand, kerb) > 0.5 and interior_at(spot) ~= interior_at(kerb) then
        log(string.format("spot %.1f %.1f %.1f lies indoors (walk %.0f m): the fare waits at the kerb", spot.x,
            spot.y, spot.z, w.length))
        j.spot_cand = kerb
        return "busy"
    end
    j.spot = spot
    log(string.format("fare spot %.1f %.1f %.1f, walk from the kerb %.1f m (%d points)", spot.x, spot.y, spot.z,
        w.length, #w.points))
    return "done"
end

function M.release()
    Clear.release("pickup spot")
end

return M
