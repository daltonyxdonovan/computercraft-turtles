-- wheat farm turtle: 11 columns x 4 rows (10 crops + the turn cell per row)
--
-- Park the turtle on the field's first cell, facing along the first row (the
-- direction it drives before its first turn), with:
--   * a tool equipped (hoe/pickaxe), or digDown() fails with "No tool to dig with"
--   * seeds in slot 1
--   * at the base: a deposit chest one block BEHIND the turtle and a fuel
--     (coal) chest one block to its LEFT, in the pose it holds at base
--
-- Measured cost: 76 moves per pass, i.e. ~76 fuel. Digging and placing are free.
-- The original 3x3 sweep cost 16 moves per cell (704 fuel a pass) for nothing:
-- CC:Tweaked already puts a dug block's drops into the turtle's inventory.

local CFG = {
    row_len      = 10,   -- crops per row; the turn cell adds one more column
    rows         = 4,
    seed_slot    = 1,    -- seeds live here and are never deposited
    fuel_target  = 1000, -- top the tank up to this at the base
    rest_secs    = 30,   -- wait for growth before the next pass
    max_wait     = 60,   -- longest wait for a ripe crop at the start cell
    wait_for_ripe = true,
}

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


-- one serpentine pass over the field: starts on the field's first cell facing
-- along row 1, ends one block past the last row's turn cell, same heading.
local function farm_pass()
    local row_east = true
    for _ = 1, CFG.rows do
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

-- drops everything except seeds into the chest in front
local function deposit()
    for slot = 1, 16 do
        local d = turtle.getItemDetail(slot)
        if slot ~= CFG.seed_slot and d and d.name ~= "minecraft:wheat_seeds" then
            turtle.select(slot)
            local tries = 0
            while not turtle.drop() do
                tries = tries + 1
                if tries > 24 then fail("deposit chest is full (slot " .. slot .. ")") end
                print("deposit chest full, waiting")
                os.sleep(5)
            end
        end
    end
    turtle.select(CFG.seed_slot)
end

-- burns coal from the chest in front up to CFG.fuel_target
local function refuel()
    local target = math.min(CFG.fuel_target, fuel_limit())
    if fuel_level() >= target then return end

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
    farm_pass()
    to_base()
    unload_and_refuel()
    to_start()
    wait_for_ripe(CFG.max_wait)
end
