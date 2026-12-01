-- wheat farm turtle: 4 columns x 10 cells, 40 crops
--
-- Park the turtle on the field's own starting cell - the bottom left corner,
-- which is also where the chests are - facing along that first column, with:
--   * a tool equipped (hoe or pickaxe), or digDown() fails with "No tool to dig with"
--   * seeds somewhere in its inventory
--   * the fuel (coal) chest one block to its LEFT
--   * the dump chest one block BEHIND it
--
-- No compass direction is assumed: the field runs away from the turtle and the
-- other three columns are to its right.
--
-- A cycle is: turn left to the fuel chest and refuel, turn left again to the
-- dump chest and empty out, turn back to face the first column, then farm all
-- four columns in a serpentine and drive home. Emptying before the pass means a
-- full turtle drains itself instead of spilling its harvest - CC:Tweaked throws
-- the drops of a dug block behind the turtle when they do not fit.
--
-- Cost: 42 moves per pass, so ~42 fuel. Digging and placing are free.
--
-- It links to a base station (controller.lua) through lib/link.lua and reports its
-- state, position and fuel, so the whole fleet shows on the base monitors. The base
-- can also `stop` it, which takes effect at the end of the pass it is on (so it
-- walks itself home first). Run `sync lib` on the turtle once: lib/nav.lua and
-- lib/link.lua are shared with the other programs.

local CFG = {
    columns       = 4,    -- field columns, farmed one after the other
    column_len    = 10,   -- cells per column, counting the one it starts on
    seed_slot     = 1,    -- seeds are left here after a dump
    seed_reserve  = nil,  -- seeds kept for the next pass; default one pass + 16
    fuel_target   = 1000, -- top the tank up to this at home
    max_wait      = 1800, -- longest wait for the start cell to ripen (wheat takes minutes)
    wait_for_ripe = true,

    -- the base link (lib/link.lua) and the position it reports (lib/nav.lua)
    token         = "turtlenet",        -- must match controller.lua
    heartbeat     = 5,                  -- seconds between status reports
    facing        = "north",            -- the field runs north from its first cell; set it, so
                                        -- a restart does not move the turtle to work it out
    state_file    = "farmer-state.json",
    log_file      = "farmer.log",
}

local SEED_RESERVE = CFG.seed_reserve or (CFG.columns * CFG.column_len + 16)

-- The shared library. A program the shell runs has require(); the dofile fallback
-- keeps this working if the file is loaded some other way. Both modules are
-- idempotent, so loading them twice cannot produce two copies of anything.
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

-- Our identity first, so a mistake in the config below reaches the base with the
-- right role instead of as an anonymous turtle that only ever errors.
link.init{
    role = "farmer",
    token = CFG.token,
    heartbeat = CFG.heartbeat,
    state = nav,
    on_log = print,
}

-- clearmap forgets the cells we remember as blocked. A wrong memory costs a detour
-- now rather than a dead end, but forgetting it is how a world that has been fixed
-- gets noticed.
link.on("clearmap", function()
    nav.clear_blocked()
    nav.save_state(true)
    nav.note("obstacle map cleared")
    link.event("clearmap", "forgot the remembered obstacles")
    link.report()
end)

-- sethome records where the farmer is parked (and facing) as home, so a field it
-- has been moved onto can be re-pinned, and startup knows where to put it back.
link.on("sethome", function()
    local p = nav.pos()
    if not p then
        link.event("error", "no position to set home from")
        return
    end
    nav.set_home{ x = p.x, y = p.y, z = p.z, facing = nav.facing() }
    nav.save_state(true)
    link.report()
    link.event("home", "home set to " .. nav.pos_str(nav.home()))
end)

local function fail(msg)
    link.fatal(msg)                  -- tell the base why, then stop like error(msg, 0)
end

-- the walk home runs back along the near edge, which only lands on the first
-- column when there is an even number of them
if CFG.columns % 2 ~= 0 then
    fail("columns must be an even number: an odd field finishes at the far edge")
end

local function fuel_level()
    local l = turtle.getFuelLevel()
    return type(l) == "number" and l or math.huge   -- "unlimited" on some servers
end

local function fuel_limit()
    local l = turtle.getFuelLimit()
    return type(l) == "number" and l or math.huge
