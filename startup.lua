-- startup.lua: what a worker turtle runs when it boots.
--
-- When the server empties, every computer is unloaded and its program stops; when
-- the chunk loads again the computer reboots, and this is the file that runs. A
-- turtle stopped mid-job wakes up somewhere in its work, so before starting the
-- program it walks back to its home cell and faces the way it started - a farmer
-- is only correct when it is parked on the field's first cell facing along it.
--
--   sync lib
--   sync farmer            (or whichever program this turtle runs)
--   sync startup           -> ./startup.lua   (run on boot)
--
-- Set ROLE to the program to run, and HOME/FACING to where this turtle belongs.
-- The home is what it walks back to and the facing is what it turns to before the
-- program starts. Once a home is recorded (by the first run, or `sethome` on the
-- base) that recorded home is used, so sethome can move it later. If the turtle
-- cannot get a position, or cannot get home, it says so and does NOT start the
-- program: a farmer working from the wrong cell would till the wrong ground.

local ROLE   = "farmer"
local STATE  = nil                 -- state file; nil = "<role>-state.json"
local HOME   = { x = -225, y = 71, z = -56 }   -- where this turtle belongs
local FACING = "north"             -- the way it faces there

-- ---- shared library --------------------------------------------------------
-- The same loader every program uses, so a turtle behaves the same however the
-- file was started.
local function loadmod(name)
    if require then
        local ok, mod = pcall(require, "lib." .. name)
        if ok and type(mod) == "table" then return mod end
    end
    local chunk = loadfile("/lib/" .. name .. ".lua")
    if not chunk then
        error("cannot load lib/" .. name .. ".lua - run 'sync lib' on this computer", 0)
    end
    return chunk()
end

local nav = loadmod("nav")

-- ---- home first, then hand over -------------------------------------------
local function main()
    local state = STATE or (ROLE .. "-state.json")
    local had_home = fs.exists(state)          -- a home recorded by an earlier run

    local ok, why = nav.init{
        role = ROLE,
        state_file = state,
        home_on_start = false,     -- the saved home is the truth, not where we woke up
        note = print,              -- so the turtle's own screen shows what it is doing
    }
    if not ok then
        print("startup: " .. tostring(why))
        print("startup: not starting " .. ROLE ..
            " - from here it would work the wrong patch")
        return
    end

    -- The config HOME seeds a turtle with no recorded home yet - a fresh one, or one
    -- whose state file was cleared. After that the recorded home wins, so `sethome`
    -- on the base can move it.
    if HOME and not had_home then
        nav.set_home{ x = HOME.x, y = HOME.y, z = HOME.z, facing = FACING }
    end

    local home = nav.home()
    if not home then
        print("startup: no home recorded for " .. ROLE)
        print("startup: run " .. ROLE .. " parked on its home cell once, or sethome it")
        return
    end

    if not nav.at(home) then
        print(("startup: %s is at %s, not home - heading for %s")
            :format(ROLE, nav.pos_str(nav.pos()), nav.pos_str(home)))
        local reached, why_not = nav.go(home)
        if not reached then
            print("startup: could not get home: " .. tostring(why_not))
            print("startup: not starting " .. ROLE)
            return
        end
    end

    if home.facing then nav.face(home.facing) end
    print(("startup: home %s facing %s - starting %s")
        :format(nav.pos_str(nav.pos()), tostring(nav.facing()), ROLE))
    shell.run(ROLE)
end

local ok, err = pcall(main)
if not ok then
    print("startup stopped: " .. tostring(err))
end
