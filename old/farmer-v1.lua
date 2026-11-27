local facing_north = true

local function suckDown3x3()
    local function suckAll()
        while turtle.suckDown() do
        end
    end

    suckAll()

    if turtle.forward() then
        suckAll()

        turtle.turnLeft()
        if turtle.forward() then
            suckAll()
            turtle.back()
        end

        turtle.turnRight()
        turtle.turnRight()
        if turtle.forward() then
            suckAll()
            turtle.back()
        end

        turtle.turnLeft()
        turtle.back()
    end

    turtle.turnLeft()
    if turtle.forward() then
        suckAll()
        turtle.back()
    end

    turtle.turnRight()
    turtle.turnRight()
    if turtle.forward() then
        suckAll()
        turtle.back()
    end
    turtle.turnLeft()

    turtle.turnLeft()
    turtle.turnLeft()
    if turtle.forward() then
        suckAll()

        turtle.turnRight()
        if turtle.forward() then
            suckAll()
            turtle.back()
        end

        turtle.turnLeft()
        turtle.turnLeft()
        if turtle.forward() then
            suckAll()
            turtle.back()
        end

        turtle.turnRight()
        turtle.back()
    end

    turtle.turnLeft()
    turtle.turnLeft()
end

local function unload_and_refuel()
    turtle.turnRight()
    turtle.turnRight()
    for slot = 2, 16 do
        if turtle.getItemCount(slot) > 0 then
            turtle.select(slot)
            turtle.drop()
        end
    end

    if turtle.getFuelLevel() < 500 then
        turtle.turnRight()
        if turtle.suck(16) then
            turtle.refuel()
            if turtle.getItemCount(16) > 0 then
                turtle.drop()
            end
            turtle.turnRight()
        end
    else
        turtle.turnRight()
        turtle.turnRight()
    end

    turtle.select(1)
end

local function go_home()
    for x = 1, 4 do
        turtle.forward()
    end
    turtle.turnLeft()

    for x = 1, 10 do
        turtle.forward()
    end
    turtle.turnLeft()
    turtle.turnLeft()
end

local function plant()
    if turtle.getItemCount() == 0 then
        for slot = 1, 16 do
            if turtle.getItemCount(slot) > 0 then
                turtle.select(slot)
                break
            end
        end
    end
    turtle.placeDown()
end

local function farm()
    local hasBlock, data = turtle.inspectDown()
    if hasBlock then
        if data.state and data.state.age == 7 then
            turtle.digDown()
            while suckDown3x3() do
            end
            plant()
        end
    else
        turtle.digDown()
        while suckDown3x3() do
        end
        plant()
    end
end

while true do
    for row = 1, 4 do
        for i = 1, 10 do
            farm()
            turtle.forward()
        end

        if facing_north then
            turtle.turnRight()
            farm()
            plant()
            turtle.forward()
            turtle.turnRight()
        else
            turtle.turnLeft()
            farm()
            plant()
            turtle.forward()
            turtle.turnLeft()
        end

        facing_north = not facing_north
    end
    go_home()
    unload_and_refuel()
    sleep(50)
end
