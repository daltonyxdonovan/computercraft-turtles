-- lib/link.lua: the fleet's base-station link.
--
-- One place for the turtlenet protocol: open the modem, say hello, report on a
-- heartbeat, take commands, and tell the base when something goes wrong. The
-- controller (controller.lua) lists every turtle that speaks it.
--
--   local link = require("lib.link")
--   link.init{ role = "farmer", state = nav, token = "turtlenet" }
--   link.start()
--   ...
--   link.tick()                       -- in your loop, and inside nav.go's on_step
--   link.state("farming")
--   link.event("error", "out of seeds")
--   link.fatal("no seeds in the chest")   -- reports, then error()s like fail()
--
-- It is deliberately hard to get wrong: a missing modem, a wired modem, a token
-- that does not match the base, a message the base should not have sent, or a
-- command it does not understand all get said out loud (and to the base) rather
-- than quietly doing nothing. `link.check()` returns the findings as a list, and
-- navcheck prints them.

_G.turtlenet = _G.turtlenet or {}
if _G.turtlenet.link then return _G.turtlenet.link end
local link = {}
_G.turtlenet.link = link

local PROTOCOL = "turtlenet"
local VERSION = 2

local CFG = {
    role       = "turtle",
    name       = nil,           -- nil = the computer's nametag
    token      = "turtlenet",   -- must match controller.lua
    heartbeat  = 5,             -- seconds between status reports
    poll_every = 1,             -- seconds between checks for a command
    state      = nil,           -- anything with report(), e.g. nav
    handlers   = nil,           -- [action] = function(args, msg)
    on_log     = nil,           -- function(line)
}

local base_id, state = nil, "idle"
local last_report, last_poll = 0, 0
local stop_requested = false
local sent, got, refused, token_seen, wrong_base = 0, 0, 0, 0, 0
local modems = { wireless = 0, wired = 0 }
local started, start_note = false, nil
local log_fn = nil

local function now()
    if os.epoch then return os.epoch("utc") / 1000 end
    return os.clock()
end

local function log(text)
    text = tostring(text)
    if log_fn then pcall(log_fn, text) else print(text) end
end
link.log = log

local function name()
    local ok, label = pcall(os.getComputerLabel)
    if ok and type(label) == "string" and label ~= "" then return label end
    return CFG.name or CFG.role
end
link.name = name

