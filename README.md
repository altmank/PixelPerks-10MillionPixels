# Pixel Perks for 10 Million Pixels

A perk / shop / loadout mod for **10 Million Pixels** (Steam, PC), run through Cheat Engine.
It adds an in-game menu (press **F8**) where you spend the game's own pixels on perks that change how
your balls mine. Nothing in the game files is changed; turning it off puts every value back.

**[Download the latest release](https://github.com/altmank/PixelPerks-10MillionPixels/releases/latest)** and follow the install steps below.

## What it adds

- **60 perks and shop items** in 4 perk tiers plus 2 shop markets, all paid for with in-game pixels.
  Prices scale with your income, so they stay meaningful early and late.
- **Loadout slots**: perks you switch on take a slot (7 to start, up to 8 more buyable), so you build a loadout
  instead of turning everything on.
- **Unlocks and tiers**: each perk is unlocked once with pixels; higher tiers open as you unlock lower ones,
  find treasures (golden/silver pixels) and clear more of the world.
- **Ranks**: most perks rank up (to III, some to V or X) for stronger effects. High ranks need treasures found.
- **Combos**: certain perk pairs equipped together trigger an extra bonus.
- **Contracts and wagers**: take a mining or treasure target for a payout, bet on beating your own pace,
  insure your bets, buy bonds and futures.
- **Active tools** used with the mouse cursor:
  hold **V** Ball Magnet, tap **X** Shockwave, hold **Z** Vortex, tap **K** teleport every ball to the cursor,
  tap **J** Power Surge.
- **Homing**: gravity balls can steer toward golden pixels, silver pixels, upgrade pixels or the densest vein.
- **Ball-census mechanics**: perks that react to how many balls of each colour are on the map.
- **In-game overlay**: Loadout / Perks / Shop tabs with tier sub-tabs, search and filters, expandable cards,
  tooltips, a compact HUD strip and pop-up notices. F8 cycles window, HUD and hidden.
- **Progress is saved** (unlocks, ranks, slots, loadout) in `mpx-unlocks.txt` next to `mpx.lua`.

## Full catalog

### Tier I - Basics (7)

| Name | Ranks | What it does |
|---|---|---|
| **Buyer's Rebate** | I–3 | 20 s after you buy something, 10% of the price comes back. Rank II: 15% after 15 s. Rank III: 20% after 10 s. |
| **Compound Interest** | I–10 | Every 30 s, +1% of your banked pixels, no cap. Half while idle. Ranks: II 25 s/1.5%, III 20 s/2%, IV 18 s/2.5%, V 15 s/3%, VI 15 s/3.5%, VII 14 s/4%, VIII 13 s/4.5%, IX 12 s/5%, X 10 s/6%. |
| **Equipped Focus** | I–3 | The ball colour you have equipped gets +20% speed and +1 damage. |
| **Overclock** | I–3 | All balls move 20% faster. |
| **Shrapnel** | I–3 | Splash hits reach one extra pixel. |
| **Strength in Numbers** | I–3 | +1% speed for every 10 balls on the map (max +25%). |
| **Tides** | I–3 | The tide turns every 45 s. Flood: +25% speed and +1 splash reach. Ebb: +1 damage and +20% recall speed. Always something on. |

### Tier II - Tactics (18)

| Name | Ranks | What it does |
|---|---|---|
| **Ball Magnet** | – | Active tool: hold V to pull balls near your cursor toward it (Shift+V pushes them away). Costs 0.5 s of income per second held. |
| **Colour Identities** | I–3 | Each colour leans into its role: orange/gray +1 damage, green poison spreads +1, red splash +1, yellow lightning x1.25, blue speed x1.15, pink speed-over-time +0.15, purple boost +1 s. |
| **Favoured Colour** | I–3 | Every 2 min one random ball colour deals double damage for 60 s. |
| **Gravity Flip** | – | Every 30 s every gravity ball reverses its pull, digging back the way it came. |
| **Loyalty** | I–3 | Stick with one base ball colour: it gains +1% damage per 20 s held, up to +30%. Switching resets it. |
| **Lucky Seven** | – | Every 7th purchase is refunded, up to the average of your last 7 purchases. |
| **Majority Rule** | I–3 | The colour with the most balls on the map gets +1 damage, +2 if it holds over half of all balls. |
| **Momentum** | I–3 | Every 60 s you go without buying anything, all balls gain +5% speed (max +30%). Any purchase resets it. |
| **Overflow** | I–3 | A full vault hits harder: every 3 min of income sitting in your bank gives +1 damage to all balls (max +3). |
| **Plague Bloom** | I–3 | Poison spreads one extra generation. |
| **Quick Recall** | I–3 | Recall cooldown a third shorter (never under 3 s). |
| **Second Wind** | – | If your income falls below half your 5-minute average for 20 s, every ball gets 30 s of +50% speed and +1 damage. 2 min cooldown. |
| **Shockwave** | – | Active tool: tap X to blast every ball near the cursor outward at double speed. 8 s cooldown, costs 10 s of income per blast. |
| **Static Storm** | I–3 | Lightning procs 50% more often. |
| **Underdog** | I–3 | The base colour with the fewest balls on the map (at least 1) gets +50% speed and +2 damage. |
| **Upgrade Hunter** | – | Gravity balls steer toward the nearest upgrade pixel still on the map. |
| **Vein Seeker** | – | Every 2 s each gravity ball sniffs 16 directions and turns toward the one with the most unmined pixel health nearby. |
| **Vortex** | – | Active tool: hold Z to spin balls near the cursor into an orbit around it, carving a ring. Costs 0.5 s of income per second held. |

### Tier III - Treasure (14)

| Name | Ranks | What it does |
|---|---|---|
| **Aftershock** | – | Breaking a treasure shakes the screen and grants 15 s of +2 splash reach. |
| **Ball Recall Gate** | – | Active tool: tap K to teleport every ball on the map to your cursor. 45 s cooldown, costs 60 s of income. |
| **Golden Compass** | – | Gravity balls steer toward the nearest golden pixel. Takes priority over the other homing perks. |
| **Golden Echo** | – | Breaking a golden or silver pixel sets off a 30 s frenzy: +50% speed, double lightning. |
| **Golden Haste** | – | Golden/silver break cinematic 60% shorter. |
| **Hot Streak** | I–3 | Mine faster than your 2-minute average to build Heat (max 5). Each level: +6% speed, +10% damage. Slack off and it cools. |
| **Kill Chain** | I–3 | Each 10 s window that out-mines the one before adds a stack (max 5): +5% speed each, splash +1 at 3+. A slower window breaks the chain. |
| **Milestones** | – | Every 1% of the world cleared pays a bonus that grows each milestone (5% of the segment, +0.5% per milestone). |
| **Minimalist** | I–3 | Every empty loadout slot gives all balls +8% speed. With 3 or more empty slots, +1 damage too. |
| **Night Shift** | I–3 | Between 22:00 and 06:00 (your clock): +10% speed and poison spreads +1. |
| **Power Surge** | – | Active tool: tap J to supercharge the ball colours inside the cursor circle: +1 damage and +30% speed for 15 s. 30 s cooldown, costs 30 s of income. |
| **Silver Compass** | – | Gravity balls steer toward the nearest silver pixel. |
| **Treasure Bloom** | – | Breaking a treasure gives your equipped colour 20 s of +1 to each of its abilities (pierce, poison, smash, lightning). |
| **Treasure Tithe** | I–5 | 5% of all your income (every gain to your bank) drips into a jar. Breaking a golden or silver pixel pays the jar out x3. Ranks: II 6% x3.5, III 7% x4, IV 8% x5, V 10% x6. |

### Tier IV - Endgame (3)

| Name | Ranks | What it does |
|---|---|---|
| **Endgame Momentum** | I–3 | Past 50% cleared, damage rises with progress, up to +50% at the end. |
| **Merged Mastery** | I–3 | Golden and silver balls gain +1 damage per distinct ability they carry (max +3). |
| **Wildcard** | I–3 | Every 2 minutes this slot copies the stat bonuses of a random other unlocked perk you don't have on. |

### Market (12)

| Name | Ranks | What it does |
|---|---|---|
| **Colour Feast** | – | Your equipped ball colour gets +2 damage for 60 s. |
| **Contract Board** | – | Take a contract: hit a mining or treasure target in time for a payout. Failing or abandoning only costs a 60 s cooldown. |
| **Demolition Charge** | – | 40 s of +3 splash reach and +1 splash damage. |
| **Extra Slot** | – | Permanently adds one loadout slot. Up to 8: 5K, 15K, 45K, 135K, then 338K, 844K, 2.1M, 5.3M. |
| **Frenzy Draught** | – | 45 s of +40% speed and +50% damage. Stacks time. |
| **Miasma** | – | 30 s: poison spreads +2 and +1 poison damage. |
| **Mystery Box** | – | 5%. Could be a dud, a short frenzy, splash, lightning, double your money back, or the jackpot (5x). |
| **Overdrive** | – | 20 s of double speed for every ball. Stacks time. |
| **Quick Turnaround** | – | For 30 s every ball's recall cooldown is cut to a quarter. |
| **Recall Rally** | – | 30 s: balls that can recall get half the recall cooldown and +1 recall capacity. |
| **Thunderhead** | – | 30 s: lightning twice as often and +2 lightning damage. |
| **Vault Bond** | I–10 | Lock away 25% of your bank. It comes back as 112% after 5 minutes (gain capped at 300 s of your average income). One bond at a time. Rank II: 30% -> 115% in 4 min, cap 450 s. Rank III: 35% -> 118% in 3 min, cap 600 s, 2 bonds. IV: 40% -> 121% in 2.5 min, cap 750 s. V: 45% -> 124% in 2 min, cap 900 s, 3 bonds. VI: 50% -> 127% in 90 s, cap 1200 s. VII: 55% -> 130% in 75 s, cap 1500 s, 4 bonds. VIII: 60% -> 133% in 60 s, cap 1800 s. IX: 65% -> 136% in 50 s, cap 2100 s, 5 bonds. X: 70% -> 140% in 40 s, cap 2400 s. |

### Black Market (6)

| Name | Ranks | What it does |
|---|---|---|
| **Bounty Contract** | – | Stake 10% of your bank. Break a golden or silver pixel within 5 min for 2.5x the stake (bonus capped at 2 min of income). Can't post within 60 s of a Divination. |
| **Divination** | – | Reveals direction and distance to the nearest hidden golden or silver pixel from where you're looking. |
| **Double or Nothing** | – | Stake 15%. Beat 110% of your usual minute (best of last minute and 5-min average) in the next 60 s to win the stake back doubled. |
| **Golden Hour** | I–5 | For a while every pixel you mine pays out extra. Rank I: 120 s, +100%. Each rank adds 60 s and +50% (Rank V: 360 s, +300%). |
| **Insurance Policy** | – | 5 min cover: a lost wager or a dud Mystery Box pays half the stake back. |
| **Pixel Futures** | – | Pay now, get 130% back, dripped over the next 2 minutes. One contract at a time. |

## Install and use

```
WHAT YOU NEED
-------------
1. 10 Million Pixels (Steam, PC).
2. Cheat Engine 7.5 or newer:  https://www.cheatengine.org  (Windows).
   Tip: the installer offers bundled extra software - decline it.


INSTALL (once)
--------------
1. Unzip this archive. The easiest place is your Documents folder, so you end up with:
       Documents\PixelPerks\10MillionPixels.CT
       Documents\PixelPerks\mpx.lua
       Documents\PixelPerks\menu\bin\MpxMenu*.dll
   Any other folder works too - Cheat Engine will ask you to point at mpx.lua the first time
   and remembers it after that.
   Keep the three files together; do not rename them.


EVERY TIME YOU PLAY
-------------------
1. Start 10 Million Pixels and load your save (be in the game, not the main menu).
2. Start Cheat Engine.
3. Click the glowing computer icon (top-left) -> pick "10 Million Pixels.exe" -> Open.
4. File -> Open File... -> choose 10MillionPixels.CT.
   If Cheat Engine asks "This table contains a Lua script. Execute it?" -> Yes.
5. In the table at the bottom of Cheat Engine, tick the box next to
       "10 Million Pixels - Pixel Perks (enable first; in-game menu = F8)".
   The first time, if the files are not in Documents\PixelPerks, a window asks you to
   select mpx.lua - pick it from the folder you unzipped.
6. Switch to the game. The Pixel Perks window appears top-right.


USING IT
--------
F8            cycles the menu: full window -> small HUD strip -> hidden
Loadout tab   what you have equipped right now
Perks tab     unlock perks with pixels, switch them on (each uses a loadout slot), rank them up
Shop tab      one-off purchases and timed boosts
Click a card  to expand it (description, progress, Rank+ button)

Active-tool keys (only once that perk is unlocked AND switched on):
  hold V  Ball Magnet        tap X  Shockwave       hold Z  Vortex
  tap K   Ball Recall Gate   tap J  Power Surge

"All off" in the window turns every perk off.

Your progress (unlocks, ranks, extra slots, loadout) is saved next to mpx.lua in
mpx-unlocks.txt. Delete that file to start over.


TURNING IT OFF
--------------
Untick the table entry in Cheat Engine. All game values go back to normal.
Closing Cheat Engine does the same.


TROUBLESHOOTING
---------------
- No window in game: make sure you attached to the game (step 3) BEFORE ticking the entry,
  and that you are in a running save, not the main menu. Untick and tick it again.
- "mpx.lua not selected": tick the entry again and pick mpx.lua from your unzipped folder.
- Moved the folder: it will ask again automatically.
- After a game update the mod may stop working until it is updated.
- Use at your own risk; back up your save if you care about it.
  Save files are in  %USERPROFILE%\AppData\LocalLow\BATTLE LAB\10 Million Pixels
```

## Source

- `10MillionPixels.CT` - the Cheat Engine table (the switch you tick).
- `mpx.lua` - all perk logic; writes game values by name through Cheat Engine's Mono support.
- `menu/MpxMenu.cs` - the IMGUI overlay, built to a DLL that Cheat Engine injects into the game.
