--!strict
-- An outfit source kept on hand: a spawned fare stays invisible until it copies the outfit of a ped of its model,
-- and at a lonely pickup (a house up a hill) nobody was within 120 m. So during a shift the nearest passer-by around the
-- cab (on foot or at a wheel) is held as a mission entity until a fare has used them.

local U = require("ober_util")
local Peds = require("ober_peds")
local call, log, exists, model_of, handle_buffer = U.call, U.log, U.exists, U.model_of, U.handle_buffer

local M = {}

type Point = { x: number, y: number, z: number }

local held: string? = nil
local wait = 0
local SCAN_EVERY, RANGE = 3, 250

-- During a shift: hold someone if nobody is held.
function M.tick(here: Point, dt: number)
    if held ~= nil and not exists(held) then
        log("outfit donor gone")
        held = nil
    end
    if held ~= nil then
        return
    end
    wait -= dt
    if wait > 0 then
        return
    end
    wait = SCAN_EVERY
    local ped = Peds.passer_by(here.x, here.y, here.z, RANGE, true)
    if ped == nil then
        return
    end
    call("ENTITY::SET_ENTITY_AS_MISSION_ENTITY", "h,b,b->", ped, true, true)
    held = ped
    log("outfit donor held, model " .. tostring(model_of(ped)))
end

-- The held donor, if any.
function M.get(): string?
    if held ~= nil and exists(held) then
        return held
    end
    return nil
end

-- Lets the donor go back to the street (after its outfit was copied, at shift end); with `ped`, only if it is the
-- donor.
function M.release(ped: string?)
    local h = held
    if h == nil or (ped ~= nil and ped ~= h) then
        return
    end
    held = nil
    wait = 0
    if exists(h) then
        call("ENTITY::SET_PED_AS_NO_LONGER_NEEDED", "buf->", handle_buffer(h))
    end
end

return M
