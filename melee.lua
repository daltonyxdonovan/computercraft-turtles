-- melee.lua: advanced wireless melee turtle for the turtle fleet.
--
-- Requirements: a sword upgrade, a wireless modem (rednet + GPS) and a GPS tower
-- in range. Park the turtle at the spot that should become home, facing the chest
-- you want drop/refuel to use, then:
--
--   sync lib
--   sync melee
--   melee
--
-- The navigation is lib/nav.lua's, shared with the farmer and the miner: it owns
-- the position (counting every move, and only taking a GPS fix that agrees with
-- that count), the facing, the obstacle map and the A*. What is left here is what
-- makes it a hunter: the hunt loop, the attack scan, drop and refuel, and the
-- commands.
--
-- The position it starts on is taken as home, along with the facing it starts on.
-- A controller (controller.lua) links automatically and can send hunt/home/stop/
-- status/goto/sethome/drop/refuel/clearmap commands. Commands and modes are logged
-- to melee.log.

local CFG = {
    token        = "turtlenet",     -- must match controller.lua
    state_file   = "melee-state.json",
    log_file     = "melee.log",
    heartbeat    = 5,               -- seconds between status reports
    radius       = 16,              -- hunt waypoints stay this close to home
    plan_step    = 10,              -- longest leg of a long goto
    plan_margin  = 8,               -- cells A* may explore around a leg
    climb        = 6,               -- highest above home it will fly
    node_limit   = 3000,            -- A* safety cap
    gps_every    = 8,               -- moves between GPS checks
    gps_max_jump = 2,               -- a fix further than this from the tracked cell
    max_blocked  = 512,             -- blocked cells remembered
    scan_every   = 3,               -- moves between attack scans
    fuel_reserve = 80,              -- return home below this
    slot_margin  = 2,               -- return home when fewer free slots
    auto_hunt    = false,           -- start hunting on boot
    home_on_start = true,           -- the turtle is parked at home; take that as home
    facing       = "west",          -- forces west; change to north/south/east if needed
}

-- The shared library. require() is what a program the shell runs uses; the dofile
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

link.init{
    role = "melee",
    token = CFG.token,
    heartbeat = CFG.heartbeat,
    state = nav,
    on_log = print,
}

local note = nav.note                  -- prints, and appends to CFG.log_file
local function fail(msg) link.fatal(msg) end

local mode, target, after = "idle", nil, nil
local hunt_moves = 0
local idle_steps = 0                  -- hunt steps that arrived without moving

local set_mode                        -- forward: defined with the mode code below

-- ---- commands from the base -------------------------------------------------
-- status, stop, link, scan and waypoints are lib/link.lua's; it also refuses
-- anything without a handler here, out loud.
link.on("hunt", function()
    if nav.fuel() < CFG.fuel_reserve then
        link.event("low fuel", ("fuel %s below reserve %d")
            :format(tostring(nav.fuel()), CFG.fuel_reserve))
        set_mode("idle")
    else
        set_mode("hunt")
    end
end)

link.on("home", function() set_mode("returning", nav.home(), "idle") end)

link.on("goto", function(args)
    local x, y, z = tonumber(args.x), tonumber(args.y), tonumber(args.z)
    if not (x and y and z) then
        link.event("error", "goto needs x, y and z")
    else
        set_mode("goto", { x = x, y = y, z = z }, "idle")
    end
end)

link.on("sethome", function()
    local p = nav.pos()
    nav.set_home{ x = p.x, y = p.y, z = p.z, facing = nav.facing() }
    link.report()
    link.event("home", "home set to " .. nav.pos_str(nav.home()))
end)

link.on("drop", function() set_mode("returning", nav.home(), "drop") end)
link.on("refuel", function() set_mode("returning", nav.home(), "refuel") end)

link.on("clearmap", function()
    nav.clear_blocked()
    nav.save_state(true)
    note("obstacle map cleared")
    link.event("clearmap", "forgot the remembered obstacles")
    link.report()
end)
-- ---- at home: face the chest, drop, refuel -----------------------------------
local function home_face()
    local h = nav.home()
    if h and h.facing then nav.face(h.facing) end
end

-- swing at everything around: four sides, then up and down
local function scan_around()
    local n = 0
    for _ = 1, 4 do
        if turtle.attack() then n = n + 1 end
        nav.turn("right")
    end
    if turtle.attackUp() then n = n + 1 end
    if turtle.attackDown() then n = n + 1 end
    if n > 0 then
        nav.add_hits(n)
        note(("scan: %d hit(s)"):format(n))
    end
    return n
end

local function do_drop()
    home_face()
    if peripheral.getType("front") ~= "inventory" then
        note("drop: no chest in front")
        link.event("error", "drop: no chest in front")
        return
    end
    local dropped = 0
    for slot = 1, 16 do
        local d = turtle.getItemDetail(slot)
        if d and d.name ~= "minecraft:coal" and d.name ~= "minecraft:charcoal" then
            turtle.select(slot)
            if turtle.drop(d.count) then dropped = dropped + d.count end
        end
    end
    turtle.select(1)
    local text = ("dropped %d items"):format(dropped)
    note(text)
    link.event("drop", text)
end

local function do_refuel()
    home_face()
    local before = nav.fuel()
    for slot = 1, 16 do
        if turtle.getItemCount(slot) > 0 then
            turtle.select(slot)
            turtle.refuel()
        end
    end
    if peripheral.getType("front") == "inventory" then
        for slot = 1, 16 do
            if turtle.getItemCount(slot) == 0 then
                turtle.select(slot)
                if not turtle.suck(64) then break end
                turtle.refuel()
            end
        end
    end
    turtle.select(1)
    local text = ("fuel %s -> %s"):format(tostring(before), tostring(nav.fuel()))
    note(text)
    link.event("refuel", text)
