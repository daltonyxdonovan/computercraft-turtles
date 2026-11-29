-- melee.lua: advanced wireless melee turtle for the turtle fleet.
--
-- Requirements: a sword upgrade, a wireless modem (rednet + GPS) and a GPS
-- tower in range. Park the turtle at the spot that should be home (facing the
-- chest you want drop/refuel to use), then:
--
--   sync melee
--   melee
--
-- Park the turtle on its home spot before starting it: the GPS position it
-- starts on is taken as home on every start (CFG.home_on_start), along with the
-- facing it starts on, so home is always right and can be planned from anywhere.
-- A controller (controller.lua) links automatically and can send
-- hunt/home/stop/goto/sethome/drop/refuel/clearmap/status commands.
--
-- Navigation: GPS locates the turtle, a persistent blocked-cell map remembers
-- walls and machinery, and a small A* plans around them (including up/down to
-- climb or fly over obstacles). It never digs, so houses and machines are left
-- intact. All movement and command output is logged to melee.log.

local PROTOCOL = "turtlenet"
local VERSION = 2
local ID = os.getComputerID()

local CFG = {
    token        = "turtlenet",     -- must match controller.lua
    role         = "melee",
    name         = "melee",
    state_file   = "melee-state.json",
    log_file     = "melee.log",
    gps_timeout  = 2,
    radius       = 16,              -- hunt waypoints stay this close to home
    plan_step    = 10,              -- longest leg of a long goto
    plan_margin  = 8,               -- cells A* may explore around a leg
    max_climb    = 6,               -- highest above home it will fly
    node_limit   = 3000,            -- A* safety cap
    gps_every    = 8,               -- moves between GPS corrections
    gps_max_jump = 2,               -- a fix further than this from the moved-to cell is a bad fix
    heartbeat    = 5,               -- seconds between status reports
    scan_every   = 3,               -- moves between full attack scans
    fuel_reserve = 80,              -- return home below this
    slot_margin  = 2,               -- return home when fewer free slots
    attack_tries = 6,               -- attacks before giving up on an entity
    auto_hunt    = false,           -- start hunting on boot
    home_on_start = true,           -- the turtle is parked at home; take the starting GPS position as home
    max_blocked  = 512,             -- blocked cells remembered
    facing       = "west",          -- forces west; change to north/south/east if needed
    base_id      = nil,
}

local function fail(msg) error(msg, 0) end

local function now()
    if os.epoch then return os.epoch("utc") / 1000 end
    return os.clock()
end

local function hhmmss(t)
    local s = math.floor(t or now())
    return ("%02d:%02d:%02d"):format(
        math.floor(s / 3600) % 24, math.floor(s / 60) % 60, s % 60)
end

local function pos_key(x, y, z) return x .. "," .. y .. "," .. z end

local function pos_str(p)
    if not p then return "?" end
    return ("%d,%d,%d"):format(p.x, p.y, p.z)
end

local function log(line)
    local ok, h = pcall(fs.open, CFG.log_file, "a")
    if ok and h then
        h.writeLine(("%s %s"):format(hhmmss(), tostring(line)))
        h.close()
    end
end

local function note(line)
    print(line)
    log(line)
end

local blocked, blocked_order = {}, {}
local blocked_dirty, last_save = false, 0
local pos, facing, base_id = nil, nil, CFG.base_id
local home = nil
local mode, target, after, path = "idle", nil, nil, nil
local hunt_path, hunt_target = nil, nil
local hits, gps_ok, moves_since_gps, hunt_moves = 0, false, 0, 0
local last_status = 0

local DIRS = {
    north = { x = 0, z = -1 }, south = { x = 0, z = 1 },
    east = { x = 1, z = 0 }, west = { x = -1, z = 0 },
}
local RIGHT = { north = "east", east = "south", south = "west", west = "north" }
local LEFT = { north = "west", west = "south", south = "east", east = "north" }
local OPPOSITE = { north = "south", south = "north", east = "west", west = "east" }
local SHORT_DIR = { n = "north", s = "south", e = "east", w = "west" }

