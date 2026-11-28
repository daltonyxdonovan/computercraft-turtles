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

local CFG = {
    columns       = 4,    -- field columns, farmed one after the other
    column_len    = 10,   -- cells per column, counting the one it starts on
    seed_slot     = 1,    -- seeds are left here after a dump
    seed_reserve  = nil,  -- seeds kept for the next pass; default one pass + 16
    fuel_target   = 1000, -- top the tank up to this at home
    max_wait      = 60,   -- longest wait for the start cell to ripen
    wait_for_ripe = true,
}

local SEED_RESERVE = CFG.seed_reserve or (CFG.columns * CFG.column_len + 16)

local function fail(msg) error(msg, 0) end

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
        turtle.placeDown()   -- false where the ground is not farmland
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

local function drop_stack(count)
    local tries = 0
    while not turtle.drop(count) do
        tries = tries + 1
        if tries > 24 then fail("dump chest is full") end
        print("dump chest full, waiting")
        os.sleep(5)
    end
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

-- farm every column, serpentine: away from home up the first, back down the
-- next, and so on. Enters on the field's first cell facing along it, leaves at
-- the far end of the last column.
local function farm_pass()
    for column = 1, CFG.columns do
        for cell = 1, CFG.column_len do
            tend()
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

-- from the far end of the last column, back along the near edge to home, facing
-- along the first column again
local function to_home()
    turtle.turnRight()
    fwd(CFG.columns - 1)
    turtle.turnRight()
end

-- the crops are planted in order, so the cell it starts on ripens first
local function wait_for_ripe(max_secs)
    if not CFG.wait_for_ripe then return end
    local waited = 0
    while waited < max_secs do
        local has, data = turtle.inspectDown()
        if not has or is_ripe(data) then return end     -- empty: plant it this pass
        os.sleep(5)
        waited = waited + 5
    end
end

while true do
    unload_and_refuel()   -- fuel, then dump, then face the first column
    farm_pass()
    to_home()
    wait_for_ripe(CFG.max_wait)
end

