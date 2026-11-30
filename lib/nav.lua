-- lib/nav.lua: the fleet's shared GPS navigation.
--
-- Every turtle that has to know where it is, or get somewhere, uses this. It owns
-- the position (dead reckoning, checked against GPS), the facing, the obstacles it
-- has bumped into, the A* planner and the named waypoints. It never digs, it only
-- moves when asked, and every call answers with a reason rather than erroring, so
-- a program cannot end up wandering because something underneath it was wrong.
--
--   local nav = require("lib.nav")
--   nav.init{ role = "melee", facing = "west" }
--   ...
--   nav.tick()                                        -- once per loop
--   local ok, why = nav.go(nav.waypoint("deposit"), { on_step = link.tick })
--
-- init() resets everything, so it is safe even when the shell already has a copy
-- of this module cached from a program that ran before (require caches per shell,
-- and two programs sharing stale state is exactly the sort of thing that makes a
-- turtle behave inexplicably).

_G.turtlenet = _G.turtlenet or {}
if _G.turtlenet.nav then return _G.turtlenet.nav end
local nav = {}
_G.turtlenet.nav = nav

local VERSION = 1

local CFG = {
    role         = "turtle",    -- set by init; used for file names
    facing       = nil,         -- forced facing ("west"); nil = work it out
    state_file   = nil,         -- home + blocked cells; nil = keep in memory
    log_file     = nil,         -- nil = no log file
    gps          = true,
    gps_timeout  = 1,
    gps_tries    = 5,           -- attempts to get a first fix before giving up
    gps_wait     = 2,           -- seconds between those attempts
    gps_max_jump = 2,           -- a fix this far off the tracked cell is a bad fix
    gps_max_refresh = 64,       -- nav.refresh() accepts up to this much
    gps_every    = 8,           -- moves between GPS checks
    home_on_start = true,       -- take the starting position as home
    climb        = 6,           -- highest above home it will fly
    plan_step    = 10,          -- longest leg of a long trip
    plan_margin  = 8,           -- cells A* explores around a leg
    node_limit   = 3000,        -- A* safety cap on expansions
    blocked_cost = 24,          -- what a remembered obstacle adds to a step
    max_blocked  = 512,         -- cells remembered
    settle       = 0,           -- seconds to wait after a move (0 = none)
}

local pos, facing, home = nil, nil, nil
local blocked, blocked_order = {}, {}
local blocked_dirty, last_save = false, 0
local moves_since_gps, moves = 0, 0
local waypoints = {}
local route, route_target = nil, nil
local stopped, note_fn = false, nil

local DIRS = {
    north = { x = 0, z = -1 }, south = { x = 0, z = 1 },
    east = { x = 1, z = 0 }, west = { x = -1, z = 0 },
}
local RIGHT = { north = "east", east = "south", south = "west", west = "north" }
local LEFT = { north = "west", west = "south", south = "east", east = "north" }
local OPPOSITE = { north = "south", south = "north", east = "west", west = "east" }
local SHORT_DIR = { n = "north", s = "south", e = "east", w = "west" }

local function now()
    if os.epoch then return os.epoch("utc") / 1000 end
    return os.clock()
end

local function hhmmss(t)
    local s = math.floor(t or now())
    return ("%02d:%02d:%02d"):format(
        math.floor(s / 3600) % 24, math.floor(s / 60) % 60, s % 60)
end

local function note(line)
    line = tostring(line)
    if note_fn then pcall(note_fn, line) end
    if CFG.log_file then
        pcall(function()
            local h = fs.open(CFG.log_file, "a")
            if h then h.writeLine(hhmmss() .. " " .. line); h.close() end
        end)
    end
end
nav.note = note

local function pos_key(x, y, z) return x .. "," .. y .. "," .. z end
local function pos_str(p)
    if not p then return "?" end
    return ("%d,%d,%d"):format(p.x, p.y, p.z)
end
nav.pos_str = pos_str

local function normalize_dir(d)
    if type(d) ~= "string" then return nil end
    d = d:lower()
    d = SHORT_DIR[d] or d
    if DIRS[d] then return d end
end
nav.normalize_dir = normalize_dir

local function dir_from_delta(dx, dz)
    if dx == 1 and dz == 0 then return "east" end
    if dx == -1 and dz == 0 then return "west" end
    if dx == 0 and dz == 1 then return "south" end
    if dx == 0 and dz == -1 then return "north" end
