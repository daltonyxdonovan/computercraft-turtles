-- fueler.lua: a fuel ferry turtle for the fleet.
--
-- It walks a list of named world positions and looks after the fuel there. At a
-- stop marked `source` it takes on fuel and tops up its own tank; at a stop with a
-- `target` it restocks the chest there up to that target; at any other stop it
-- just reads the level. Every reading is kept in fueler-levels.json, so "how much
-- fuel was there last time" survives a restart, and every level is reported to the
-- base (controller.lua) and written to fueler.log.
--
-- Coordinates are world coordinates - the numbers F3 shows, and the ones the base
-- reports for a turtle - not positions relative to this turtle. `facing` is the
-- way to face on arrival: the side the chest is on.
--
--   sync lib
--   sync fueler
--   fueler
--
-- Park it on its home base, facing east (CFG.facing) with its own fuel source chest
-- directly in front of it. A GPS tower in range is all it needs to find its way to
-- each chest it stocks. It never digs, so it goes round obstacles rather than
-- through them, and a chest it cannot reach is reported and left for the next lap
-- instead of being drifted past. It links to the base automatically, so it shows on
-- the monitors like the other turtles, and it answers stop/status/goto/sethome/
-- clearmap/home as well as its own `run` and `levels`.
--
-- The first stop is home: given no coordinates, it is wherever the turtle is parked,
-- so the source chest is simply in front of it and it comes back here to load up.

local CFG = {
    -- The stops, visited in this order. A stop is either the ferry's own home (set
    -- `home = true` and give no coordinates: it is wherever the turtle is parked) or
    -- a chest to stock. Give a chest the cell the turtle STANDS on, and the way it
    -- turns to reach the chest. Both chests below are read from their WEST side, so
    -- the turtle stands on the block west of each and faces east at it.
    --
    -- The cell can be absolute world coordinates (x, y, z - the numbers F3 shows) or
    -- relative to home (dx, dy, dz). Prefer dx/dy/dz if the GPS tower is not exact:
    -- home and the stop are then measured in the same frame and the error cancels,
    -- which is the same reason nav tolerates a constant GPS offset.
    --
    -- `source = true` marks the ferry's own fuel: it loads up there and refuels
    -- itself. `target = N` is a chest to keep topped up, in fuel units (the same
    -- scale turtle.getFuelLevel() uses). A stop with neither is read and recorded
    -- only.
    stations = {
        -- home: the ferry starts here, facing `facing`, its own source chest in
        -- front of it (east). It comes back here every lap to load up.
        { name = "home", home = true, facing = "east", source = true },
        -- the chest at -226,71,-56, read from its west side; stocked to 4000 fuel
        { name = "chest-a", x = -227, y = 71, z = -56, facing = "east", target = 4000 },
        -- the chest at -233,70,-37, read from its west side; stocked to 4000 fuel
        { name = "chest-b", x = -234, y = 70, z = -37, facing = "east", target = 4000 },
    },

    fuel_item   = "minecraft:coal", -- the fuel the ferry is expected to carry and
                                    -- deliver; any item with a fuel value is taken
    fuel_target = 2000,   -- top the ferry's own tank up to this at the source
    reserve     = 300,    -- top the ferry's own tank up from its cargo below this
    carry       = 0,      -- most fuel items to load (0 = every free slot, 64 each)
    lap_wait    = 15,     -- seconds to idle between laps

    -- What counts as fuel, and what each item is worth in fuel units (the same
    -- scale turtle.getFuelLevel() uses). Anything not listed is not treated as
    -- fuel; add modded fuels here. These are the classic values - change them if
    -- the server's own fuel values differ.
    fuel_values = {
        ["minecraft:coal"]        = 80,
        ["minecraft:charcoal"]    = 80,
        ["minecraft:coal_block"]  = 800,
        ["minecraft:blaze_rod"]   = 120,
        ["minecraft:lava_bucket"] = 1000,
    },

    -- How far above or below home the ferry will fly to reach a chest. The base and
    -- the chests are often at different heights - a base on a tower against chests
    -- on the ground, say - and nav refuses any target more than this far from home,
    -- so give it room. A chest the ferry cannot plan a route to is reported, with
    -- the height difference, before it moves a single block.
    climb       = 64,
    node_limit  = 16000,  -- A* expansions before it gives up (nav default 3000)

    -- the base link (lib/link.lua) and the position it reports (lib/nav.lua)
    token       = "turtlenet",           -- must match controller.lua
    heartbeat   = 5,                     -- seconds between status reports
    facing      = "east",                -- the ferry starts facing east (chest in front)
    state_file  = "fueler-state.json",
    log_file    = "fueler.log",
    levels_file = "fueler-levels.json",
}