local function normalize_dir(d)
    if type(d) ~= "string" then return nil end
    d = d:lower()
    d = SHORT_DIR[d] or d
    if DIRS[d] then return d end
end

local function dir_from_delta(dx, dz)
    if dx == 1 and dz == 0 then return "east" end
    if dx == -1 and dz == 0 then return "west" end
    if dx == 0 and dz == 1 then return "south" end
    if dx == 0 and dz == -1 then return "north" end
end

local function fuel()
    local l = turtle.getFuelLevel()
    if type(l) == "number" then return l end
    return math.huge
end

local function free_slots()
    local n = 0
    for slot = 1, 16 do
        if turtle.getItemCount(slot) == 0 then n = n + 1 end
    end
    return n
end

local function inventory_count()
    local n = 0
    for slot = 1, 16 do n = n + turtle.getItemCount(slot) end
    return n
end

local function blocked_count()
    local n = 0
    for _ in pairs(blocked) do n = n + 1 end
    return n
end

local function mark_blocked(x, y, z)
    local k = pos_key(x, y, z)
    if blocked[k] then return end
    blocked[k] = true
    blocked_order[#blocked_order + 1] = k
    while #blocked_order > CFG.max_blocked do
        local old = table.remove(blocked_order, 1)
        blocked[old] = nil
    end
    blocked_dirty = true
    log("blocked " .. k)
end

local function is_blocked(x, y, z)
    return blocked[pos_key(x, y, z)] == true
end

local function save_state(quiet)
    local data = {
        base_id = base_id, facing = facing, home = home,
        blocked = blocked_order,
    }
    local body = textutils.serialiseJSON(data)
    local ok, h = pcall(fs.open, CFG.state_file, "w")
    if ok and h then
        h.write(body)
        h.close()
    end
    blocked_dirty = false
    last_save = now()
    if not quiet then log("state saved") end
end

local function load_state()
    if not fs.exists(CFG.state_file) then return false end
    local h = fs.open(CFG.state_file, "r")
    if not h then return false end
    local body = h.readAll()
    h.close()
    local ok, data = pcall(textutils.unserialiseJSON, body)
    if not ok or type(data) ~= "table" then return false end
    base_id = tonumber(data.base_id) or CFG.base_id
    facing = normalize_dir(data.facing) or normalize_dir(CFG.facing)
    if type(data.home) == "table" and data.home.x then
        home = {
            x = tonumber(data.home.x), y = tonumber(data.home.y),
            z = tonumber(data.home.z), facing = normalize_dir(data.home.facing),
        }
    end
    for _, k in ipairs(data.blocked or {}) do
        if type(k) == "string" then
            blocked[k] = true
            blocked_order[#blocked_order + 1] = k
        end
    end
    return true
end

local function gps_pos(timeout)
    local ok, x, y, z = pcall(gps.locate, timeout or CFG.gps_timeout)
    if ok and x then
        return { x = math.floor(x), y = math.floor(y), z = math.floor(z) }
    end
end

local function face(dir)
    if not DIRS[facing] then fail("facing is invalid: " .. tostring(facing)) end
    local guard = 0
    while facing ~= dir and guard < 4 do
        turtle.turnRight()
        facing = RIGHT[facing]
        guard = guard + 1
    end
end

-- GPS tells us the position but not the facing. Move one cell, locate, and
-- come back; the delta is the facing. If forward is blocked (a chest at home),
-- try backward and reverse the delta.
local function calibrate_facing()
    local p0 = gps_pos()
    if not p0 then return nil end
    if turtle.forward() then
        local p1 = gps_pos()
        turtle.back()
        if p1 then return dir_from_delta(p1.x - p0.x, p1.z - p0.z) end
    elseif turtle.back() then
        local p1 = gps_pos()
        turtle.forward()
        if p1 then
            local d = dir_from_delta(p1.x - p0.x, p1.z - p0.z)
            return d and OPPOSITE[d]
        end
    end
end

local modem_side
local function open_modems()
    local opened = 0
    for _, name in ipairs(peripheral.getNames()) do
        if peripheral.getType(name) == "modem" then
            local m = peripheral.wrap(name)
            local wireless = m.isWireless and m.isWireless()
            if pcall(rednet.open, name) then
                opened = opened + 1
                if wireless and not modem_side then modem_side = name end
            end
        end
    end
    return opened
end

-- a turtle's nametag is its computer label; report that as its name
local function my_name()
    local ok, label = pcall(os.getComputerLabel)
    if ok and type(label) == "string" and label ~= "" then return label end
    return CFG.name
end

local function send(msg, force_broadcast)
    msg.v = VERSION
    msg.token = CFG.token
    msg.id = ID
    msg.role = CFG.role
    msg.name = my_name()
    local ok, err
    if base_id and not force_broadcast then
        ok, err = pcall(rednet.send, base_id, msg, PROTOCOL)
    else
        ok, err = pcall(rednet.broadcast, msg, PROTOCOL)
    end
    if not ok then log("send failed: " .. tostring(err)) end
end

local function status_msg(kind)
    local f = fuel()
    if f == math.huge then f = -1 end
    return {
        type = kind, state = mode, pos = pos, home = home, facing = facing,
        fuel = f, hits = hits, inv = inventory_count(),
        blocked = blocked_count(), gps = gps_ok,
    }
end

local function send_hello()
    send(status_msg("hello"), true)
end

local function send_status()
    send(status_msg("status"))
    last_status = now()
end

local function send_event(kind, text)
    local msg = status_msg("event")
    msg.kind = kind
    msg.text = text
    send(msg, kind == "error")
end

local set_mode

local function handle_command(msg)
    local action = msg.action
    local args = msg.args or {}
    if action == "stop" then
        set_mode("idle")
    elseif action == "hunt" then
        if fuel() < CFG.fuel_reserve then
            send_event("low fuel", ("fuel %s below reserve %d")
                :format(tostring(fuel()), CFG.fuel_reserve))
            set_mode("idle")
        else
            set_mode("hunt")
        end
    elseif action == "home" then
        set_mode("returning", home, "idle")
    elseif action == "goto" then
        local x, y, z = tonumber(args.x), tonumber(args.y), tonumber(args.z)
        if not (x and y and z) then
            send_event("error", "goto needs x, y and z")
        else
            set_mode("goto", { x = x, y = y, z = z }, "idle")
        end
    elseif action == "sethome" then
        home = { x = pos.x, y = pos.y, z = pos.z, facing = facing }
        save_state(true)
        note(("home set to %s"):format(pos_str(home)))
        send_status()
        send_event("home", "home set to " .. pos_str(home))
    elseif action == "drop" then
        set_mode("returning", home, "drop")
    elseif action == "refuel" then
        set_mode("returning", home, "refuel")
    elseif action == "clearmap" then
        blocked, blocked_order = {}, {}
        save_state(true)
        note("obstacle map cleared")
        send_status()
    elseif action == "status" then
        send_status()
    elseif action == "link" then
        if msg.base then base_id = tonumber(msg.base) end
        send_hello()
    else
        send_event("error", "unknown command: " .. tostring(action))
    end
end

local FLUIDS = {
    ["minecraft:water"] = true, ["minecraft:flowing_water"] = true,
    ["minecraft:lava"] = true, ["minecraft:flowing_lava"] = true,
    ["minecraft:bubble_column"] = true,
}

local function is_fluid(data)
    return data and data.name and FLUIDS[data.name] == true
end

local function heuristic(ax, ay, az, bx, by, bz)
    return math.abs(ax - bx) + math.abs(az - bz) + math.abs(ay - by) * 2
end

-- A* over cells we have not marked blocked. Unknown cells are treated as open,
-- which is optimistic; when a move is refused the cell is remembered and the
-- path is planned again. Vertical moves cost more so it walks around before it
-- flies, but climbing over a house or machine is allowed.
local function plan_path(from, to)
    if from.x == to.x and from.y == to.y and from.z == to.z then return {} end
    if to.y < home.y - CFG.max_climb - 2 or to.y > home.y + CFG.max_climb + 2 then
        return nil
    end
    local x0 = math.min(from.x, to.x) - CFG.plan_margin
    local x1 = math.max(from.x, to.x) + CFG.plan_margin
    local z0 = math.min(from.z, to.z) - CFG.plan_margin
    local z1 = math.max(from.z, to.z) + CFG.plan_margin
    local y0 = math.min(from.y, to.y, home.y) - 2
    local y1 = math.max(from.y, to.y, home.y) + CFG.max_climb
    y0 = math.max(y0, home.y - CFG.max_climb - 2)
    y1 = math.min(y1, home.y + CFG.max_climb + 2)

    local nodes, open_list, closed = {}, {}, {}
    local start_key = pos_key(from.x, from.y, from.z)
    local goal_key = pos_key(to.x, to.y, to.z)
    nodes[start_key] = {
        x = from.x, y = from.y, z = from.z, g = 0,
        f = heuristic(from.x, from.y, from.z, to.x, to.y, to.z), parent = nil,
    }
    open_list[1] = start_key
    local visited = 0

    while #open_list > 0 do
        visited = visited + 1
        if visited > CFG.node_limit then return nil end

        local best = 1
        for i = 2, #open_list do
            if nodes[open_list[i]].f < nodes[open_list[best]].f then best = i end
        end
        local current_key = open_list[best]
        table.remove(open_list, best)
        if not closed[current_key] then
            closed[current_key] = true
            local current = nodes[current_key]

            if current_key == goal_key then
                local out, key = {}, goal_key
                while key do
                    local n = nodes[key]
                    if n.parent then table.insert(out, 1, { x = n.x, y = n.y, z = n.z }) end
                    key = n.parent
                end
                return out
            end

            local neighbours = {
                { current.x + 1, current.y, current.z, 1 },
                { current.x - 1, current.y, current.z, 1 },
                { current.x, current.y, current.z + 1, 1 },
                { current.x, current.y, current.z - 1, 1 },
                { current.x, current.y + 1, current.z, 3 },
                { current.x, current.y - 1, current.z, 3 },
            }
            for _, n in ipairs(neighbours) do
                local nx, ny, nz, cost = n[1], n[2], n[3], n[4]
                if nx >= x0 and nx <= x1 and nz >= z0 and nz <= z1
                    and ny >= y0 and ny <= y1 then
                    local nk = pos_key(nx, ny, nz)
                    if not closed[nk] and not is_blocked(nx, ny, nz) then
                        local ng = current.g + cost
                        local node = nodes[nk]
                        if not node then
                            node = { x = nx, y = ny, z = nz, parent = current_key }
                            nodes[nk] = node
                            open_list[#open_list + 1] = nk
                        elseif ng >= node.g then
                            node = nil
                        else
                            node.parent = current_key     -- a cheaper way to it
                        end
                        if node then
                            node.g = ng
                            node.f = ng + heuristic(nx, ny, nz, to.x, to.y, to.z)
                        end
                    end
                end
            end
        end
    end
    return nil
end

local function poll(timeout)
    local ok, sender, msg, proto = pcall(rednet.receive, PROTOCOL, timeout or 0.1)
    if not ok or not msg then return end
    if proto ~= PROTOCOL or type(msg) ~= "table" or msg.token ~= CFG.token then return end
    if msg.type == "link" or msg.type == "discover" then
        local new_base = tonumber(msg.base) or sender
        if new_base then
            if base_id ~= new_base then
                base_id = new_base
                save_state(true)
                note(("linked to base #%d"):format(new_base))
            end
            send_hello()
        end
    elseif msg.type == "cmd" then
        if not base_id then
            base_id = sender
            save_state(true)
        end
        if sender == base_id then handle_command(msg) end
    end
end

local function plan_route(from, to)
    local cur = { x = from.x, y = from.y, z = from.z }
    local all = {}
    for _ = 1, 64 do
        if cur.x == to.x and cur.y == to.y and cur.z == to.z then return all end
        local dx, dz = to.x - cur.x, to.z - cur.z
        local leg
        if math.max(math.abs(dx), math.abs(dz)) <= CFG.plan_step then
            leg = { x = to.x, y = to.y, z = to.z }
        else
            local sx = dx > 0 and 1 or (dx < 0 and -1 or 0)
            local sz = dz > 0 and 1 or (dz < 0 and -1 or 0)
            leg = {
                x = cur.x + sx * math.min(math.abs(dx), CFG.plan_step),
                y = cur.y,
                z = cur.z + sz * math.min(math.abs(dz), CFG.plan_step),
            }
        end
        local part = plan_path(cur, leg)
        if not part then return nil end
        for _, c in ipairs(part) do all[#all + 1] = c end
        cur = leg
    end
    return nil
end

local function sync_gps()
    local p = gps_pos()
    moves_since_gps = 0

    if not p then
        if gps_ok then
            gps_ok = false
            send_event("gps", "no GPS fix - dead reckoning")
        end
        return false
    end

    -- The turtle knows every move it made, so it is a good judge of where it is.
    -- A fix a long way from that cell is a bad reading - a jumpy or offset GPS
    -- tower - and not a move, and following it is what makes the turtle wander:
    -- every path would then be drawn from a cell it is not standing in. Ignore
    -- it, keep the dead reckoning, and say so, so the base shows gps=false.
    local jump = math.abs(p.x - pos.x) + math.abs(p.y - pos.y) + math.abs(p.z - pos.z)
    if jump > CFG.gps_max_jump then
        log(("gps fix ignored (off by %d): %s vs %s"):format(jump, pos_str(pos), pos_str(p)))
        if gps_ok then
            gps_ok = false
            send_event("gps", ("GPS fix off by %d - steering by dead reckoning"):format(jump))
        end
        return false
    end

    if not gps_ok then
        gps_ok = true
        send_event("gps", "GPS fix back")
    end
    if p.x ~= pos.x or p.y ~= pos.y or p.z ~= pos.z then
        log(("gps correction %s -> %s"):format(pos_str(pos), pos_str(p)))
        pos = p
        return true
    end
    return false
end

local function attack_dir(dir, dy)
    if dy and dy ~= 0 then
        if dy > 0 then return turtle.attackUp() else return turtle.attackDown() end
    end
    if dir then face(dir) end
    return turtle.attack()
end

-- move into one adjacent cell. A solid cell is remembered; an air cell that
-- still refuses the move has an entity in it, so attack it and retry.
local function step(cell)
    local dx, dy, dz = cell.x - pos.x, cell.y - pos.y, cell.z - pos.z
    if math.abs(dx) + math.abs(dy) + math.abs(dz) ~= 1 then
        return false, "not adjacent"
    end
    local dir = dir_from_delta(dx, dz)

    local function attempt()
        if dy > 0 then return turtle.up()
        elseif dy < 0 then return turtle.down()
        else face(dir); return turtle.forward() end
    end
    local function inspect()
        if dy > 0 then return turtle.inspectUp()
        elseif dy < 0 then return turtle.inspectDown()
        else face(dir); return turtle.inspect() end
    end
    local function landed()
        pos = { x = cell.x, y = cell.y, z = cell.z }
        moves_since_gps = moves_since_gps + 1
        if moves_since_gps >= CFG.gps_every and sync_gps() then
            return true, "gps"
        end
        return true
    end

    local ok, err = attempt()
    if ok then return landed() end
    if err and tostring(err):lower():find("fuel") then return false, "fuel" end

    local has, data = inspect()
    if has and not is_fluid(data) then
        mark_blocked(cell.x, cell.y, cell.z)
        return false, "blocked"
    end

    for _ = 1, CFG.attack_tries do
        if attack_dir(dir, dy) then hits = hits + 1 end
        ok, err = attempt()
        if ok then return landed() end
        if err and tostring(err):lower():find("fuel") then return false, "fuel" end
        has, data = inspect()
        if has and not is_fluid(data) then
            mark_blocked(cell.x, cell.y, cell.z)
            return false, "blocked"
        end
    end
    return false, "entity"
end

local function scan_around()
    local n = 0
    for _ = 1, 4 do
        if turtle.attack() then n = n + 1 end
        if facing then
            turtle.turnRight()
            facing = RIGHT[facing]
        end
    end
    if turtle.attackUp() then n = n + 1 end
    if turtle.attackDown() then n = n + 1 end
    if n > 0 then
        hits = hits + n
        log(("scan: %d hit(s)"):format(n))
    end
    return n
end

local function at(cell)
    return pos and pos.x == cell.x and pos.y == cell.y and pos.z == cell.z
end

local function home_face()
    local d = (home and home.facing) or facing
    if d then face(d) end
end

local function do_drop()
    home_face()
    local kind = peripheral.getType("front")
    if kind ~= "inventory" then
        note("drop: no chest in front")
        send_event("error", "drop: no chest in front")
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
    send_event("drop", text)
end

local function do_refuel()
    home_face()
    local before = fuel()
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
    local text = ("fuel %s -> %s"):format(tostring(before), tostring(fuel()))
    note(text)
    send_event("refuel", text)
end

function set_mode(m, tgt, aft)
    mode, target, after, path = m, tgt, aft, nil
    if m == "hunt" then
        hunt_path, hunt_target = nil, nil
    end
    note("mode: " .. m .. (tgt and (" -> " .. pos_str(tgt)) or ""))
    send_status()
end

local function finish_action()
    local a = after
    after, target, path = nil, nil, nil
    if a == "drop" then
        do_drop()
    elseif a == "refuel" then
        do_refuel()
    end
    mode = "idle"
    send_status()
end

local function pick_waypoint()
    for _ = 1, 8 do
        local x = home.x + math.random(-CFG.radius, CFG.radius)
        local z = home.z + math.random(-CFG.radius, CFG.radius)
        local y = home.y       -- the level it walks at: home.y - 1 is the floor
        if not is_blocked(x, y, z) then
            local path = plan_route(pos, { x = x, y = y, z = z })
            if path and #path > 0 then
                return { x = x, y = y, z = z }, path
            end
        end
    end
end

local function hunt_step()
    if fuel() < CFG.fuel_reserve then
        send_event("low fuel", "fuel " .. tostring(fuel()))
        set_mode("returning", home, "idle")
        return
    end
    if free_slots() <= CFG.slot_margin then
        send_event("inventory full", "free slots " .. free_slots())
        set_mode("returning", home, "idle")
        return
    end
    if not hunt_path or #hunt_path == 0 then
        local cell, path
        -- after a bump, keep the same waypoint: the blocked cell is known now, so
        -- the new route goes around it instead of wandering off to a fresh one
        if hunt_target and not is_blocked(hunt_target.x, hunt_target.y, hunt_target.z) then
            path = plan_route(pos, hunt_target)
            if path and #path > 0 then cell = hunt_target end
        end
        if not cell then
            cell, path = pick_waypoint()
        end
        if not cell then
            send_event("stuck", "no waypoint found")
            set_mode("idle")
            return
        end
        hunt_target, hunt_path = cell, path
    end

    local cell = hunt_path[1]
    local ok, why = step(cell)
    if ok then
        table.remove(hunt_path, 1)
        hunt_moves = hunt_moves + 1
        if why == "gps" then
            hunt_path = nil
        elseif #hunt_path == 0 then
            scan_around()
            hunt_target, hunt_path = nil, nil
        elseif hunt_moves % CFG.scan_every == 0 then
            scan_around()
        end
    elseif why == "blocked" then
        hunt_path = nil
    elseif why == "entity" then
        scan_around()
        hunt_path = nil
    elseif why == "fuel" then
        send_event("low fuel", "out of fuel mid-path")
        set_mode("returning", home, "idle")
    else
        hunt_path = nil
    end
end

local function goto_step()
    if not target then
        set_mode("idle")
        return
    end
    if at(target) then
        finish_action()
        return
    end
    if not path then
        path = plan_route(pos, target)
        if not path then
            send_event("stuck", "no path to " .. pos_str(target))
            set_mode("idle")
            return
        end
    end
    local cell = path[1]
    if not cell then
        finish_action()
        return
    end
    local ok, why = step(cell)
    if ok then
        table.remove(path, 1)
        if why == "gps" then
            path = nil
        elseif #path == 0 then
            finish_action()
        end
    elseif why == "blocked" or why == "entity" or why == "not adjacent" then
        path = nil
    elseif why == "fuel" then
        send_event("low fuel", "out of fuel mid-path")
        set_mode("idle")
    end
end

local function main()
    math.randomseed(((os.epoch and os.epoch("utc")) or math.floor(os.clock() * 1000)) + ID)
    load_state()
    local opened = open_modems()
    note(("melee #%d starting (CFG.facing=%s)"):format(ID, tostring(CFG.facing)))
    if opened == 0 then
        fail("no modem - equip/open a wireless modem first")
    end

    local p
    for _ = 1, 10 do
        p = gps_pos()
        if p then break end
        note("waiting for GPS...")
        os.sleep(2)
    end
    if not p then fail("no GPS fix - check the GPS tower") end
    pos = p

    local forced = normalize_dir(CFG.facing)
    if CFG.facing and not forced then
        note(("warning: CFG.facing %q is not north/south/east/west; ignoring")
            :format(tostring(CFG.facing)))
    end
    local calibrated
    if not forced then
        calibrated = calibrate_facing()
        pos = gps_pos() or pos
    end
    if forced then
        facing = forced
    elseif calibrated then
        facing = calibrated
    end

    -- the turtle is parked on its home spot before melee is started, so the
    -- position it starts on is home. CFG.home_on_start = false keeps the saved
    -- home instead, for a turtle that was restarted away from home.
    if CFG.home_on_start or not home then
        if home and not at(home) then
            note(("home moved %s -> %s"):format(pos_str(home), pos_str(pos)))
        end
        home = { x = pos.x, y = pos.y, z = pos.z }
    end
    -- announce before the facing check so the base can see a turtle with a
    -- bad facing instead of it disappearing silently
    send_hello()

    if not facing then
        send_event("error", ("facing unknown (CFG.facing=%s)"):format(tostring(CFG.facing)))
        fail(("cannot determine facing (CFG.facing=%s); set it to west")
            :format(tostring(CFG.facing)))
    end
    if not home.facing or (home.x == pos.x and home.y == pos.y and home.z == pos.z) then
        home.facing = facing
    end
    save_state(true)

    note(("home %s facing %s (%s) fuel %s"):format(
        pos_str(home), facing,
        forced and "CFG.facing" or (calibrated and "GPS" or "state"),
        tostring(fuel())))
    send_status()
    mode = "idle"
    if CFG.auto_hunt then set_mode("hunt") end

    while true do
        poll(mode == "idle" and 0.2 or 0.05)
        if mode == "hunt" then
            hunt_step()
        elseif mode == "goto" or mode == "returning" then
            goto_step()
        end
        if now() - last_status >= CFG.heartbeat then
            send_status()
        end
        if blocked_dirty and now() - last_save >= 5 then
            save_state(true)
        end
    end
end

local ok, err = pcall(main)
save_state(true)
if not ok then
    note("stopped: " .. tostring(err))
    send_event("error", tostring(err))
end
