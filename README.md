# ComputerCraft turtles

CC:Tweaked turtle programs for Minecraft: a wheat farm, a quarry miner, a recon
surveyor and a fuel ferry, and a base controller with an advanced wireless melee
turtle.

## Install on a computer or turtle

Grab the updater once (the server must have the `http` API enabled):

```lua
wget https://raw.githubusercontent.com/daltonyxdonovan/computercraft-turtles/main/sync
```

After that, `sync` keeps itself and everything else current:

```lua
sync <file> [local name]   -- any file in the repo, with or without .lua
sync lib                   -- ./lib/ : the shared library every program uses
sync controller            -- ./controller.lua (the base station)
sync melee                 -- ./melee.lua (the melee turtle)
sync farmer                -- ./farmer.lua
sync miner                 -- ./miner.lua
sync survey                -- ./survey.lua (the recon turtle)
sync fueler                -- ./fueler.lua (the fuel ferry)
sync startup               -- ./startup.lua (re-home, then run the program, on boot)
sync clearmap              -- ./clearmap.lua (forget the remembered obstacles)
sync farmer startup        -- the same file, installed as startup so it runs on boot
sync old/farmer-v1         -- ./farmer-v1.lua
sync sync                  -- update the updater itself
sync                       -- list everything in the repo
```

Run **`sync lib` first**: every program loads `lib/nav.lua` and `lib/link.lua`, and
says so if they are missing.

`sync` downloads to a temp file and only replaces the old one once it has arrived
whole and parses, so a failed download leaves the working copy alone. On a colour
terminal it says whether the file was installed, updated or already current.

## What's here

| File                 | What it is                                                     |
| -------------------- | -------------------------------------------------------------- |
| `farmer.lua`         | The wheat farm turtle; links to the base station.               |
| `miner.lua`          | The quarry miner; links to the base (fluids, falls, retreats).  |
| `controller.lua`     | Base station: monitors, rednet, speakers, relay, printer, disk. |
| `melee.lua`          | Advanced wireless melee turtle: GPS home, A*, hunting.          |
| `lib/nav.lua`        | Shared position and navigation (`nav`).                         |
| `lib/link.lua`       | Shared base-station protocol (`link`).                          |
| `lib/scan.lua`       | Shared block recording and rendering (`scan`).                  |
| `survey.lua`         | Recon: flies a rectangle and maps one level of it.              |
| `fueler.lua`         | The fuel ferry: tops up the fuel chests at its named stops.     |
| `startup.lua`        | Boot: re-home the turtle, then start its program.               |
| `clearmap.lua`       | Forget a turtle's remembered obstacles, from the turtle.        |
| `navcheck.lua`       | Ask a turtle what is wrong with it, in plain English.           |
| `sync`               | Installer/updater: `sync <file> [local name]`.                  |
| `old/farmer-v1.lua`  | The first version, kept for reference. Has the bugs below.     |
| `emulator-test/`     | World file and harness to run either version in craftos-mcp.   |

## The mission control map

The second monitor can show a map instead of the event log (`map on`, `map off`):
every turtle drawn where its GPS says it is, every named point, at a scale that
fits whatever the base knows about, with a legend tying the marks to names.

Named places are how you avoid coordinates. Park a turtle where you want a place
recorded, select it on the base, and run `point deposit` (or give coordinates
outright). `points` lists them, `unpoint <name>` forgets one, and they are saved
with the rest of the registry. Then `goto deposit` sends the selected turtle
there, and on an advanced monitor you can simply **tap the map** - the turtle
goes to that spot, keeping the height it is already at.

## The recon surveyor

`survey.lua` flies a rectangle and maps one level of it:

```lua
sync lib
sync survey
survey depot -20 -20 20 20        -- name, then two opposite corners: x0 z0 x1 z1
survey depot -20 -20 20 20 62     -- ... and the level to record
```

The four numbers are **world coordinates** - the same ones F3 shows, and the ones
the base reports for a turtle - not positions relative to the turtle. They are two
opposite corners of the rectangle, and either order works.

It flies one block above the level, records the block under each cell, writes
`survey-depot.json` on the turtle, prints the summary and the map on a printer if
one is attached, and reports the whole map to the base. On the base, `surveys`
lists what has arrived and `map survey depot` draws it (a survey is usually wider
than a monitor, so `map survey depot 10 30` shows row 10 from column 30).

The flight is a serpentine through `lib/nav.lua`, so it never digs: it goes round
what is in the way, and a row it cannot reach is reported and left blank. The map
is drawn with one character per block - `#` stone, `~` water, `L` logs, `C`
chests, and the first letter of the name for anything else - and the JSON keeps
the real block names, so a survey doubles as a blueprint source.

## The fuel ferry

`fueler.lua` is the fleet's fuel run. It walks a list of named stops and looks after
the fuel at each one: a stop marked `source` is where it loads up (and refuels
itself), a stop with a `target` is restocked up to that level out of what it is
carrying, and any other stop is just read. Every level is kept in
`fueler-levels.json`, so "how much was there last time" survives a restart, and
reported to the base and written to `fueler.log`.

Park it on its **home base, facing east**, with its own fuel source chest directly in
front of it; it comes back here every lap to load:

```lua
sync lib
sync fueler
fueler
```

A stop to stock is given as the cell the turtle **stands on** and the way it turns
to face the chest. That cell is either **absolute** world coordinates (`x, y, z` -
the numbers F3 shows, and the ones the base reports for a turtle), or **relative to
home** (`dx, dy, dz`). `home` has no coordinates: it is the cell the turtle is
parked on. `facing` is the side the chest is on once the turtle is standing there,
and `target` is in fuel units, the same scale `turtle.getFuelLevel()` uses, so
`4000` is fifty coal. Tuning is at the top of the file:

