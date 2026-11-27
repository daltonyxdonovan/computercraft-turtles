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
|  Installer/updater: `sync <file> [local name]`.                 | Installer/updater: `sync <name> [local name]`.                 |
| `old/farmer-v1.lua`  | The first version, kept for reference. Has the bugs below.     |
| `emulator-test/`     | World file and harness to run either version in craftos-mcp.   |

## Setup

Park the turtle on the field's **first cell**, facing along the **first row**
(the direction it drives before its first turn), with:

* a tool equipped on a side: a hoe or a pickaxe. Without a tool
  `turtle.digDown()` fails with `No tool to dig with` and nothing is ever
  harvested.
* seeds in slot 1.
* at the base: the **deposit chest** one block behind the turtle and the
  **coal chest** one block to its left, in the pose it holds at the base.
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
    seed_slot     = 1,    -- seeds live here and are never deposited
    fuel_target   = 1000, -- top the tank up to this at the base
    rest_secs     = 30,   -- wait for growth before the next pass
    max_wait      = 60,   -- longest wait for a ripe crop at the start cell
    wait_for_ripe = true,
}
```

## How it works

One cycle is: `farm_pass()` -> `to_base()` -> `unload_and_refuel()` ->
`to_start()` -> wait for the start cell to ripen. Every leg ends on the exact
pose the next one expects, so a pass always starts on the same cell facing the
same way.

* `tend()` looks down: if the crop is ripe it digs it, then plants a seed if the
  cell is empty. Ripeness is looked up per crop in `MAX_AGE` (wheat, carrots and
  potatoes ripen at 7, beetroot and nether wart at 3).
* Digging needs no follow-up collection. CC:Tweaked routes a broken block's
  drops straight into the turtle's inventory; only overflow, when the inventory
  is full, is thrown behind the turtle.
* `deposit()` empties every slot except seeds and retries while the chest is
  full, so a full chest cannot quietly fill the turtle up.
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

Smaller issues in the first version: `age == 7` only suits wheat/carrots/potatoes,
the field is really 11 x 4 rather than 10 x 4, planting was done twice per turn
cell, `digDown()` on an empty cell tills the block below when a hoe is equipped,
movement return values were ignored, and every movement failure slid the whole
pattern without a word.

## Emulator check

The `emulator-test/` folder has a world file (11 x 4 ripe wheat, farmland, both
chests, hoe equipped) and a harness that runs a program unchanged and counts what
the turtle actually did. It stops when the turtle is back on its start cell
facing the way it started, so pass the number of cycles you want as the first
argument. With [craftos-mcp](https://github.com/Akkiruk/craftos-mcp):

```bash
craftos-mcp run emulator-test/harness.lua 1 farmer.lua \
    --world emulator-test/world-farm.json --dir . --monitor top:8x6 \
    --timeout 60 --timescale 20
```

The report is drawn on the monitor: pose per cycle, fuel, dig/plant/deposit
counts, refuels, and both chests' contents. One pass of `farmer.lua` should
report:

```
c1 at (0,0) facing east  fuel 1924 moves 76
   dig ok 44 fail 0 | plant ok 44 fail 0 | suckDown 0 calls 0 ok
   drop ok 1 fail 0 | suck ok 0 fail 0 | inv wheat 0 seeds 141
   distinct cells dug 44 | expected wheat 44, wheat held 0
```

76 moves and 76 fuel for the whole pass, 44 crops harvested and replanted, and no
wheat left in the inventory after the deposit. The first version never returns to
its start cell, so the harness runs it to the timeout instead of drawing a
report; watch its live state in that case:

```bash
craftos-mcp run old/farmer-v1.lua --world emulator-test/world-farm.json --dir . --timeout 60 --timescale 20
```