end

-- ---------------------------------------------------------------------------
-- Base station link (controller.lua). The protocol itself lives in lib/link.lua;
-- what is left here is who we are and what "stop" means for a farmer. A farmer
-- never leaves its field, so the position the base shows is the field's own cell.
-- ---------------------------------------------------------------------------
local function link_up()
    local ok, why = nav.init{
        role = "farmer",
        facing = CFG.facing,
        state_file = CFG.state_file,
        log_file = CFG.log_file,
        -- keep the recorded home: the farmer is only correct on its field's first
        -- cell, so the home must not be re-taken from wherever it woke up. startup
        -- puts it back here before it farms; sethome records a new one.
        home_on_start = false,
        note = print,                  -- so the turtle's own screen shows what it is doing
    }
    if not ok then
        -- a farmer does not need to navigate, so no position is a warning rather
        -- than a reason to refuse to work
        print("nav: " .. tostring(why))
        print("nav: carrying on without a position - the base will show '?'")
    end
    link.start()
end


-- movement that stops the program instead of silently desyncing the path
local function step(n, dir)
    for i = 1, n or 1 do
        link.tick()
        local ok, err = turtle[dir]()
        if not ok then
            fail(("%s %d of %d failed: %s"):format(dir, i, n or 1, tostring(err)))
        end
    end
end
local function fwd(n) step(n, "forward") end

-- crops this script understands, and the age at which they are ripe.
-- age == 7 is wrong for beetroot (3) and nether wart (3).
local MAX_AGE = {
    ["minecraft:wheat"] = 7,
    ["minecraft:carrots"] = 7,
    ["minecraft:potatoes"] = 7,
    ["minecraft:beetroots"] = 3,
    ["minecraft:nether_wart"] = 3,
}

local function crop_max_age(data)
    return data and data.name and MAX_AGE[data.name]
end

local function is_ripe(data)
    local max = crop_max_age(data)
    if not max then return false end
    local age = data.state and tonumber(data.state.age)   -- some versions hand back a string
    return age ~= nil and age >= max
end

local function select_seeds()
    for slot = 1, 16 do
        local d = turtle.getItemDetail(slot)
        if d and d.name == "minecraft:wheat_seeds" then
            turtle.select(slot)
            return true
        end
    end
    return false
end

local stats = { cut = 0, plant = 0, growing = 0, floor = 0, mopped = 0, dumped = 0 }

-- CC:Tweaked hands a dug block's drops straight to the turtle, so this normally
-- finds nothing - and costs no fuel, since it is one call and no movement. When
-- it does find something (a tool being used on the crop, or a harvest mod
-- answering the interaction, both leave the drops on the floor) that cell's
-- harvest is on the ground, and the stray ones are worth a second walk.
local function collect_here()
    local got = false
    while turtle.suckDown() do got = true end
    if got then stats.floor = stats.floor + 1 end
    return got
end

-- one field cell: harvest if ripe, then replant if the cell is empty
local function tend()
    local has, data = turtle.inspectDown()
    if has and is_ripe(data) then
        if not turtle.digDown() then fail("digDown failed") end
        stats.cut = stats.cut + 1
        collect_here()
        has = false
    elseif has then
        stats.growing = stats.growing + 1
    end
    if not has then
        if not select_seeds() then fail("out of seeds") end
        if turtle.placeDown() then stats.plant = stats.plant + 1 end
    end
end

-- blocks a turtle can drop into. In game a chest reports the generic
-- "inventory" peripheral type, but some emulators report the block name, so
-- accept either and look at the block as a last resort.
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
    ["minecraft:brewing_stand"] = true,
    ["minecraft:shulker_box"] = true,
}

local function is_container(name)
    if type(name) ~= "string" then return false end
    if name == "inventory" then return true end
    if CONTAINERS[name] then return true end
    return name:find("shulker_box$") ~= nil
end

-- what the turtle is facing, as either a peripheral type or a block name
local function front_block()
    local kind = peripheral.getType("front")
    if kind == "inventory" then return "inventory" end
    local has, data = turtle.inspect()
    if has and type(data) == "table" then return data.name end
    return kind
end

