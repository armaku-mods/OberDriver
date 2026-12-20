--!strict
-- An outfit donor held during a shift: a spawned fare stays invisible until it copies the outfit of a ped of its
-- model, and at a lonely pickup nobody may be near.

local U = require("ober_util")
local Peds = require("ober_peds")
local call, log, exists, model_of, handle_buffer = U.call, U.log, U.exists, U.model_of, U.handle_buffer

local M = {}

type Point = { x: number, y: number, z: number }

local held: string? = nil
local wait = 0
local SCAN_EVERY, RANGE = 3, 250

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

function M.get(): string?
    if held ~= nil and exists(held) then
        return held
    end
    return nil
end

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
