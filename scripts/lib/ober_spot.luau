--!strict
-- Where a fare waits at a pickup, settled by the game's foot path search before the fare is made: the spot at the
-- street, and for a house with a door the walk from its door to the spot (moved out of ober_ride, 12-15).

local U = require("ober_util")
local Pick = require("ober_pick")
local Walk = require("ober_walk")
local Nav = require("ober_nav")
local Clear = require("ober_clear")
local call, log, distance = U.call, U.log, U.distance

local M = {}

type Point = { x: number, y: number, z: number }
-- The fields of a ride's job this works on.
export type Settling = { pickup: Pick.Place, spot: Point?, spot_cand: Point?, spot_ask: number?, spot_said: boolean?,
    spot_cleared: string?, door_cand: Point?, door_ask: number?, door_done: boolean?, door_cleared: string?,
    door_at: Point?, variant: string?, timer: number }

-- No spot for the fare yet: tried again (every SPOT_RETRY s) while the cab comes closer, the last time this near, so
-- the fare stands there before the cab does.
local SPOT_LAST, SPOT_RETRY = 100, 1
-- A fare from a house comes out of its door when the door lies this far from the spot.
local DOOR_WALK_MIN, DOOR_WALK_MAX = 4, 45
-- A spawn this far above the spot stands on an upper floor (a motel walkway): it walks down by the nav mesh first;
-- the enter task alone ran into the railing.
M.UPPER_FLOOR = 2.0
local UPPER_FLOOR = M.UPPER_FLOOR

-- Where a fare from a house could come from: outside its door (the map data's door, not a yard guess); nil for
-- places, mailbox houses or no door spot. Its walk to the spot is checked next.
local function door_candidate(p: Pick.Place, spot: Point): Point?
    local door = p.door
    if not p.home or door == nil then
        return nil
    end
    local q, missed = Walk.door_spot(door :: Point, spot)
    local d = if q ~= nil then distance(q, spot) else -1
    if q == nil or d < DOOR_WALK_MIN or d > DOOR_WALK_MAX then
        log(string.format("fare waits at the spot (door spot %s, %.0f m from it)",
            if q ~= nil then "found" else "none: " .. missed, d))
        return nil
    end
    return q
end

-- A spawn closer to the cab than this would appear in front of it (a retry after a spawn that never showed): the
-- fare comes from a pavement point about SPAWN_AWAY metres beyond the spot instead and walks to it; failing that,
-- from a house's door when it has a walk to the spot and is not in view.
M.SPAWN_GAP = 35
local SPAWN_GAP, SPAWN_AWAY, YARD_GAP = M.SPAWN_GAP, 30, 12
function M.away_spawn(spot: Point, cab_at: Point, door_at: Point?): Point?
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
    if door_at ~= nil and distance(door_at :: Point, cab_at) >= YARD_GAP and not Nav.visible(door_at :: Point, 1.5) then
        log(string.format("cab %.0f m from the spot: the fare comes from the door, %.0f m off", distance(cab_at, spot),
            distance(door_at :: Point, spot)))
        return door_at
    end
    log("no spawn point away from the cab: the fare comes at the spot")
    return nil
end

local function interior_at(p: Point): number
    local ok, id = call("INTERIOR::GET_INTERIOR_AT_COORDS", "v3->i32", p.x, p.y, p.z)
    return if ok and type(id) == "number" then id else 0
end

-- The fare spot, settled by the game's walks: a candidate at the street (on the last try with none, the kerb point
-- itself), then the walk from the kerb to it; the spot is the walk's last point, on the ground (never on a fence or
-- beside a mailbox on top of something). For a house with a door, then the walk from its door to the spot, and how
-- this fare comes. "busy" while the game answers (one request a second), "done", or "failed" (no walk even at the
-- kerb). Asked near the pickup only (ober_ride): far off the nav mesh is not loaded and every walk reads "none".
function M.settle(j: Settling, d: number): string
    local p = j.pickup
    local kerb: Point = { x = p.x, y = p.y, z = p.z }
    if j.spot == nil then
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
            j.spot, j.door_done, j.variant = cand, true, "street"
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
        -- the search walks through shop doors: a spot in another interior than the kerb's (the back room of a salon)
        -- may lie behind a door the game keeps locked, and the fare never came out
        if p.wait == nil and distance(cand, kerb) > 0.5 and interior_at(spot) ~= interior_at(kerb) then
            log(string.format("spot %.1f %.1f %.1f lies indoors (walk %.0f m): the fare waits at the kerb", spot.x,
                spot.y, spot.z, w.length))
            j.spot_cand = kerb
            return "busy"
        end
        j.spot = spot
        log(string.format("fare spot %.1f %.1f %.1f, walk from the kerb %.1f m (%d points)", spot.x, spot.y, spot.z,
            w.length, #w.points))
        j.door_cand = door_candidate(p, spot)
        if j.door_cand == nil then
            j.door_done = true
            j.variant = "street"
            return "done"
        end
    end
    if j.door_ask == nil then
        j.door_ask = Nav.ask(j.door_cand :: Point, j.spot :: Point)
        return "busy"
    end
    local state, walk = Nav.read(j.door_ask :: number)
    if state == "pending" then
        return "busy"
    end
    j.door_ask = nil
    if j.door_cleared == nil and state == "found" and walk ~= nil then
        j.door_cleared = if Clear.look("pickup door", "walk from the door", (walk :: Nav.Walk).points,
            Clear.PICKUP_HOLD) then "blocked" else "looked"
        if j.door_cleared == "blocked" then
            return "busy"
        end
    end
    j.door_done = true
    if state ~= "found" or walk == nil then
        if j.door_cleared == "blocked" then
            log("walk from the door: closed by the objects in the way, their blocks removed")
            Clear.release("pickup door")
        end
        log("no walk from the door to the spot: the fare waits at the street")
        j.variant = "street"
        return "done"
    end
    local w = walk :: Nav.Walk
    j.door_at = w.points[1]
    local u = math.random()
    j.variant = if u < 1 / 3 then "street" elseif u < 2 / 3 then "door" else "porch"
    log(string.format("house with a door: walk to the spot %.1f m (%d points), the fare %s", w.length, #w.points,
        if j.variant == "street" then "waits at the street"
            elseif j.variant == "door" then "comes out of the door"
            else "waits at the door"))
    return "done"
end

-- The blocks of the walks at the pickup go once the fare sits in the cab or the ride ends.
function M.release()
    Clear.release("pickup spot")
    Clear.release("pickup door")
end

return M
