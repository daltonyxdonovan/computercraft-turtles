-- clearmap.lua: forget the obstacles a turtle remembers bumping into, on the
-- turtle itself - no base, no program, no GPS.
--
--   clearmap                  every *-state.json in this folder
--   clearmap farmer           just farmer-state.json (or give the file name)
--   clearmap farmer home      also forget the home, so it is re-taken where parked
--   clearmap all              every one (the same as no argument)
--
-- The remembered obstacles are the part of a turtle's state that goes stale: the
-- world changes, or the cells were recorded while the GPS was offset. Home and
-- everything else in the file is left alone unless you say `home`.
--
-- Run it with the program STOPPED. A program that is running keeps its own copy of
-- the map in memory and writes it back on its next save, so a file edited from
-- under it is lost. Get back to a shell with Ctrl+T (which stops the running
-- program), clear the map, then start the program again or reboot. From the base,
-- `clearmap <id>` does the same to a running turtle in memory, with no restart.

local args = { ... }

local what = args[1]
local want_home = false
for i = 2, #args do
    if tostring(args[i]):lower() == "home" then want_home = true end
end

local function here()
    if shell and shell.dir then
        local ok, d = pcall(shell.dir)
        if ok and type(d) == "string" and d ~= "" then return d end
    end
    return "/"
end

-- the state files nav writes: <role>-state.json
local function state_files()
    local d, out = here(), {}
    local ok, names = pcall(fs.list, d)
    if ok then
        for _, name in ipairs(names) do
            local path = fs.combine(d, name)
            if name:match("%-state%.json$") and not fs.isDir(path) then
                out[#out + 1] = path
            end
        end
    end
    table.sort(out)
    return out
end

local function targets(name)
    if name == nil or name == "" or name:lower() == "all" then return state_files() end
    name = tostring(name)
    if not name:match("%.json$") then name = name .. "-state.json" end
    return { fs.combine(here(), name) }
end

-- clear one file: drop the blocked list, and home too when asked. Returns the
-- number of cells forgotten, or nil and a reason.
local function clear(path, also_home)
    if not fs.exists(path) then return nil, "no such file" end
    local h = fs.open(path, "r")
    if not h then return nil, "cannot read it" end
    local body = h.readAll()
    h.close()

    local parsed, data = pcall(textutils.unserialiseJSON, body)
    if not parsed or type(data) ~= "table" then return nil, "not a state file" end

    local cells = type(data.blocked) == "table" and #data.blocked or 0
    data.blocked = {}
    if also_home then data.home = nil end

    local encoded = textutils.serialiseJSON(data)
    local w = fs.open(path, "w")
    if not w then return nil, "cannot write it" end
    w.write(encoded)
    w.close()
    return cells
end

local files = targets(what)
if #files == 0 then
    print("clearmap: no *-state.json in " .. here())
    print("          (a turtle that has never run has none yet)")
    return
end

print("clearmap: forgetting remembered obstacles" .. (want_home and " and home" or ""))
local cleared = 0
for _, path in ipairs(files) do
    local cells, why = clear(path, want_home)
    if cells then
        cleared = cleared + 1
        print(("  %-22s %d cell(s) forgotten%s"):format(
            fs.getName(path), cells, want_home and ", home cleared" or ""))
    else
        print(("  %-22s %s"):format(fs.getName(path), tostring(why)))
    end
end

if cleared > 0 then
    print("")
    print("Restart the program (or reboot) so it picks this up.")
end