end

-- ---- modes -------------------------------------------------------------------
set_mode = function(m, tgt, aft)
    mode, target, after = m, tgt, aft
    nav.abort_route()
    if m == "hunt" then
        hunt_moves = 0
        idle_steps = 0
    end
    note("mode: " .. m .. (tgt and (" -> " .. nav.pos_str(tgt)) or ""))
    link.state(m)
end

local function finish_action()
    local a = after
    after, target = nil, nil
    if a == "drop" then do_drop()
    elseif a == "refuel" then do_refuel() end
    mode = "idle"
    link.state("idle")
end

-- ---- hunting -----------------------------------------------------------------
local function pick_waypoint()
    local h = nav.home()
    if not h then return nil end
    for _ = 1, 8 do
        local x = h.x + math.random(-CFG.radius, CFG.radius)
        local z = h.z + math.random(-CFG.radius, CFG.radius)
        -- not the cell we are standing on: a route to where we already are is
        -- empty, which arrives instantly, and arriving instantly for ever is a
        -- turtle that stands still and swings at the air
        if not nav.is_blocked(x, h.y, z) and not nav.at({ x = x, y = h.y, z = z }) then
            if nav.plan_route(nav.pos(), { x = x, y = h.y, z = z }) then
                return { x = x, y = h.y, z = z }
            end
        end
    end
end

local function hunt_step()
    if nav.fuel() < CFG.fuel_reserve then
        link.event("low fuel", "fuel " .. tostring(nav.fuel()))
        set_mode("returning", nav.home(), "idle")
        return
    end
    if nav.free_slots() <= CFG.slot_margin then
        link.event("inventory full", "free slots " .. tostring(nav.free_slots()))
        set_mode("returning", nav.home(), "idle")
        return
    end
    if not nav.has_route() then
        local cell = pick_waypoint()
        if not cell then
            link.event("stuck", "no waypoint found")
            set_mode("idle")
            return
        end
        local ok, why = nav.begin_route(cell)
        if not ok then
            link.event("stuck", tostring(why))
            set_mode("idle")
            return
        end
    end

    local res, why = nav.route_step()
    if res == "moving" then
        hunt_moves = hunt_moves + 1
        idle_steps = 0
        if hunt_moves % CFG.scan_every == 0 then scan_around() end
    elseif res == "arrived" then
        scan_around()
        -- arriving without having moved anywhere means the waypoint was no good:
        -- count it, so a hunt that is going round in circles says so instead of
        -- swinging at the air for ever
        idle_steps = idle_steps + 1
        if idle_steps > 8 then
            link.event("stuck", "not getting anywhere - giving up on hunting")
            set_mode("idle")
        end
    elseif res == false then
        link.event("stuck", tostring(why))
        if why == "no fuel" then
            link.event("low fuel", "out of fuel mid-path")
            set_mode("returning", nav.home(), "idle")
        else
            set_mode("idle")
        end
    end
end

-- ---- going somewhere ---------------------------------------------------------
local function goto_step()
    if not target then
        set_mode("idle")
        return
    end
    if nav.at(target) then
        finish_action()
        return
    end
    if not nav.has_route() then
        local ok, why = nav.begin_route(target)
        if not ok then
            link.event("stuck", tostring(why))
            set_mode("idle")
            return
        end
    end
    local res, why = nav.route_step()
    if res == "arrived" then
        finish_action()
    elseif res == false then
        link.event("stuck", tostring(why))
        if why == "no fuel" then link.event("low fuel", "out of fuel mid-path") end
        set_mode("idle")
    end
end
-- ---- start -------------------------------------------------------------------
local function main()
    math.randomseed(((os.epoch and os.epoch("utc")) or math.floor(os.clock() * 1000))
        + os.getComputerID())

    -- a hunter cannot work without knowing where it is, so no position is fatal
    local ok, why = nav.init{
        role = "melee",
        facing = CFG.facing,
        state_file = CFG.state_file,
        log_file = CFG.log_file,
        climb = CFG.climb,
        plan_step = CFG.plan_step,
        plan_margin = CFG.plan_margin,
        node_limit = CFG.node_limit,
        gps_every = CFG.gps_every,
        gps_max_jump = CFG.gps_max_jump,
        max_blocked = CFG.max_blocked,
        home_on_start = CFG.home_on_start,
        note = print,                  -- so the turtle's own screen shows what it is doing
    }
    if not ok then fail(why) end
    if not link.start() then
        fail("no wireless modem - the base cannot reach this turtle")
    end

    note(("home %s facing %s, fuel %s"):format(nav.pos_str(nav.home()),
        tostring(nav.facing()), tostring(nav.fuel())))
    link.report()

    mode = "idle"
    if CFG.auto_hunt then set_mode("hunt") end

    while true do
        link.tick()                     -- commands in, status out on the heartbeat
        nav.tick()                      -- saves the obstacle map when it changed
        if link.stop_requested() and mode ~= "idle" then
            set_mode("idle")            -- "stop where you are"
        end
        if mode == "hunt" then
            hunt_step()
        elseif mode == "goto" or mode == "returning" then
            goto_step()
        end
    end
end

local ok, err = pcall(main)
nav.save_state(true)
if not ok then
    note("stopped: " .. tostring(err))
    link.event("error", tostring(err))
end


