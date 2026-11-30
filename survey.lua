-- survey.lua: fly a rectangle and map one level of it.
--
--   survey <name> <x0> <z0> <x1> <z1> [level]
--
-- It flies one block above `level`, records the block at `level` under every cell
-- it passes, writes survey-<name>.json on the turtle, prints a summary on the
-- printer if one is attached, and reports the whole map to the base in its status
-- so the base can draw it. `level` defaults to the turtle's own level.
--
-- The flight is a serpentine - away along one row, back along the next - using
-- lib/nav.lua, so it never digs: it goes around whatever is in the way, and the
-- cells it could not reach are simply left blank in the map.

local args = { ... }
local name = tostring(args[1] or "survey")
local x0, z0 = tonumber(args[2]), tonumber(args[3])
local x1, z1 = tonumber(args[4]), tonumber(args[5])
local level = tonumber(args[6])

if not (x0 and z0 and x1 and z1) then
    print("survey <name> <x0> <z0> <x1> <z1> [level]")
    print("")
    print("  x and z are world coordinates: the numbers F3 shows, and the ones the")
    print("  base reports for a turtle - not positions relative to this turtle. The")
    print("  four are two opposite corners of the rectangle, in either order.")
    print("")
    print("    survey depot -20 -20 20 20       the 41 x 41 area centred on 0,0")
    print("    survey depot -20 -20 20 20 62    ... recording level y 62")
    print("")
    print("  It flies one above <level> and records the block at <level> under each")
    print("  cell, then writes survey-<name>.json and reports it to the base.")
    print("  <level> defaults to the turtle's own level (its home).")
    return
end

-- Tuning, the same shape as the other programs. Everything here used to be
-- hard-coded, including the token, so this turtle could not be pointed at a base
-- with a different secret - and there was nowhere to set a facing.
local CFG = {
    token      = "turtlenet",         -- must match controller.lua
    heartbeat  = 5,                   -- seconds between status reports
    facing     = nil,                 -- force a facing, e.g. "west"; nil = work it out
    state_file = "surveyor-state.json",
    log_file   = "surveyor.log",
}

-- The shared library, the same way every other program loads it.
local function loadmod(mod)
    if require then
        local ok, m = pcall(require, "lib." .. mod)
        if ok and type(m) == "table" then return m end
    end
    local chunk = loadfile("/lib/" .. mod .. ".lua")
    if not chunk then
        error("cannot load lib/" .. mod .. ".lua - run 'sync lib' on this turtle", 0)
    end
    return chunk()
end

local nav = loadmod("nav")
local link = loadmod("link")
local scan = loadmod("scan")

local survey                      -- the recording, once the map starts
local announce = false            -- send the map with the next report only, so the
                                  -- five-second heartbeat does not carry it

-- what the base gets: everything nav reports, and the map when there is news
local link_state = {
    report = function()
        local r = nav.report()
        if survey and announce then
            r.survey = {
                name = survey.name, x0 = survey.x0, z0 = survey.z0, y = survey.y,
                w = survey.w, h = survey.h, seen = survey.seen,
                lines = scan.lines(survey),
            }
        end
        return r
    end,
}

link.init{
    role = "surveyor",
    token = CFG.token,
    heartbeat = CFG.heartbeat,
    state = link_state,
    on_log = print,
}

-- clearmap forgets the cells we remember as blocked: a surveyor bumps into walls
-- while flying its rows, and a world that has been fixed should be re-learned
link.on("clearmap", function()
    nav.clear_blocked()
    nav.save_state(true)
    nav.note("obstacle map cleared")
    link.event("clearmap", "forgot the remembered obstacles")
    link.report()
end)

local note = nav.note
local function fail(msg) link.fatal(msg) end
-- ---- flying ----------------------------------------------------------------
-- record the block one below the turtle: that is the level being mapped
local function record_cell()
    local p = nav.pos()
    if not p then return end
    local has, data = turtle.inspectDown()
    local block = ""
    if has and type(data) == "table" and data.name then block = data.name end
    scan.set(survey, p.x, p.z, block)
end

-- walk one row: fly to its start, then along it, recording as we go. Returns
-- true, or false and why - a row we could not reach is a gap in the map.
local function fly_row(z, from, to, y)
    if not nav.at({ x = from, y = y, z = z }) then
        local ok, why = nav.go({ x = from, y = y, z = z }, { on_step = link.tick })
        if not ok then return false, why end
    end
    record_cell()
    local ok, why = nav.begin_route({ x = to, y = y, z = z })
    if not ok then return false, why end
    for _ = 1, 4096 do
        link.tick()
        local res, reason = nav.route_step()
        if res == "arrived" then
            record_cell()
            return true
        end
        if res == false then return false, reason end
        record_cell()
    end
    return false, "row too long"
