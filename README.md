# ComputerCraft farming turtles

CC:Tweaked turtle programs for Minecraft. Right now: one wheat farm turtle for a
4 x 10 field that harvests, replants, dumps the crop into one chest and refuels
from another.

## Install on a computer or turtle

Grab the updater once (the server must have the `http` API enabled):

```lua
wget https://raw.githubusercontent.com/daltonyxdonovan/computercraft-turtles/main/sync
```

After that, `sync` keeps itself and everything else current:

```lua
sync <file> [local name]   -- any file in the repo, with or without .lua
sync farmer                -- ./farmer.lua
sync farmer startup        -- the same file, installed as startup so it runs on boot
sync old/farmer-v1         -- ./farmer-v1.lua
sync sync                  -- update the updater itself
sync                       -- list everything in the repo
```

`sync` downloads to a temp file and only replaces the old one once it has arrived
whole and parses, so a failed download leaves the working copy alone. On a colour
terminal it says whether the file was installed, updated or already current.

## What's here

| File                 | What it is                                                     |
| -------------------- | -------------------------------------------------------------- |
| `farmer.lua`         | The wheat farm turtle. This is the one to sync.                |
| `sync`               | Installer/updater: `sync <file> [local name]`.                 |
| `old/farmer-v1.lua`  | The first version, kept for reference. Has the bugs below.     |
| `emulator-test/`     | World file and harness to run either version in craftos-mcp.   |

## Setup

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
    max_wait      = 60,   -- longest wait for the start cell to ripen
    wait_for_ripe = true,
}
```

## How it works

One cycle is: `unload_and_refuel()` at home -> `farm_pass()` -> `to_home()` ->
wait for the start cell to ripen. At home the turtle turns left to the fuel chest,
turns left again to the dump chest, then turns back to face the first column and
starts farming. It empties itself *before* it farms rather than halfway through.

A pass is a serpentine: 10 cells away from home up the first column, sideways
into the next, 10 cells back down it, and so on for all four, then home along the
near edge.

* `tend()` looks down: if the crop is ripe it digs it, then plants a seed if the
  cell is empty. Ripeness is looked up per crop in `MAX_AGE` (wheat, carrots and
  potatoes ripen at 7, beetroot and nether wart at 3).
* Digging needs no follow-up collection. CC:Tweaked routes a broken block's
  drops straight into the turtle's inventory; only overflow, when the inventory
  is full, is thrown behind the turtle.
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

Costs, measured in the emulator: **42 moves per pass (~42 fuel)**, 40 crops dug and
replanted. Digging and placing are free.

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

## Emulator check

The `emulator-test/` folder has a world file (a 4 x 10 ripe wheat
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
