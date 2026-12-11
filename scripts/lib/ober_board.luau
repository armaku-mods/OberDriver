--!strict
-- A fare on the wrong side of the cab walks around its front before getting in: sent straight to the seat across
-- the cab, the game took the way through the driver's door and pulled the player out.

local H = require("vise_helpers")
local Walk = require("ober_walk")

local M = {}

type Point = { x: number, y: number, z: number }
type Around = { legs: { Point }, at: number, t: number }

local walks: { [string]: Around } = {}
local LEG_DONE, LEG_SECONDS = 1.2, 6
local FRONT, OUT, DOOR = 3.2, 1.9, 0.6

local function native(name: string, sig: string, ...: any): (boolean, any, any, any)
    return pcall(vise.native.call, name, sig, ...)
end

local function where(entity: string): Point?
    local ok, x, y, z = H.entity_coords(entity)
    if not ok or type(x) ~= "number" then
        return nil
    end
    return { x = x, y = y :: number, z = z :: number }
end

local function go(ped: string, p: Point): boolean
    return Walk.straight(ped, p, LEG_SECONDS * 1000 + 2000)
end

-- Starts the walk from `side` ("left" or "right" of the cab) around the front to the other side's front door.
function M.around(fare: string, cab: string, side: string): boolean
    local c = where(cab)
    local okf, fx, fy = native("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", cab)
    if c == nil or not okf or type(fx) ~= "number" or type(fy) ~= "number" then
        return false
    end
    local s = if side == "right" then 1 else -1
    local rx, ry = fy, -fx
    local function at(f: number, r: number): Point
        return { x = c.x + fx * f + rx * r, y = c.y + fy * f + ry * r, z = c.z }
    end
    local legs = { at(FRONT, s * OUT), at(FRONT, -s * OUT), at(DOOR, -s * OUT) }
    walks[fare] = { legs = legs, at = 1, t = 0 }
    return go(fare, legs[1])
end

-- The go-straight task outlives a later enter task: once the fare sat down it took them out of the cab again and
-- held them at the last leg's point, so it is cleared before they get in.
local function clear(fare: string)
    native("TASK::CLEAR_PED_TASKS", "h,b->", fare, false)
end

-- True once the walk is over (each leg ends when reached or after a few seconds).
function M.tick(fare: string, dt: number): boolean
    local w = walks[fare]
    if w == nil then
        return true
    end
    w.t += dt
    local p = where(fare)
    local leg = w.legs[w.at]
    local near = p ~= nil and math.sqrt((p.x - leg.x) ^ 2 + (p.y - leg.y) ^ 2) < LEG_DONE
    if near or w.t > LEG_SECONDS then
        w.at += 1
        w.t = 0
        if w.at > #w.legs then
            walks[fare] = nil
            clear(fare)
            return true
        end
        go(fare, w.legs[w.at])
    end
    return false
end

function M.forget(fare: string)
    if walks[fare] ~= nil then
        walks[fare] = nil
        clear(fare)
    end
end

return M