```lua
local CFG = {
    stations = {
        -- home: no coordinates - the cell the turtle is parked on, its own source
        -- chest in front of it. It loads and refuels here.
        { name = "home", home = true, facing = "east", source = true },
        -- the chests to keep stocked, read from their west side (stand west, face east)
        { name = "chest-a", x = -227, y = 71, z = -56, facing = "east", target = 4000 },
        { name = "chest-b", x = -234, y = 70, z = -37, facing = "east", target = 4000 },
        -- ... or relative to home, which cancels a constant GPS offset:
        -- { name = "chest-a", dx = 13, dy = 1, dz = -6, facing = "east", target = 4000 },
        -- { name = "chest-b", dx = 6,  dy = 0, dz = 13, facing = "east", target = 4000 },
    },
    fuel_item   = "minecraft:coal", -- the fuel the ferry carries; any fuel item is taken
    fuel_target = 2000,   -- top the ferry's own tank up to this at the source
    reserve     = 300,    -- top the ferry's own tank up from its cargo below this
    carry       = 0,      -- most fuel items to load (0 = every free slot, 64 each)
    lap_wait    = 15,     -- seconds to idle between laps
    facing      = "east", -- the ferry starts facing east, its fuel chest in front
    climb       = 64,     -- how far above/below home it will fly to reach a chest
    node_limit  = 16000,  -- A* expansions before it gives up (nav default 3000)
}
```

`climb` matters: nav refuses any target more than `climb + 2` blocks from **home**
in height, so a chest on top of a tower or down a shaft is refused no matter how
open the route is. At startup the ferry prints its home and every stop the way the
planner sees it, with the height difference, so a refused stop is obvious:

```
home -240,70,-50 facing east, tank 100
  route to chest-a: stand -227,71,-56 facing east (d 13,1,-6) - 20 moves
  route to chest-b: stand -234,70,-37 facing east (d 6,0,13) - NO PATH: 28 from home in height, climb is 64
```

`d x,y,z` is the stop relative to the ferry: a large `dy` against the `climb` is
the fix, otherwise the stop cell is not somewhere the planner can reach.

A GPS tower that is not quite right shows up here as a wrong `home`. GPS reports
your position in the same coordinate frame you gave the hosts, so if a host's
coordinates are off - `gps host x y z` must be read off F3 - every fix is shifted,
which looks exactly like "position is relative to the tower". The ferry is the first
program that takes absolute coordinates from you; a constant shift cancels for the
farmer and the miner, which only ever move relative to where they are, so nothing
noticed. If `home` is not where you parked the turtle (`gps.locate 2` on the turtle
against F3 confirms it), either fix the hosts, or give the stops as `dx, dy, dz`
above and the shift cancels.

Add any fuel the chests hold to `CFG.fuel_values` (the classic values are there:
coal 80, charcoal 80, coal block 800, blaze rod 120, lava bucket 1000), so the
levels add up the way `turtle.getFuelLevel()` counts them. A GPS tower in range is
all the ferry needs to find its way; it never digs, so a stop it cannot reach is
reported and left for the next lap rather than drifted past.

One line is printed for every stop, each lap:

```
lap 1: home (source): 0 fuel, loaded 192, tank +1920
lap 1: chest-a: 1600 -> 4000 fuel, 50 items (target 4000, +30)
lap 1: chest-b: 0 -> 4000 fuel, 50 items (target 4000, +50)
```

`X -> Y fuel` is the chest's level before and after, in fuel units, and `+N` is how
many items went in. The ferry is not a fighter: it refuels itself out of its own
cargo, so it keeps enough to get home.

Every stop is pinged to the base as a `fuel` event as it is read or restocked, and
one more a lap carries every stop's level, so the base event log reads as a fuel
report and the speakers chime. From the base, `fuel [id]` sends the ferry on a lap
now, `home [id]` sends it back to its base, and `levels [id]` asks for the levels it
has recorded; it also answers `stop`/`status`/`goto`/`sethome`/`clearmap`.

The ferry keeps the home it recorded (`home_on_start = false`), so a reboot in the
middle of a lap does not move its base: `home`, and the source stop that starts each
lap, always aim at the cell it was first started on. Move its base by parking it
there and running `sethome` on the base, or delete `fueler-state.json` before the
next start (then it takes the cell it starts on).


## The shared library

`lib/link.lua` (the base protocol) is used by every program, and `lib/nav.lua`
(position and navigation) by the farmer, the miner, the surveyor and the fueler - melee keeps its own copy of
that side, which is where `nav.lua` was extracted from. Run `sync lib` once per
computer before syncing a program. Loading is idempotent: `init()` resets
everything, so a turtle that runs two programs in one shell session cannot inherit
the first one's state.

`nav` owns the position. It counts every move it makes and only takes a GPS fix
that agrees with that count, so a jumpy, offset or ambiguous tower cannot drag it
to a cell it is not standing in. It also owns the facing, the obstacles it has
bumped into, the A* planner and the named waypoints.

```lua
local nav = require("lib.nav")
nav.init{ role = "melee", facing = "west" }
nav.tick()                                             -- once per loop
local ok, why = nav.go(nav.waypoint("deposit"), { on_step = link.tick })
```

`link` owns the conversation with the base: the modem, the hello, the heartbeat,
commands, and reporting failures. It refuses to fail silently - a missing modem, a
*wired* modem, a token that does not match the base, a message it cannot read, a
command it does not understand and a crash all get said out loud and sent to the
base.

```lua
local link = require("lib.link")
link.init{ role = "farmer", state = nav }
link.start()
link.tick()
link.state("farming")
link.fatal("no seeds in the chest")      -- reports, then error()s
```

`nav.selfcheck()` and `link.check()` each return findings tagged
`ok`/`info`/`warn`/`bad`; `navcheck` prints them. Run it on a turtle that is
misbehaving, or `navcheck link` to also prove the base can hear it.

Every command a turtle hears is written to its log, with its action. A command
from a computer that is *not* the base - the case that looks exactly like a working
link, because statuses are broadcast - is logged and counted, and `link.check()`
reports it, rather than being ignored in silence.

## Starting on boot

When the server empties, every computer is unloaded and its program stops; when the
chunk loads again the computer reboots and runs `startup`. `startup.lua` walks a
turtle back to its home cell, faces the way it started, and then hands over to its
program - so a farmer stopped mid-pass does not wake up in the middle of the field
and start tilling from the wrong cell:

```lua
sync lib
sync farmer
sync startup
```

