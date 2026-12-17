--!strict
-- Getting out at the destination, on the side of the goal (user 12-15): a fare in the back on the other side slides over
-- the bench first, nearly always on a main road, mostly on a street, sometimes on a car park. The attempt is enough:
-- where the seats have no link they get out on their own side.
-- TASK_SHUFFLE_TO_NEXT_VEHICLE_SEAT h,h,i32-> (ped, vehicle, the seat to go to), read from its handler; only for a ped
-- who sits there. The game's scripts poll the seat to see that it is done.

local U = require("ober_util")
local Board = require("ober_board")
local Cabs = require("ober_cabs")
local call, log = U.call, U.log

local M = {}

type Point = { x: number, y: number, z: number }
type Slide = { cab: string, seat: number, from: number, t: number }

-- By the stop's traffic: 0 car park or lane, 1 street, 2 main road.
M.SHARE = { [0] = 0.3, [1] = 0.7, [2] = 0.95 } :: { [number]: number }
local SECONDS = 5
-- The goal nearly ahead or behind (metres to the side, share of the distance along): their own door.
local ASIDE, ALONG = 1.5, 0.4
local NAMES = { [1] = "left", [2] = "right" }

local slides: { [string]: Slide } = {}

local function seat_of(fare: string): number?
    local ok, s = call("PED::GET_SEAT_PED_IS_USING", "h->i32", fare)
    return if ok and type(s) == "number" then s else nil
end

local function leave(fare: string, cab: string)
    call("TASK::TASK_LEAVE_VEHICLE", "h,h,i32,u64,u64,u64,i32->", fare, cab, 0, 0, 0, 0, 0)
end

-- The rear seat on the goal's side when the fare sits on the other one and it is free.
local function other_seat(cab: string, seat: number?, goal: Point): number?
    if (seat ~= 1 and seat ~= 2) or Cabs.side_of_seat(cab, 1) ~= "left" then
        return nil
    end
    local at = Board.seen_from(cab, goal)
    if at == nil or math.abs(at.r) < math.max(ASIDE, ALONG * math.abs(at.f)) then
        return nil
    end
    local wanted = if at.r < 0 then 1 else 2
    if wanted == seat then
        return nil
    end
    local ok, free = call("VEHICLE::IS_VEHICLE_SEAT_FREE", "h,i32->b", cab, wanted)
    return if ok and free then wanted else nil
end

function M.start(fare: string, cab: string, goal: Point?, traffic: number?)
    slides[fare] = nil
    local seat = seat_of(fare)
    local over = if goal ~= nil then other_seat(cab, seat, goal :: Point) else nil
    if over ~= nil then
        local share = M.SHARE[traffic or 1] or M.SHARE[1]
        local does = math.random() < share
        log(string.format("the goal is on the cab's %s, the fare sits on the other side: %s (traffic %d)", NAMES[over],
            if does then "slides over" else "gets out there", traffic or 1))
        if does then
            call("TASK::TASK_SHUFFLE_TO_NEXT_VEHICLE_SEAT", "h,h,i32->", fare, cab, over)
            slides[fare] = { cab = cab, seat = over, from = seat :: number, t = 0 }
            return
        end
    end
    leave(fare, cab)
end

-- Still on the way over the bench; gets out once there (or after SECONDS where they are), the cab standing.
function M.sliding(fare: string, dt: number, stands: boolean): boolean
    local s = slides[fare]
    if s == nil then
        return false
    end
    s.t += dt
    local seat = seat_of(fare)
    local oks, sits = call("PED::IS_PED_SITTING_IN_VEHICLE", "h,h->b", fare, s.cab)
    local there = seat == s.seat and oks and sits == true
    if (not there and s.t < SECONDS) or not stands then
        return true
    end
    log(string.format("slid over from seat %d to %d: %s after %.1f s (in seat %s)", s.from, s.seat, if there then "yes" else "no",
        s.t, tostring(seat)))
    slides[fare] = nil
    leave(fare, s.cab)
    return false
end

function M.forget(fare: string)
    slides[fare] = nil
end

return M