-- The shared library. A program the shell runs has require(); the loadfile
-- fallback keeps this working if the file is loaded some other way. Both modules
-- are idempotent, so loading them twice cannot produce two copies of anything.
local function loadmod(name)
    if require then
        local ok, mod = pcall(require, "lib." .. name)
        if ok and type(mod) == "table" then return mod end
    end
    local chunk = loadfile("/lib/" .. name .. ".lua")
    if not chunk then
        error("cannot load lib/" .. name .. ".lua - run 'sync lib' on this turtle", 0)
    end
    return chunk()
end

local nav = loadmod("nav")
local link = loadmod("link")

local function now()
    if os.epoch then return os.epoch("utc") / 1000 end
    return os.clock()
end

-- ---- what the base gets: nav's fields, plus the fuel levels we have recorded --
local levels = {}                 -- name -> { fuel = , items = , at = }
local STATIONS = {}               -- the stops, normalised; filled in at startup
local SOURCES, TARGETS = 0, 0

local function snapshot()
    local out = {}
    for _, st in ipairs(STATIONS) do
        local l = levels[st.name]
        out[#out + 1] = {
            name  = tostring(st.name or "?"),
            fuel  = l and l.fuel or -1,
            items = l and l.items or -1,
            age   = l and (now() - (l.at or now())) or -1,
        }
    end
    return out
end

local link_state = {
    report = function()
        local r = nav.report()
        r.stations = snapshot()
        return r
    end,
}

link.init{
    role = "fueler",
    token = CFG.token,
    heartbeat = CFG.heartbeat,
    state = link_state,
    on_log = print,
}

local function fail(msg)
    link.fatal(msg)                  -- tell the base why, then stop like error(msg, 0)
end

local note = nav.note                -- prints, and appends to CFG.log_file

-- the callback nav.go calls between moves: answer the base, save what we have
-- learned about the world, and turn a stop into nav.stop() so a long walk is cut
-- short rather than finished first. Saving here (not just between laps) is what
-- makes the ferry remember an obstacle it bumped into even if it never reaches a
-- quiet moment.
local function step_tick()
    link.tick()
    nav.tick()
    if link.stop_requested() then nav.stop() end
end

-- clearmap forgets the cells we remember as blocked. A wrong memory costs a detour
-- rather than a dead end, but forgetting it is how a world that has been fixed
-- gets noticed.
link.on("clearmap", function()
    nav.clear_blocked()
    nav.save_state(true)
    nav.note("obstacle map cleared")
    link.event("clearmap", "forgot the remembered obstacles")
    link.report()
end)

-- ---------------------------------------------------------------------------
-- Fuel accounting
-- ---------------------------------------------------------------------------
local FUEL = {}
for name, value in pairs(CFG.fuel_values or {}) do FUEL[name] = tonumber(value) or 0 end

-- what one of this item is worth in fuel units, or 0 for "not fuel"
local function fuel_value(name)
    return FUEL[name] or 0
end

local function fuel_level()
    local l = turtle.getFuelLevel()
    return type(l) == "number" and l or math.huge   -- "unlimited" on some servers
end

