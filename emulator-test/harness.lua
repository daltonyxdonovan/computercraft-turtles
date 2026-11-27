-- harness.lua: run a turtle program unchanged, with an instrumented turtle API.
-- usage: craftos-mcp run emulator-test/harness.lua <cycles> [program.lua] [x,z,facing]
local cycles_arg, program, start_arg = ...
local CYCLES = tonumber(cycles_arg) or 1
program = program or "farmer.lua"
local DX = {[0] = 1, [1] = 0, [2] = -1, [3] = 0}
local DZ = {[0] = 0, [1] = 1, [2] = 0, [3] = -1}
local FACE = {"east", "south", "west", "north"}
local x, z, f = 0, 0, 0

local st = {
    moves = 0, digs = 0, digFail = 0, digErr = {},
    placeOK = 0, placeFail = 0, placeErr = {},
    suckDownCalls = 0, suckDownOK = 0,
    dropOK = 0, dropFail = 0, suckOK = 0, suckFail = 0,
    refuels = {}, dug = {}, cycle = 0, log = {},
}

local real = {}
for k, v in pairs(turtle) do real[k] = v end

-- the wrappers are installed on the turtle table itself: a loaded program gets
-- its own environment, so replacing the global would not reach it
local T = turtle

local function bump(t, key) t[key] = (t[key] or 0) + 1 end

-- a cycle ends when the turtle is back on the start cell, facing the way it
-- started (programs that sleep at the end of a cycle are caught as well, below)
local FACING = {east = 0, south = 1, west = 2, north = 3}
local START = {x = 0, z = 0, facing = 0}
if start_arg then
    local sx, sz, sf = start_arg:match("^(%-?%d+),(%-?%d+),(%a+)$")
    if sx and FACING[sf] then
        START = {x = tonumber(sx), z = tonumber(sz), facing = FACING[sf]}
    else
        print("harness: bad start pose '" .. start_arg .. "', using 0,0,east")
    end
end
-- the tracked pose starts where the turtle is parked, or every reading is
-- rotated by whatever direction it happens to be facing
x, z, f = START.x, START.z, START.facing

local armed = false
local on_move   -- defined with endCycle, further down

function T.forward()
    local ok, e = real.forward()
    if ok then x, z, st.moves = x + DX[f], z + DZ[f], st.moves + 1 end
    if ok then on_move() end
    return ok, e
end

function T.back()
    local ok, e = real.back()
    if ok then x, z, st.moves = x - DX[f], z - DZ[f], st.moves + 1 end
    if ok then on_move() end
    return ok, e
end

function T.turnLeft() local ok, e = real.turnLeft(); f = (f + 3) % 4; if ok then on_move() end; return ok, e end
function T.turnRight() local ok, e = real.turnRight(); f = (f + 1) % 4; if ok then on_move() end; return ok, e end

function T.digDown()
    local ok, e = real.digDown()
    if ok then
        st.digs = st.digs + 1
        st.dug[x .. "," .. z] = true
    else
        st.digFail = st.digFail + 1
        bump(st.digErr, tostring(e))
    end
    return ok, e
end

function T.placeDown()
    local ok, e = real.placeDown()
    if ok then st.placeOK = st.placeOK + 1
    else st.placeFail = st.placeFail + 1; bump(st.placeErr, tostring(e)) end
    return ok, e
end

function T.suckDown(...)
    st.suckDownCalls = st.suckDownCalls + 1
    local ok, e = real.suckDown(...)
    if ok then st.suckDownOK = st.suckDownOK + 1 end
    return ok, e
end

function T.suck(...)
    local ok, e = real.suck(...)
    if ok then st.suckOK = st.suckOK + 1 else st.suckFail = st.suckFail + 1 end
    return ok, e
end

function T.drop(...)
    local ok, e = real.drop(...)
    if ok then st.dropOK = st.dropOK + 1 else st.dropFail = st.dropFail + 1 end
    return ok, e
end