Set `ROLE`, `HOME` and `FACING` at the top of `startup.lua` to the program this
turtle runs and where it belongs - home on `-225,71,-56` facing north, for this
farmer. The first time it runs with no home on file it pins that one; after that the
recorded home is used, so `sethome` on the base can move it. If `startup` cannot get
a position, or cannot get home, it says so and does **not** start the program: a
farmer working from the wrong cell would till the wrong ground.

The farmer keeps the home it recorded (`home_on_start = false`) rather than
re-taking it from wherever it woke up, faces north at its first cell instead of
working the direction out, and answers `sethome`.

## Forgetting obstacles

A turtle remembers the solid cells it has bumped into, so `nav` plans around them
next time. That memory is the one part of a turtle's state that goes stale: the
world changes, or - as happened here - the cells were recorded while the GPS was
offset, so they now sit in the wrong place.

The easy way is from the base: `clearmap <id>` clears it on a **running** turtle, in
memory, so nothing needs restarting. (A farmer that is running is fine - the command
is handled between its moves.)

On the turtle itself, `clearmap.lua` edits the state files directly, for when you
are at a shell instead of the base:

```lua
sync clearmap
clearmap              -- every *-state.json in this folder
clearmap farmer       -- just farmer-state.json
clearmap farmer home  -- ... and forget home too, so it is re-taken where parked
```

To get to that shell, stop the program first - `stop <id>` on the base makes a
farmer finish its pass and quit cleanly, or Ctrl+T stops it where it is. Clear the
map, then start the program again (or reboot). A program that is still running holds
its own copy of the map and would write it straight back, so clear it while stopped.