local function fuel_limit()
    local l = turtle.getFuelLimit()
    return type(l) == "number" and l or math.huge
end

-- how many fuel items the ferry is holding, and how many of one named item
local function held_fuel()
    local n = 0
    for slot = 1, 16 do
        local d = turtle.getItemDetail(slot)
        if d and fuel_value(d.name) > 0 then n = n + d.count end
    end
    return n
end

-- ---------------------------------------------------------------------------
-- The chest a stop is asked about: the container directly in front
-- ---------------------------------------------------------------------------
-- A chest in front is an "inventory" peripheral. Some emulators and a few mods
-- report the block name instead, so accept either and fall back to inspecting the
-- block. A turtle can only read a container through its peripheral, so with no
-- peripheral the level is simply unknown rather than guessed.
local CONTAINERS = {
    ["minecraft:chest"] = true,
    ["minecraft:trapped_chest"] = true,
    ["minecraft:barrel"] = true,
    ["minecraft:hopper"] = true,
    ["minecraft:dispenser"] = true,
    ["minecraft:dropper"] = true,
    ["minecraft:furnace"] = true,
    ["minecraft:blast_furnace"] = true,
    ["minecraft:smoker"] = true,
    ["minecraft:shulker_box"] = true,
}

local function is_container(name)
    if type(name) ~= "string" then return false end
    if name == "inventory" then return true end
    if CONTAINERS[name] then return true end
    return name:find("shulker_box$") ~= nil
end

local function front_inventory()
    local kind = peripheral.getType and peripheral.getType("front")
    if kind ~= "inventory" then
        local has, data = turtle.inspect()
        if not (has and type(data) == "table" and is_container(data.name)) then
            return nil
        end
    end
    local ok, inv = pcall(peripheral.wrap, "front")
    if ok and type(inv) == "table" and inv.list then return inv end
    return nil
end

-- the fuel in the chest in front: total burn value, how many fuel items, and how
-- many stacks it holds. Returns nil (not 0) when there is no chest at all, so the
-- difference between "empty" and "no container here" is kept.
local function read_front()
    local inv = front_inventory()
    if not inv then return nil end
    local ok, list = pcall(inv.list)
    if not ok or type(list) ~= "table" then return nil end
    local fuel, items, stacks = 0, 0, 0
    for _, item in pairs(list) do
        if type(item) == "table" and item.name then
            local n = tonumber(item.count) or 0
            stacks = stacks + 1
            local value = fuel_value(item.name)
            if value > 0 then
                fuel = fuel + value * n
                items = items + n
            end
        end
    end
    return fuel, items, stacks
end

-- ---------------------------------------------------------------------------
-- Moving fuel: load at a source, restock a stop, keep the ferry itself moving
-- ---------------------------------------------------------------------------
-- suck() and drop() and refuel() all act on the SELECTED slot, so every one of
-- these selects the slot it means first. A slot left selected by someone else is
-- exactly how the farmer used to feed coal to the wrong place.

-- take fuel from the chest in front into the ferry, up to CFG.carry items (0 =
-- fill every free slot, 64 per slot). A stack that is not fuel is put straight
-- back and the load stops, so a mixed chest cannot fill the ferry with junk.
local function load()
    if not front_inventory() then return false, "no chest in front" end
    local want = CFG.carry > 0 and (CFG.carry - held_fuel()) or math.huge
    if want <= 0 then return false, "already carrying enough" end

    local loaded = 0
    for slot = 1, 16 do
        if held_fuel() >= want then break end
        if turtle.getItemCount(slot) == 0 then
            turtle.select(slot)
            local take = CFG.carry > 0 and math.min(64, want - held_fuel()) or 64
            if not turtle.suck(take) then break end
            local d = turtle.getItemDetail(slot)
            if d and fuel_value(d.name) > 0 then
                loaded = loaded + d.count
            else
                note("source holds " .. tostring(d and d.name) .. " (not fuel) - stopping the load")
                turtle.drop(d and d.count or nil)
                break
            end
        end
    end
    turtle.select(1)
    return true, loaded
