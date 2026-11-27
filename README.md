# ComputerCraft farming turtles

CC:Tweaked turtle programs for Minecraft. Right now: one wheat farm turtle for an
11 x 4 field that harvests, replants, deposits the crop into one chest and refuels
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

Park the turtle at the **base**, **facing south** - the same spot and heading
it returns to at the end of every cycle - with:

* a tool equipped on a side: a hoe or a pickaxe. Without a tool
  `turtle.digDown()` fails with `No tool to dig with` and nothing is ever
  harvested.
* seeds in slot 1.
* the **deposit chest** one block behind the turtle and the **coal chest** one
  block to its left. The script checks the deposit chest before it drops
  anything, so a wrong parking spot is an error rather than a pile of wheat on
  the ground.
* farmland 11 wide x 4 deep (10 crops per row plus the turn cell), with water so
  it does not dry out into dirt. If a cell is not farmland the plant simply
  fails and that cell stays empty.

Geometry, as the script drives it: 4 rows of 11 cells (44 crops), a base 4 blocks
east and 10 blocks north of the field's first cell, and a clear lane for the
return trip.

Tuning is at the top of the file:

```lua
local CFG = {
    row_len       = 10,   -- crops per row; the turn cell adds one more column
    rows          = 4,
    seed_slot     = 1,    -- seeds are left here after a deposit
    seed_reserve  = nil,  -- seeds kept for the next pass; default one pass + 16
    fuel_target   = 1000, -- top the tank up to this at the base
    rest_secs     = 30,   -- wait for growth before the next pass
    max_wait      = 60,   -- longest wait for a ripe crop at the start cell
    wait_for_ripe = true,
}
```

## How it works

One cycle is: `unload_and_refuel()` at the base -> `to_start()` -> wait for the
first cell to ripen -> `farm_pass()` -> `to_base()`. Every leg ends on the exact
pose the next one expects, so a pass always starts on the same cell facing the
same way, and the turtle empties itself *before* it farms rather than halfway
through.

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

Costs, measured in the emulator: **76 moves per pass (~76 fuel)**. Digging and
placing are free.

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
   not fit behind the turtle). Measured before the fix: 44 crops dug, 0 wheat
   held, nothing deposited. `farmer.lua` now keeps `SEED_RESERVE` seeds and puts
   the rest in the chest, empties the inventory before it farms, and refuses to
   run if the chest it is about to drop into is not there.

Smaller issues in the first version: `age == 7` only suits wheat/carrots/potatoes,
the field is really 11 x 4 rather than 10 x 4, planting was done twice per turn
cell, `digDown()` on an empty cell tills the block below when a hoe is equipped,
movement return values were ignored, and every movement failure slid the whole
pattern without a word.

## Emulator check

The `emulator-test/` folder has a world file (11 x 4 ripe wheat, farmland, both
chests, hoe equipped, turtle parked at the base) and a harness that runs a
program unchanged and counts what the turtle actually did. It stops when the
turtle is back on its start pose, so pass the number of cycles and the pose it is
parked in. With [craftos-mcp](https://github.com/Akkiruk/craftos-mcp):

```bash
craftos-mcp run emulator-test/harness.lua 1 farmer.lua 4,-6,south \
    --world emulator-test/world-farm.json --dir . --monitor top:8x6 \
    --timeout 60 --timescale 20
```

The report is drawn on the monitor: pose per cycle, fuel, dig/plant/deposit
counts, refuels, and both chests' contents. One pass of `farmer.lua` should
report:

```
c1 at (4,-6) facing south fuel 1924 moves 76
   dig ok 44 fail 0 | plant ok 44 fail 0 | suckDown 0 calls 0 ok
   drop ok 1 fail 0 | suck ok 0 fail 0 | inv wheat 44 seeds 130
   distinct cells dug 44 | expected wheat 44, wheat held 44
c2 at (4,-6) facing south fuel 1848 moves 76
   dig ok 0 fail 0 | plant ok 0 fail 0 | suckDown 0 calls 0 ok
   drop ok 4 fail 0 | suck ok 0 fail 0 | inv wheat 0 seeds 56
   distinct cells dug 0 | expected wheat 0, wheat held 0
```

76 moves and 76 fuel per pass, 44 crops harvested and replanted, and every
harvested wheat accounted for: held at the end of the pass that dug it, gone
from the inventory after the next deposit (cycle 2 here digs nothing because the
emulator does not regrow crops). The seed counts move around between runs, since
a harvest returns 0 to 3 of them. The first version never returns to its start
cell, so the harness runs it to the timeout instead of drawing a report; watch
its live state in that case:

```bash
craftos-mcp run old/farmer-v1.lua --world emulator-test/world-farm.json --dir . --timeout 60 --timescale 20
```
