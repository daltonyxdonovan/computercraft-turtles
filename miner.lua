-- quarry miner turtle: 4 columns x 10 cells x 4 layers, 160 blocks
--
-- Park the turtle on the grid's own starting cell - the bottom left corner of
-- the x/z footprint, on top of the block it is about to mine - facing along
-- that first column, with:
--   * a pickaxe equipped (a mining turtle digs nothing without a tool)
--   * the fuel (coal) chest one block to its LEFT
--   * the dump chest one block BEHIND it
--   * a stack of cobblestone (CFG.seal_item) for sealing fluids
--
-- No compass direction is assumed: the grid runs away from the turtle, the
-- other three columns are to its right and the layers are below it.
--
-- A cycle is one layer: dig down the shaft at home to the layer, mine the
-- layer in a serpentine, drive home along the near edge and climb back up to
-- the chests, then turn twice to the dump chest behind it and empty out, turn
-- right to the fuel chest on its left and top the tank up, and turn back to
-- face the first column. The chests stay on the surface, so every layer comes
-- back for fuel and to empty its inventory.
--
-- Resuming a stopped quarry: set CFG.already_done to the number of complete
-- layers at the top. The turtle still walks down the old shaft through them,
-- but starts the serpentine at layer already_done + 1, so the dead area is not
-- walked again. If the last layer was only partly mined, leave it out of the
-- count so it is finished.
--
-- Hazards:
--   * water and lava are inspected before anything is done to them. A fluid
--     SOURCE in the way is replaced with a seal block, the plug is dug and the
--     turtle steps through, which consumes the source. A FLOWING fluid has its
--     source elsewhere, so plugging it would only waste blocks: the turtle
--     swims through. CC:Tweaked lets a turtle move into any liquid, and there
--     is no lava damage path, so swimming is safe even in lava - it is only
--     wet. Every fluid crossed is counted, so a wet layer is visible.
--   * falling blocks: after every dig the turtle waits for block updates and
--     looks again, digging whatever sand or gravel dropped into the way. The
--     same re-check happens while it retreats.
--   * bedrock, a protected block, a missing pickaxe or a full dump chest stop
--     the job. The turtle then walks back out along the journal it kept before
--     it reports, instead of stranding itself.
--   * a nearly full inventory is emptied mid-layer: the turtle retreats along
--     the journal, dumps and refuels, then replays the journal back to the
--     same cell and carries on. Nothing is spilled into the world.
--
-- Cost: 42 moves a layer, plus 2 moves for every block of depth (down and back
-- up). Digging, placing and sealing are free, and a seal is recovered when its
-- plug is dug. A 4 x 10 x 4 quarry is 188 moves, plus any rescue runs.
--
-- It links to a base station (controller.lua) and reports its state and fuel, so
-- the whole fleet shows on the base monitors. The base can also `stop` it, which
-- retreats along the journal the way a hazard stop does, then stops.

local CFG = {
    columns      = 4,    -- grid columns, mined one after the other
    column_len   = 10,   -- cells per column, counting the one it starts on
    layers       = 4,    -- block layers below the turtle; layer 1 is under it
    already_done = 0,    -- whole layers already quarried above a restart
    fuel_target  = 1000, -- top the tank up to this at the surface
    seal_item    = "minecraft:cobblestone", -- block used to plug fluid sources
    seal_reserve = 64,   -- blocks of seal_item kept through a dump
    seal_tries   = 3,    -- seals spent on one cell before swimming instead
    step_tries   = 32,   -- clear attempts per step (falls can need several)
    settle       = 0.15, -- seconds to let falls/liquids move after a dig
    slot_margin  = 3,    -- empty slots that trigger a mid-layer dump
    break_containers = false, -- dig chests/barrels too, risking their contents
    extra_fluids = {},   -- ["modid:block"] = "water"/"lava", for modded fluids
}

local link_error   -- forward declaration; the base link below fills it in
local function fail(msg)
    if link_error then pcall(link_error, msg) end   -- tell the base before we die
    error(msg, 0)
end

-- the walk home runs back along the near edge, which only lands on the first
-- column when there is an even number of them
if CFG.columns % 2 ~= 0 then
    fail("columns must be an even number: an odd grid finishes at the far edge")
end
if CFG.layers < 1 then
    fail("layers must be at least 1")