end

-- restock: top the chest in front up to `target` fuel units, out of the ferry's
-- cargo. Returns the level it was left at, how many items went in and whether the
-- chest filled up before the target was reached.
local function restock(target)
    if not front_inventory() then return false, "no chest in front" end
    if (read_front() or 0) >= target then return true, read_front() or 0, 0 end

    local delivered, stuck = 0, false
    for slot = 1, 16 do
        local have = read_front() or 0
        if have >= target then break end
        local d = turtle.getItemDetail(slot)
        if d and fuel_value(d.name) > 0 then
            local per = fuel_value(d.name)
            local needed = math.ceil((target - have) / per)
            local n = math.min(needed, d.count)
            if n > 0 then
                turtle.select(slot)
                if turtle.drop(n) then
                    delivered = delivered + n
                else
                    stuck = true               -- the chest is full
                    break
                end
            end
        end
    end
    turtle.select(1)
    return true, read_front() or 0, delivered, stuck
end

-- burn the ferry's own cargo until its tank reaches `target` (capped at what the
-- tank holds). One item at a time, so the rest of the cargo stays cargo.
local function refuel_self(target)
    local t = math.min(target or CFG.fuel_target, fuel_limit())
    local before = fuel_level()
    if before >= t then return 0 end
    for slot = 1, 16 do
        if fuel_level() >= t then break end
        if turtle.getItemCount(slot) > 0 then
            turtle.select(slot)
            while fuel_level() < t and turtle.getItemCount(slot) > 0
                and turtle.refuel(1) do end
        end
    end
    turtle.select(1)
    return fuel_level() - before
end

-- ---------------------------------------------------------------------------
-- The levels we have recorded, so "last time" survives a restart
-- ---------------------------------------------------------------------------
local function save_levels()
    if not CFG.levels_file then return end
    local ok, body = pcall(textutils.serialiseJSON, levels)
    if not ok then return end
    pcall(function()
        local h = fs.open(CFG.levels_file, "w")
        if h then h.write(body); h.close() end
    end)
end

local function load_levels()
    if not (CFG.levels_file and fs.exists(CFG.levels_file)) then return end
    pcall(function()
        local h = fs.open(CFG.levels_file, "r")
        local body = h.readAll()
        h.close()
        local data = textutils.unserialiseJSON(body)
        if type(data) == "table" then levels = data end
    end)
end

local function fmt(v)
    if v == nil then return "?" end
    return tostring(v)
end

local function age_str(secs)
    if not secs then return "?" end
    if secs < 60 then return ("%ds"):format(math.floor(secs)) end
    if secs < 3600 then return ("%dm"):format(math.floor(secs / 60)) end
    return ("%dh"):format(math.floor(secs / 3600))
end

-- the recorded levels, newest reading of each stop, with how stale each is
local function print_levels()
    note("fuel levels:")
    for _, st in ipairs(STATIONS) do
        local l = levels[st.name]
        if l then
            note(("  %-12s %s fuel, %s items  (read %s ago)"):format(
                tostring(st.name), fmt(l.fuel), fmt(l.items),
                age_str(now() - (l.at or now()))))
        else
            note(("  %-12s not read yet"):format(tostring(st.name)))
        end
    end
end