function T.refuel(...)
    local before = real.getFuelLevel()
    local slot = real.getSelectedSlot()
    local had = real.getItemCount()
    local detail = real.getItemDetail(slot)
    local ok, e = real.refuel(...)
    local after = real.getFuelLevel()
    st.refuels[#st.refuels + 1] = {
        ok = ok, err = e, slot = slot, fuelGain = after - before,
        item = detail and detail.name or "empty", had = had,
    }
    return ok, e
end

local function invCount(name)
    local n = 0
    for i = 1, 16 do
        local d = real.getItemDetail(i)
        if d and (not name or d.name == name) then n = n + d.count end
    end
    return n
end


local function emit(s) st.log[#st.log + 1] = s end

local function sides()
    local res = {}
    for _, side in ipairs({"front", "right", "left", "back", "top", "bottom"}) do
        if peripheral.getType(side) == "inventory" then
            local inv = peripheral.wrap(side)
            local items = inv and inv.list and inv.list() or {}
            local parts = {}
            for _, it in pairs(items) do
                parts[#parts + 1] = string.format("%s x%d", (it.name:gsub("^minecraft:", "")), it.count)
            end
            table.sort(parts)
            res[side] = table.concat(parts, ", ")
        end
    end
    return res
end

local function endCycle()
    st.cycle = st.cycle + 1
    local fuel = real.getFuelLevel()
    emit(string.format("c%d at (%d,%d) facing %-5s fuel %d moves %d", st.cycle, x, z, FACE[f + 1], fuel, st.moves))
    emit(string.format("   dig ok %d fail %d | plant ok %d fail %d | suckDown %d calls %d ok",
        st.digs, st.digFail, st.placeOK, st.placeFail, st.suckDownCalls, st.suckDownOK))
    emit(string.format("   drop ok %d fail %d | suck ok %d fail %d | inv wheat %d seeds %d",
        st.dropOK, st.dropFail, st.suckOK, st.suckFail, invCount("minecraft:wheat"), invCount("minecraft:wheat_seeds")))
    for _, r in ipairs(st.refuels) do
        emit(string.format("   REFUEL slot %d held %s x%d -> ok %s gain %d (%s)",
            r.slot, (r.item:gsub("^minecraft:", "")), r.had, tostring(r.ok), r.fuelGain, tostring(r.err)))
    end
    local s = sides()
    for _, side in ipairs({"front", "right", "left", "back"}) do
        if s[side] then emit("   " .. side .. ": " .. s[side]) end
    end
    local dug = 0
    for _ in pairs(st.dug) do dug = dug + 1 end
    emit(string.format("   distinct cells dug %d | expected wheat %d, wheat held %d",
        dug, st.digs, invCount("minecraft:wheat")))
    st.digs, st.digFail, st.placeOK, st.placeFail = 0, 0, 0, 0
    st.suckDownCalls, st.suckDownOK, st.dropOK, st.dropFail = 0, 0, 0, 0
    st.suckOK, st.suckFail, st.refuels, st.dug = 0, 0, {}, {}
    st.moves = 0
end

-- one stop check, used both by the pose watcher and by programs that sleep at
-- the end of a cycle
local function stop_if_done()
    if st.cycle >= CYCLES then error("HARNESS_STOP", 0) end
end

function on_move()
    if x == START.x and z == START.z and f == START.facing then
        if armed and st.moves > 0 then
            endCycle()
            armed = false
            stop_if_done()
        end
    else
        armed = true
    end
end

_ENV.sleep = function(_)
    if st.moves > 0 then
        endCycle()
        stop_if_done()
    end
end

local ok, err = pcall(dofile, program)
if not ok and tostring(err) ~= "HARNESS_STOP" then
    emit("ERROR: " .. tostring(err))
end

for k, v in pairs(st.digErr) do emit("dig fail reason: " .. k .. " x" .. v) end
for k, v in pairs(st.placeErr) do emit("place fail reason: " .. k .. " x" .. v) end

local mon = peripheral.find("monitor")
if mon then
    mon.clear()
    for i = 1, math.min(#st.log, 34) do
        mon.setCursorPos(1, i)
        mon.write(st.log[i]:sub(1, 63))
    end
    mon.setCursorPos(1, 1)
end
local n = #st.log
for i = math.max(1, n - 10), n do print(st.log[i]:sub(1, 39)) end