end
nav.dir_from_delta = dir_from_delta

local function fuel()
    local l = turtle.getFuelLevel()
    if type(l) == "number" then return l end
    return math.huge
end
nav.fuel = fuel

local function free_slots()
    local n = 0
    for slot = 1, 16 do if turtle.getItemCount(slot) == 0 then n = n + 1 end end
    return n
end
nav.free_slots = free_slots
-- ---------------------------------------------------------------------------
-- GPS: a fix, and whether it is worth believing
-- ---------------------------------------------------------------------------
-- The turtle counts every move it makes, so it is a good judge of where it is. A
-- fix that disagrees with that count is a bad reading - a jumpy, offset or
-- ambiguous tower - not a move, and steering by one is what makes a turtle
-- wander: every route would then be drawn from a cell it is not standing in.
--
-- A tower with a *constant* offset is harmless either way: the first fix at init
-- sets our position and home together, so the offset cancels out. A tower that
-- disagrees with us after that is ignored, and reported, and we keep counting.
local gps_state, gps_reason = "unknown", nil    -- unknown | trusted | bad | off
local gps_fixes, gps_bad = 0, 0
local gps_rejected = nil                        -- the fix we refused last time

local function gps_fix()
    if not CFG.gps or not (gps and gps.locate) then return nil end
    local ok, x, y, z = pcall(gps.locate, CFG.gps_timeout)
    if ok and type(x) == "number" and type(y) == "number" and type(z) == "number" then
        return { x = math.floor(x), y = math.floor(y), z = math.floor(z) }
    end
end
nav.gps_fix = gps_fix

local function gps_mark(state, reason)
    if gps_state ~= state then
        gps_state, gps_reason = state, reason
        note(("gps %s: %s"):format(state, reason or "-"))
    end
end

local function refresh()
    local p = gps_fix()
    if not p then
        gps_mark("bad", "no fix")
        return false
    end
    if pos then
        local jump = math.abs(p.x - pos.x) + math.abs(p.y - pos.y) + math.abs(p.z - pos.z)
        if jump > CFG.gps_max_refresh then
            gps_mark("bad", ("off by %d: %s vs %s"):format(jump, pos_str(pos), pos_str(p)))
            return false
        end
    end
    pos = { x = p.x, y = p.y, z = p.z }
    if not home then home = { x = pos.x, y = pos.y, z = pos.z } end
    gps_mark("trusted", nil)
    return true
end
nav.refresh = refresh

-- keep the position the moves imply; take a fix only when it agrees
local function gps_sync()
    moves_since_gps = 0
    if gps_state == "off" then return false end
    local p = gps_fix()
    if not p then
        gps_bad = gps_bad + 1
        gps_mark("bad", "no fix")
        return false
    end
    gps_fixes = gps_fixes + 1
    local jump = math.abs(p.x - pos.x) + math.abs(p.y - pos.y) + math.abs(p.z - pos.z)
    if jump > CFG.gps_max_jump then
        -- A fix that disagrees once is a bad reading. The *same* fix twice is not:
        -- a persistent disagreement means the dead reckoning is what is wrong - a
        -- turn that did not happen, say - and the turtle would otherwise steer off
        -- in the wrong direction forever with a perfectly consistent belief, while
        -- every honest fix is thrown away as noise.
        if gps_rejected and gps_rejected.x == p.x and gps_rejected.y == p.y
            and gps_rejected.z == p.z then
            note(("gps resync %s -> %s: what we counted was wrong, not the tower")
                :format(pos_str(pos), pos_str(p)))
            pos = p
            gps_rejected = nil
            gps_mark("trusted", nil)
            return true
        end
        gps_rejected = p
        gps_bad = gps_bad + 1
        gps_mark("bad", ("off by %d: %s vs %s"):format(jump, pos_str(pos), pos_str(p)))
        return false
    end
    gps_rejected = nil
    gps_mark("trusted", nil)
    if jump > 0 then
        note(("gps correction %s -> %s"):format(pos_str(pos), pos_str(p)))
        pos = p
        return true
    end
    return false
end
nav.gps_sync = gps_sync