end

local function survey_area()
    local y = survey.y + 1                 -- fly one above the level we record
    local gaps = 0
    for i = 0, survey.h - 1 do
        local z = survey.z0 + i
        local from, to
        if i % 2 == 0 then from, to = survey.x0, survey.x1
        else from, to = survey.x1, survey.x0 end
        link.state(("row %d/%d"):format(i + 1, survey.h))
        local ok, why = fly_row(z, from, to, y)
        if not ok then
            gaps = gaps + 1
            note(("row %d (z %d): %s"):format(i + 1, z, tostring(why)))
            link.event("survey", ("row %d unreachable: %s"):format(i + 1, tostring(why)))
        end
    end
    return gaps
end

-- ---- reporting -------------------------------------------------------------
local function fit(text, width)
    text = tostring(text)
    if #text > width then return text:sub(1, width) end
    return text
end

local function print_map()
    local found = peripheral.find and peripheral.find("printer")
    if not found then
        note("no printer attached - the map is in survey-" .. survey.name .. ".json")
        return
    end
    local ok, ready = pcall(found.newPage)
    if not ok or not ready then
        note("printer: needs paper and ink")
        return
    end
    pcall(found.setPageTitle, "survey " .. survey.name)
    local w, h = found.getPageSize()
    local y = 1
    local function line(text)
        if y > h then return false end
        found.setCursorPos(1, y)
        found.write(fit(text, w))
        y = y + 1
        return true
    end
    line(("survey %s at level y %d"):format(survey.name, survey.y))
    line(("x %d..%d  z %d..%d  %d x %d cells, %d seen")
        :format(survey.x0, survey.x1, survey.z0, survey.z1, survey.w, survey.h, survey.seen))
    line("")
    for _, text in ipairs(scan.summary(survey, 8)) do line("  " .. text) end
    line("")
    -- the map itself, in column blocks the page is wide enough for
    local lines = scan.lines(survey)
    for start = 1, (lines[1] and #lines[1] or 0), w - 3 do
        for _, text in ipairs(lines) do
            if not line(" " .. text:sub(start, start + w - 3)) then break end
        end
        line("")
    end
    pcall(found.endPage)
end

-- ---- start -----------------------------------------------------------------
local function main()
    -- Check the modem first. Without one the base never hears this turtle, and it is
    -- much clearer to be told that than to watch the turtle step one cell and back
    -- working out which way it faces, and then stop.
    if link.modems().wireless == 0 then
        fail("no wireless modem - attach one, then run survey again")
    end

    local ok, why = nav.init{
        role = "surveyor",
        facing = CFG.facing,
        state_file = CFG.state_file,
        log_file = CFG.log_file,
        note = print,                  -- so the turtle's own screen shows what it is doing
    }
    if not ok then fail(why) end
    if not link.start() then
        fail("no wireless modem - the base cannot reach this turtle")
    end

    local h = nav.home()
    level = level or (h and h.y) or 64
    survey = scan.new{ name = name, x0 = x0, z0 = z0, x1 = x1, z1 = z1, y = level }

    note(("survey %s: x %d..%d  z %d..%d  level %d  (%d x %d cells)")
        :format(survey.name, survey.x0, survey.x1, survey.z0, survey.z1,
            survey.y, survey.w, survey.h))
    link.state("surveying")

    local gaps = survey_area()

    local saved, size = scan.save(survey, ("survey-%s.json"):format(survey.name))
    note(saved and ("wrote survey-%s.json (%d bytes)"):format(survey.name, size)
        or ("could not write survey-%s.json: %s"):format(survey.name, tostring(size)))
    for _, text in ipairs(scan.summary(survey, 6)) do note("  " .. text) end
    print_map()

    link.state("done")
    announce = true
    link.report()                      -- this one report carries the whole map
    announce = false
    link.event("survey", ("%s: %d of %d cells at y %d%s"):format(
        survey.name, survey.seen, survey.w * survey.h, survey.y,
        gaps > 0 and (" (" .. gaps .. " rows unreachable)") or ""))
    note("survey done")
end

local ok, err = pcall(main)
if not ok then
    -- the screen always, the log as well when there is one: a failure before the
    -- position and the log file are ready must still say what happened
    print("surveyor stopped: " .. tostring(err))
    note("stopped: " .. tostring(err))
    link.event("error", tostring(err))
end

