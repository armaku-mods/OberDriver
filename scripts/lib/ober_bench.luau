--!strict
-- Getting in where nobody gets round the cab: by the rear door on their own side and over the bench.

local U = require("ober_util")
local Board = require("ober_board")
local Cabs = require("ober_cabs")
local Walk = require("ober_walk")
local call, log, exists = U.call, U.log, U.exists

local M = {}

type Over = { cab: string, seat: number, near: number, at: number, sat: number?, slides: number? }

local PATIENCE, SECONDS = 2.5, 5
local LIMIT = 30

local going: { [string]: { seat: number, at: number, cab: string, flag: number } } = {}
local overs: { [string]: Over } = {}

function M.enter(ped: string, cab: string, seat: number, pace: number, side: string?)
    local flag = if side ~= nil then Cabs.BY_SIDE[side] else 0
    going[ped], overs[ped] = { seat = seat, at = U.clock, cab = cab, flag = flag }, nil
    call("TASK::TASK_ENTER_VEHICLE", "h,h,i32,i32,f32,i32->", ped, cab, 30000, seat, Walk.pace(ped, pace), flag)
end

local AT_DOOR = 3.5
function M.hurry(ped: string)
    local g = going[ped]
    local p, at = U.position(ped), if g ~= nil then U.position(g.cab) else nil
    if g ~= nil and p ~= nil and at ~= nil and U.distance(p, at) > AT_DOOR then
        call("TASK::TASK_ENTER_VEHICLE", "h,h,i32,i32,f32,i32->", ped, g.cab, 30000, g.seat, Walk.pace(ped), g.flag)
    end
end

function M.across(ped: string, cab: string, seat: number, pace: number): boolean
    local side, beside = Board.side_of(cab, ped)
    local near = if side ~= nil and beside then Cabs.rear_seat(cab, side) else nil
    if near == nil or seat ~= Cabs.rear_seat(cab, if side == "left" then "right" else "left") then
        return false
    end
    for o, g in going do
        if o ~= ped and (g.seat == near or g.seat == seat) then
            return false
        end
    end
    if not Cabs.is_free(cab, near) or not Cabs.is_free(cab, seat) then
        return false
    end
    M.enter(ped, cab, seat, pace, side)
    local o: Over = { cab = cab, seat = seat, near = near :: number, at = U.clock :: number }
    overs[ped] = o
    log(string.format("nobody gets round the cab: in by seat %d's door and over to seat %d", near, seat))
    return true
end

function M.passing(ped: string, seat: number): boolean
    for o, v in overs do
        if o ~= ped and v.near == seat then
            return true
        end
    end
    return false
end

function M.goes_over(ped: string): boolean
    return overs[ped] ~= nil
end

function M.forget(ped: string)
    going[ped], overs[ped] = nil, nil
end

function M.tick()
    for ped, g in going do
        local ok, seat = call("PED::GET_SEAT_PED_IS_USING", "h->i32", ped)
        local sits = ok and type(seat) == "number" and seat >= 0
        if not exists(ped) or U.clock - g.at > LIMIT or U.clock < g.at then
            M.forget(ped)
            continue
        end
        local v = overs[ped]
        if v == nil then
            going[ped] = if sits then nil else g
            continue
        end
        local oks, seated = call("PED::IS_PED_SITTING_IN_VEHICLE", "h,h->b", ped, v.cab)
        if not (sits and oks and seated) then
            continue
        end
        if seat == v.seat then
            log(string.format("over the bench to seat %d %.1f s after the enter task%s", v.seat, U.clock - v.at,
                if v.sat ~= nil then string.format(", in seat %d after %.1f", v.near, v.sat - v.at) else ""))
            M.forget(ped)
        elseif seat == v.near then
            v.sat = v.sat or U.clock
            if v.slides == nil and U.clock - (v.sat :: number) > PATIENCE then
                v.slides = U.clock
                log(string.format("still in seat %d after %.1f s: an order for the slide alone", v.near, U.clock - (v.sat :: number)))
                call("TASK::TASK_SHUFFLE_TO_NEXT_VEHICLE_SEAT", "h,h,i32->", ped, v.cab, v.seat)
            elseif v.slides ~= nil and U.clock - (v.slides :: number) > SECONDS then
                log(string.format("stays in seat %d", v.near))
                M.forget(ped)
            end
        end
    end
end

return M