If your home also looks wrong after a GPS fix, `clearmap <role> home` drops it too,
and `startup` re-takes it (or `startup.lua`'s `HOME` seeds it again).

## Farm setup

Park the turtle on the field's own **starting cell** - the corner with the
chests, bottom left - **facing along the first column** (the direction it farms
in), with:

* a tool equipped on a side: a hoe or a pickaxe. Without a tool
  `turtle.digDown()` fails with `No tool to dig with` and nothing is ever
  harvested.
* seeds somewhere in its inventory (slot 1 by preference).
* the **fuel (coal) chest** one block to its **left** and the **dump chest** one
  block **behind** it. The script checks the chest it is about to use, so a
  wrong parking spot is an error rather than a pile of wheat on the ground.
* farmland 4 columns x 10 cells, with water so it does not dry out into dirt. If
  a cell is not farmland the plant fails there and that cell stays empty.

No compass direction is assumed. The field runs away from the turtle, the other
three columns are to its right, and it comes home along the near edge. That
return trip lands on the first column only when there is an **even** number of
columns, so an odd count is refused at startup rather than farming the wrong
route.

Geometry: 4 columns x 10 cells = 40 crops. The turtle starts on one of them, so
a column is 9 moves and the whole pass is 36 moves plus 3 sideways steps and 3
back home: **42 moves, 42 fuel**.

Tuning is at the top of the file:

```lua
local CFG = {
    columns       = 4,    -- field columns, farmed one after the other
    column_len    = 10,   -- cells per column, counting the one it starts on
    seed_slot     = 1,    -- seeds are left here after a dump
    seed_reserve  = nil,  -- seeds kept for the next pass; default one pass + 16
    fuel_target   = 1000, -- top the tank up to this at home
    max_wait      = 1800, -- longest wait for the start cell to ripen (30 min)
    wait_for_ripe = true,
}
```

## How the farm works

One cycle is: `unload_and_refuel()` at home -> `farm_pass()` -> `to_home()` ->
report -> wait for the start cell to ripen. It prints one line per pass, plus
anything that went wrong:

```
pass 12: fuel 1958 | 40 cut, 40 planted
```

`cut` and `planted` are what the pass did. Only real issues are appended after
the second `|`: `N not replanted` (a plant failed), `N on the floor` (the
harvest was not handed to the turtle, so the second walk ran), and `N still
growing` when the pass harvested nothing because the field was not ready. At
home the turtle turns left to the fuel chest, turns left again to the dump
chest, then turns back to face the first column and starts farming. It empties
itself *before* it farms rather than halfway through.

A pass is a serpentine: 10 cells away from home up the first column, sideways
into the next, 10 cells back down it, and so on for all four, then home along the
near edge.

* `tend()` looks down: if the crop is ripe it digs it, then plants a seed if the
  cell is empty. Ripeness is looked up per crop in `MAX_AGE` (wheat, carrots and
  potatoes ripen at 7, beetroot and nether wart at 3), and the age is read
  through `tonumber` in case a version hands back a string.
* Digging normally needs no follow-up collection: CC:Tweaked routes a broken
  block's drops straight into the turtle's inventory, and only overflow, when the
  inventory is full, is thrown behind it. Not every setup does - a tool that can
  be *used* on the crop, or a harvest mod answering the interaction, can leave
  them on the floor - so after each dig it calls `suckDown()` once, which costs no
  fuel and no movement.
* If that ever finds something, the pack is leaving the harvest on the floor, so
  after the pass it walks the field a second time with no digging, sucking every
  cell. That is 39 moves against 42 for the pass itself, where chasing each
  cell's neighbours one by one cost 8 moves a cell. A pack that hands the drops
  over never pays it: no `on the floor` issue in the pass line means no second
  walk.
* Drops that bounce right off the edge of the field are not chased.
* `deposit()` empties the crop into the chest and drops the seeds beyond
  `SEED_RESERVE` (one pass plus a margin, 60 by default). A pass plants 44 seeds
  and a harvest returns roughly twice that, so the surplus has to leave or the
  16 slots fill with seeds and every harvest after that lands on the ground. It
  retries while the chest is full, so a full chest cannot quietly fill the
  turtle up.
* `refuel()` picks an empty slot, selects it, sucks coal into it and burns one
  item at a time until it reaches `fuel_target`. `suck()` and `refuel()` both act
  on the *selected* slot, so the selection matters. Leftover coal is dropped back
  into the fuel chest.
* Movement, dig, plant, deposit and refuel failures stop the program with a
  message instead of letting the pattern drift.

Costs, measured in the emulator: **42 moves per pass (~42 fuel)** when the pack hands
the harvest over, and 78 when it needs the second walk (39 + 39). 40 crops dug
and replanted. Digging and placing are free.

## What was wrong with the first version

Kept in the repo so the history is visible. The first version:

1. never returned to the field. After the last row it drove to the base and
   started the next pass from there, at a heading 90 degrees off, so pass 2
   farmed around the base instead of the field (measured: edits spread over
   z = -6..+4, 49 blocks tilled into farmland by the hoe).
2. refuelled at a threshold of 500 fuel while a pass cost 762, so it started
   passes it could not finish. With 300 fuel it stopped on cell 17 of 44; a full
   run went 1955 -> 0 and then sat still forever, silently, with no error.
3. refuelled from the wrong slot. `suck()` fills from the selected slot, so the
   coal landed in slot 2 while `refuel()` read slot 1 (the seeds) and returned
   `Items not combustible`. Fuel never went up, and the coal was later deposited
   into the wheat chest.
4. spent 16 moves per cell on a 3x3 sweep after digging, to collect drops that
   were already in the inventory: 704 of the 762 fuel per pass.
5. never deposited surplus seeds, so they filled all 16 slots over time and
   every harvest after that was thrown on the ground (CC:Tweaked drops what does
   not fit behind the turtle). Measured with a full turtle: every crop dug, 0
   wheat held, nothing deposited. `farmer.lua` now keeps `SEED_RESERVE` seeds and puts
   the rest in the chest, empties the inventory before it farms, and refuses to
   run if the chest it is about to drop into is not there.

Smaller issues in the first version: `age == 7` only suits wheat/carrots/potatoes,
the field is really 11 x 4 rather than 10 x 4, planting was done twice per turn
cell, `digDown()` on an empty cell tills the block below when a hoe is equipped,
movement return values were ignored, and every movement failure slid the whole
pattern without a word.

## Farm troubleshooting

Run it and read the `pass N:` line, it usually says what is happening.

| What you see                            | What it means                                                                                                                                                                        |
| --------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `0 cut` with `40 still growing`         | The crops are not ripe yet. It waits after each pass (up to `max_wait`, 30 minutes), prints `waiting for the first cell to ripen` once, then `still waiting: N min` every five minutes. |
| `40 on the floor` in a pass line        | The harvest is being left on the floor and the turtle is walking the field a second time to pick it up, 78 moves a pass instead of 42. Usually a tool that can be used on the crop (a hoe) or a harvest mod answering the interaction - a pickaxe avoids that. |
| `N not replanted` in a pass line        | A replant failed somewhere. Dry farmland that has reverted to dirt is the usual reason; put water in the field.                                                                         |
| nothing at all, it just sits there      | It is waiting for the crop under it to ripen: `waiting for the first cell to ripen`, then `still waiting:` every five minutes.                                                          |
| `no fuel chest in front (found ...)`    | It is not on its home cell, or the chests are not where it expects. Nothing is dropped in that case.                                                                                  |
| `dump chest is full - waiting for room` | Empty the dump chest. It waits and retries for two minutes first, and says so once per dump.                                                                                           |
| `out of seeds`                          | The dump took seeds it needs, or the field has holes it cannot fill.                                                                                                                    |

## Quarry setup

`miner.lua` clears a rectangular quarry below itself. Park it on the grid's own
**starting cell** - the bottom left corner of the x/z footprint, **on top of the
first block it will remove** - **facing along the first column** (the direction
it mines in), with:

* a pickaxe equipped. Without a tool `turtle.digDown()` fails with
  `No tool to dig with`, and the program stops on the first step of the shaft.
* the **fuel (coal) chest** one block to its **left** and the **dump chest** one
  block **behind** it, both on the surface. It checks the chest in front before
  dropping or sucking, so a wrong parking spot is an error rather than a pile of
  cobblestone on the ground.
* **a stack of cobblestone** in the inventory, or whatever `CFG.seal_item` names.
  Each water/lava source in the way is replaced with one of these; the plug is
  dug back up as the turtle steps through, so the stack is not used up in normal
  operation. Only a plug left behind by an aborted job is lost. With no seal
  blocks the turtle still crosses fluids (it swims, see below); it just cannot
  consume the source first.
* solid ground under it: that block is layer 1. The turtle itself is parked one
  block above layer 1, and layers 2, 3, ... are below that.

Nothing to the left or behind the turtle is mined, so the ground under the
chests is safe. No compass direction is assumed: the grid runs away from the
turtle, the other columns are to its right and the layers are below it.

Geometry: 4 columns x 10 cells x 4 layers = **160 blocks**. A layer is the same
42-move serpentine as the farm, plus 2 moves for every block of depth (down and
back up), so the four layers are `42*4 + 2*(1+2+3+4)` = **188 moves, 188 fuel**.
Digging, placing and sealing are free. A mid-layer dump run costs twice the moves
made so far in that layer (home and back).

Tuning is at the top of the file:

```lua
local CFG = {
    columns      = 4,    -- grid columns, mined one after the other
    column_len   = 10,   -- cells per column, counting the one it starts on
    layers       = 4,    -- block layers below the turtle; layer 1 is under it
    already_done = 0,    -- whole layers already quarried above a restart
    fuel_target  = 1000, -- top the tank up to this at the surface
    seal_item    = "minecraft:cobblestone", -- block used to plug fluid sources
    seal_reserve = 64,   -- blocks of seal_item kept through a dump
    seal_tries   = 3,    -- seals spent on one cell before swimming instead
    step_tries   = 32,   -- clear attempts per step (falls can need several)
    settle       = 0.15, -- seconds to let falls/liquids move after a dig
    slot_margin  = 3,    -- empty slots that trigger a mid-layer dump
    break_containers = false, -- dig chests/barrels too, risking their contents
    extra_fluids = {},   -- ["modid:block"] = "water"/"lava", for modded fluids
}
```

`layers` is the number to change for a deeper quarry. `columns` must stay
**even**, for the same near-edge walk home as the farm. `fuel_target` must cover
a layer **and the rescue trip back** (`2 x LAYER_COST`), because the turtle only
refuels at the surface: a smaller tank could strand it after a mid-layer dump, so
startup refuses one. `extra_fluids` is for modded liquids whose block name
`miner.lua` does not know.

### Resuming a stopped quarry

If the turtle was stopped after finishing some complete layers, park it back on
the start cell and set `already_done` to the number of finished layers. It walks
down the old (now open) shaft through them, then starts the serpentine at the
next layer - the dead area is not walked again.

With `columns = 10, column_len = 10, layers = 40, already_done = 30`:

```
quarry: 10 x 10 cells, layers 31-40 of 40 = 1000 blocks | fuel 1000, seals 64
layer 31/40: fuel 830
...
quarry complete: 1000 blocks cleared (from layer 31; 30 already done) | fuel 890
```

Count a layer as done only if it was fully mined. If the last layer was only
partly done, leave it out of `already_done` so this run finishes it.
`already_done` must be a whole number from `0` to `layers - 1`.

The turtle must be back on the surface start cell with both chests in place
before restarting, and the old shaft has to be open above the resume layer (the
turtle clears drops or liquids it meets on the way down as usual).

## How the quarry works

One cycle is one layer:

1. `shaft(layer, "down")`: step down the shaft at home, clearing the way.
2. `mine_layer()`: the farm's serpentine, with `enter()` on every cell.
3. `to_home()`: back along the near edge.
4. `shaft(layer, "up")`: back up to the surface.
5. `unload_and_refuel()`: turn twice to the dump chest behind, empty the
   inventory (keeping the seal reserve), turn right to the fuel chest on the
   left, top the tank up, turn right to face the first column again.

It prints a short report each time it is back at the surface:

```
quarry: 4 x 10 cells, 4 layers = 160 blocks | fuel 1000, seals 64
layer 1/4: fuel 956
layer 2/4: fuel 990 | swam 2
...
quarry complete: 160 blocks cleared | fuel 972
```

Each `layer` line is the fuel left when it got home, before the chest top-up,
then only the things worth knowing, if any: `sealed N` fluid sources plugged,
`swam N` fluid cells crossed without a plug, `falls N` blocks that dropped into
the way, and `rescues N` mid-layer dump runs. The startup line has the grid and
seal stock; the final line has the block count and final fuel. A hard stop also
names the layer/column/cell and the work done. The same lines are appended to
`miner.log`, and a stop also writes `miner-stop.txt` (see below) - useful because
a restart can clear the screen. The miner is a **one-shot job**: there is
nothing to regrow, so it stops when `layers` is done, parked on the start cell
facing the first column.

Every move goes through `enter(dir)`:

* **Inspect first.** The block in the way is read with `inspect`/`inspectUp`/
  `inspectDown` before it is touched.
* **A fluid source is plugged.** `place` puts one seal block into the cell (CC's
  placement falls back to the turtle's own face, so it works with no other block
  nearby), which consumes the source. The plug is dug and stepped through. A
  flowing fluid has its source elsewhere, so the turtle swims instead of wasting
  plugs. CC:Tweaked lets a turtle move into any liquid and has no lava damage
  path, so swimming is safe even in lava - it is only wet.
* **Falling blocks re-check.** After every dig it sleeps for `CFG.settle`,
  inspects again and digs whatever sand, gravel or concrete powder dropped into
  the cell. The same loop handles a fall that blocks a retreat.
* **A full inventory is emptied.** Before each dig it counts empty slots. At
  `CFG.slot_margin` it walks back along its journal of moves, dumps and refuels,
  replays the journal to the same cell and carries on - so nothing is thrown
  behind the turtle.
* **A hard stop is survivable.** Bedrock, a protected block, a chest/barrel
  (unless `break_containers = true`), a missing pickaxe or a full dump chest stop
  the job. The turtle walks back along its journal first, then reports the layer,
  column and cell of the obstacle and what it had done. A full dump chest prints
  `dump chest is full - waiting for room` once, retries for two minutes, and then
  stops - at the surface, next to the chest.

Limits:

* a large body of flowing water or lava is crossed, not drained: the part of the
  layer it touches stays wet and the crossing is reported as `swam`. Only
  sources directly in the turtle's path are consumed.
* containers are obstacles by default, because breaking one can spill more than
  16 slots can take. Set `break_containers = true` to break them anyway.
* it places no torches, sorts no ore and keeps nothing except the seal reserve.
* the seal item must be a normal block - not a gravity block, and not a fluid.
* a modded fluid must be added to `CFG.extra_fluids`; otherwise it looks like a
  solid block and stops the job.
* if the way home is blocked by something it cannot dig - bedrock, or a
  protected block - it stops where it is and says so instead of guessing.
* `settle` catches falling blocks and water; lava spreads more slowly, so a
  source just out of sight can still seep in behind the turtle. It is lavaproof,
  so that only makes the pit wetter, and the crossing is reported.
* it does not fight mobs or survive explosions; a creeper that reaches it can
  still destroy it.

### When the miner stops

It never clears the terminal itself, so a blank screen means something else did:
a server/chunk restart, a startup wrapper, or the computer is off. The output is
recorded anyway:

* `cat miner-stop.txt` - the last stop: exact layer/column/cell, the reason, a
  hint, fuel, the equipped tool, the work done and the seal stock.
* `cat miner.log` - append-only: the startup line, every layer line, and the
  stop or completion. It survives restarts. `rm miner.log` when it gets long.

Example `miner-stop.txt`:

```
at layer 31, column 2, cell 7
reason: forward 1 of 1: minecraft:chest in the way (break_containers is off)
hint: a container is in the way: set CFG.break_containers = true (with room), or skip this layer with CFG.already_done
retreat: ok
fuel: 9986
tool: minecraft:diamond_pickaxe
work: dug 6, sealed 0, swam 0, falls 0, rescues 0
seals held: 64
```

A stop at the same cell twice is almost always a block:

| `reason:` says                              | What to do                                                                                                                                                |
| ------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `... chest/barrel ... in the way`           | Set `CFG.break_containers = true` if the turtle has room for the loot, or skip this layer with `already_done` (the layer stays partly mined).                |
| `Cannot break unbreakable block`            | Bedrock or an unbreakable mod block. Stop above it with a smaller `CFG.layers`, or skip the layer with `already_done` and mine below it if its shaft is clear. |
| `Cannot break protected block`              | A claim/spawn-protected area. Move the grid or skip the layer.                                                                                            |
| `No tool to dig with`                       | `tool: none` in the file: the pickaxe is missing or broke. Equip one.                                                                                       |
| `Cannot break block with this tool`         | The pickaxe is too weak for that block (e.g. iron on obsidian). Use a better one.                                                                           |
| `the way would not clear: <block> (...)`    | A falling block or entity keeps refilling the cell. Raise `CFG.step_tries`/`CFG.settle`, or clear it.                                                       |
| `could not swim through ...`                | An obstruction in a fluid cell. Clear it or retry.                                                                                                        |

If `layer 31` is blocked and you want to carry on below it, set
`already_done = 31`; the next run starts at layer 32 and leaves the blocked
layer partly mined. This only works when the home shaft through it is clear -
if the reason says `layer 31, shaft`, the turtle cannot get past it.

The fuel target is not the cause when `fuel:` is high; it only controls the
surface top-up, and the startup guard already ensures a layer plus the rescue
trip fit in the tank.

The program warns at startup if no tool is equipped. If `miner.log` shows the
same `quarry:` line and stop over and over, a startup wrapper is relaunching the
miner (and may be the thing clearing the screen): fix the wrapper or the block,
whichever applies.

## Base station

`controller.lua` is the fleet console. It needs a computer with a **wireless
modem directly on one of the computer's own sides**; a modem attached to a
monitor is not visible to the computer (a monitor does not bridge its attached
peripherals). A wired modem on the computer with a cable to a wired modem on the
monitor lets the computer see the monitor, but the wireless modem still has to
be on the computer or a wired-exposed block. Once a modem is on the computer,
everything else is detected if present:

* one or two **monitors** - the largest shows the fleet, the second the event log;
  with one it splits, and two the same size are ordered by their peripheral name
  so the fleet does not change sides between restarts. The fleet is a table of
  `NAME STATE FUEL POS HITS AGE` columns, each sized to its contents and separated
  by a gutter that widens to fill a bigger monitor (the role is not shown: the
  nametag is the handle); the columns that do not fit are dropped from the least
  important end. Only **advanced** monitors are touch screens: they get clickable
  rows and a `[HUNT] [HOME] [STOP] [STATUS] [SCAN]` footer (as many as fit). A
  monitor is `round((blocks - 0.3125) / (scale * 6 / 64))` characters wide and
  `round((blocks - 0.3125) / (scale * 9 / 64))` lines tall, so at scale 0.5 one
  block is 15 x 10, a 3 x 2 wall is 57 x 24 and a 4 x 2 wall is 79 x 24. Each
  monitor is written a line at a time, and only when that line has changed, so a
  busy fleet does not make the screens flicker: they are cleared once, at the first
  draw and after a resize. The terminal is always the command console.
* **speakers** - a cue when a turtle links, when it is low on fuel, on a command
  and on an event. `sound <name>` tests one.
* a **redstone relay** - `relay <side> on|off|status`; sides are the relay's own
  `top/bottom/left/right/front/back`.
* a **disk drive** - the registry (`controller-data.json`) is written locally and
  copied to the inserted disk on every save.
* a **printer** - `report` prints the fleet and the last events; it needs paper
  and ink.

Install and run:

```lua
sync controller
controller
```

Commands:

```
help
devices                  list peripherals the computer can see
list                     show every known turtle
select <id|name>        choose the default target
hunt [id]                start hunting
home [id]                return to its home
stop [id]                stop where it is
status [id]              ask for a status update now
goto <x> <y> <z> [id]    navigate to a GPS position
sethome [id]             make the turtle's current position its home
drop [id]                go home and empty loot into the chest in front
refuel [id]              go home and refuel from the chest/inventory
clearmap [id]            forget remembered obstacles
fuel [id]                send the fuel ferry on a lap now
levels [id]              ask the fuel ferry for the levels it recorded
scan                     broadcast a discovery/link request
relay <side> on|off|status
report                   print a fleet report
sound <name> [volume] [pitch]
save / load              registry to/from controller-data.json and the disk
clear                    clear the event log
quit
```

A turtle's **name** is its nametag. Every turtle sends `os.getComputerLabel()`,
so the fleet list, the event log and both monitors show the name you gave it, and
fall back to its role when it has no label. Commands take an id **or a name**
(`select Quarry`, `hunt Wheat`, `stop blade`); a unique name prefix is enough.

`CFG.token` in `controller.lua` and every turtle (`CFG.token` in `melee.lua`,
`LINK.token` in `farmer.lua`/`miner.lua`) is a shared secret: commands and
telemetry with the wrong token are ignored. Change it in all of them on a server
with other players. `CFG.alarm_fuel` (default 100) is the low-fuel warning level.
`CFG.offline_after` marks a turtle offline after 30 seconds without a message.

The base writes `/controller-data.json` and, when a data disk is mounted, a copy
to the disk. It loads the local file first and falls back to the disk. Normal
monitors are display-only and get no footer; touch is only available on advanced
ones, so the terminal commands are the reliable interface.

## Melee turtle

`melee.lua` is for an **advanced wireless melee turtle** with a sword upgrade
and a wireless modem. A GPS tower must be in range (four satellites). Park it on
the spot that should be **home**, facing the chest you want `drop`/`refuel` to
use, then:

```lua
sync melee
melee
```

On start it takes a GPS fix, takes that position as home, records home and the
facing in `melee-state.json`, and broadcasts a hello. The base links
automatically (or `scan` on the base); the turtle then waits for commands.
`CFG.auto_hunt = true` starts hunting on boot instead.

### Home and navigation

* **home** is a GPS position plus a facing. Park the turtle on its home spot
  before starting it: the position it starts on is taken as home on every boot
  (`CFG.home_on_start = true`). Set that to `false` to keep the home recorded in
  `melee-state.json` instead, for a turtle that is restarted away from home.
  `sethome` on the base updates it at any time.
* **facing** is calibrated by moving one cell forward/back and comparing GPS
  fixes. If that is wrong, or both cells are blocked (a chest in front and a
  wall behind), set `CFG.facing = "west"` in the repo copy of `melee.lua`.
  `West`, `W`, `w` and n/s/e/w are accepted. A set `CFG.facing` is authoritative:
  it skips calibration and overrides the saved facing. Edit the repo copy and
  `sync melee`, or edit the turtle's copy after syncing.
* **obstacle memory**: when a move is refused by a solid block, the cell is added
  to a persistent blocked map (`melee-state.json`, capped at `CFG.max_blocked`).
  A* plans around those cells; `clearmap` forgets them if the world changed.
* **The A-star planner** searches a bounded box (`CFG.plan_margin`) around each
  leg, with horizontal moves cost 1 and vertical moves cost 3, so it walks around
  a house before it flies over one. `CFG.max_climb` is the highest above home it
  will fly. Long `goto`s are broken into `CFG.plan_step` legs. A blocked cell
  keeps the hunt's waypoint: the route is redrawn around the obstacle instead of
  the turtle wandering off to a fresh one.
* It **never digs**. A wall stays a wall; if no path exists it reports
  `stuck`/`no path` and goes idle rather than damaging the base.
* GPS is checked every `CFG.gps_every` moves. The turtle counts every move it
  makes, so it is a good judge of where it is: a fix further than
  `CFG.gps_max_jump` from that cell is a bad reading, not a move. It is ignored,
  the turtle keeps dead reckoning, and the base is told (`gps=false`, plus an
  event naming the offset). A jumpy or offset GPS tower used to drag the turtle
  to a cell it was not standing in, and every route was then drawn from there -
  which is what made it wander and hover along a line.
* Hunt waypoints sit on the level the turtle walks at (`home.y`), never a block
  below it: that cell is the floor, and a refused move into it left a phantom
  obstacle in the map.

### Hunting

`hunt` picks random waypoints within `CFG.radius` of home, plans to each one, and
attacks at every step (and a four-way plus up/down scan every `CFG.scan_every`
moves). A move refused by an *entity* (the cell is air but movement fails) is
answered by attacking in that direction and retrying. It counts `hits`; actual
drops stay in its inventory and are reported as `inv`.

It returns home when fuel drops below `CFG.fuel_reserve` (80) or fewer than
`CFG.slot_margin` (2) inventory slots are free, and reports `returning`. At home
`drop`/`refuel` face `home.facing`: put a chest there if you want automatic loot
and coal handling. `drop` keeps coal/charcoal; `refuel` burns fuel items in the
inventory or sucks coal from the chest.

Commands accepted: `hunt`, `home`, `stop`, `status`, `goto <x> <y> <z>`,
`sethome`, `drop`, `refuel`, `clearmap`, `link`. The turtle writes
`melee.log` and `melee-state.json`; the first is the full command/state history
and the second is home/facing/base/blocked cells. Delete `melee-state.json` to
forget all of them (or `clearmap` for just the obstacles).

Tuning at the top of `melee.lua`:

```lua
local CFG = {
    token        = "turtlenet",  -- must match controller.lua
    radius       = 16,           -- hunt waypoints stay this close to home
    plan_step    = 10,           -- longest leg of a long goto
    plan_margin  = 8,            -- cells A* explores around a leg
    max_climb    = 6,            -- highest above home it will fly
    gps_every    = 8,            -- moves between GPS checks
    gps_max_jump = 2,            -- a fix further than this from the tracked cell is a bad fix
    heartbeat    = 5,            -- seconds between status reports
    scan_every   = 3,            -- moves between attack scans
    fuel_reserve = 80,           -- return home below this
    slot_margin  = 2,            -- return home when fewer slots are free
    attack_tries = 6,            -- attacks before giving up on an entity
    auto_hunt    = false,        -- start hunting on boot
    home_on_start = true,        -- take the starting GPS position as home
    max_blocked  = 512,          -- blocked cells remembered
    facing       = "west",       -- forced instead of GPS calibration
}
```

### Turtle protocol

The base and every turtle speak rednet on `PROTOCOL = "turtlenet"`. Every
message carries `v`, `token`, `id`, `role` and `name`:

* turtle -> base: `hello`/`status` with `state`, `pos`, `home`, `facing`, `fuel`,
  `hits`, `inv`, `blocked`, `gps`; or `event` with `kind`/`text`.
* base -> turtle: `link` (adopt this base) or `cmd` with `action`/`args`.
* A turtle broadcasts hello at startup and after a link, so a stale saved base ID
  cannot hide it. Normal statuses go to the linked base; errors are broadcast, and
  the base marks a turtle `error` only when it reports one (any other event leaves
  its state alone).

`melee.lua`, `farmer.lua` and `miner.lua` all speak this. Each opens every modem,
says hello at startup and after a link, reports its state and fuel on a heartbeat,
and answers `status` and `stop`. A failure is broadcast as an `error` event, so
the base shows that turtle as `error` and logs the reason. `stop` is graceful -
the farmer finishes the pass it is on and the miner retreats along its journal, so
neither strands itself away from home.

Set the shared secret in `controller.lua` (`CFG.token`) and in every turtle
(`CFG.token` in `melee.lua`, `LINK.token` in `farmer.lua`/`miner.lua`). To add
another turtle type (a builder), give it the same hello/status/event poll and
command handler; the base lists it by role and can send the common commands. The
base stores the fleet in `controller-data.json`.

### If it doesn't work

| Symptom | Check |
| --- | --- |
| base says `no modem found` | attach the wireless modem to the computer itself; a modem on a monitor is not visible; run `devices` |
| base shows a turtle as offline | the turtle's wireless modem, the `CFG.token` in both files, and that `melee` is running |
| turtle `no GPS fix` | the GPS tower has four satellites and the wireless modem is open; `gps.locate 2` on the turtle should return a position |
| turtle `cannot determine facing` | the startup line prints `CFG.facing=...`; if it says `nil`, the turtle is running a file where the edit did not stick (sync overwrote it or you edited another copy); set `CFG.facing = "west"` and restart `melee` |
| turtle `stuck` / `no path` | `clearmap` after the world changed, `sethome`, or raise `CFG.max_climb`/`radius` |
| melee wanders, hovers, or traces a line | `clearmap` first (a stale obstacle map), then read `melee.log`: `gps fix ignored` means the GPS tower is offset or jumpy - that is now ignored rather than followed, but the tower still wants fixing |
| any turtle is behaving oddly | run `navcheck` on it (and `navcheck link`): it names the broken thing - no modem, a wired modem, a token that does not match the base, or a tower the turtle disagrees with |
| `no chest in front` on drop/refuel | place a chest where the turtle faces at home, then `sethome` to record the facing |
| a base monitor is blank | normal monitors have no touch; the terminal commands always work; check the `peripheral` events/connection |
| base does not see a wired turtle | both modems are opened automatically; check the wired network and `rednet.open` |
| base never lists the melee | the base modem must be on the computer (run `devices`); the melee now broadcasts hello even when its facing is bad, and startup errors are broadcast; check `melee.log`, `list`, and `scan` |

## Emulator check

The `emulator-test/` folder has a farmer world file (a 4 x 10 ripe wheat
field, farmland, both chests, hoe equipped, turtle on its home cell) and a harness that runs a
program unchanged and counts what the turtle actually did. It stops when the
turtle is back on its start pose, so pass the number of cycles and the pose it is
parked in. With [craftos-mcp](https://github.com/Akkiruk/craftos-mcp):

```bash
craftos-mcp run emulator-test/harness.lua 1 farmer.lua 0,9,north \
    --world emulator-test/world-farm.json --dir . --monitor top:8x6 \
    --timeout 60 --timescale 20
```

The report is drawn on the monitor: pose per cycle, fuel, dig/plant/deposit
counts, refuels, and both chests' contents. One pass of `farmer.lua` should
report:

```
c1 at (0,9) facing north fuel 1958 moves 42
   dig ok 40 fail 0 | plant ok 40 fail 0 | suckDown 0 calls 0 ok
   drop ok 1 fail 0 | suck ok 0 fail 0 | inv wheat 40 seeds 124
   distinct cells dug 40 | expected wheat 40, wheat held 40
c2 at (0,9) facing north fuel 1916 moves 42
   dig ok 0 fail 0 | plant ok 0 fail 0 | suckDown 0 calls 0 ok
   drop ok 3 fail 0 | suck ok 0 fail 0 | inv wheat 0 seeds 56
   distinct cells dug 0 | expected wheat 0, wheat held 0
```

42 moves and 42 fuel per pass, 40 crops harvested and replanted, and every
harvested wheat accounted for: held at the end of the pass that dug it, gone
from the inventory after the next deposit (cycle 2 here digs nothing because the
emulator does not regrow crops). The seed counts move around between runs, since
a harvest returns 0 to 3 of them. The first version never returns to its start
cell, so the harness runs it to the timeout instead of drawing a report; watch
its live state in that case:

```bash
craftos-mcp run old/farmer-v1.lua --world emulator-test/world-farm.json --dir . --timeout 60 --timescale 20
```

The harness report is farm-shaped (plants, seeds, wheat), so it does not fit a
quarry, and there is no miner world file yet. `miner.lua` was instead checked
with Lua 5.4 against a stub turtle and a block-level world that models vanilla
behavior: movement into air and liquids, source versus flowing fluids, `place`
replacing a fluid source, falling sand/gravel, and drops filling the inventory.
All of these passed:

* clean stone at 4 x 10 x 4, 2 x 5 x 5, 2 x 1 x 1, 2 x 3 x 3, 4 x 7 x 9,
  6 x 2 x 2 and 8 x 3 x 2: every block dug once, 188 moves for 4 x 10 x 4, home
  on the start pose, nothing spilled;
* a full 10 x 10 x 40 run: 4000 blocks in 5960 moves, home, nothing spilled;
* resumed 10 x 10 x 40 runs with 30 layers already done (1000 blocks in 1790
  moves) and with 39 done (100 blocks in 188 moves): starts at the right layer,
  leaves the finished layers alone, home, nothing spilled; water, lava, bedrock,
  container and inventory-pressure cases were also run on a resumed layer;
* a water source, a lava source, a 2 x 2 lava pool and a water source in the
  shaft: sources sealed and consumed or swum, all solids still dug, home;
* a 3 x 3 region of flowing water: every wet cell swum, no seals wasted on it;
* sand and gravel falling in from above the layer: re-dug and counted as `falls`;
* bedrock at layer 1, at layer 4 and mid-column on layer 2: the job stops, the
  turtle walks back to the start pose, and the message names the
  layer/column/cell;
* the stop post-mortem (`miner-stop.txt`) and append-only `miner.log` are written
  for bedrock, container, missing-tool and stuck-block stops, with the reason,
  hint, fuel, tool and progress; a clean run logs the start, every layer and the
  completion;
* a chest in the path (stops and names it), a missing pickaxe (stops at the
  shaft), odd `columns`, a too-small `fuel_target` and a 50-fuel tank (all
  refused at startup);
* a lava source with no seal blocks loaded: swum, job completes;
* 40 unique ore types: 12 mid-layer dump runs, 800 moves, nothing spilled,
  final inventory just the seal reserve;
* unique ores plus water, and unique ores plus bedrock: rescues and hazards
  interact correctly.

`controller.lua` and `melee.lua` were checked against their own Lua 5.4 stub
harnesses:

* base: a hello/status, `hunt`, `relay top on`, `report`, `save` and `quit` were
  scripted. The harness saw the link and hunt commands, the discovery broadcast,
  a printed page, the relay turning on, six speaker cues, 16 monitor draws, and
  both `controller-data.json` and the disk copy; the registry kept the hunting
  status and the base exited cleanly;
* melee `goto`: a walled world with a mob, a `goto` behind the wall, then `home`.
  It killed the mob, remembered the wall, took 32 moves, saved the blocked map
  and returned home;
* melee `hunt`: the same world with a `hunt` command and a `home` after three
  reports; 222 moves, home again, and it never entered a wall cell.

The craftos-mcp world file in `emulator-test/` is still the farm; the base and
melee are covered by the stub harnesses rather than that emulator.
