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
-- It links to a base station (controller.lua) and reports its state and fuel, so
-- the whole fleet shows on the base monitors. The base can also `stop` it, which
-- takes effect at the end of the pass it is on (so it walks itself home first).

local CFG = {
    columns       = 4,    -- field columns, farmed one after the other
    column_len    = 10,   -- cells per column, counting the one it starts on
    seed_slot     = 1,    -- seeds are left here after a dump
    seed_reserve  = nil,  -- seeds kept for the next pass; default one pass + 16
    fuel_target   = 1000, -- top the tank up to this at home
    max_wait      = 1800, -- longest wait for the start cell to ripen (wheat takes minutes)
    wait_for_ripe = true,
}

local SEED_RESERVE = CFG.seed_reserve or (CFG.columns * CFG.column_len + 16)

local link_error   -- forward declaration; the base link below fills it in
local function fail(msg)
    if link_error then pcall(link_error, msg) end   -- tell the base before we die
    error(msg, 0)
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
-- Base station link (controller.lua). This turtle speaks the same turtlenet
-- protocol as melee.lua: it opens every modem, answers a link request with a
-- hello, reports its state and fuel on a heartbeat, and accepts status and stop
-- commands. Every failure also goes to the base as an event, so controller.lua
-- shows the whole fleet. Set LINK.token to match controller.lua.
--
-- `stop` is graceful: the turtle finishes the pass it is on (so it walks itself
-- home) and then stops.
-- ---------------------------------------------------------------------------
local PROTOCOL = "turtlenet"
local VERSION = 1
local ID = os.getComputerID()

local LINK = {
    token       = "turtlenet",   -- must match controller.lua
    role        = "farmer",
    name        = "farmer",
    heartbeat   = 5,             -- seconds between status reports
    poll_every  = 1,             -- seconds between checks for a command
    gps         = true,          -- report a position when GPS is available
    gps_timeout = 1,
    base_id     = nil,
}

local link_base, link_state = LINK.base_id, "idle"
local link_last, link_polled = 0, 0
local link_pos, link_stopped = nil, false

local function link_now()
    if os.epoch then return os.epoch("utc") / 1000 end
    return os.clock()
end

local function link_gps()
    if not LINK.gps or not (gps and gps.locate) then return nil end
    local ok, x, y, z = pcall(gps.locate, LINK.gps_timeout)
    if ok and x then
        return { x = math.floor(x), y = math.floor(y), z = math.floor(z) }
    end
end

-- the turtle is home at the top of a cycle, which is a cheap moment for a fix
local function link_home_fix()
    link_pos = link_gps()
end

local function link_inventory()
    local n = 0
    for slot = 1, 16 do n = n + turtle.getItemCount(slot) end
    return n
end

local function link_fuel()
    local l = turtle.getFuelLevel()
    return type(l) == "number" and l or -1
end

local function link_open()
    local opened = 0
    for _, name in ipairs(peripheral.getNames()) do
        if peripheral.getType(name) == "modem" and pcall(rednet.open, name) then
            opened = opened + 1
        end
    end
    return opened
end

-- a turtle's nametag is its computer label; report that as its name
local function link_name()
    local ok, label = pcall(os.getComputerLabel)
    if ok and type(label) == "string" and label ~= "" then return label end
    return LINK.name
end

local function link_send(msg, force)
    msg.v = VERSION
    msg.token = LINK.token
    msg.id = ID
    msg.role = LINK.role
    msg.name = link_name()
    if link_base and not force then
        pcall(rednet.send, link_base, msg, PROTOCOL)
    else
        pcall(rednet.broadcast, msg, PROTOCOL)
    end
end

local function link_message(kind)
    local msg = {
        type = kind, state = link_state, fuel = link_fuel(),
        hits = 0, inv = link_inventory(), blocked = 0, gps = link_pos ~= nil,
    }
    if link_pos then
        -- separate tables for pos and home: a shared reference would be a
        -- "repeated entry" the base cannot write to controller-data.json
        msg.pos = { x = link_pos.x, y = link_pos.y, z = link_pos.z }
        msg.home = { x = link_pos.x, y = link_pos.y, z = link_pos.z }
    end
    return msg
end

local function link_report()
    link_send(link_message("status"))
    link_last = link_now()
end

local function link_hello()
    link_send(link_message("hello"), true)
end

local function link_event(kind, text)
    local msg = link_message("event")
    msg.kind = kind
    msg.text = tostring(text)
    link_send(msg, kind == "error")
end
link_error = function(text) link_event(link_stopped and "stop" or "error", text) end

local function link_set_state(s)
    if link_state ~= s then
        link_state = s
        link_report()
    end
end

local function link_command(msg)
    local action = tostring(msg.action or "")
    if action == "status" then
        link_report()
    elseif action == "stop" then
        if not link_stopped then
            link_stopped = true
            link_set_state("stopping")
            link_event("stop", "finishing this pass, then stopping")
        end
    elseif action == "link" or action == "scan" then
        if msg.base then link_base = tonumber(msg.base) end
        link_hello()
    else
        link_event("error", LINK.role .. " cannot " .. action)
    end
end

-- take any waiting command without blocking for more than a moment
local function link_poll()
    for _ = 1, 8 do
        local ok, sender, msg, proto = pcall(rednet.receive, PROTOCOL, 0)
        if not ok or not msg then return end
        if proto == PROTOCOL and type(msg) == "table" and msg.token == LINK.token then
            if msg.type == "link" then
                local new_base = tonumber(msg.base) or sender
                if new_base then
                    if link_base ~= new_base then
                        link_base = new_base
                        print(("linked to base #%d"):format(new_base))
                    end
                    link_hello()
                end
            elseif msg.type == "cmd" then
                if not link_base then link_base = sender end
                if sender == link_base then link_command(msg) end
            end
        end
    end
end

-- called on every move: check for a command now and then, report on the heartbeat
local function link_tick()
    local t = link_now()
    if t - link_polled >= LINK.poll_every then
        link_polled = t
        link_poll()
    end
    if t - link_last >= LINK.heartbeat then
        link_report()
    end
end

local function link_start()
    local opened = link_open()
    link_pos = link_gps()
    if opened > 0 then
        print(("base link: %d modem(s), %s"):format(opened,
            link_pos and ("at " .. link_pos.x .. "," .. link_pos.y .. "," .. link_pos.z)
                or "no GPS fix"))
    else
        print("base link: no modem - controller.lua will not see this turtle")
    end
    link_last = link_now()
    link_hello()
    return opened > 0
end

-- movement that stops the program instead of silently desyncing the path
local function step(n, dir)
    for i = 1, n or 1 do
        link_tick()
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
        link_tick()
        if link_stopped then return end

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

link_start()

while not link_stopped do
    link_home_fix()       -- home again, so a fresh GPS fix is cheap
    link_set_state("dumping")
    unload_and_refuel()   -- fuel, then dump, then face the first column

    pass = pass + 1
    stats.cut, stats.plant, stats.growing = 0, 0, 0
    stats.floor, stats.mopped, stats.dumped = 0, 0, 0

    link_set_state("farming")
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

    link_set_state("waiting")
    wait_for_ripe(CFG.max_wait)
end

print("stopped by the base")
link_set_state("stopped")
link_event("stop", ("stopped at home after %d pass(es)"):format(pass))