-- drop() with no container in front throws the items into the world instead of
-- failing, so check what is in front before emptying anything into it
local function need_container(what)
    local seen = front_block()
    if is_container(seen) then return end
    fail("no " .. what .. " chest in front (found " .. tostring(seen) ..
        ") - is the turtle on its home spot?")
end

-- say this once per deposit, not every five seconds
local warned_dump_full = false

local function drop_stack(count)
    local tries = 0
    while not turtle.drop(count) do
        tries = tries + 1
        if tries > 24 then fail("dump chest is full") end
        if not warned_dump_full then
            print("dump chest is full - waiting for room")
            warned_dump_full = true
        end
        os.sleep(5)
    end
    stats.dumped = (stats.dumped or 0) + count
end

-- empties the harvest into the chest in front, keeping enough seeds for a pass
local function deposit()
    need_container("dump")

    -- everything that is not a seed goes in the chest
    for slot = 1, 16 do
        local d = turtle.getItemDetail(slot)
        if d and d.name ~= "minecraft:wheat_seeds" then
            turtle.select(slot)
            drop_stack(d.count)
        end
    end

    -- then the seeds beyond what the next pass will plant. Without this the
    -- seeds a farm keeps making fill every slot, and the harvest has nowhere to
    -- go: CC:Tweaked then drops it on the ground behind the turtle.
    local seeds = 0
    for slot = 1, 16 do
        local d = turtle.getItemDetail(slot)
        if d and d.name == "minecraft:wheat_seeds" then seeds = seeds + d.count end
    end
    local surplus = seeds - SEED_RESERVE
    for slot = 16, 1, -1 do
        if surplus <= 0 then break end
        local d = turtle.getItemDetail(slot)
        if d and d.name == "minecraft:wheat_seeds" then
            local n = math.min(surplus, d.count)
            turtle.select(slot)
            drop_stack(n)
            surplus = surplus - n
        end
    end

    warned_dump_full = false
    turtle.select(CFG.seed_slot)
end


-- burns coal from the chest in front up to CFG.fuel_target
local function refuel()
    local target = math.min(CFG.fuel_target, fuel_limit())
    if fuel_level() >= target then return end
    need_container("fuel")            -- suck() would come back empty at best

    -- refuel() and suck() both act on the SELECTED slot: pick an empty one and
    -- select it before sucking, or the coal lands elsewhere and refuel() reads
    -- the seeds instead.
    local slot
    for s = 16, 1, -1 do
        if turtle.getItemCount(s) == 0 then
            slot = s
            break
        end
    end
    if not slot then fail("no empty slot to hold fuel") end

    while fuel_level() < target do
        turtle.select(slot)
        if turtle.getItemCount(slot) == 0 then
            if not turtle.suck(64) then fail("no fuel in the fuel chest") end
        end
        local before = fuel_level()
        if not turtle.refuel(1) or fuel_level() == before then
            turtle.drop()                     -- not fuel: give it back
            turtle.select(CFG.seed_slot)
            fail("the chest on the left does not hold fuel")
        end
    end
    turtle.select(slot)
    if turtle.getItemCount(slot) > 0 then turtle.drop() end   -- leftovers back
    turtle.select(CFG.seed_slot)
end

-- home, facing along the first column: fuel is to the left, the dump chest
-- behind. Leaves facing along that column again.
local function unload_and_refuel()
    turtle.turnLeft()                     -- the fuel chest
    refuel()
    turtle.turnLeft()                     -- the dump chest
    deposit()
    turtle.turnLeft()
    turtle.turnLeft()                     -- back along the first column
end

-- walk every cell of the field, serpentine: away from home up the first
-- column, back down the next, and so on, calling `visit` on each cell. Enters on
-- the field's first cell facing along it, leaves at the far end of the last
-- column, so both passes start and finish in the same place.
local function walk_field(visit)
    for column = 1, CFG.columns do
        for cell = 1, CFG.column_len do
            visit()
            if cell < CFG.column_len then fwd(1) end
        end
        if column < CFG.columns then
            -- step sideways into the next column and turn to face back along it
            if column % 2 == 1 then
                turtle.turnRight(); fwd(1); turtle.turnRight()
            else
                turtle.turnLeft(); fwd(1); turtle.turnLeft()
            end
        end
    end