-- ---------------------------------------------------------------------------
-- The obstacle map: cells a move was refused by
-- ---------------------------------------------------------------------------
local function mark_blocked(x, y, z)
    local k = pos_key(x, y, z)
    if blocked[k] then return end
    blocked[k] = true
    blocked_order[#blocked_order + 1] = k
    while #blocked_order > CFG.max_blocked do
        blocked[table.remove(blocked_order, 1)] = nil
    end
    blocked_dirty = true
    note("blocked " .. k)
end
nav.mark_blocked = mark_blocked

local function is_blocked(x, y, z) return blocked[pos_key(x, y, z)] == true end
nav.is_blocked = is_blocked
nav.blocked_count = function() return #blocked_order end
nav.clear_blocked = function()
    blocked, blocked_order = {}, {}
    blocked_dirty = true
end

local function save_state(force)
    if not CFG.state_file then return false end
    if not force and not blocked_dirty and now() - last_save < 5 then return false end
    local ok, body = pcall(textutils.serialiseJSON,
        { home = home, blocked = blocked_order })
    if not ok then
        note("state not saved: " .. tostring(body))
        return false
    end
    local wrote = pcall(function()
        local h = fs.open(CFG.state_file, "w")
        if not h then error("cannot write " .. CFG.state_file, 0) end
        h.write(body)
        h.close()
    end)
    if not wrote then note("state not saved: cannot write " .. CFG.state_file) end
    blocked_dirty, last_save = false, now()
    return wrote
end
nav.save_state = save_state

local function load_state()
    if not CFG.state_file or not fs.exists(CFG.state_file) then return false end
    local ok, data = pcall(function()
        local h = fs.open(CFG.state_file, "r")
        if not h then error("cannot read " .. CFG.state_file, 0) end
        local body = h.readAll()
        h.close()
        return textutils.unserialiseJSON(body)
    end)
    if not ok or type(data) ~= "table" then
        note("state file ignored (unreadable): " .. CFG.state_file)
        return false
    end
    if type(data.home) == "table" and tonumber(data.home.x) then
        home = {
            x = math.floor(tonumber(data.home.x)), y = math.floor(tonumber(data.home.y)),
            z = math.floor(tonumber(data.home.z)), facing = normalize_dir(data.home.facing),
        }
    end
    for _, k in ipairs(type(data.blocked) == "table" and data.blocked or {}) do
        if type(k) == "string" and not blocked[k] then
            blocked[k] = true
            blocked_order[#blocked_order + 1] = k
        end
    end
    return true
end
-- ---------------------------------------------------------------------------
-- Facing
-- ---------------------------------------------------------------------------
local function face(dir)
    dir = normalize_dir(dir)
    if not dir then return false, "not a direction: " .. tostring(dir) end
    if not DIRS[facing] then return false, "facing unknown" end
    local guard = 0
    while facing ~= dir and guard < 4 do
        turtle.turnRight()
        facing = RIGHT[facing]
        guard = guard + 1
    end
    return facing == dir
end
nav.face = face

-- Turn the turtle through here: turning it directly would leave our facing stale,
-- and a stale facing makes every route wrong.
local function turn(way)
    if way == "left" then
        turtle.turnLeft()
        facing = LEFT[facing] or facing
    else
        turtle.turnRight()
        facing = RIGHT[facing] or facing
    end
    return facing
end
nav.turn = turn

-- When a solid cell refuses us, look at its neighbours as well: one bump then
-- teaches the planner the whole bit of wall, instead of one cell at a time, so a
-- detour becomes visible immediately. It is only ever told about cells that really
-- are solid, so the memory stays truthful.
local function probe_solid(x, y, z)
    for _, n in ipairs({
        { x + 1, y, z }, { x - 1, y, z }, { x, y, z + 1 }, { x, y, z - 1 },
        { x, y + 1, z }, { x, y - 1, z },
    }) do
        local nx, ny, nz = n[1], n[2], n[3]
        if not is_blocked(nx, ny, nz) then
            local has
            if ny > y then
                has = turtle.inspectUp()
            elseif ny < y then
                has = turtle.inspectDown()
            else
                local dir = dir_from_delta(nx - x, nz - z)
                if dir then
                    face(dir)
                    has = turtle.inspect()
                end
            end
            if has then mark_blocked(nx, ny, nz) end
        end
    end
end
nav.probe_solid = probe_solid

local function at(cell)
    return pos ~= nil and cell ~= nil and pos.x == cell.x and pos.y == cell.y
        and pos.z == cell.z
end
nav.at = at

-- ---------------------------------------------------------------------------
-- A*: walk around obstacles, and only fly when going round costs more
-- ---------------------------------------------------------------------------
local HORIZONTAL, VERTICAL = 1, 3

local function heuristic(ax, ay, az, bx, by, bz)
    return math.abs(ax - bx) + math.abs(az - bz) + math.abs(ay - by) * 2
end

-- A binary heap for the open set. The first version scanned the whole open list for
-- the best node on every expansion - O(n^2), which in the CraftOS VM turns a hard
-- search into tens of seconds of apparent silence. Improving a node pushes it again
-- and the closed-set check skips the stale copy: the usual lazy A*.
local function heap_push(heap, nodes, key)
    local i = #heap + 1
    local f = nodes[key].f
    while i > 1 do
        local up = math.floor(i / 2)
        if nodes[heap[up]].f <= f then break end
        heap[i] = heap[up]
        i = up
    end
    heap[i] = key
end

local function heap_pop(heap, nodes)
    local best = heap[1]
    local last = table.remove(heap)
    local n = #heap
    if n > 0 then
        local i, f = 1, nodes[last].f
        while true do
            local child = i * 2
            if child > n then break end
            if child + 1 <= n and nodes[heap[child + 1]].f < nodes[heap[child]].f then
                child = child + 1
            end
            if nodes[heap[child]].f >= f then break end
            heap[i] = heap[child]
            i = child
        end
        heap[i] = last
    end
    return best
end
-- One A* search, in a box `margin` cells wider than the straight line.
--
-- A remembered obstacle is expensive rather than impassable. A memory can be wrong
-- - the world changed, or the cell was marked while the position was wrong - and
-- treating it as a wall is what reported "no path" from a few blocks away in the
-- open. With a high cost any reasonable detour wins, so a remembered obstacle is
-- only walked through when there is nothing better, and a stale one costs a detour
-- instead of a dead end. With ignore_blocked the memory is disregarded altogether,
-- which is the second try for a start that is completely walled in by memory.
local function search(from, to, margin, ignore_blocked)
    local x0 = math.min(from.x, to.x) - margin
    local x1 = math.max(from.x, to.x) + margin
    local z0 = math.min(from.z, to.z) - margin
    local z1 = math.max(from.z, to.z) + margin
    local y0 = math.max(math.min(from.y, to.y, home.y) - 2, home.y - CFG.climb - 2)
    local y1 = math.min(math.max(from.y, to.y, home.y) + CFG.climb, home.y + CFG.climb + 2)

    local start_key = pos_key(from.x, from.y, from.z)
    local goal_key = pos_key(to.x, to.y, to.z)
    local nodes, heap, closed = {}, {}, {}
    nodes[start_key] = {
        x = from.x, y = from.y, z = from.z, g = 0,
        f = heuristic(from.x, from.y, from.z, to.x, to.y, to.z),
    }
    heap_push(heap, nodes, start_key)

    -- the cap is a safety net, not a limit to design around: the search tries the
    -- remembered map first and then, if that finds nothing, plans again on an empty
    -- one, which is cheap and always has an answer inside the box
    local cap = CFG.node_limit
    local visited = 0

    while #heap > 0 do
        visited = visited + 1
        if visited > cap then return nil end
        local current_key = heap_pop(heap, nodes)
        if not closed[current_key] then
            closed[current_key] = true
            local current = nodes[current_key]

            if current_key == goal_key then
                local out, key = {}, current_key
                while key do
                    local n = nodes[key]
                    if n.parent then table.insert(out, 1, { x = n.x, y = n.y, z = n.z }) end
                    key = n.parent
                end
                return out
            end

            for _, n in ipairs({
                { current.x + 1, current.y, current.z, HORIZONTAL },
                { current.x - 1, current.y, current.z, HORIZONTAL },
                { current.x, current.y, current.z + 1, HORIZONTAL },
                { current.x, current.y, current.z - 1, HORIZONTAL },
                { current.x, current.y + 1, current.z, VERTICAL },
                { current.x, current.y - 1, current.z, VERTICAL },
            }) do
                local nx, ny, nz, cost = n[1], n[2], n[3], n[4]
                if nx >= x0 and nx <= x1 and nz >= z0 and nz <= z1
                    and ny >= y0 and ny <= y1 then
                    local nk = pos_key(nx, ny, nz)
                    if not closed[nk] then
                        local extra = 0
                        if not ignore_blocked and is_blocked(nx, ny, nz) then
                            extra = CFG.blocked_cost
                        end
                        local ng = current.g + cost + extra
                        local node = nodes[nk]
                        if not node then
                            node = { x = nx, y = ny, z = nz, g = ng, parent = current_key }
                            node.f = ng + heuristic(nx, ny, nz, to.x, to.y, to.z)
                            nodes[nk] = node
                            heap_push(heap, nodes, nk)
                        elseif ng < node.g then
                            node.g = ng
                            node.parent = current_key
                            node.f = ng + heuristic(nx, ny, nz, to.x, to.y, to.z)
                            heap_push(heap, nodes, nk)
                        end
                    end
                end
            end
        end
    end
    return nil
end
-- What we remember, then - if even that finds nothing, which means the start is
-- walled in by memory - the same search ignoring the memory entirely. It cannot
-- report "no path" for somewhere it could walk to.
local function plan_path(from, to)
    if not (from and to and home) then return nil end
    if from.x == to.x and from.y == to.y and from.z == to.z then return {} end
    if to.y < home.y - CFG.climb - 2 or to.y > home.y + CFG.climb + 2 then return nil end
    local path = search(from, to, CFG.plan_margin, false)
    if path then return path end
    return search(from, to, CFG.plan_margin, true)
end
nav.plan_path = plan_path



local function plan_route(from, to)
    if not (from and to) then return nil end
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
nav.plan_route = plan_route

-- ---------------------------------------------------------------------------
-- One move
-- ---------------------------------------------------------------------------
local hits = 0
nav.hits = function() return hits end
nav.add_hits = function(n) hits = hits + (n or 1) end

local function attack_dir(dir, dy)
    if dy and dy ~= 0 then
        if dy > 0 then return turtle.attackUp() end
        return turtle.attackDown()
    end
    if dir then face(dir) end
    return turtle.attack()
end

-- Move into one adjacent cell. A solid cell is remembered; air that still refuses
-- the move has something alive in it, so hit it and try again. Returns true (and
-- "gps" when the fix disagreed with us and the route should be redrawn), or false
-- and one of "not adjacent", "no fuel", "blocked", "entity".
local function step(cell)
    if not (pos and cell) then return false, "no position" end
    local dx, dy, dz = cell.x - pos.x, cell.y - pos.y, cell.z - pos.z
    if math.abs(dx) + math.abs(dy) + math.abs(dz) ~= 1 then return false, "not adjacent" end
    local dir = dir_from_delta(dx, dz)

    local function attempt()
        if dy > 0 then return turtle.up() end
        if dy < 0 then return turtle.down() end
        face(dir)
        return turtle.forward()
    end
    local function look()
        if dy > 0 then return turtle.inspectUp() end
        if dy < 0 then return turtle.inspectDown() end
        face(dir)
        return turtle.inspect()
    end
    local function arrival()
        pos = { x = cell.x, y = cell.y, z = cell.z }
        moves = moves + 1
        moves_since_gps = moves_since_gps + 1
        if moves_since_gps >= CFG.gps_every and gps_sync() then return true, "gps" end
        return true
    end

    local ok, err = attempt()
    if ok then return arrival() end
    if err and tostring(err):lower():find("fuel") then return false, "no fuel" end

    if look() then
        mark_blocked(cell.x, cell.y, cell.z)
        probe_solid(cell.x, cell.y, cell.z)
        return false, "blocked"
    end
    for _ = 1, 6 do
        if attack_dir(dir, dy) then hits = hits + 1 end
        ok, err = attempt()
        if ok then return arrival() end
        if err and tostring(err):lower():find("fuel") then return false, "no fuel" end
        if look() then
            mark_blocked(cell.x, cell.y, cell.z)
            probe_solid(cell.x, cell.y, cell.z)
            return false, "blocked"
        end
    end
    return false, "entity"
end
nav.step = step

-- A single move, retrying once if the route it came from is now wrong. Returns
-- true, "gps" (the position was corrected: redraw the route), false + a reason.
local function try_step(cell)
    local ok, why = step(cell)
    if not ok and why == "blocked" then
        -- the cell we are standing on was planned against stale information; try
        -- once more, and let the caller redraw if it still refuses
        ok, why = step(cell)
    end
    return ok, why
end
nav.try_step = try_step
-- ---------------------------------------------------------------------------
-- Routes: a plan you walk a step at a time, so the caller keeps its own loop
-- ---------------------------------------------------------------------------
local function begin_route(target)
    if not (pos and target and target.x) then return false, "no target" end
    route_target, stopped = target, false
    if at(target) then
        route = {}
        return true
    end
    route = plan_route(pos, target)
    if not route then
        route_target = nil
        return false, "no path to " .. pos_str(target)
    end
    return true
end
nav.begin_route = begin_route
nav.has_route = function() return route ~= nil end
nav.route_target = function() return route_target end
nav.stop = function() stopped = true end
nav.stopped = function() return stopped end

local function abort_route(reason)
    route, route_target = nil, nil
    return false, reason or "stopped"
end
nav.abort_route = abort_route

-- one move of the current route: "moving", "arrived", or false + a reason
local function route_step()
    if not route then return false, "no route" end
    if stopped then return abort_route("stopped") end
    if #route == 0 then route, route_target = nil, nil; return "arrived" end

    local ok, why = try_step(route[1])
    if ok then
        table.remove(route, 1)
        if why == "gps" then
            -- the fix corrected where we are, so the rest of the route was drawn
            -- from the wrong cell: redraw it from where we actually are
            local t = route_target
            route = t and plan_route(pos, t)
            if not route then return abort_route("no path to " .. pos_str(t)) end
        end
        if #route == 0 then route, route_target = nil, nil; return "arrived" end
        return "moving"
    end

    if why == "gps" then return "moving" end
    if why == "blocked" or why == "entity" or why == "not adjacent" then
        -- the world changed under us: redraw around the cell we just learned about
        local t = route_target
        route = t and plan_route(pos, t)
        if route then return "moving" end
        return abort_route("no path to " .. pos_str(t))
    end
    return abort_route(why)                 -- "no fuel", "stopped", ...
end
nav.route_step = route_step

-- Walk all the way there. `on_step` runs between moves so the caller can keep
-- answering its base (pass link.tick): a turtle is never unreachable for long.
-- Returns true, or false and a reason ("no path", "no fuel", "stopped").
local function go(target, opts)
    opts = opts or {}
    local ok, why = begin_route(target)
    if not ok then return false, why end
    for _ = 1, 8192 do
        if opts.on_step then pcall(opts.on_step) end
        local res, reason = route_step()
        if res == "arrived" then return true end
        if res == false then return false, reason end
    end
    return abort_route("route too long")
end
nav.go = go

-- ---------------------------------------------------------------------------
-- Home and named waypoints
-- ---------------------------------------------------------------------------
nav.home = function() return home end
nav.set_home = function(t)
    if not (t and t.x) then return false, "no position" end
    home = { x = t.x, y = t.y, z = t.z, facing = normalize_dir(t.facing) or facing }
    save_state(true)
    note("home set to " .. pos_str(home))
    return true
end
nav.set_waypoints = function(t)
    waypoints = type(t) == "table" and t or {}
end
nav.waypoints = function() return waypoints end
nav.waypoint = function(name)
    if name == "home" then return home end
    local w = waypoints[name]
    if type(w) == "table" and w.x then
        return { x = w.x, y = w.y, z = w.z }
    end
    return home                        -- an unknown name falls back to home
end
-- ---------------------------------------------------------------------------
-- init, and the status the base asks for
-- ---------------------------------------------------------------------------
-- GPS knows where we are but not which way we face: step one cell, look again,
-- and the delta is the facing. It tries backwards too, so a chest in front is ok.
local function calibrate_facing()
    local p0 = gps_fix()
    if not p0 then return nil end
    if turtle.forward() then
        local p1 = gps_fix()
        turtle.back()
        if p1 then return dir_from_delta(p1.x - p0.x, p1.z - p0.z) end
    elseif turtle.back() then
        local p1 = gps_fix()
        turtle.forward()
        if p1 then
            local d = dir_from_delta(p1.x - p0.x, p1.z - p0.z)
            return d and OPPOSITE[d]
        end
    end
end

local function inventory()
    local n = 0
    for slot = 1, 16 do n = n + turtle.getItemCount(slot) end
    return n
end

local function init(opts)
    opts = opts or {}
    for k, v in pairs(opts) do CFG[k] = v end

    -- reset everything: require() caches per shell, so a program that runs after
    -- another can be handed this same table with the last one's state still in it
    pos, facing, home = nil, nil, nil
    blocked, blocked_order = {}, {}
    blocked_dirty, last_save = false, 0
    moves, moves_since_gps, hits = 0, 0, 0
    route, route_target, stopped = nil, nil, false
    waypoints = type(opts.waypoints) == "table" and opts.waypoints or {}
    gps_state, gps_reason, gps_fixes, gps_bad = "unknown", nil, 0, 0
    note_fn = opts.note
    if not CFG.gps then gps_state = "off" end

    local saved_home
    if CFG.state_file then
        load_state()
        saved_home = home
    end

    local p = opts.pos
    if not p and gps_state ~= "off" then
        for _ = 1, CFG.gps_tries do
            p = gps_fix()
            if p then break end
            note("waiting for GPS...")
            os.sleep(CFG.gps_wait)
        end
    end
    if not p then
        if gps_state == "off" then
            return false, "GPS is switched off, so init needs a starting pos = {x,y,z}"
        end
        return false, "no GPS fix - check the tower (gps.locate should give a position)"
    end
    pos = { x = math.floor(p.x), y = math.floor(p.y), z = math.floor(p.z) }
    if gps_state ~= "off" then gps_mark("trusted", nil) end

    local forced = normalize_dir(CFG.facing)
    if forced then
        facing = forced
    else
        facing = calibrate_facing()
        local again = gps_fix()
        if again then pos = again end
    end
    if not facing then
        return false, 'cannot work out which way it faces - set the facing to "west" '
            .. "in the program's config"
    end

    if CFG.home_on_start ~= false or not home then
        home = { x = pos.x, y = pos.y, z = pos.z }
        if saved_home then
            local d = math.abs(saved_home.x - pos.x) + math.abs(saved_home.y - pos.y)
                + math.abs(saved_home.z - pos.z)
            if d > 0 then
                note(("home moved %s -> %s"):format(pos_str(saved_home), pos_str(home)))
                if d >= 8 then
                    note(("note: started %d blocks from the saved home - a turtle is"):format(d))
                    note("      meant to be parked on its home spot before it starts")
                end
            end
        end
    end
    if not home.facing then home.facing = facing end
    save_state(true)
    note(("nav ready: %s facing %s, gps %s, home %s")
        :format(pos_str(pos), facing, gps_state, pos_str(home)))
    return true
end
nav.init = init

local function tick()
    if blocked_dirty then save_state() end
    return true
end
nav.tick = tick

nav.pos = function() return pos end
nav.facing = function() return facing end
nav.moves = function() return moves end
nav.gps_state = function() return gps_state end
nav.gps_reason = function() return gps_reason end
nav.gps_counts = function() return gps_fixes, gps_bad end

-- the fields the base wants. pos and home are separate tables on purpose: the same
-- table twice is a "repeated entry", which is JSON the base cannot write out
local function report()
    local r = {
        facing = facing, fuel = fuel(), hits = hits, inv = inventory(),
        blocked = #blocked_order, gps = gps_state == "trusted",
    }
    if pos then r.pos = { x = pos.x, y = pos.y, z = pos.z } end
    if home then r.home = { x = home.x, y = home.y, z = home.z } end
    return r
end
nav.report = report

-- a plain list of findings for a human, each "ok" / "info" / "warn" / "bad"
local function selfcheck()
    local out = {}
    local function add(level, text) out[#out + 1] = { level = level, text = text } end
    if pos then
        add("ok", ("position %s, facing %s"):format(pos_str(pos), tostring(facing)))
    else
        add("bad", "no position yet")
    end
    if home then add("info", ("home %s facing %s"):format(pos_str(home), tostring(home.facing))) end
    if gps_state == "off" then
        add("info", "GPS switched off (init{gps=false})")
    elseif gps_state == "trusted" then
        add("ok", ("GPS trusted (%d good fixes, %d bad)"):format(gps_fixes, gps_bad))
    elseif gps_state == "unknown" then
        add("warn", "no GPS fix yet")
    else
        add("bad", "GPS not trusted: " .. tostring(gps_reason))
        add("info", "the tower is offset or jumpy - check each gps host's x y z")
    end
    if #blocked_order > 0 then
        add("info", ("%d cells remembered as blocked (clearmap forgets them)")
            :format(#blocked_order))
    end
    if not turtle.inspectDown() then
        add("warn", "nothing under the turtle - if it is parked on the floor, its y is wrong")
    end
    return out
end
nav.selfcheck = selfcheck

return nav





