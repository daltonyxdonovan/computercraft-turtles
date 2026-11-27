-- wheat farm turtle: 11 columns x 4 rows (10 crops + the turn cell per row)
--
-- Park the turtle at the BASE, facing south, with:
--   * a tool equipped (hoe/pickaxe), or digDown() fails with "No tool to dig with"
--   * seeds in slot 1
--   * a deposit chest one block BEHIND it and a fuel (coal) chest one block to
--     its LEFT, in the pose it holds at the base
--
-- A cycle is: empty the inventory at the base, drive out, farm, drive back.
-- Emptying first means a full turtle drains itself instead of spilling its
-- harvest, and the deposit chest is checked before anything is dropped, so a
-- missing chest is an error rather than items on the floor.
--
-- Measured cost: 76 moves per pass, i.e. ~76 fuel. Digging and placing are free.
-- The original 3x3 sweep cost 16 moves per cell (704 fuel a pass) for nothing:
-- CC:Tweaked already puts a dug block's drops into the turtle's inventory.
--
-- Seeds are the one thing that grows without bound: a pass plants 44 and
-- harvests more than that, so SEED_RESERVE is kept and the surplus goes in the
-- chest. A turtle whose 16 slots fill up has nowhere to put a harvest, and
-- CC:Tweaked throws those drops on the ground.

local CFG = {
    row_len      = 10,   -- crops per row; the turn cell adds one more column
    rows         = 4,
    seed_slot    = 1,    -- seeds are left here after a deposit
    seed_reserve = nil,  -- seeds kept for the next pass; default is one pass + 16
    fuel_target  = 1000, -- top the tank up to this at the base
    rest_secs    = 30,   -- wait for growth before the next pass
    max_wait     = 60,   -- longest wait for a ripe crop at the start cell
    wait_for_ripe = true,
}

local SEED_RESERVE = CFG.seed_reserve or (CFG.row_len * CFG.rows + 16)

local function fail(msg) error(msg, 0) end

local function fuel_level()
    local l = turtle.getFuelLevel()
    return type(l) == "number" and l or math.huge   -- "unlimited" on some servers
end

local function fuel_limit()
    local l = turtle.getFuelLimit()
    return type(l) == "number" and l or math.huge
end

-- movement that stops the program instead of silently desyncing the path
local function step(n, dir)
    for i = 1, n or 1 do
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

local function is_ripe(data)
    local max = data and data.name and MAX_AGE[data.name]
    return max ~= nil and data.state ~= nil and data.state.age == max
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

-- one field cell: harvest if ripe, then replant if the cell is empty
local function tend()
    local has, data = turtle.inspectDown()
    if has and is_ripe(data) then
        if not turtle.digDown() then fail("digDown failed") end
        -- CC:Tweaked puts a dug block's drops straight into the inventory,
        -- so there is nothing here to suck up.
        has = false
    end
    if not has then
        if not select_seeds() then fail("out of seeds") end
        turtle.placeDown()   -- false on cells with no farmland (turn cells)
    end
end


-- is there anywhere for a harvest to go? CC:Tweaked throws the drops of a dug
-- block behind the turtle when they do not fit, which is where "drops
-- everywhere" comes from.
local function room_for_crop()
    for slot = 1, 16 do
        local d = turtle.getItemDetail(slot)
        if not d then return true end
        if d.count < 64 and (d.name == "minecraft:wheat" or d.name == "minecraft:wheat_seeds") then
            return true
        end
    end
    return false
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
        ") - is the turtle parked in the right spot?")
end

local function drop_stack(count)
    local tries = 0
    while not turtle.drop(count) do
        tries = tries + 1
        if tries > 24 then fail("deposit chest is full") end
        print("deposit chest full, waiting")
        os.sleep(5)
    end
end

-- one serpentine pass over the field: starts on the field's first cell facing
-- along row 1, ends one block past the last row's turn cell, same heading.
local function farm_pass()
    local row_east = true
    for row = 1, CFG.rows do
        if not room_for_crop() then
            fail("inventory full before row " .. row .. " - is the deposit chest full?")
        end
        for _ = 1, CFG.row_len do
            tend()
            fwd(1)
        end
        -- the cell we now stand on is this row's turn cell (the 11th column)
        if row_east then turtle.turnRight() else turtle.turnLeft() end
        tend()
        fwd(1)
        if row_east then turtle.turnRight() else turtle.turnLeft() end
        row_east = not row_east
    end
end

-- drive to the base; leaves the turtle facing south, which is the pose the
-- deposit and refuel helpers below expect
local function to_base()
    fwd(4)                                   -- step off the field
    turtle.turnLeft()                        -- face the base row
    fwd(10)
    turtle.turnLeft()
    turtle.turnLeft()                        -- face south
end

-- empties the harvest into the chest in front, keeping enough seeds for a pass
local function deposit()
    need_container("deposit")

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
            fail("the chest in front does not hold fuel")
        end
    end
    turtle.select(slot)
    if turtle.getItemCount(slot) > 0 then turtle.drop() end   -- leftovers back
    turtle.select(CFG.seed_slot)
end

-- the base stop: enters and leaves facing south
local function unload_and_refuel()
    turtle.turnLeft()
    turtle.turnLeft()                        -- north: deposit chest
    deposit()
    turtle.turnLeft()
    turtle.turnLeft()                        -- south
    turtle.turnLeft()                        -- east: fuel chest
    refuel()
    turtle.turnRight()                       -- south again
end

-- drive from base back to the field's first cell, facing row 1 again
local function to_start()
    fwd(10)
    turtle.turnRight()
    fwd(4)
    turtle.turnRight()
    fwd(4)
    turtle.turnRight()
end

-- the crops are planted in order, so the first cell ripens first
local function wait_for_ripe(max_secs)
    if not CFG.wait_for_ripe then
        sleep(CFG.rest_secs)
        return
    end
    local waited = 0
    while waited < max_secs do
        local has, data = turtle.inspectDown()
        if not has or is_ripe(data) then return end     -- empty: plant it this pass
        os.sleep(5)
        waited = waited + 5
    end
end

while true do
    unload_and_refuel()          -- parked at the base: empty out, then refuel
    to_start()                   -- field's first cell, facing row 1
    wait_for_ripe(CFG.max_wait)  -- the first cell ripens first
    farm_pass()
    to_base()                    -- back to the base, facing south
end