-- ---------------------------------------------------------------------------
-- Modems
-- ---------------------------------------------------------------------------
local function find_modems()
    modems = { wireless = 0, wired = 0, sides = {} }
    for _, side in ipairs(peripheral.getNames()) do
        local ok, kind = pcall(peripheral.getType, side)
        if ok and kind == "modem" then
            local m = peripheral.wrap(side)
            local wireless = m and m.isWireless and m.isWireless()
            modems.sides[#modems.sides + 1] = side
            if wireless then modems.wireless = modems.wireless + 1
            else modems.wired = modems.wired + 1 end
        end
    end
    return modems
end
link.find_modems = find_modems

local function open_modems()
    local opened = 0
    find_modems()
    for _, side in ipairs(modems.sides) do
        if pcall(rednet.open, side) then opened = opened + 1 end
    end
    return opened
end
link.open_modems = open_modems
-- ---------------------------------------------------------------------------
-- init
-- ---------------------------------------------------------------------------
local function init(opts)
    opts = opts or {}
    for k, v in pairs(opts) do CFG[k] = v end
    base_id, state = nil, "idle"
    last_report, last_poll = 0, 0
    stop_requested = false
    sent, got, refused, token_seen, wrong_base = 0, 0, 0, 0, 0
    started, start_note = false, nil
    log_fn = CFG.on_log
    modems = { wireless = 0, wired = 0, sides = {} }
    -- The base id is deliberately not written to a file: the hello/link handshake
    -- rebuilds it every start, and a saved one can only ever be stale.
    return true
end
link.init = init

-- ---------------------------------------------------------------------------
-- Talking to the base
-- ---------------------------------------------------------------------------
local function body(kind)
    local msg = {
        type = kind, state = state, v = VERSION, token = CFG.token,
        id = os.getComputerID(), role = CFG.role, name = name(),
    }
    if CFG.state and CFG.state.report then
        local ok, fields = pcall(CFG.state.report)
        if ok and type(fields) == "table" then
            for k, v in pairs(fields) do msg[k] = v end
        end
    end
    return msg
end
link.body = body

local function send(msg, force)
    sent = sent + 1
    if base_id and not force then
        return (pcall(rednet.send, base_id, msg, PROTOCOL))
    end
    return (pcall(rednet.broadcast, msg, PROTOCOL))
end

local function hello()
    send(body("hello"), true)
end
link.hello = hello

local function report()
    send(body("status"))
    last_report = now()
end
link.report = report

-- errors are broadcast, so a turtle that has not linked yet is still visible
local function event(kind, text)
    local msg = body("event")
    msg.kind = tostring(kind or "event")
    msg.text = tostring(text or "")
    send(msg, msg.kind == "error" or not base_id)
end
link.event = event

local function set_state(s)
    s = tostring(s or "idle")
    if state ~= s then
        state = s
        report()
    end
    return state
end
link.state = set_state
link.get_state = function() return state end
link.base = function() return base_id end
link.stop_requested = function() return stop_requested end
link.counts = function() return sent, got, refused, token_seen, wrong_base end
link.modems = function() find_modems(); return modems end
-- ---------------------------------------------------------------------------
-- Commands from the base
-- ---------------------------------------------------------------------------
local function command(msg)
    local action = tostring(msg.action or "")
    got = got + 1
    log("command " .. action)              -- so the turtle's own log shows what it heard
    if action == "status" then
        report()
    elseif action == "stop" then
        stop_requested = true
        set_state("stopping")
        event("stop", "stopping when this step is done")
    elseif action == "link" or action == "scan" then
        if msg.base then base_id = tonumber(msg.base) or base_id end
        hello()
    elseif action == "waypoints" then
        if CFG.state and CFG.state.set_waypoints then
            CFG.state.set_waypoints(msg.points)
            event("waypoints", "waypoints updated")
        else
            event("error", CFG.role .. " has no waypoints")
        end
    else
        local handler = CFG.handlers and CFG.handlers[action]
        if handler then
            local ok, err = pcall(handler, msg.args or {}, msg)
            if not ok then event("error", action .. ": " .. tostring(err)) end
        else
            refused = refused + 1
            event("error", CFG.role .. " cannot " .. action)
        end
    end
end
link.command = command

-- register a command handler after init: [action] = function(args, message).
-- stop, status, link, scan and waypoints are handled here and never reach these.
local function on(action, handler)
    CFG.handlers = CFG.handlers or {}
    CFG.handlers[tostring(action)] = handler
    return true
end
link.on = on

-- take any waiting message without blocking for more than a moment
local function poll()
    for _ = 1, 8 do
        local ok, sender, msg, proto = pcall(rednet.receive, PROTOCOL, 0)
        if not ok or msg == nil then return end
        if proto ~= PROTOCOL or type(msg) ~= "table" then
            -- not a turtlenet message: nothing to say
        elseif msg.token ~= CFG.token then
            -- everything is ignored, but count it and say so once: this is almost
            -- always a token that does not match controller.lua, and silence is
            -- exactly how that hides
            token_seen = token_seen + 1
            if token_seen == 1 then
                log("a message arrived with a different token - controller.lua and"
                    .. " this turtle must use the same one")
            end
        elseif msg.type == "link" then
            local new_base = tonumber(msg.base) or sender
            if new_base then
                if base_id ~= new_base then
                    base_id = new_base
                    log(("base #%d linked"):format(new_base))
                end
                hello()
            end
        elseif msg.type == "cmd" then
            if not base_id then
                base_id = sender
                log(("base #%d linked (by a command)"):format(sender))
            end
            if sender == base_id then
                command(msg)
            else
                -- A command from something that is not our base. Ignoring these in
                -- silence is how "the base sent home and nothing happened" hides:
                -- a stale or wrong base id looks exactly like a working link,
                -- because our statuses still go out (they are broadcast).
                wrong_base = wrong_base + 1
                log(("command %s from #%d IGNORED: my base is #%d")
                    :format(tostring(msg.action), sender, base_id or 0))
                if wrong_base == 1 then
                    event("error", ("ignored a command from #%d: I am linked to #%d")
                        :format(sender, base_id or 0))
                end
            end
        end
    end
end
link.poll = poll

-- called on every move, or from a loop: a command now and then, a report on the
-- heartbeat. Never blocks for long and never raises.
local function tick()
    local t = now()
    if t - last_poll >= CFG.poll_every then
        last_poll = t
        poll()
    end
    if t - last_report >= CFG.heartbeat then
        report()
    end
    return true
end
link.tick = tick

-- ---------------------------------------------------------------------------
-- Starting up, failing, and the findings a human wants
-- ---------------------------------------------------------------------------
local function start()
    local opened = open_modems()
    started = true
    local p = CFG.state and CFG.state.pos and CFG.state.pos()
    if modems.wireless == 0 then
        if modems.wired > 0 then
            start_note = "only a wired modem: the base cannot hear a turtle over wire"
        else
            start_note = "no modem: attach a wireless modem to appear on the base"
        end
    else
        start_note = ("%d wireless modem(s) open%s"):format(modems.wireless,
            p and (" at " .. p.x .. "," .. p.y .. "," .. p.z) or "")
    end
    log("base link: " .. start_note)
    hello()
    last_report = now()
    return opened > 0
end
link.start = start

-- report, then die like error(msg, 0). If the base asked us to stop, the report is
-- a stop rather than an error: a turtle that stopped because it was told to must
-- not be shown as broken. The message is printed here as well, because a program's
-- own logging may not be up yet when this is called (nav's note is silent until
-- init has run) and a turtle that stops without saying why is a mystery.
local function fatal(text)
    event(stop_requested and "stop" or "error", text)
    print(tostring(text))
    error(tostring(text), 0)
end
link.fatal = fatal

local function check()
    local out = {}
    local function add(level, text) out[#out + 1] = { level = level, text = text } end
    find_modems()
    if modems.wireless > 0 then
        add("ok", ("%d wireless modem(s)"):format(modems.wireless))
    elseif modems.wired > 0 then
        add("bad", "only a wired modem: the base cannot hear a turtle over wire")
    else
        add("bad", "no modem at all - attach a wireless modem")
    end
    if token_seen > 0 then
        add("bad", ("%d messages came from a base using a different token"):format(token_seen))
        add("info", "controller.lua and this turtle must use the same token")
    elseif base_id then
        add("ok", ("linked to base #%d"):format(base_id))
    else
        add("warn", "no base has linked yet (run 'scan' on the base)")
    end
    if wrong_base > 0 then
        add("bad", ("%d commands came from a different computer and were ignored")
            :format(wrong_base))
        add("info", "if the base was replaced, run 'sync' and reboot this turtle")
    end
    if sent == 0 then add("warn", "nothing has been sent yet") end
    if refused > 0 then
        add("info", ("%d commands this role does not handle"):format(refused))
    end
    return out
end
link.check = check
link.findings = check

return link


