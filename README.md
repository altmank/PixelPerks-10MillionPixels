PIXEL PERKS - a perk / shop / loadout mod for "10 Million Pixels", run through Cheat Engine
==========================================================================================

Pixel Perks adds an in-game menu (press F8) with ~60 perks, a shop, loadout slots, ranks,
combos, contracts and active tools (magnet, shockwave, vortex, ball teleport, power surge).
Perks cost the game's own pixels. It writes game memory only - no game files are changed.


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