end
local DONE = tonumber(CFG.already_done)
if not DONE or DONE < 0 or DONE ~= math.floor(DONE) or DONE >= CFG.layers then
    fail(("already_done must be a whole number from 0 to %d")
        :format(CFG.layers - 1))
end
if type(CFG.seal_item) ~= "string" then
    fail("seal_item must be an item name")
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
-- `stop` retreats along the journal the way a hazard stop does, so the turtle
-- never strands itself mid-layer.
-- ---------------------------------------------------------------------------
local PROTOCOL = "turtlenet"
local VERSION = 1
local ID = os.getComputerID()

local LINK = {
    token       = "turtlenet",   -- must match controller.lua
    role        = "miner",
    name        = "miner",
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
            link_event("stop", "retreating, then stopping")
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

-- the equipped upgrade's item name, or nil. Used to explain "No tool to dig
-- with" stops without guessing.
local function equipped_tool()
    local left, right
    if turtle.getEquippedLeft then left = turtle.getEquippedLeft() end
    if turtle.getEquippedRight then right = turtle.getEquippedRight() end
    if left and left.name then return left.name end
    if right and right.name then return right.name end
end

-- append to miner.log. The terminal can be cleared by a restart or a startup
-- wrapper, so the run is recorded here as well. Never fatal if the disk is full.
local function log(line)
    if not (fs and fs.open) then return end
    pcall(function()
        local h = fs.open("miner.log", "a")
        if not h then return end
        h.writeLine(tostring(line))
        h.close()
    end)
end

-- one layer is the serpentine plus the climb in and out of the shaft. The tank
-- must cover twice that: the turtle may have to walk home, dump, and walk back
-- to the same cell, and it only refuels at the surface.
local LAYER_COST = CFG.columns * (CFG.column_len - 1) + 2 * (CFG.columns - 1)
                 + 2 * CFG.layers
if CFG.fuel_target < 2 * LAYER_COST then
    fail(("fuel_target %d must cover a layer and the rescue trip back (%d moves)")
        :format(CFG.fuel_target, 2 * LAYER_COST))
end
if fuel_limit() < 2 * LAYER_COST then
    fail(("this turtle's tank holds %d fuel, but a layer and the rescue trip need %d")
        :format(fuel_limit(), 2 * LAYER_COST))
end

-- water/lava in modern versions is one block with a level: 0 is a source and
-- 1..7 (8 for falling) is flowing. Modded fluids can be added by name.
local FLUIDS = {
    ["minecraft:water"] = "water",
    ["minecraft:flowing_water"] = "water",
    ["minecraft:lava"] = "lava",
    ["minecraft:flowing_lava"] = "lava",
    ["minecraft:bubble_column"] = "water",
}
for name, kind in pairs(CFG.extra_fluids or {}) do FLUIDS[name] = kind end

-- blocks that hold items: breaking one can spill more than 16 slots can take,
-- so they are obstacles unless break_containers is enabled.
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
    if CONTAINERS[name] then return true end
    return name:find("shulker_box$") ~= nil
end

local stats = { cells = 0, dug = 0, seals = 0, swims = 0, falls = 0,
                dumped = 0, rescues = 0 }
local where = { layer = 0, column = 0, cell = 0 }

-- journal of the successful moves from the surface to the current cell, so the
-- turtle can undo its way home or replay its way back after a dump. F/U/D/L/R.
local journal = {}
local OP = { forward = "F", back = "B", up = "U", down = "D" }
local INVERSE = { F = "back", U = "down", D = "up", L = "turnRight", R = "turnLeft" }

local function settle()
    if CFG.settle > 0 then os.sleep(CFG.settle) end
end

-- the block in `dir`, or nil for air
local function look(dir)
    local has, data
    if dir == "forward" then
        has, data = turtle.inspect()
    elseif dir == "up" then
        has, data = turtle.inspectUp()
    else
        has, data = turtle.inspectDown()
    end
    if has and type(data) == "table" then return data end
    return nil
end

local function fluid_kind(data)
    if not data or not data.name then return nil end
    return FLUIDS[data.name]
end

-- a fluid with no level reported (a modded fluid) is treated as a source, so
-- the turtle tries one seal before giving up and swimming.
local function is_source(data)
    local level = tonumber(data.state and data.state.level)
    return level == nil or level == 0
end

local DIG = { forward = "dig", up = "digUp", down = "digDown" }

-- dig one block. Returns true if one was broken, false with no error if the
-- cell was already empty, and false with a reason if it could not be broken.
local function dig_dir(dir)
    local ok, err = turtle[DIG[dir]]()
    if ok then return true end
    if err and tostring(err):lower():find("nothing to dig") then return false end
    return false, err
end

local function select_seal()
    for slot = 1, 16 do
        local d = turtle.getItemDetail(slot)
        if d and d.name == CFG.seal_item then
            turtle.select(slot)
            return true
        end
    end
    return false
end

local PLACE = { forward = "place", up = "placeUp", down = "placeDown" }

-- put one seal block into the (fluid) cell `dir`. Returns true on success.
local function place_seal(dir)
    if not select_seal() then return false, "no " .. CFG.seal_item end
    local ok, err = turtle[PLACE[dir]]()
    turtle.select(1)
    if not ok then return false, err end
    return true
end

local function turn(which)
    local ok, err = turtle[which]()
    if not ok then fail(which .. " failed: " .. tostring(err)) end
    journal[#journal + 1] = which == "turnLeft" and "L" or "R"
end
local function left() turn("turnLeft") end
local function right() turn("turnRight") end

-- walking back out: the journal is undone in reverse. Liquids are passable, so
-- only a solid block - a fall, or a plug - needs digging, and a block behind
-- the turtle is dug by turning round first.
local function force_back()
    for _ = 1, 16 do
        local ok, err = turtle.back()
        if ok then return true end
        if err and tostring(err):lower():find("fuel") then return false, err end
        if not (turtle.turnLeft() and turtle.turnLeft()) then return false, "turn" end
        turtle.dig()
        settle()
        if not (turtle.turnRight() and turtle.turnRight()) then return false, "turn" end
    end
    return false, "blocked behind"
end

local function force_vertical(dir)
    local dig = dir == "up" and "digUp" or "digDown"
    for _ = 1, 16 do
        local ok, err = turtle[dir]()
        if ok then return true end
        if err and tostring(err):lower():find("fuel") then return false, err end
        turtle[dig]()
        settle()
    end
    return false, "blocked " .. dir
end

local function retreat()
    while #journal > 0 do
        local op = journal[#journal]
        local inv = INVERSE[op]
        local ok, why
        if inv == "turnRight" or inv == "turnLeft" then
            ok = turtle[inv]()
        elseif inv == "back" then
            ok, why = force_back()
        else
            ok, why = force_vertical(inv)
        end
        if not ok then
            return false, ("%s (%s)"):format(inv, tostring(why))
        end
        journal[#journal] = nil
    end
    return true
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
    if seen == "inventory" or is_container(seen) then return end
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
    stats.dumped = stats.dumped + count
end

-- empties the inventory into the chest in front, keeping the seal reserve. The
-- plugs are dug back up as the turtle goes, so the reserve normally stays put;
-- the surplus is what accumulates when a layer is full of cobblestone.
local function deposit()
    need_container("dump")

    for slot = 1, 16 do
        local d = turtle.getItemDetail(slot)
        if d and d.name ~= CFG.seal_item then
            turtle.select(slot)
            drop_stack(d.count)
        end
    end

    local held = 0
    for slot = 1, 16 do
        local d = turtle.getItemDetail(slot)
        if d and d.name == CFG.seal_item then held = held + d.count end
    end
    local surplus = held - CFG.seal_reserve
    for slot = 16, 1, -1 do
        if surplus <= 0 then break end
        local d = turtle.getItemDetail(slot)
        if d and d.name == CFG.seal_item then
            local n = math.min(surplus, d.count)
            turtle.select(slot)
            drop_stack(n)
            surplus = surplus - n
        end
    end
    warned_dump_full = false
    turtle.select(1)
end

-- burns coal from the chest in front up to CFG.fuel_target
local function refuel()
    local target = math.min(CFG.fuel_target, fuel_limit())
    if fuel_level() >= target then return end
    need_container("fuel")            -- suck() would come back empty at best

    -- refuel() and suck() both act on the SELECTED slot: pick an empty one and
    -- select it before sucking, or the coal lands elsewhere and refuel() reads
    -- whatever is there instead.
    local slot
    for s = 16, 1, -1 do
        if turtle.getItemCount(s) == 0 then
            slot = s
            break
        end
    end
    if not slot then fail("no empty slot to hold fuel - dump first") end

    while fuel_level() < target do
        turtle.select(slot)
        if turtle.getItemCount(slot) == 0 then
            if not turtle.suck(64) then fail("no fuel in the fuel chest") end
        end
        local before = fuel_level()
        if not turtle.refuel(1) or fuel_level() == before then
            turtle.drop()                     -- not fuel: give it back
            turtle.select(1)
            fail("the chest on the left does not hold fuel")
        end
    end
    turtle.select(slot)
    if turtle.getItemCount(slot) > 0 then turtle.drop() end   -- leftovers back
    turtle.select(1)
end

-- home, facing along the first column: the dump chest is behind, the fuel
-- chest to its left. Empty out before refuelling, so the coal has an empty
-- slot to land in. Leaves facing along that column again.
local function unload_and_refuel()
    turtle.turnRight()
    turtle.turnRight()                    -- the dump chest behind
    deposit()
    turtle.turnRight()                    -- the fuel chest on the left
    refuel()
    turtle.turnRight()                    -- back along the first column
end

-- make the cell in `dir` passable and step into it. A fluid source is sealed
-- and the plug dug; a flowing fluid (or a source with no seal left) is swum.
-- A solid block, including one that just fell in, is dug and the cell checked
-- again. Returns true, or false and a reason.
local function enter(dir)
    link_tick()
    local seals, dug_once, plug, last_err = 0, false, false, nil

    for _ = 1, CFG.step_tries do
        local data = look(dir)
        local kind = data and fluid_kind(data)

        if kind then
            if is_source(data) and seals < CFG.seal_tries then
                seals = seals + 1
                local placed, err = place_seal(dir)
                local after = placed and look(dir)
                if placed and after and not fluid_kind(after) then
                    stats.seals = stats.seals + 1
                    plug = true
                else
                    -- no seal (or it did not take): liquids are passable, so
                    -- cross anyway rather than stopping the quarry
                    stats.swims = stats.swims + 1
                    local moved, merr = turtle[dir]()
                    if moved then
                        journal[#journal + 1] = OP[dir]
                        return true
                    end
                    return false, ("could not swim through the %s (%s)")
                        :format(kind, tostring(merr or err))
                end
            else
                stats.swims = stats.swims + 1
                local moved, merr = turtle[dir]()
                if moved then
                    journal[#journal + 1] = OP[dir]
                    return true
                end
                return false, ("could not swim through the %s (%s)")
                    :format(kind, tostring(merr))
            end
        elseif data then
            if not CFG.break_containers and is_container(data.name) then
                return false, ("%s in the way (break_containers is off)")
                    :format(tostring(data.name))
            end
            if dug_once and not plug then stats.falls = stats.falls + 1 end
            plug = false
            local dug, err = dig_dir(dir)
            if dug then
                stats.dug = stats.dug + 1
            elseif err then
                return false, ("cannot dig %s: %s")
                    :format(tostring(data.name), tostring(err))
            end
            dug_once = true
            settle()
        end

        local moved, err = turtle[dir]()
        if moved then
            journal[#journal + 1] = OP[dir]
            return true
        end
        last_err = err
        if err and tostring(err):lower():find("fuel") then return false, err end
        settle()
    end
    return false, ("the way would not clear: %s (%s)")
        :format(tostring((look(dir) or { name = "an obstruction" }).name), tostring(last_err))
end

local function replay(route)
    for _, op in ipairs(route) do
        if op == "L" then
            left()
        elseif op == "R" then
            right()
        else
            local dir = (op == "F" and "forward") or (op == "U" and "up") or "down"
            local ok, why = enter(dir)
            if not ok then return false, why end
        end
    end
    return true
end

-- a hazard stopped the job: undo the journal, then report the exact cell
local function stop_hint(reason)
    local r = tostring(reason):lower()
    if r:find("chest") or r:find("barrel") or r:find("shulker") or r:find("container") then
        return "a container is in the way: set CFG.break_containers = true (with room), or skip this layer with CFG.already_done"
    elseif r:find("unbreakable") or r:find("protected") then
        return "this block cannot be mined: stop above it with CFG.layers, or skip this layer with CFG.already_done"
    elseif r:find("no tool") then
        return "equip a pickaxe - the old one may have broken"
    elseif r:find("with this tool") then
        return "the pickaxe is too weak for that block; use a better one"
    elseif r:find("would not clear") then
        return "a falling block or obstruction keeps filling the cell; raise CFG.step_tries/CFG.settle or clear it"
    elseif r:find("could not swim") then
        return "the fluid cell would not let the turtle through; clear the obstruction and retry"
    end
end

-- leave a short post-mortem on the turtle's disk; the screen may scroll
local function write_stop(at, msg, hint, ok, why)
    if not (fs and fs.open) then return end
    local h = fs.open("miner-stop.txt", "w")
    if not h then return end
    h.writeLine("at " .. at)
    h.writeLine("reason: " .. msg)
    if hint then h.writeLine("hint: " .. hint) end
    h.writeLine("retreat: " .. (ok and "ok" or tostring(why)))
    h.writeLine("fuel: " .. tostring(turtle.getFuelLevel()))
    h.writeLine("tool: " .. tostring(equipped_tool() or "none"))
    h.writeLine(("work: dug %d, sealed %d, swam %d, falls %d, rescues %d")
        :format(stats.dug, stats.seals, stats.swims, stats.falls, stats.rescues))
    local seals = 0
    for slot = 1, 16 do
        local d = turtle.getItemDetail(slot)
        if d and d.name == CFG.seal_item then seals = seals + d.count end
    end
    h.writeLine("seals held: " .. seals)
    h.close()
end

local function abort(msg)
    local ok, why = retreat()
    local at
    if where.column == 0 then
        at = ("layer %d, shaft"):format(where.layer)
    else
        at = ("layer %d, column %d, cell %d")
            :format(where.layer, where.column, where.cell)
    end
    local done = ("dug %d, sealed %d, swam %d, falls %d, rescues %d")
        :format(stats.dug, stats.seals, stats.swims, stats.falls, stats.rescues)
    local hint = stop_hint(msg)
    journal = {}
    write_stop(at, msg, hint, ok, why)
    log(("stopped: %s - %s"):format(at, msg))
    if fs and fs.open then print("stopped - details in miner-stop.txt") end
    if hint then print("hint: " .. hint) end
    if not ok then
        fail(("%s: %s; could not walk back to the start (%s); %s")
            :format(at, msg, tostring(why), done))
    end
    fail(("%s: %s; the turtle walked back to the start cell (%s)")
        :format(at, msg, done))
end

local function free_slots()
    local n = 0
    for slot = 1, 16 do
        if turtle.getItemCount(slot) == 0 then n = n + 1 end
    end
    return n
end

-- a nearly full inventory cannot take another dig's drops - CC:Tweaked throws
-- the overflow behind the turtle - so walk home, dump, and come back to this
-- exact cell. The route is kept, and the fuel check leaves enough to come back.
local function dump_if_needed()
    if free_slots() > CFG.slot_margin then return end

    local route = {}
    for i = 1, #journal do route[i] = journal[i] end

    local moves = 0
    for _, op in ipairs(route) do
        if op == "F" or op == "U" or op == "D" then moves = moves + 1 end
    end
    if fuel_level() < 2 * moves + 2 then
        abort("the inventory is nearly full and there is not enough fuel for a dump run")
    end

    stats.rescues = stats.rescues + 1
    local ok, why = retreat()
    if not ok then fail("could not walk back to dump: " .. tostring(why)) end
    unload_and_refuel()
    local back, why2 = replay(route)
    if not back then
        abort("could not return to the face after dumping: " .. tostring(why2))
    end
end

local function dig_fwd(n)
    for i = 1, n or 1 do
        local ok, why = enter("forward")
        if not ok then
            abort(("forward %d of %d: %s"):format(i, n or 1, tostring(why)))
        end
    end
end

-- the shaft at home: down to the layer at the start of a cycle, back up at the
-- end of it. Earlier cycles opened the shaft above, but the new layer's own
-- home cell is still solid, and falling blocks or liquid can land in the rest,
-- so every step looks and clears before moving.
local function shaft(n, dir)
    for i = 1, n do
        local ok, why = enter(dir)
        if not ok then
            abort(("%s %d of %d: %s"):format(dir, i, n, tostring(why)))
        end
    end
end

-- walk every cell of the layer, serpentine: away from home up the first column,
-- back down the next, and so on. Enters on the layer's first cell facing along
-- it and leaves at the near end of the last column.
local function mine_layer()
    for column = 1, CFG.columns do
        for cell = 1, CFG.column_len do
            if link_stopped then abort("stopped by the base") end
            where.column, where.cell = column, cell
            stats.cells = stats.cells + 1
            if cell < CFG.column_len then
                where.cell = cell + 1        -- the block a forward dig will hit
                dump_if_needed()
                dig_fwd(1)
            end
        end
        if column < CFG.columns then
            where.column, where.cell = column + 1, 1
            dump_if_needed()
            -- step sideways into the next column and turn to face back along it
            if column % 2 == 1 then
                right(); dig_fwd(1); right()
            else
                left(); dig_fwd(1); left()
            end
        end
    end
end

-- from the near end of the last column, back along the near edge to home,
-- facing along the first column again
local function to_home()
    where.column, where.cell = CFG.columns, CFG.column_len
    right()
    dig_fwd(CFG.columns - 1)              -- a fall can block the edge as well
    right()
end

local function count_item(name)
    local n = 0
    for slot = 1, 16 do
        local d = turtle.getItemDetail(slot)
        if d and d.name == name then n = n + d.count end
    end
    return n
end

link_start()
unload_and_refuel()   -- setup check: the chests, and the tank topped up

local seals = count_item(CFG.seal_item)

-- a previous stop's log should not be mistaken for this run's
if fs and fs.delete then pcall(fs.delete, "miner-stop.txt") end

local first = DONE + 1
local todo = CFG.layers - DONE
local span
if DONE == 0 then
    span = ("%d layer%s"):format(CFG.layers, CFG.layers == 1 and "" or "s")
elseif first == CFG.layers then
    span = ("layer %d of %d"):format(first, CFG.layers)
else
    span = ("layers %d-%d of %d"):format(first, CFG.layers, CFG.layers)
end
local header = ("quarry: %d x %d cells, %s = %d blocks | fuel %s, seals %d"):format(
    CFG.columns, CFG.column_len, span,
    CFG.columns * CFG.column_len * todo,
    tostring(turtle.getFuelLevel()), seals)
print(header)
log(header)
if seals == 0 then
    print("warning: no " .. CFG.seal_item ..
        " loaded: fluid sources will be swum, not sealed")
end
if (turtle.getEquippedLeft or turtle.getEquippedRight) and not equipped_tool() then
    print("warning: no tool equipped - digging will fail")
end

local final_fuel = "?"

for layer = first, CFG.layers do
    if link_stopped then break end
    where.layer = layer
    where.column, where.cell = 0, 0
    stats.cells, stats.dug, stats.seals, stats.swims = 0, 0, 0, 0
    stats.falls, stats.dumped, stats.rescues = 0, 0, 0

    link_pos = link_gps()   -- home again, so a fresh fix is cheap
    link_set_state(("mining %d/%d"):format(layer, CFG.layers))
    shaft(layer, "down")  -- the block under the turtle is layer 1
    mine_layer()
    to_home()
    shaft(layer, "up")    -- the chests are on the surface
    journal = {}

    local fuel = tostring(turtle.getFuelLevel())   -- before the top-up
    final_fuel = fuel
    unload_and_refuel()   -- the layer's ore goes in the chest before the report

    local issues = {}
    if stats.seals > 0 then issues[#issues + 1] = ("sealed %d"):format(stats.seals) end
    if stats.swims > 0 then issues[#issues + 1] = ("swam %d"):format(stats.swims) end
    if stats.falls > 0 then issues[#issues + 1] = ("falls %d"):format(stats.falls) end
    if stats.rescues > 0 then issues[#issues + 1] = ("rescues %d"):format(stats.rescues) end

    local line = ("layer %d/%d: fuel %s%s"):format(
        layer, CFG.layers, fuel,
        #issues > 0 and (" | " .. table.concat(issues, ", ")) or "")
    print(line)
    log(line)
end

if link_stopped then
    local line = ("stopped by the base at layer %d of %d"):format(
        math.min(where.layer, CFG.layers), CFG.layers)
    print(line)
    log(line)
    link_set_state("stopped")
    link_event("stop", line)
else
    local note = ""
    if DONE > 0 then
        note = (" (from layer %d; %d already done)"):format(first, DONE)
    end
    local line = ("quarry complete: %d blocks cleared%s | fuel %s"):format(
        CFG.columns * CFG.column_len * todo, note, final_fuel)
    print(line)
    log(line)
    link_set_state("done")
    link_event("done", line)
end
