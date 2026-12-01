-- controller.lua: base station for a ComputerCraft turtle fleet.
--
-- Hardware: a computer with a wireless modem (and optionally a wired modem),
-- two monitors, two speakers, a redstone relay, a disk drive and a printer.
-- Everything is optional except a modem; the program adapts to what is present.
--
-- Turtles run melee.lua (or another program speaking the same protocol) and
-- link automatically. The terminal is the command console; the monitors show
-- the fleet and the event log. The disk drive keeps a backup of the registry.
--
--   sync controller
--   controller
--
-- Commands: help, list, select <id|name>, hunt [id], home [id], stop [id],
-- status [id], goto <x y z|point> [id], point <name> [x y z], points,
-- unpoint <name>, map on|off|survey, surveys, sethome [id], drop [id],
-- refuel [id], clearmap [id], fuel [id], levels [id], scan, relay <side>
-- on|off|status, report, sound <name>, save, load, clear, quit.

local PROTOCOL = "turtlenet"
local VERSION = 1
local BASE_ID = os.getComputerID()

local CFG = {
    token         = "turtlenet", -- must match melee.lua on every turtle
    refresh       = 1.0,         -- seconds between redraws and heartbeat checks
    offline_after = 30,          -- seconds without a message before "offline"
    log_max       = 120,         -- events kept in memory / shown in reports
    console_max   = 12,          -- command results kept on the terminal
    monitor_scale = 0.5,         -- text scale on the monitors
    save_every    = 15,          -- seconds between automatic saves
    data_file     = "controller-data.json",
    alarm_fuel    = 100,         -- low-fuel warning threshold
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

local function age_str(secs)
    if not secs then return "?" end
    if secs < 0 then secs = 0 end
    if secs < 60 then return ("%ds"):format(math.floor(secs)) end
    if secs < 3600 then return ("%dm"):format(math.floor(secs / 60)) end
    return ("%dh"):format(math.floor(secs / 3600))
end

local points, point_order = {}, {}      -- named places: the map draws them, and
local second_view = "log"               -- goto can name them. "log" or "map".
local surveys, last_survey = {}, nil    -- surveys the fleet has reported
local survey_view = { name = nil, top = 1, left = 1 }

local function pos_str(p)
    if not p or not p.x then return "?" end
    return ("%d,%d,%d"):format(p.x, p.y, p.z)
end

-- named places: "point deposit" with the selected turtle parked there records its
-- position, and "goto deposit" sends any turtle to it later
local function set_point(name, p)
    name = tostring(name or ""):lower()
    if name == "" or not (p and p.x) then return nil end
    if not points[name] then point_order[#point_order + 1] = name end
    points[name] = { x = math.floor(p.x), y = math.floor(p.y), z = math.floor(p.z) }
    return points[name]
end

local function drop_point(name)
    name = tostring(name or ""):lower()
    if not points[name] then return false end
    points[name] = nil
    for i, n in ipairs(point_order) do
        if n == name then table.remove(point_order, i) break end
    end
    return true
end

local function find_point(name)
    if not name then return nil end
    return points[tostring(name):lower()]
end

local function short(text, width)
    text = tostring(text)
    if #text > width then return text:sub(1, width) end
    return text
end

local function paint(target, colour)
    if colour then pcall(target.setTextColour, colour) end
end

-- Draw one line, but only when it has actually changed. A busy base used to clear
-- and rewrite both monitors on every message and every second, and a full repaint
-- is what reads as a flicker. Each target keeps the last line it was given.
local function draw_line(entry, y, colour, text)
    entry.drawn = entry.drawn or {}
    text = short(text or "", entry.w)
    if entry.drawn[y] == text then return end
    local mon, old = entry.mon, entry.drawn[y]
    entry.drawn[y] = text
    mon.setCursorPos(1, y)
    if colour then paint(mon, colour) end
    if old and #old > #text then
        mon.write(text .. string.rep(" ", #old - #text))   -- wipe what was there
    else
        mon.write(text)
    end
    if colour then paint(mon, colors.white) end
end

-- Everything must be written again: the first draw, or after a resize.
local function reset_target(entry)
    entry.mon.clear()
    entry.drawn = {}
end

-- Monitors are touch screens only when they are advanced ones: those report
-- colour, plain monitors do not. Used so we never draw buttons nobody can press.
local function touch_capable(entry)
    if type(entry.mon.isColour) ~= "function" then return false end
    local ok, colour = pcall(entry.mon.isColour)
    return ok and colour == true
end

-- The header has to fit the monitor: a single block at scale 0.5 is only 15
-- characters wide, so fall back to shorter titles rather than cut one mid-word.
local function status_title(width)
    local names = {
        ("TURTLE FLEET  base #%d"):format(BASE_ID),
        ("TURTLE FLEET #%d"):format(BASE_ID),
        ("FLEET #%d"):format(BASE_ID),
        "TURTLE FLEET",
        "FLEET",
    }
    for _, text in ipairs(names) do
        if #text <= width then return text end
    end
    return "FLEET"
end

local monitors, speakers = {}, {}
local relay, printer, drive
local modem_sides = {}

local function discover()
    monitors, speakers, modem_sides = {}, {}, {}
    relay, printer, drive = nil, nil, nil
    for _, name in ipairs(peripheral.getNames()) do
        local kind = peripheral.getType(name)
        if kind == "monitor" then
            local mon = peripheral.wrap(name)
            local w, h = mon.getSize()
            monitors[#monitors + 1] = { name = name, mon = mon, w = w, h = h }
        elseif kind == "speaker" then
            speakers[#speakers + 1] = peripheral.wrap(name)
        elseif kind == "redstone_relay" and not relay then
            relay = peripheral.wrap(name)
        elseif kind == "printer" and not printer then
            printer = peripheral.wrap(name)
        elseif kind == "drive" and not drive then
            drive = peripheral.wrap(name)
        elseif kind == "modem" then
            modem_sides[#modem_sides + 1] = name
        end
    end
    -- biggest first; equal sizes keep a stable order so the two monitors do not
    -- swap which one is the fleet and which is the log between restarts
    table.sort(monitors, function(a, b)
        local area_a, area_b = a.w * a.h, b.w * b.h
        if area_a ~= area_b then return area_a > area_b end
        return a.name < b.name
    end)
    for _, m in ipairs(monitors) do
        pcall(m.mon.setTextScale, CFG.monitor_scale)
        m.w, m.h = m.mon.getSize()
        m.drawn = nil            -- a resize wipes it: the next draw rewrites all
    end
end

local turtles, selected = {}, nil
local events, console = {}, {}
local input = ""
local dirty, last_save = false, 0
local say, draw_all, draw_term, execute

local function log_event(text, colour)
    events[#events + 1] = { at = now(), text = tostring(text), colour = colour }
    while #events > CFG.log_max do table.remove(events, 1) end
    dirty = true
end

local function play(name, volume, pitch)
    if not name then return end
    for _, speaker in ipairs(speakers) do
        pcall(speaker.playSound, name, volume or 1, pitch or 1)
    end
end

local function cue(kind)
    if kind == "linked" then
        play("minecraft:block.note_block.pling", 1, 1.5)
    elseif kind == "click" then
        play("minecraft:ui.button.click", 0.5, 1)
    elseif kind == "lowfuel" then
        play("minecraft:block.note_block.bass", 1, 0.7)
    elseif kind == "fuel" then
        play("minecraft:block.note_block.pling", 0.8, 1.2)
    elseif kind == "offline" then
        play("minecraft:block.note_block.bass", 1, 0.5)
    elseif kind == "event" then
        play("minecraft:block.note_block.hat", 0.6, 1.2)
    end
end

local function turtle_ids()
    local ids = {}
    for id in pairs(turtles) do ids[#ids + 1] = id end
    table.sort(ids)
    return ids
end

local function is_online(t)
    return not t.offline and now() - t.last_seen <= CFG.offline_after
end

local function online_count()
    local n = 0
    for _, t in pairs(turtles) do
        if is_online(t) then n = n + 1 end
    end
    return n
end

-- a turtle's name is its nametag, sent as msg.name; nil when it has none
local function name_of(t)
    local n = t and t.name
    if type(n) == "string" and n ~= "" then return n end
end

-- what to print for a turtle: its name, or #id when it has no nametag
local function label_of(id, t)
    return name_of(t or turtles[id]) or ("#" .. tostring(id))
end

-- a command argument may be an id, a name, or an unambiguous name prefix
local function resolve_turtle(arg)
    if arg == nil or arg == "" then return selected end
    local id = tonumber(arg)
    if id and turtles[id] then return id end
    local want = tostring(arg):lower()
    local hit, ambiguous
    for _, tid in ipairs(turtle_ids()) do
        local name = name_of(turtles[tid])
        if name then
            local lower = name:lower()
            if lower == want then return tid end
            if lower:sub(1, #want) == want then
                if hit then ambiguous = true end
                hit = tid
            end
        end
    end
    if ambiguous then return nil, "more than one turtle matches " .. tostring(arg) end
    return hit
end

local function target_of(arg)
    local id, err = resolve_turtle(arg)
    if not id then
        if err then fail(err) end
        fail(arg and ("no turtle matches " .. tostring(arg)) or "select a turtle first")
    end
    local t = turtles[id]
    if not t then fail("no turtle #" .. tostring(id)) end
    return t
end

local function snapshot()
    local data = { selected = selected, turtles = {}, points = points,
        second_view = second_view }
    for id, t in pairs(turtles) do
        data.turtles[tostring(id)] = {
            id = id, role = t.role, name = t.name, state = t.state,
            pos = t.pos, home = t.home, facing = t.facing, fuel = t.fuel,
            hits = t.hits, inv = t.inv, blocked = t.blocked, gps = t.gps,
            stations = t.stations,
            last_event = t.last_event, last_seen = t.last_seen,
        }
    end
    return data
end

local function write_file(path, body)
    local ok, handle = pcall(fs.open, path, "w")
    if not ok or not handle then return false end
    handle.write(body)
    handle.close()
    return true
end

local function read_file(path)
    if not fs.exists(path) then return nil end
    local handle = fs.open(path, "r")
    if not handle then return nil end
    local body = handle.readAll()
    handle.close()
    return body
end

local function disk_path()
    if not drive then return nil end
    local ok, mount = pcall(drive.getMountPath)
    if not ok or not mount then return nil end
    return fs.combine(mount, CFG.data_file)
end

local function save_state(quiet)
    -- a malformed field from one turtle must not take the base down with it
    local serialised, body = pcall(textutils.serialiseJSON, snapshot())
    if not serialised then
        say("state not saved: " .. tostring(body))
        return
    end
    local saved = write_file(CFG.data_file, body)
    local path = disk_path()
    if path then saved = write_file(path, body) or saved end
    last_save = now()
    dirty = false
    if not quiet then
        say(saved and "state saved" or "state saved locally (no writable disk)")
    end
end

local function load_state()
    local body = read_file(CFG.data_file)
    if not body then
        local path = disk_path()
        if path then body = read_file(path) end
    end
    if not body then return false end
    local ok, data = pcall(textutils.unserialiseJSON, body)
    if not ok or type(data) ~= "table" then return false end
    for key, t in pairs(data.turtles or {}) do
        local id = tonumber(key) or t.id
        if id and id == math.floor(id) then
            t.id = id
            t.offline = true
            t.last_seen = 0
            turtles[id] = t
        end
    end
    if type(data.points) == "table" then
        for name, p in pairs(data.points) do
            if type(p) == "table" and tonumber(p.x) then set_point(name, p) end
        end
    end
    if data.second_view == "map" then second_view = "map" end
    selected = tonumber(data.selected)
    if selected and not turtles[selected] then selected = nil end
    return true
end

local function open_modems()
    local opened = 0
    for _, side in ipairs(modem_sides) do
        if pcall(rednet.open, side) then opened = opened + 1 end
    end
    return opened
end

local hitboxes = {}

local function fleet_info(width)
    local online, total = online_count(), #turtle_ids()
    if selected then
        local named = ("on %d/%d  sel %s"):format(online, total, label_of(selected))
        if #named <= width then return named end          -- a name if it fits...
    end
    return ("on %d/%d  sel %s"):format(online, total,   -- ...otherwise the id
        selected and ("#" .. selected) or "-")
end

-- The fleet is a table: one column per field, each as wide as its widest cell,
-- under a header row. The least important columns are dropped until the table
-- fits the monitor, so the words line up instead of being packed together, and a
-- narrow monitor just shows fewer columns. The role is not shown - a turtle's
-- nametag is a better handle than its role.
local FLEET_COLUMNS = {
    { key = "name",  head = "NAME",  min = 4 },
    { key = "state", head = "STATE", min = 4 },
    { key = "fuel",  head = "FUEL",  min = 3 },
    { key = "pos",   head = "POS",   min = 3 },
    { key = "hits",  head = "HITS",  min = 2 },
    { key = "age",   head = "AGE",   min = 2 },
}

local function fleet_cell(key, t, id, online)
    if key == "name" then return label_of(id, t) end
    if key == "state" then return online and tostring(t.state or "?") or "OFF" end
    if key == "fuel" then return tostring(t.fuel or "?") end
    if key == "pos" then return pos_str(t.pos) end
    if key == "hits" then return tostring(tonumber(t.hits) or 0) end
    if key == "age" then return online and age_str(now() - t.last_seen) or "-" end
    return ""
end

local FLEET_GAP_MIN, FLEET_GAP_MAX = 1, 8

-- the rendered length of a table row
local function fleet_width(columns, gap)
    local total = 2                                     -- the marker and its space
    for _, column in ipairs(columns) do total = total + column.width end
    return total + math.max(0, #columns - 1) * gap
end

-- the columns that fit, each as wide as its widest cell, plus the gutter to use
local function fleet_layout(ids, width)
    local show_hits = false
    for _, id in ipairs(ids) do
        if (tonumber(turtles[id].hits) or 0) > 0 then show_hits = true end
    end

    local columns = {}
    for _, column in ipairs(FLEET_COLUMNS) do
        if column.key ~= "hits" or show_hits then
            local w = #column.head
            for _, id in ipairs(ids) do
                local t = turtles[id]
                w = math.max(w, #fleet_cell(column.key, t, id, is_online(t)))
            end
            columns[#columns + 1] = {
                key = column.key, head = column.head,
                min = column.min, width = math.max(column.min, w),
            }
        end
    end

    -- drop the least important column - or shrink the last one into the space
    -- left - until the table fits the monitor with a plain gutter
    while #columns > 1 and fleet_width(columns, FLEET_GAP_MIN) > width do
        local last = columns[#columns]
        local room = width - fleet_width(columns, FLEET_GAP_MIN) + last.width
        if room >= math.max(last.min, 5) then
            last.width = room
            break
        end
        table.remove(columns)
    end

    -- then spend whatever is left over on the gutter, so a wall of screens reads
    -- as spread out instead of crammed over to the left
    local gap = FLEET_GAP_MIN
    if #columns > 1 then
        local content = 2
        for _, column in ipairs(columns) do content = content + column.width end
        gap = math.max(FLEET_GAP_MIN,
            math.min(FLEET_GAP_MAX, math.floor((width - content) / (#columns - 1))))
    end
    return columns, gap
end

-- cells padded to their column width and joined with the gutter
local function fleet_text(columns, gap, marker, cells)
    local parts = {}
    for i, column in ipairs(columns) do
        local text = short(cells[i] or "", column.width)
        parts[i] = text .. string.rep(" ", column.width - #text)
    end
    local line = marker .. " " .. table.concat(parts, string.rep(" ", gap))
    return (line:gsub("%s+$", ""))
end

local function fleet_rows(entry, y0, y1, hits)
    local width = entry.w
    local ids = turtle_ids()
    local columns, gap = {}, FLEET_GAP_MIN
    if #ids > 0 then columns, gap = fleet_layout(ids, width) end
    local y = y0

    if #columns > 0 and y <= y1 then                -- the header row
        local heads = {}
        for i, column in ipairs(columns) do heads[i] = column.head end
        draw_line(entry, y, colors.lightGray, fleet_text(columns, gap, " ", heads))
        y = y + 1
    end

    for _, id in ipairs(ids) do
        if y > y1 then break end
        local t = turtles[id]
        local online = is_online(t)
        local cells = {}
        for i, column in ipairs(columns) do
            cells[i] = fleet_cell(column.key, t, id, online)
        end
        local chosen = selected == id
        draw_line(entry, y,
            online and (chosen and colors.yellow or colors.white) or colors.red,
            fleet_text(columns, gap, chosen and ">" or " ", cells))
        hits[#hits + 1] = { y = y, id = id }
        y = y + 1
    end

    -- blank the rest of the table so a turtle that went away leaves nothing behind
    while y <= y1 and entry.drawn[y] do
        draw_line(entry, y, colors.white, "")
        y = y + 1
    end

    if #ids == 0 then
        draw_line(entry, y0, colors.lightGray, width >= 42
            and "no turtles yet - start melee.lua on a turtle" or "no turtles yet")
    end
end

local function log_rows(entry, y0, y1)
    local y = y0
    local first = math.max(1, #events - (y1 - y0 + 1) + 1)
    for i = first, #events do
        if y > y1 then break end
        local e = events[i]
        draw_line(entry, y, e.colour or colors.white, e.text)
        y = y + 1
    end
    while y <= y1 and entry.drawn[y] do
        draw_line(entry, y, colors.white, "")
        y = y + 1
    end
    if #events == 0 then draw_line(entry, y0, colors.lightGray, "no events yet") end
end

local function draw_status(entry)
    local w, h = entry.w, entry.h
    if not entry.drawn then reset_target(entry) end
    draw_line(entry, 1, colors.cyan, status_title(w))
    draw_line(entry, 2, colors.lightGray, fleet_info(w))

    local touch = touch_capable(entry)
    local hits = {}
    -- keep the bottom row free for the button strip on a touch screen
    fleet_rows(entry, 3, touch and math.max(3, h - 1) or h, hits)

    local buttons = {}
    if touch then
        local labels = {
            { "HUNT", "hunt" }, { "HOME", "home" }, { "STOP", "stop" },
            { "FUEL", "fuel" }, { "STATUS", "status" }, { "SCAN", "scan" },
        }
        local parts, x = {}, 1
        for _, b in ipairs(labels) do
            local text = "[" .. b[1] .. "]"
            if x + #text - 1 > w then break end
            parts[#parts + 1] = text
            buttons[#buttons + 1] = { x1 = x, x2 = x + #text - 1, y = h, action = b[2] }
            x = x + #text + 1
        end
        draw_line(entry, h, colors.lime, table.concat(parts, " "))
    end
    hitboxes[entry.name] = { rows = touch and hits or {}, buttons = buttons }
end

local function draw_events(entry)
    if not entry.drawn then reset_target(entry) end
    draw_line(entry, 1, colors.cyan, "EVENTS")
    log_rows(entry, 2, entry.h)
    hitboxes[entry.name] = { rows = {}, buttons = {} }
end

-- ---- the map ---------------------------------------------------------------
-- Everything known about the base, to scale: every turtle's position and every
-- named point. The scale is picked so it all fits, and the aspect is roughly
-- square (a character cell is taller than it is wide, so a row covers twice as
-- many blocks as a column).
local function map_bounds()
    local x0, x1, z0, z1
    local function see(p)
        if not (p and p.x) then return end
        x0 = math.min(x0 or p.x, p.x)
        x1 = math.max(x1 or p.x, p.x)
        z0 = math.min(z0 or p.z, p.z)
        z1 = math.max(z1 or p.z, p.z)
    end
    for _, id in ipairs(turtle_ids()) do
        local t = turtles[id]
        see(t.pos)
        see(t.home)
    end
    for _, name in ipairs(point_order) do see(points[name]) end
    if not x0 then return nil end
    local pad = 8
    x0, x1, z0, z1 = x0 - pad, x1 + pad, z0 - pad, z1 + pad
    if x1 - x0 < pad * 2 then x0, x1 = x0 - pad, x1 + pad end
    if z1 - z0 < pad * 2 then z0, z1 = z0 - pad, z1 + pad end
    return x0, x1, z0, z1
end

local function map_scale(span_x, span_z, cols, rows)
    local step = 1
    while math.ceil(span_x / step) > cols or math.ceil(span_z / (step * 2)) > rows do
        step = step + 1
    end
    return step
end

local function draw_map(entry)
    if not entry.drawn then reset_target(entry) end
    local w, h = entry.w, entry.h
    local x0, x1, z0, z1 = map_bounds()
    if not x0 then
        draw_line(entry, 1, colors.cyan, "MAP")
        draw_line(entry, 2, colors.lightGray, "no positions yet - start a turtle")
        return
    end

    local rows = math.max(3, h - 2)
    local step = map_scale(x1 - x0, z1 - z0, w, rows)
    local step_z = step * 2
    draw_line(entry, 1, colors.cyan,
        ("MAP  x %d..%d  z %d..%d  one char = %d x %d blocks")
            :format(x0, x1, z0, z1, step, step_z))

    local marks, legend = {}, {}
    local function put(p, ch)
        local col = math.floor((p.x - x0) / step)
        local row = math.floor((p.z - z0) / step_z)
        if col >= 0 and col < w and row >= 0 and row < rows then
            marks[#marks + 1] = { col = col, row = row, ch = ch }
        end
    end
    for i, id in ipairs(turtle_ids()) do
        local t = turtles[id]
        if t.pos and t.pos.x then
            local ch = ("%X"):format(i)      -- 1..9, then A, B, ...
            put(t.pos, ch)
            legend[#legend + 1] = ch .. " " .. label_of(id, t)
        end
    end
    for _, name in ipairs(point_order) do
        put(points[name], "+")
        legend[#legend + 1] = "+ " .. name
    end

    local by_row = {}
    for _, m in ipairs(marks) do
        by_row[m.row] = by_row[m.row] or {}
        by_row[m.row][#by_row[m.row] + 1] = m
    end
    local empty = (string.rep(" ", w):gsub("%s+$", ""))
    for row = 0, rows - 1 do
        local line = empty
        local here = by_row[row]
        if here then
            local chars = {}
            for col = 1, w do chars[col] = " " end
            for _, m in ipairs(here) do chars[m.col + 1] = m.ch end
            line = (table.concat(chars):gsub("%s+$", ""))
        end
        draw_line(entry, row + 2, colors.white, line)
    end

    draw_line(entry, h, colors.lightGray, table.concat(legend, "  "))
    hitboxes[entry.name] = {
        rows = {}, buttons = {},
        map = { x0 = x0, z0 = z0, step = step, step_z = step_z,
                top = 2, left = 1, rows = rows, cols = w },
    }
end

-- ---- a survey view ---------------------------------------------------------
-- A surveyor reports the map it recorded (lib/scan.lua). That is usually wider and
-- taller than a monitor, so the base shows a window of it, which "map survey
-- <name> [top row] [left column]" moves around.
local function draw_survey(entry)
    if not entry.drawn then reset_target(entry) end
    local w, h = entry.w, entry.h
    local name = survey_view.name or last_survey
    local s = name and surveys[name]
    if not s then
        draw_line(entry, 1, colors.cyan, "SURVEY")
        draw_line(entry, 2, colors.lightGray, "no survey yet - survey.lua reports one")
        return
    end
    local top = math.max(1, math.min(tonumber(survey_view.top) or 1, s.h))
    local left = math.max(1, math.min(tonumber(survey_view.left) or 1, s.w))
    local rows = math.min(h - 2, s.h - top + 1)
    local cols = math.min(w, s.w - left + 1)
    draw_line(entry, 1, colors.cyan,
        ("SURVEY %s  y%d  r%d-%d c%d-%d of %dx%d"):format(
            tostring(s.name), tonumber(s.y) or 0, top, top + rows - 1,
            left, left + cols - 1, s.w or 0, s.h or 0))
    for i = 0, rows - 1 do
        local line = (s.lines and s.lines[top + i]) or ""
        draw_line(entry, i + 2, colors.white, line:sub(left, left + cols - 1))
    end
    for y = rows + 2, h do
        draw_line(entry, y, colors.white, "")
    end
end

local function draw_second(entry)
    if second_view == "map" then
        draw_map(entry)
    elseif second_view == "survey" then
        draw_survey(entry)
    else
        draw_events(entry)
    end
end

local function draw_combined(entry)
    if not entry.drawn then reset_target(entry) end
    draw_line(entry, 1, colors.cyan, status_title(entry.w))
    local half = math.max(3, math.floor(entry.h / 2))
    local hits = {}
    fleet_rows(entry, 2, half, hits)
    log_rows(entry, half + 1, entry.h)
    hitboxes[entry.name] = { rows = touch_capable(entry) and hits or {}, buttons = {} }
end

local term_cache = { mon = term }

function draw_term()
    local w, h = term.getSize()
    if term_cache.w ~= w or term_cache.h ~= h then
        term_cache.drawn = nil                 -- resized: write it all again
    end
    term_cache.w, term_cache.h = w, h
    if not term_cache.drawn then
        term.clear()
        term_cache.drawn = {}
    end

    draw_line(term_cache, 1, colors.cyan, ("TURTLE BASE #%d"):format(BASE_ID))
    draw_line(term_cache, 2, colors.lightGray,
        ("online %d/%d  selected %s  %s"):format(online_count(), #turtle_ids(),
            selected and label_of(selected) or "-", hhmmss()))

    local rows = math.max(0, h - 4)
    local first = math.max(1, #console - rows + 1)
    local y = 3
    for i = first, #console do
        draw_line(term_cache, y, colors.white, console[i])
        y = y + 1
    end
    while y <= h - 1 and term_cache.drawn[y] do
        draw_line(term_cache, y, colors.white, "")
        y = y + 1
    end

    draw_line(term_cache, h, colors.lime, "> " .. short(input, math.max(0, w - 2)))
    term.setCursorPos(math.min(w, #input + 3), h)
end

function say(text)
    console[#console + 1] = tostring(text)
    while #console > CFG.console_max do table.remove(console, 1) end
    if draw_term then draw_term() end
end

function draw_all()
    hitboxes = {}
    if #monitors >= 2 then
        draw_status(monitors[1])
        draw_second(monitors[2])
    elseif #monitors == 1 then
        draw_combined(monitors[1])
    end
    if draw_term then draw_term() end
    dirty = false
end

local function send_to(id, msg)
    msg.v = VERSION
    msg.token = CFG.token
    msg.base = BASE_ID
    local ok, err = pcall(rednet.send, id, msg, PROTOCOL)
    if not ok then
        log_event("send to #" .. id .. " failed: " .. tostring(err), colors.red)
        return false
    end
    return true
end

local function command(t, action, args)
    send_to(t.id, { type = "cmd", action = action, args = args or {} })
    log_event(("-> %s %s"):format(label_of(t.id, t), action), colors.lightGray)
    cue("click")
end

local function link_to(id)
    send_to(id, { type = "link", base = BASE_ID })
end

local function scan()
    local ok, err = pcall(rednet.broadcast,
        { type = "link", v = VERSION, token = CFG.token, base = BASE_ID }, PROTOCOL)
    if ok then
        log_event("discovery broadcast", colors.lightGray)
    else
        log_event("discovery failed: " .. tostring(err), colors.red)
    end
end

local function on_status(sender, msg)
    local t = turtles[sender]
    local new = not t
    if new then
        t = { id = sender, hits = 0 }
        turtles[sender] = t
        if not selected then selected = sender end
    end
    t.role = msg.role or t.role or "?"
    t.name = msg.name or t.name
    t.state = msg.state or t.state
    t.pos = msg.pos or t.pos
    t.home = msg.home or t.home
    t.facing = msg.facing or t.facing
    t.fuel = tonumber(msg.fuel) or t.fuel
    t.hits = tonumber(msg.hits) or t.hits or 0
    t.inv = tonumber(msg.inv) or t.inv
    t.blocked = tonumber(msg.blocked) or t.blocked
    t.gps = msg.gps
    if type(msg.stations) == "table" then t.stations = msg.stations end
    if type(msg.survey) == "table" and msg.survey.name then
        surveys[msg.survey.name] = msg.survey
        last_survey = msg.survey.name
    end
    t.last_seen = now()
    local was_off = t.offline
    t.offline = false

    if new then
        log_event(("%s (%s) linked"):format(label_of(sender, t), t.role), colors.lime)
        cue("linked")
        link_to(sender)
    elseif was_off then
        log_event(("%s back online"):format(label_of(sender, t)), colors.lime)
    end

    if t.fuel and t.fuel >= 0 and t.fuel < CFG.alarm_fuel then
        if not t.low_fuel then
            t.low_fuel = true
            log_event(("%s low fuel: %d"):format(label_of(sender, t), t.fuel), colors.orange)
            cue("lowfuel")
        end
    else
        t.low_fuel = false
    end
    dirty = true
end

local function on_event(sender, msg)
    local t = turtles[sender]
    local new = not t
    if new then
        t = { id = sender, hits = 0 }
        turtles[sender] = t
        if not selected then selected = sender end
    end
    t.role = msg.role or t.role or "?"
    t.name = msg.name or t.name
    local kind = tostring(msg.kind or "")
    if kind == "error" then t.state = "error" end
    t.pos = msg.pos or t.pos
    t.home = msg.home or t.home
    t.facing = msg.facing or t.facing
    t.fuel = tonumber(msg.fuel) or t.fuel
    t.hits = tonumber(msg.hits) or t.hits or 0
    t.inv = tonumber(msg.inv) or t.inv
    t.blocked = tonumber(msg.blocked) or t.blocked
    t.gps = msg.gps
    if type(msg.survey) == "table" and msg.survey.name then
        surveys[msg.survey.name] = msg.survey
        last_survey = msg.survey.name
    end
    t.last_event = tostring(msg.text or msg.kind or "event")
    t.last_seen = now()
    t.offline = false
    if new then
        log_event(("%s (%s) reported in"):format(label_of(sender, t), t.role), colors.orange)
        cue("event")
    end
    log_event(("%s %s"):format(label_of(sender, t),
        tostring(msg.text or msg.kind or "event")), msg.colour)
    cue(kind == "fuel" and "fuel" or "event")
    dirty = true
end

local function on_message(sender, msg, proto)
    if proto ~= PROTOCOL or type(msg) ~= "table" then return end
    if msg.token ~= CFG.token then
        log_event(("rejected message from #%d (bad token)"):format(sender), colors.red)
        return
    end
    if msg.type == "hello" or msg.type == "status" then
        on_status(sender, msg)
    elseif msg.type == "event" then
        on_event(sender, msg)
    elseif msg.type == "ack" then
        log_event(("%s ack %s"):format(label_of(sender), tostring(msg.cmd or "?")), colors.lightGray)
    end
    draw_all()
end

local function print_report()
    if not printer then fail("no printer attached") end
    if not printer.newPage() then fail("printer needs paper and ink") end
    printer.setPageTitle("Turtle fleet")
    local w, h = printer.getPageSize()
    local y = 1
    local function line(text)
        if y > h then return false end
        printer.setCursorPos(1, y)
        printer.write(short(text, w))
        y = y + 1
        return true
    end
    line(("Turtle fleet report  base #%d"):format(BASE_ID))
    line(("printed %s"):format(hhmmss()))
    line("")
    local ids = turtle_ids()
    if #ids == 0 then line("no turtles registered") end
    for _, id in ipairs(ids) do
        local t = turtles[id]
        local online = is_online(t)
        line(("#%d %s  %s  %s"):format(id, label_of(id, t), tostring(t.role or "?"),
            online and tostring(t.state or "?") or "OFFLINE"))
        line(("  pos %s  home %s  fuel %s"):format(
            pos_str(t.pos), pos_str(t.home), tostring(t.fuel or "?")))
        line(("  hits %d  inv %s  blocked %s  seen %s"):format(
            tonumber(t.hits) or 0, tostring(t.inv or "?"),
            tostring(t.blocked or "?"), online and age_str(now() - t.last_seen) or "-"))
        line("")
    end
    line("Recent events:")
    local first = math.max(1, #events - 10)
    for i = first, #events do
        if not line(("%s %s"):format(hhmmss(events[i].at), events[i].text)) then break end
    end
    if not printer.endPage() then fail("could not finish the page") end
    say("report printed")
end

local function run_command(cmd, words)
    if cmd == "help" then
        say("devices | list | select <id|name> | scan")
        say("hunt/home/stop/status [id] | fuel/levels [id]")
        say("goto <x y z|point> [id] | map on|off|survey")
        say("point <name> [x y z] | points | unpoint <name> | surveys")
        say("sethome/drop/refuel/clearmap [id]")
        say("relay <side> on|off|status | report")
        say("sound <name> | save/load/clear/quit")
    elseif cmd == "devices" then
        local seen = {}
        for _, name in ipairs(peripheral.getNames()) do
            local ok, kind = pcall(peripheral.getType, name)
            seen[#seen + 1] = name .. " [" .. (ok and tostring(kind) or "?") .. "]"
        end
        if #seen == 0 then say("no peripherals visible") end
        for _, line in ipairs(seen) do say(line) end
        say(("modems detected: %d"):format(#modem_sides))
    elseif cmd == "list" then
        local ids = turtle_ids()
        if #ids == 0 then say("no turtles yet - run melee.lua on one") end
        for _, id in ipairs(ids) do
            local t = turtles[id]
            local online = is_online(t)
            say(("#%d %s %s %s %s F%s H%d %s"):format(
                id, label_of(id, t), tostring(t.role or "?"),
                online and tostring(t.state or "?") or "OFF",
                pos_str(t.pos), tostring(t.fuel or "?"),
                tonumber(t.hits) or 0,
                online and age_str(now() - t.last_seen) or "-"))
        end
    elseif cmd == "select" then
        local id, err
        if words[2] then id, err = resolve_turtle(words[2]) end
        if id and turtles[id] then
            selected = id
            say("selected " .. label_of(id, turtles[id]))
        else
            say(err or "usage: select <id|name> (list shows both)")
        end
    elseif cmd == "hunt" or cmd == "home" or cmd == "stop"
        or cmd == "status" or cmd == "sethome" or cmd == "drop"
        or cmd == "refuel" or cmd == "clearmap" then
        local t = target_of(words[2])
        command(t, cmd)
        say(("%s -> %s"):format(cmd, label_of(t.id, t)))
    elseif cmd == "fuel" or cmd == "run" then
        -- the fuel ferry's own commands: "run" starts a lap now, "levels" asks for
        -- the levels it has recorded. Both are just passed on to the turtle.
        local t = target_of(words[2])
        command(t, "run")
        say(("fuel run -> %s"):format(label_of(t.id, t)))
    elseif cmd == "levels" then
        local t = target_of(words[2])
        command(t, "levels")
        say(("levels -> %s"):format(label_of(t.id, t)))
        if type(t.stations) == "table" then
            for _, s in ipairs(t.stations) do
                say(("  %-12s %s fuel"):format(tostring(s.name), tostring(s.fuel)))
            end
        end
    elseif cmd == "point" then
        local name = words[2]
        if not name then
            say("usage: point <name> [x y z] - with no coords it uses where the")
            say("       selected turtle is, so park one there and select it")
            return
        end
        local x, y, z = tonumber(words[3]), tonumber(words[4]), tonumber(words[5])
        local p
        if x and y and z then
            p = { x = x, y = y, z = z }
        else
            local t = selected and turtles[selected]
            if not (t and t.pos) then
                say("point " .. name .. ": give x y z, or select a turtle that has a position")
                return
            end
            p = t.pos
        end
        set_point(name, p)
        dirty = true
        draw_all()
        say(("point %s = %s"):format(name:lower(), pos_str(p)))
    elseif cmd == "points" then
        if #point_order == 0 then say("no points yet - point <name> [x y z]") end
        for _, name in ipairs(point_order) do
            say(("%-12s %s"):format(name, pos_str(points[name])))
        end
    elseif cmd == "unpoint" then
        if drop_point(words[2]) then
            dirty = true
            draw_all()
            say("forgot " .. tostring(words[2]):lower())
        else
            say("no point called " .. tostring(words[2]))
        end
    elseif cmd == "map" then
        local what = words[2]
        if what == "off" or what == "log" then
            second_view = "log"
        elseif what == nil or what == "on" or what == "map" then
            second_view = "map"
        elseif what == "survey" then
            local name = words[3] or last_survey
            if not (name and surveys[name]) then
                say("no survey called " .. tostring(name or "?")
                    .. " - a surveyor reports its map with its status")
                return
            end
            survey_view.name = name
            survey_view.top = tonumber(words[4]) or 1
            survey_view.left = tonumber(words[5]) or 1
            second_view = "survey"
        else
            say("usage: map on|off|survey [name] [top] [left]")
            return
        end
        dirty = true
        if monitors[2] then
            monitors[2].drawn = nil             -- the view changed: rewrite it all
            say(("the second monitor shows the %s"):format(second_view))
        else
            say("there is no second monitor to show a map on")
        end
        draw_all()
    elseif cmd == "surveys" then
        local n = 0
        for name, s in pairs(surveys) do
            n = n + 1
            say(("%-12s y%s  %dx%d  %s cells seen"):format(
                tostring(name), tostring(s.y), tonumber(s.w) or 0,
                tonumber(s.h) or 0, tostring(s.seen)))
        end
        if n == 0 then say("no surveys yet - run survey.lua on a turtle") end
    elseif cmd == "goto" then
        local x, y, z = tonumber(words[2]), tonumber(words[3]), tonumber(words[4])
        local who = words[5]
        if not x then
            -- goto <point> [id]: a named place instead of coordinates
            local p = find_point(words[2])
            if not p then
                say("usage: goto <x> <y> <z> [id]  or  goto <point> [id]  (points lists them)")
                return
            end
            x, y, z, who = p.x, p.y, p.z, words[3]
        end
        local t = target_of(who)
        command(t, "goto", { x = x, y = y, z = z })
        say(("goto %s -> %d,%d,%d"):format(label_of(t.id, t), x, y, z))
    elseif cmd == "relay" then
        if not relay then say("no redstone relay attached"); return end
        local side, action = words[2], words[3]
        local valid = { top = 1, bottom = 1, left = 1, right = 1, front = 1, back = 1 }
        if not side then
            for _, s in ipairs({ "top", "bottom", "left", "right", "front", "back" }) do
                local ok1, out = pcall(relay.getOutput, s)
                local ok2, inn = pcall(relay.getInput, s)
                say(("%s out=%s in=%s"):format(s,
                    ok1 and tostring(out) or "?", ok2 and tostring(inn) or "?"))
            end
        elseif not valid[side] then
            say("side: top/bottom/left/right/front/back")
        elseif not action or action == "status" then
            local ok1, out = pcall(relay.getOutput, side)
            local ok2, inn = pcall(relay.getInput, side)
            say(("%s out=%s in=%s"):format(side,
                ok1 and tostring(out) or "?", ok2 and tostring(inn) or "?"))
        elseif action == "on" or action == "off" then
            local ok, err = pcall(relay.setOutput, side, action == "on")
            if ok then say(("relay %s %s"):format(side, action))
            else say("relay error: " .. tostring(err)) end
        else
            say("usage: relay <side> on|off|status")
        end
    elseif cmd == "report" then
        print_report()
    elseif cmd == "sound" then
        local name = words[2] or "minecraft:block.note_block.pling"
        play(name, tonumber(words[3]) or 1, tonumber(words[4]) or 1)
        say("sound: " .. name)
    elseif cmd == "save" then
        save_state()
    elseif cmd == "load" then
        if load_state() then say("state loaded") else say("no saved state") end
        draw_all()
    elseif cmd == "scan" then
        scan()
        say("discovery broadcast")
    elseif cmd == "clear" then
        events = {}
        say("event log cleared")
        draw_all()
    elseif cmd == "quit" then
        error("QUIT", 0)
    else
        say("unknown command - try help")
    end
end

local function handle_touch(side, x, y)
    local box = hitboxes[side]
    if not box then return end
    if box.map then
        -- tapping the map sends the selected turtle to that spot. The map is 2D,
        -- so it keeps the height the turtle is already at.
        local m = box.map
        local row = y - m.top
        if x >= 1 and x <= m.cols and row >= 0 and row < m.rows then
            local t = selected and turtles[selected]
            if not t then
                say("select a turtle, then tap the map to send it somewhere")
                return
            end
            local wx = m.x0 + (x - m.left) * m.step + math.floor(m.step / 2)
            local wz = m.z0 + row * m.step_z + math.floor(m.step_z / 2)
            local wy = (t.pos and t.pos.y) or (t.home and t.home.y) or 64
            say(("send %s to %d,%d (y %d)"):format(label_of(selected, t), wx, wz, wy))
            command(t, "goto", { x = wx, y = wy, z = wz })
            return
        end
    end
    for _, row in ipairs(box.rows or {}) do
        if row.y == y then
            selected = row.id
            say("selected #" .. row.id)
            draw_all()
            return
        end
    end
    for _, button in ipairs(box.buttons or {}) do
        if y == button.y and x >= button.x1 and x <= button.x2 then
            if button.action == "scan" then
                execute("scan")
            elseif selected then
                execute(button.action .. " " .. selected)
            else
                say("select a turtle first")
            end
            return
        end
    end
end

function execute(line)
    line = tostring(line or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if line == "" then return end
    say("> " .. line)
    local words = {}
    for w in line:gmatch("%S+") do words[#words + 1] = w end
    local ok, err = pcall(run_command, words[1]:lower(), words)
    if not ok then
        if tostring(err) == "QUIT" then error(err, 0) end
        say("error: " .. tostring(err))
    end
    draw_all()
end

local function tick()
    local t = now()
    for _, turtle in pairs(turtles) do
        if not turtle.offline and t - turtle.last_seen > CFG.offline_after then
            turtle.offline = true
            log_event(("%s offline"):format(label_of(turtle.id, turtle)), colors.red)
            cue("offline")
            dirty = true
        end
    end
    if dirty and t - last_save >= CFG.save_every then
        save_state(true)
    end
    draw_all()
end

local function main()
    discover()
    local opened = open_modems()
    load_state()
    draw_all()
    if opened == 0 then
        say("no modem found - attach a wireless modem to the computer itself")
        say("(a modem on a monitor is not visible; run devices to list peripherals)")
    else
        say(("modems open: %d"):format(opened))
    end
    local touch = false
    for _, m in ipairs(monitors) do
        if touch_capable(m) then touch = true end
    end
    if #monitors > 0 then
        say(touch and "monitors: tap a turtle row to select, then tap a button"
            or "monitors are display-only; advanced monitors are touch screens")
    end
    log_event(("base #%d online"):format(BASE_ID), colors.lime)
    scan()
    draw_all()

    os.startTimer(CFG.refresh)
    local ok, err = pcall(function()
        while true do
            local event, a, b, c = os.pullEvent()
            if event == "rednet_message" then
                on_message(a, b, c)
            elseif event == "monitor_touch" then
                handle_touch(a, b, c)
            elseif event == "char" then
                input = input .. a
                draw_term()
            elseif event == "paste" then
                input = input .. a
                draw_term()
            elseif event == "key" then
                if a == keys.enter then
                    local line = input
                    input = ""
                    execute(line)
                elseif a == keys.backspace then
                    input = input:sub(1, -2)
                    draw_term()
                end
            elseif event == "timer" then
                tick()
                os.startTimer(CFG.refresh)
            elseif event == "peripheral" or event == "peripheral_detach"
                or event == "monitor_resize" or event == "term_resize" then
                discover()
                open_modems()
                draw_all()
            end
        end
    end)

    save_state(true)
    if ok then
        print("controller stopped")
    elseif tostring(err) == "QUIT" then
        print("saved; bye")
    else
        print("stopped: " .. tostring(err))
    end
end

main()