end

-- harvest and replant everything
local function farm_pass()
    walk_field(tend)
end

-- a second walk with no digging, picking up whatever a harvest left scattered
-- around. Only runs when the first pass found drops on the floor, so a pack that
-- hands them to the turtle pays nothing for it.
--
-- It walks the field backwards - it starts at the far end of the last column,
-- where the first pass finished - and so it ends up at home rather than needing
-- the walk back. 39 moves, against the 42 of the pass itself.
local function collect_pass()
    turtle.turnLeft()
    turtle.turnLeft()     -- the pass before finished facing away from the field
    for column = 1, CFG.columns do
        for cell = 1, CFG.column_len do
            local got = false
            while turtle.suckDown() do got = true end
            if got then stats.mopped = stats.mopped + 1 end
            if cell < CFG.column_len then fwd(1) end
        end
        if column < CFG.columns then
            if column % 2 == 1 then
                turtle.turnLeft(); fwd(1); turtle.turnLeft()
            else
                turtle.turnRight(); fwd(1); turtle.turnRight()
            end
        end
    end
    turtle.turnLeft()
    turtle.turnLeft()     -- home again, facing along the first column
end

-- from the far end of the last column, back along the near edge to home, facing
-- along the first column again
local function to_home()
    turtle.turnRight()
    fwd(CFG.columns - 1)
    turtle.turnRight()
end

-- the crops are planted in order, so the cell it starts on ripens first. A pass
-- over a field that is still growing cuts nothing, so wait for it instead. One
-- line when the wait starts and a progress line every five minutes, not every
-- thirty seconds.
local function wait_for_ripe(max_secs)
    if not CFG.wait_for_ripe then return end

    local has, data = turtle.inspectDown()
    if not has or is_ripe(data) then return end     -- empty: plant it this pass

    print(("waiting for the first cell to ripen (up to %d min)"):format(
        math.max(1, math.floor(max_secs / 60))))

    local waited, next_note = 0, 300
    while waited < max_secs do
        os.sleep(5)
        waited = waited + 5
        link.tick()
        if link.stop_requested() then return end

        has, data = turtle.inspectDown()
        if not has or is_ripe(data) then return end
        if waited >= next_note then
            print(("still waiting: %d min, age %s of %s"):format(
                math.floor(waited / 60),
                tostring(data.state and data.state.age),
                tostring(crop_max_age(data))))
            next_note = next_note + 300
        end
    end

    print(("still not ripe after %d min - farming anyway"):format(
        math.max(1, math.floor(max_secs / 60))))
end

local warned_floor = false
local pass = 0

link_up()

while not link.stop_requested() do
    nav.refresh()         -- parked at home again, so a fresh fix is fair here
    link.state("dumping")
    unload_and_refuel()   -- fuel, then dump, then face the first column

    pass = pass + 1
    stats.cut, stats.plant, stats.growing = 0, 0, 0
    stats.floor, stats.mopped, stats.dumped = 0, 0, 0

    link.state(("farming %d"):format(pass))
    farm_pass()
    if stats.floor > 0 then
        collect_pass()    -- backwards walk, mops up what the harvest scattered,
    else                  -- and it finishes at home by itself
        to_home()
    end

    local issues = {}
    if stats.plant < stats.cut then
        issues[#issues + 1] = ("%d not replanted"):format(stats.cut - stats.plant)
    end
    if stats.floor > 0 then
        issues[#issues + 1] = ("%d on the floor"):format(stats.floor)
    end
    if stats.cut == 0 and stats.growing > 0 then
        issues[#issues + 1] = ("%d still growing"):format(stats.growing)
    end

    print(("pass %d: fuel %s | %d cut, %d planted%s"):format(
        pass, tostring(turtle.getFuelLevel()), stats.cut, stats.plant,
        #issues > 0 and (" | " .. table.concat(issues, ", ")) or ""))

    if stats.floor > 0 and not warned_floor then
        print("note: harvest on the floor - a pickaxe avoids the second walk")
        warned_floor = true
    end

    link.state("waiting")
    wait_for_ripe(CFG.max_wait)
end

print("stopped by the base")
link.state("stopped")
link.event("stop", ("stopped at home after %d pass(es)"):format(pass))

