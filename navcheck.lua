-- navcheck: ask this turtle whether the fleet's plumbing is working, and why not.
--
--   navcheck                    check position, facing and GPS
--   navcheck link               also open the modem and wait for the base
--   navcheck link melee west    ... as a role, with the facing forced
--
-- It is safe to run on a parked turtle: it never writes the program's state file,
-- and the only movement is the one cell the facing check needs (forward and back).
-- Every line is tagged [ ok ], [info], [warn] or [BAD ] - the [BAD]s are what is
-- actually broken.

local args = { ... }
local mode = tostring(args[1] or "")
local role, facing
if mode == "link" then
    role, facing = args[2], args[3]
else
    role, facing = args[1], args[2]
end
role = role or "check"

-- The library lives in lib/. A program the shell runs has require(); the dofile
-- fallback keeps this working when the file is loaded some other way, and both
-- modules are idempotent so loading twice cannot produce two copies of anything.
local function loadmod(name)
    if require then
        local ok, mod = pcall(require, "lib." .. name)
        if ok and type(mod) == "table" then return mod end
    end
    local chunk = loadfile("/lib/" .. name .. ".lua")
    if not chunk then
        error("cannot load lib/" .. name .. ".lua - run 'sync lib' on this turtle", 0)
    end
    return chunk()
end

local nav = loadmod("nav")
local link = loadmod("link")

local function show(findings)
    for _, f in ipairs(findings) do
        local tag = ({ ok = "[ ok ]", info = "[info]", warn = "[warn]", bad = "[BAD ]" })[f.level]
            or "[?   ]"
        print(tag .. " " .. f.text)
    end
end

print(("navcheck: role %q, facing %s"):format(role, tostring(facing)))
print("")

local ok, why = nav.init{
    role = role, facing = facing, state_file = nil, home_on_start = true,
}
if not ok then
    print("[BAD ] " .. tostring(why))
    print("")
    print("position is the one thing everything else needs: fix this first")
    return
end
show(nav.selfcheck())

link.init{ role = role, state = nav }
print("")
if mode == "link" then
    print("opening the modem and waiting up to 5s for the base to answer...")
    link.start()
    for _ = 1, 50 do
        link.poll()
        os.sleep(0.1)
        if link.base() then break end
    end
    show(link.check())
else
    print("modems (nothing sent; run 'navcheck link' for a live test):")
    show(link.check())
end
print("")
print("verdict: every [BAD] is something to fix; [warn] is worth a look")
