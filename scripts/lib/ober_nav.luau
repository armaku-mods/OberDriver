--!strict
-- The game's own foot path search, asked without a ped walking it: is there a walk from one point to another, and
-- where are its points (on the nav mesh, at ground height). A walk through a gate a ped can push open counts; a
-- fence with no way through gives none. Far from the player the nav mesh is not loaded and the search says "none"
-- for a place that has a walk: ask only near the cab.
-- 1.0.2.1: NAVMESH_REQUEST_PATH h,v3,v3,i32->i32 (ped, from, to, flags; -1 within a second of the last request or
-- with all 8 slots busy), status i32->i32 (2 pending, 1 done), points found i32->b, point i32,i32->v3.

local H = require("vise_helpers")
local U = require("ober_util")
local call = U.call

local M = {}

type Point = { x: number, y: number, z: number }
export type Walk = { points: { Point }, length: number }

-- The game takes one request a second.
local GAP = 1.1
local WAIT = 5
-- A request nobody read or dropped is given back after this long: the game has 8 slots, and with all of them held it
-- answers no search for the rest of the session.
local KEEP = 20
local last_at = -math.huge

type Query = { id: number, t: number }
local queries: { [number]: Query } = {}

-- Starts a request; nil when it cannot be made now (too soon after the last one: ask again later).
function M.ask(from: Point, to: Point): number?
    if U.clock - last_at < GAP then
        return nil
    end
    local ped = H.player_ped()
    if ped == nil then
        return nil
    end
    last_at = U.clock
    for old, q in queries do
        if U.clock - q.t > KEEP then
            queries[old] = nil
            call("PATH::_NAVMESH_CLEAR_REQUESTED_PATH", "i32->", old)
            U.log(string.format("path search %d was not read for %d s: given back", old, KEEP))
        end
    end
    local ok, id = call("PATH::NAVMESH_REQUEST_PATH", "h,v3,v3,i32->i32", ped, from.x, from.y, from.z, to.x, to.y,
        to.z, 1)
    if not ok or type(id) ~= "number" or id == -1 then
        return nil
    end
    queries[id] = { id = id, t = U.clock }
    return id
end

local function release(id: number)
    queries[id] = nil
    call("PATH::_NAVMESH_CLEAR_REQUESTED_PATH", "i32->", id)
end

-- "pending", "found" with the walk, "nopath" (the search ended without one) or "none" (no answer). The request is
-- released once it is not pending.
function M.read(id: number): (string, Walk?)
    local q = queries[id]
    if q == nil then
        return "none", nil
    end
    local ok, status = call("PATH::_NAVMESH_REQUESTED_PATH_QUERY_STATUS", "i32->i32", id)
    if ok and status == 2 and U.clock - q.t < WAIT then
        return "pending", nil
    end
    local okf, found = call("PATH::_NAVMESH_REQUESTED_PATH_WAYPOINTS_FOUND", "i32->b", id)
    local okn, n = call("PATH::_NAVMESH_REQUESTED_PATH_NUM_WAYPOINTS", "i32->i32", id)
    if ok and status == 1 and okf and found == false then
        release(id)
        return "nopath", nil
    end
    if not (ok and status == 1 and okf and found and okn and type(n) == "number" and n > 0) then
        release(id)
        return "none", nil
    end
    local points: { Point } = {}
    local length = 0
    for i = 0, n - 1 do
        local okp, x, y, z = call("PATH::_NAVMESH_REQUESTED_PATH_WAYPOINT_BY_INDEX", "i32,i32->v3", id, i)
        if okp and type(x) == "number" then
            local p = { x = x, y = y :: number, z = z :: number }
            local last = points[#points]
            if last ~= nil then
                local dx, dy, dz = p.x - last.x, p.y - last.y, p.z - last.z
                length += math.sqrt(dx * dx + dy * dy + dz * dz)
            end
            table.insert(points, p)
        end
    end
    release(id)
    if #points == 0 then
        return "none", nil
    end
    return "found", { points = points, length = length }
end

-- Drops a request not read to the end (the job ended).
function M.drop(id: number?)
    if id ~= nil and queries[id] ~= nil then
        release(id)
    end
end

function M.off_road(q: Point): boolean
    local okr, road = call("PATH::IS_POINT_ON_ROAD", "v3->b", q.x, q.y, q.z)
    return not (okr and road == true)
end

-- Whether a point is on screen (CAMERA::IS_SPHERE_VISIBLE v3,f32->b); true when unknown.
function M.visible(p: Point, radius: number): boolean
    local ok, yes = call("CAMERA::IS_SPHERE_VISIBLE", "v3,f32->b", p.x, p.y, p.z, radius)
    return not ok or yes == true
end

return M