-- ---------------------------------------------------------------------------
-- The stops, checked once at startup
-- ---------------------------------------------------------------------------
do
    local list = CFG.stations
    if type(list) ~= "table" or #list == 0 then
        fail("stations must be a list of { name = , x = , y = , z = } stops")
    end
    for i, st in ipairs(list) do
        if type(st) ~= "table" then
            fail(("station %d is not a table"):format(i))
        end
        local entry = {
            name   = tostring(st.name or ("stop " .. i)),
            facing = nav.normalize_dir(st.facing),
            source = st.source and true or false,
            target = tonumber(st.target),
        }
        if st.home then
            entry.home = true             -- the cell the turtle is parked on
        elseif st.dx ~= nil or st.dy ~= nil or st.dz ~= nil then
            -- relative to home. Immune to a constant GPS offset, because home and
            -- the stop are then measured in the same (shifted) frame, so the shift
            -- cancels in the difference.
            local dx, dy, dz = tonumber(st.dx), tonumber(st.dy), tonumber(st.dz)
            if not (dx and dy and dz) then
                fail(("station %d (%s) needs all of dx, dy and dz")
                    :format(i, tostring(st.name or "?")))
            end
            entry.dx, entry.dy, entry.dz = math.floor(dx), math.floor(dy), math.floor(dz)
        else
            local x, y, z = tonumber(st.x), tonumber(st.y), tonumber(st.z)
            if not (x and y and z) then
                fail(("station %d (%s) needs x,y,z, or dx,dy,dz, or home = true")
                    :format(i, tostring(st.name or "?")))
            end
            entry.x, entry.y, entry.z = math.floor(x), math.floor(y), math.floor(z)
        end
        if entry.source then SOURCES = SOURCES + 1 end
        if entry.target then TARGETS = TARGETS + 1 end
        STATIONS[#STATIONS + 1] = entry
    end
end

if tonumber(CFG.carry) == nil then
    fail("carry must be a number (0 = fill every free slot)")
end
if fuel_value(CFG.fuel_item) <= 0 then
    fail(("fuel_item %q has no fuel value - add it to CFG.fuel_values")
        :format(tostring(CFG.fuel_item)))
end
if TARGETS > 0 and SOURCES == 0 then
    print("fueler: no stop is marked source = true, so there is nowhere to load fuel")
    print("        from - restocking will have nothing to deliver")
end

-- ---- commands from the base -------------------------------------------------
-- status, stop, link, scan and waypoints are lib/link.lua's; it refuses anything
-- without a handler here, out loud.
local run_now = false
local go_home_now = false
local lap_no = 0

link.on("run", function()
    run_now = true                  -- cut the idle wait short and start a lap now
    link.event("run", "starting a lap now")
end)

-- `home` from the base: abandon whatever we are doing and head back to the base.
-- nav.stop() drops the route in progress; the main loop picks this up next and
-- walks home. (Without this the fueler just refused "home" out loud, while the
-- base still logged that it had sent it.)
link.on("home", function()
    go_home_now = true
    nav.stop()
    link.event("home", "heading home")
end)

link.on("levels", function()
    print_levels()
    link.report()                   -- the report carries the same levels to the base
end)

link.on("goto", function(args)
    local x, y, z = tonumber(args.x), tonumber(args.y), tonumber(args.z)
    if not (x and y and z) then
        link.event("error", "goto needs x, y and z")
        return
    end
    local ok, why = nav.go({ x = x, y = y, z = z }, { on_step = step_tick })
    link.report()
    if not ok then link.event("stuck", tostring(why)) end
end)

link.on("sethome", function()
    local p = nav.pos()
    nav.set_home{ x = p.x, y = p.y, z = p.z, facing = nav.facing() }
    link.report()
    link.event("home", "home set to " .. nav.pos_str(nav.home()))
end)

-- ---- one stop ---------------------------------------------------------------
-- the cell a stop is visited on: a fixed one, one offset from home, or home
-- itself (wherever the turtle is parked, which it took from GPS when it started)
local function station_cell(st)
    if st.home then return nav.home() end
    if st.dx then
        local h = nav.home()
        if not h then return nil end
        return { x = h.x + st.dx, y = h.y + st.dy, z = h.z + st.dz }
    end
    return { x = st.x, y = st.y, z = st.z }
end

-- walk to the stop and face its chest. Returns true, or false and why.
local function visit(st)
    local cell = station_cell(st)
    if not cell then return false, "no home position yet" end
    if not nav.at(cell) then
        local ok, why = nav.go({ x = cell.x, y = cell.y, z = cell.z }, { on_step = step_tick })
        if not ok then return false, why end
    end
    if st.facing then nav.face(st.facing) end
    return true
end

-- the ferry's own home stop: its base, with the source chest in front of it
local HOME_STOP
for _, st in ipairs(STATIONS) do
    if st.home then HOME_STOP = st; break end
end

-- what `home` does: go back to the base and face the source chest. Reports which
-- way it went, and where it ended up, so "headed home" is never just a claim.
local function go_home()
    if not HOME_STOP then
        link.event("error", "no home stop to go to")
        return
    end
    link.state("home")
    local ok, why = visit(HOME_STOP)
    link.report()
    if ok then
        link.event("home", ("at home %s facing %s")
            :format(nav.pos_str(nav.pos()), tostring(nav.facing())))
    else
        link.event("stuck", "home: " .. tostring(why))
    end
end

-- read a stop and act on it: a source is loaded and the ferry refuels itself, a
-- target is restocked toward its level, anything else is only read. The reading is
-- recorded either way, and the summary line is returned for the lap report.
local function do_stop(st)
    local had = read_front()

    -- keep the ferry itself moving before it gives any fuel away: burn cargo up
    -- to CFG.reserve first, so delivering fuel can never strand the ferry
    refuel_self(CFG.reserve)

    if st.source then
        local ok_load, loaded = load()
        if not ok_load then loaded = nil end
        local gained = refuel_self(CFG.fuel_target)
        local fuel, items = read_front()
        levels[st.name] = { fuel = fuel, items = items, at = now() }
        if had == nil then
            return ("%s (source): no chest in front"):format(st.name)
        end
        if fuel_level() <= 0 then
            link.event("error", "out of fuel - the source chest should be in front at home")
        end
        return ("%s (source): %s fuel, loaded %s, tank +%d")
            :format(st.name, fmt(fuel), tostring(loaded or 0), gained)
    end

    local delivered, filled
    if st.target then
        local ok, after, moved, full = restock(st.target)
        if not ok then
            levels[st.name] = { fuel = nil, items = nil, at = now() }
            return ("%s: no chest in front (target %d)"):format(st.name, st.target)
        end
        delivered, filled = moved, full
    end
    local fuel, items = read_front()
    levels[st.name] = { fuel = fuel, items = items, at = now() }

    if had == nil then
        return ("%s: no chest in front"):format(st.name)
    end
    local line = ("%s: %s -> %s fuel, %s items")
        :format(st.name, fmt(had), fmt(fuel), fmt(items))
    if st.target then
        line = line .. (" (target %d, +%d)"):format(st.target, delivered or 0)
        if filled then line = line .. " - chest full" end
    end
    return line
end

-- ---- one lap: every stop, in order ------------------------------------------
local function lap()
    lap_no = lap_no + 1
    local lines = {}

    for _, st in ipairs(STATIONS) do
        if link.stop_requested() then break end
        link.state("-> " .. st.name)

        local ok, why = visit(st)
        if not ok then
            if why == "stopped" then break end
            note(("lap %d: %s unreachable from %s: %s")
                :format(lap_no, st.name, nav.pos_str(nav.pos()), tostring(why)))
            link.event("stuck", ("%s unreachable: %s"):format(st.name, tostring(why)))
            lines[#lines + 1] = st.name .. " unreachable"
        else
            local line = do_stop(st)
            note(("lap %d: %s"):format(lap_no, line))
            link.event("fuel", line)          -- ping the base with this stop's level
            lines[#lines + 1] = line
        end
        save_levels()
    end

    -- one event a lap with every stop's resulting level, so the base log reads as a
    -- fuel report rather than a stream of one-liners
    local parts = {}
    for _, st in ipairs(STATIONS) do
        local l = levels[st.name]
        parts[#parts + 1] = ("%s %s"):format(st.name, l and fmt(l.fuel) or "?")
    end
    link.event("fuel", ("lap %d: %s"):format(lap_no, table.concat(parts, ", ")))

    return lines
end

-- ---- start ------------------------------------------------------------------
local function main()
    -- a ferry cannot work without knowing where it is, so no position is fatal
    local ok, why = nav.init{
        role = "fueler",
        facing = CFG.facing,
        climb = CFG.climb,             -- how high above/below home it may fly
        node_limit = CFG.node_limit,   -- give the planner room on a busy map
        -- The ferry's base is fixed, so keep the recorded home: with home_on_start
        -- (the default) a reboot mid-lap would take wherever it woke up as home, and
        -- every trip to "home" would then aim at the wrong cell.
        home_on_start = false,
        state_file = CFG.state_file,
        log_file = CFG.log_file,
        note = print,                  -- so the turtle's own screen shows what it is doing
    }
    if not ok then fail(why) end

    -- the stops are named waypoints too, so the base can `goto chest-a` and the map
    -- knows where they are
    local wp = {}
    for _, st in ipairs(STATIONS) do
        if not st.home then
            local cell = station_cell(st)
            if cell then wp[st.name] = { x = cell.x, y = cell.y, z = cell.z } end
        end
    end
    nav.set_waypoints(wp)

    if not link.start() then
        fail("no wireless modem - the base cannot reach this turtle")
    end
    load_levels()

    -- Where the ferry thinks it is, and every stop as it sees it. A stop the planner
    -- will not reach is named here, before the first lap, with the reason - instead
    -- of turning up as an unexplained "unreachable" in the middle of a trip.
    local here = nav.pos()
    note(("home %s facing %s, tank %s"):format(
        nav.pos_str(nav.home()), tostring(nav.facing()), tostring(nav.fuel())))
    for _, st in ipairs(STATIONS) do
        if not st.home then
            local cell = station_cell(st)
            local dx, dy, dz = cell.x - here.x, cell.y - here.y, cell.z - here.z
            local route = nav.plan_route(here, cell)
            if route then
                note(("  route to %s: stand %s facing %s (d %d,%d,%d) - %d moves")
                    :format(st.name, nav.pos_str(cell), tostring(st.facing), dx, dy, dz, #route))
            else
                local reason
                if math.abs(dy) > CFG.climb + 2 then
                    reason = ("%d from home in height, climb is %d"):format(dy, CFG.climb)
                else
                    reason = "the planner gave up (remembered blocks or its search cap)"
                end
                note(("  route to %s: stand %s facing %s (d %d,%d,%d) - NO PATH: %s")
                    :format(st.name, nav.pos_str(cell), tostring(st.facing), dx, dy, dz, reason))
                link.event("fuel", ("cannot plan a route to %s: %s"):format(st.name, reason))
            end
        end
    end

    note(("fueler ready: %d stops (%d source), carrying %s fuel, tank %s")
        :format(#STATIONS, SOURCES, tostring(held_fuel()), tostring(nav.fuel())))
    print_levels()

    while not link.stop_requested() do
        if go_home_now then
            go_home_now = false
            go_home()                   -- the base asked for `home`
        else
            lap()
        end

        -- idle between laps, but stay reachable; `run` and `home` cut the wait short
        local waited = 0
        while not run_now and not go_home_now and not link.stop_requested()
            and waited < CFG.lap_wait do
            link.tick()
            nav.tick()
            os.sleep(1)
            waited = waited + 1
        end
        run_now = false
    end

    print("stopped by the base")
    link.state("stopped")
    link.event("stop", ("stopped after %d lap(s)"):format(lap_no))
end

local ok, err = pcall(main)
if not ok then
    -- the screen always, the log as well when there is one: a failure before the
    -- log file is ready must still say what happened
    print("fueler stopped: " .. tostring(err))
    nav.note("stopped: " .. tostring(err))
    link.event("error", tostring(err))
end

