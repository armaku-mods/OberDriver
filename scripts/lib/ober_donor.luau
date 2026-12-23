--!strict
-- Outfit sources kept on hand: a spawned fare stays invisible until it copies the outfit of a ped of its model, and at a
-- lonely pickup (a house up a hill) nobody was within 120 m. So during a shift passers-by near the cab (on foot or at a
-- wheel), one for each who may ride along and no two of one model, are held as mission entities until their clothes are used.

local U = require("ober_util")
local Peds = require("ober_peds")
local call, log, exists, model_of, handle_buffer = U.call, U.log, U.exists, U.model_of, U.handle_buffer

local M = {}

type Point = { x: number, y: number, z: number }

local held: { string } = {}
local wait = 0
local SCAN_EVERY, RANGE = 3, 250

local function let_go(ped: string)
    if exists(ped) then
        call("ENTITY::SET_PED_AS_NO_LONGER_NEEDED", "buf->", handle_buffer(ped))
    end
end

-- During a shift: hold up to `want` people.
function M.tick(here: Point, dt: number, want: number)
    for i = #held, 1, -1 do
        if not exists(held[i]) then
            log("outfit donor gone")
            table.remove(held, i)
        end
    end
    if #held >= want then
        return
    end
    wait -= dt
    if wait > 0 then
        return
    end
    wait = SCAN_EVERY
    local models: { [string]: boolean } = {}
    for _, h in held do
        models[model_of(h) or ""] = true
    end
    local ped = Peds.passer_by(here.x, here.y, here.z, RANGE, true, models)
    if ped == nil then
        return
    end
    call("ENTITY::SET_ENTITY_AS_MISSION_ENTITY", "h,b,b->", ped, true, true)
    table.insert(held, ped)
    log(string.format("outfit donor held (%d of %d), model %s", #held, want, tostring(model_of(ped))))
end

-- One held whose model is not among `but`, if any.
function M.get(but: { [string]: boolean }?): string?
    for _, h in held do
        if exists(h) and not (but ~= nil and but[model_of(h) or ""]) then
            return h
        end
    end
    return nil
end

-- Lets the donors go back to the street (at the shift's end); with `ped`, only that one, once their clothes are copied.
function M.release(ped: string?)
    for i = #held, 1, -1 do
        if ped == nil or held[i] == ped then
            let_go(table.remove(held, i) :: string)
            wait = 0
        end
    end
end

return M
