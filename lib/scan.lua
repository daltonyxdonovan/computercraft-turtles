-- lib/scan.lua: record what the world looks like, and turn it into something a
-- human, a monitor or a blueprint can read.
--
-- The surveyor (survey.lua) does the flying; this is the bookkeeping: a
-- rectangular grid of block names at one level, saved as JSON and rendered as
-- rows of characters.
--
--   local scan = require("lib.scan")
--   local s = scan.new{ name = "base", x0 = -20, z0 = -20, x1 = 20, z1 = 20, y = 64 }
--   scan.set(s, x, z, "minecraft:stone")
--   scan.save(s, "survey-base.json")
--   for _, row in ipairs(scan.lines(s)) do print(row) end

_G.turtlenet = _G.turtlenet or {}
if _G.turtlenet.scan then return _G.turtlenet.scan end
local scan = {}
_G.turtlenet.scan = scan

-- one character per block, for the text rendering. Anything not listed falls back
-- to the first letter of its name, so a modded block still shows up as something.
local SHORT = {
    ["minecraft:air"] = " ", ["minecraft:cave_air"] = " ", ["minecraft:void_air"] = " ",
    ["minecraft:water"] = "~", ["minecraft:lava"] = "!",
    ["minecraft:stone"] = "#", ["minecraft:cobblestone"] = "#",
    ["minecraft:deepslate"] = "#", ["minecraft:andesite"] = "#", ["minecraft:granite"] = "#",
    ["minecraft:dirt"] = ",", ["minecraft:coarse_dirt"] = ",",
    ["minecraft:grass_block"] = ",", ["minecraft:podzol"] = ",",
    ["minecraft:sand"] = ".", ["minecraft:red_sand"] = ".", ["minecraft:gravel"] = ".",
    ["minecraft:oak_log"] = "L", ["minecraft:oak_planks"] = "p", ["minecraft:oak_leaves"] = "l",
    ["minecraft:glass"] = "o", ["minecraft:farmland"] = "=", ["minecraft:wheat"] = "w",
    ["minecraft:chest"] = "C", ["minecraft:barrel"] = "C", ["minecraft:hopper"] = "H",
    ["minecraft:crafting_table"] = "T", ["minecraft:furnace"] = "F",
    ["minecraft:iron_block"] = "I", ["minecraft:gold_block"] = "G",
    ["minecraft:bedrock"] = "B", ["minecraft:torch"] = "*",
}

local function char_for(name)
    if name == nil or name == "" then return " " end
    local known = SHORT[name]
    if known then return known end
    local plain = tostring(name):gsub("^[%w_]+:", "")
    return plain:sub(1, 1):upper()
end
scan.char_for = char_for

local function new(opts)
    opts = opts or {}
    local x0 = math.floor(tonumber(opts.x0) or 0)
    local z0 = math.floor(tonumber(opts.z0) or 0)
    local x1 = math.floor(tonumber(opts.x1) or x0)
    local z1 = math.floor(tonumber(opts.z1) or z0)
    if x1 < x0 then x0, x1 = x1, x0 end
    if z1 < z0 then z0, z1 = z1, z0 end
    local s = {
        name = tostring(opts.name or "survey"),
        x0 = x0, z0 = z0, x1 = x1, z1 = z1,
        y = math.floor(tonumber(opts.y) or 64),
        rows = {}, seen = 0,
    }
    s.w, s.h = s.x1 - s.x0 + 1, s.z1 - s.z0 + 1
    for row = 1, s.h do
        s.rows[row] = {}
        for col = 1, s.w do s.rows[row][col] = "" end
    end
    return s
end
scan.new = new

local function cell(s, x, z)
    local col, row = math.floor(x) - s.x0 + 1, math.floor(z) - s.z0 + 1
    if col < 1 or col > s.w or row < 1 or row > s.h then return nil end
    return row, col
end

function scan.set(s, x, z, name)
    local row, col = cell(s, x, z)
    if not row then return false end
    if s.rows[row][col] == "" then s.seen = s.seen + 1 end
    s.rows[row][col] = tostring(name or "")
    return true
end

function scan.get(s, x, z)
    local row, col = cell(s, x, z)
    if not row then return nil end
    local v = s.rows[row][col]
    if v == "" then return nil end
    return v
end
-- The map as text rows, optionally a column range: a wide survey is wider than
-- any monitor, so whoever draws it asks for the columns it can show.
function scan.lines(s, from_col, to_col)
    from_col = math.max(1, math.floor(from_col or 1))
    to_col = math.min(s.w, math.floor(to_col or s.w))
    local out = {}
    for row = 1, s.h do
        local chars = {}
        for col = from_col, to_col do chars[#chars + 1] = char_for(s.rows[row][col]) end
        out[row] = table.concat(chars)
    end
    return out
end

function scan.save(s, path)
    local ok, body = pcall(textutils.serialiseJSON, {
        name = s.name, x0 = s.x0, z0 = s.z0, x1 = s.x1, z1 = s.z1, y = s.y,
        w = s.w, h = s.h, seen = s.seen, rows = s.rows,
    })
    if not ok then return false, "cannot serialise the survey" end
    local wrote = pcall(function()
        local h = fs.open(path, "w")
        if not h then error("cannot write " .. path, 0) end
        h.write(body)
        h.close()
    end)
    if not wrote then return false, "cannot write " .. path end
    return true, #body
end

function scan.load(path)
    if not fs.exists(path) then return nil, "no such file: " .. tostring(path) end
    local ok, data = pcall(function()
        local h = fs.open(path, "r")
        local body = h.readAll()
        h.close()
        return textutils.unserialiseJSON(body)
    end)
    if not ok or type(data) ~= "table" or type(data.rows) ~= "table" then
        return nil, "not a survey file: " .. tostring(path)
    end
    return data
end

-- how many of each block, most common first: what a report wants
function scan.counts(s)
    local n = {}
    for row = 1, s.h do
        for col = 1, s.w do
            local v = s.rows[row][col]
            if v ~= "" then n[v] = (n[v] or 0) + 1 end
        end
    end
    return n
end

function scan.summary(s, limit)
    local n = scan.counts(s)
    local list = {}
    for name, count in pairs(n) do list[#list + 1] = { name = name, count = count } end
    table.sort(list, function(a, b)
        if a.count ~= b.count then return a.count > b.count end
        return a.name < b.name
    end)
    local out = {}
    for i = 1, math.min(#list, limit or 6) do
        out[#out + 1] = ("%s x%d"):format((list[i].name:gsub("^[%w_]+:", "")), list[i].count)
    end
    return out
end

return scan

