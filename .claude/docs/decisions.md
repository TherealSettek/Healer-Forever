# Owner decisions (don't re-litigate without asking)

## Look
- Vanilla-WoW feel overall.
- **Party frames:** the *original* bar look plus a **border around the health bar and the power bar** (default: tooltip style, thickness 2, black).
  The owner rejected the A/B/C frame-style system and "frames around tiles", and asked for "only bars". The mockup is `mockup/frame-styles.html#orig-borders`.
- **Buffs and debuffs are separated:** buffs above the bar, debuffs below (larger, with dispel-colour borders). Timers sit on their own line under each icon,
  with a 4 px gap between zones and the bar. The positions are configurable.
- **Range:** style **B, "Range badge"** (`mockup/range-states.html`). Out of range: slightly dimmed, an "OUT OF RANGE" badge and a dashed grey outline.
  Healable: a subtle green edge. Not visible: a "NOT VISIBLE" badge, a blue-grey dotted outline and "?" health. Dead and out of reach: "CAN'T RESURRECT".
- **Minimap pins:** design **A, "Class orbs"** (`mockup/minimap-pins.html`), plus a **red X at the spot where a member died** (corpse marker,
  kept after release; the ghost shows as a separate grey orb).
- **Minimap button:** design **B, "Status badges"** (`mockup/minimap-button.html`). A heal icon, a red/green missing-buff dot, a lock badge and the preset
  initial. Left = options, Right = lock/unlock bars, Shift = next preset, drag = move.

## Behaviour
- **No casting on yourself by accident.** If the target is out of range or sight, nothing casts. This applies to every click-cast and buff button.
- Out-of-range buff buttons are disarmed and dimmed. The smart buff skips unreachable members.
- Tank-only role buffs (e.g. the Paladin talent oath): one target at a time, hidden when the tank already has the buff, shown again under 60 s remaining.
- Hover tooltip on a bar: only the bindings for the **currently held modifiers**, plus **all debuffs** with name, type, stacks and time.
- Hover tooltip on an aura icon: Blizzard's real aura tooltip (option, default on).
- Dead member: any click casts the class res spell.
- Buff presets are chosen from a **dropdown** (not buttons). Rules are per class × role (Tank/Healer/DPS) plus a "Self (you)" override.
- Settings are **per character** and must never override the owner's existing settings.
- **Shipping:** clean defaults (nothing preset), sparse save, and the version visible in options. Releases are a **manual CurseForge upload** of
  the `scripts/release.sh` zip, game version "Forever 1.60.1". **No GitHub Release workflow**, because the owner is on the free plan, and CI skips the mutation tests.
  The first version is 0.9.0 (beta).

## Removed on purpose
- "Hide Blizzard party frames" (taint).
- The A/B/C frame styles and appearance system.
- The mouse-over highlight (dropped with the restyle; the owner may ask for it back).

## Buff presets: class-aware, stacking groups (0.10.0)
- The addon is shared with players of other classes, so buffs come from a per-class **catalog** of groups. The owner's own Mage example: "AI and
  Dampen or Amplify or none". Same group = mutually
  exclusive (Paladin blessings, Mage Dampen/Amplify); different groups stack (Priest Fortitude + Spirit, Druid Mark + Thorns).
- A preset cell is a **set** of buff keys. One click or key press can only cast ONE spell (secure action rule), so the button shows the
  next missing buff with a count badge and re-arms after each cast. Right-click casts the group version (Greater / Prayer / Brilliance / Gift).
- Only spells the character knows are armed; unknown ones are greyed with "Not in your spellbook". Role buffs (extras) are unchanged.
- Schema v4 converts every single-key cell to a one-element set and "none" to an empty set; legacy and example presets convert the same way.

## License and contact (0.10.1)
- **All Rights Reserved**, copyright trtg. `HealerForever/LICENSE.txt` ships in the zip, with a copy at the repo root. The TOC has `## X-License: All Rights Reserved`.
  On CurseForge, pick "All Rights Reserved". Code stays readable (Blizzard policy); nothing obfuscated.
- Support email: **healer.forever.trtg@gmail.com**. It's shown in a read-only copy box in the "Help & Contact" tab (option B in `mockup/contact.html`),
  with "Report a problem" (copy window: versions, game build, locale, class, settings summary, other addons, errors, debug, `/hf mark` snapshots).
  Commands: `/hf report`, `/hf contact`, `/hf mark [note]`. Nothing is ever sent automatically.
- Other addons' code is only read for ideas, never copied (HealKit and Bagnon are all-rights-reserved).

## Branding
- Project logo: design **C, "Healing bar"** (a green plus over a stylised health bar), from `mockup/logo.html`. Original artwork with no game assets.
  The PNGs are in `media/` (`healer-forever-logo-1000.png`, `-400`, `-64`, `-32`). Use the 1000 px version for the CurseForge avatar.

## Publishing rules (Blizzard UI Add-On Policy + CurseForge moderation)
- The addon must be free: no paid or premium features. The code must stay readable (never obfuscated). No advertising inside the addon.
- **No donation requests in game.** A Ko-fi or Patreon link is allowed only on the CurseForge or GitHub page, at the bottom after the description, never in the addon UI.
- The support email in Help & Contact is fine (it is contact, not solicitation).
- CurseForge: the avatar must be exactly 400x400 (`media/healer-forever-logo-400.png`); every file needs a changelog; never delete and re-upload after a rejection.
  The name rule is "no game name": "Healer Forever" may get questioned, so explain that it is the addon brand.

## Raid layout (2026-11-18, mockups `mockup/raid-style-d.html` and `mockup/raid-frames.html`)
- **Separate Raid layout with its own settings** (`raid`). The party layout and every setting saved by earlier versions stay exactly as they
  were after an update (hard rule: updates keep user settings).
- **Switching:** Auto (default) / Always party / Always raid, plus "raid layout only above 5 players" (default on). **Battlegrounds use the raid
  layout.** A raid of 5 or fewer that is split across subgroups uses the raid layout too. The switch only happens out of combat; in combat it
  waits and says so once in chat.
- **Style D, "Hurt stands out":** muted bars at full health, full colour when hurt; missing HP big, bold and red in the centre and never cut;
  the name small in the top-left and cut first; DEAD / GHOST / OFFLINE / CAN'T RES / "?" in the centre.
- **Groups:** Columns or Rows, with 8, 4×2 or 2×4 groups per line. Group labels G1-G8 on by default. A "What each corner means" legend sits in
  the options tab.
- **Name length cap:** "Name length" (3-12 characters, default 7) caps the name's width. Names can be secret, so the FontString width is set
  and the game cuts the text; the addon never shortens a name with string functions.
- **My buffs only:** a small spell icon top-right. Gold border = missing; **orange border + pulse = ending** (under the rebuff %, default 5).
  With several buffs the default is **one icon per state** (first missing with a count badge, plus first ending; max 2). Checked out of combat
  only; hidden in combat (option: keep last known, dimmed). **Raid buff markers are not clickable**: casting stays on click-casting, the
  smart buff key (which covers the raid while the raid layout is active) and the party buff buttons.
- **Debuffs: only types my class can dispel**, shown as "Glow + icons" (bar edge glow in the dispel colour + game-drawn icons bottom-right,
  max 3, shrink to fit). The glow needs checking in game; if the game refuses it, icons only.
- **Dropped from the mockup, and why:** the "Letters" debuff modes (M/C/D/P) and "All dispellable types". Both need the debuff type in our own
  code, but in combat that value is secret and aura reads are locked for addons, and the game's container filter only offers "dispellable by
  me" (`RAID_PLAYER_DISPELLABLE`). We can't build them without breaking the secret-value rules.
- **Preview full raid** (10/20/25/40): fake, non-secure frames at the raid position, not clickable, off in combat or when a real raid starts,
  never saved.
- **Shared lock:** the raid frame uses the same "Lock frames" toggle as the party frames. Default raid position TOPLEFT 60,-330 (tune in game).
- **Leaving a raid in combat (review fix, 2026-11-19):** in Auto mode the party frames come back at once through secure visibility drivers
  (`[group:raid]`) on both anchors; the party buttons keep their unit watch while the raid layout is active. Chosen over "no frames until
  combat ends" because it is the standard secure pattern (the game calls Show/Hide; no addon code in the protected path) and changes nothing
  when no raid exists (no driver is registered then). The full switch (layout, click-casting) still happens after combat; party click-casting
  stays armed all along. "Always raid" keeps the old behaviour (party unwatched). Joining a raid in combat still waits for combat end
  (group size can't be expressed as a macro condition).
- **Deficit "only when hurt" (review fix):** constant red text, shown/hidden through its alpha from a float Step curve; full health counts from
  99.5 % (`RS.FULL_AT`), so a full bar that reports 0.99999 still mutes and hides the number. Same threshold for the muted bar colour.
- **Bar glow (review fix):** a dedicated one-button glow container per bar, so the glow never depends on which icon button the game recycles,
  and glow-only mode simply doesn't run the icon container. Glow outset is at most half the bar spacing (no overlap with neighbours).

## Performance check (2026-11-18)
- `/hf perf` was added after a user said the game got slow with many addons and Questie's minimap circles vanished after enabling Healer
  Forever. Our error log only sees our own errors, so the command shows numbers: CPU/memory per addon (ours vs the others) and, with
  `/hf perf start`/`stop`, timings of our own hot paths. It's also in `/hf report` and `/hf copy`. Nothing is sent anywhere.

## Threat bar on party frames (2026-11-19)
- Mockup `mockup/threat-bar.html`, owner picked **option 4: style A now, a threat % later**.
- **Style A "level strip":** a thin full-width strip **above** the health bar (power bar stays below), coloured by
  `UnitThreatSituation(unit)` with no mob argument, i.e. the worst status across every mob fighting the group:
  1 yellow (more threat than the tank, not tanking yet), 2 orange (tanking, about to lose it), 3 red (has aggro). Level 0 = nothing drawn.
  No %: A is a state, not an amount, so it is always full width.
- Options (Frames & Bars): **Show threat bar** (default **off**, so party frames from older versions look the same), **Bar height** 2-6 px
  (default 3), **Only in combat** (default on). Style B (grey track) and the per-style picker were dropped; the existing red aggro border is unchanged.
- **Later (not built):** "show threat %" against a chosen mob (tank's target / focus / boss1) via `UnitDetailedThreatSituation`. It only
  exists per mob and may be secret in combat; to be checked on the real client first.
- **Green option (owner added 2026-11-20):** "Green when below the tank" (`frames.threatBarShowSafe`, default off) draws a fixed green
  strip (0.25, 0.8, 0.3) at level 0 (in the fight, less threat than the tank). Owner follow-up (same day): getting on a threat list takes
  a few seconds, so `nil` is green too **while you are fighting** (own combat state); out of a fight `nil` stays hidden.

## New characters start empty (2026-11-20, 0.12.1)
- A new Druid got the Paladin's buff presets and Holy Light/Purify click-casting, because older versions copied the account-wide
  settings (made on the Paladin) into every new character, and the Buff Presets UI can't show or remove another class's buffs.
  Owner: "if someone opens up that addon as a start he should just have empty buff presets, click casting etc" and "remove preset
  if exists".
- New characters start from the clean defaults; no automatic copy. `/hf copyaccount` stays as a manual command (asks to confirm).
  If the account copy holds another class's buffs, it copies everything except presets and click-casting (chosen over refusing:
  the frame layout etc. still comes across, and nothing foreign can land in a pane that can't remove it).
- Characters already hit are cleaned once on load (presets + click-casting back to defaults, one chat line). Characters whose class
  matches the copied buffs (the owner's Paladin) are never touched.

## MP5 and current mana on own mana bar (2026-12-04)
- Mockup `mockup/mp5-overheal.html`, owner picked **option D "Inside + 5-second sweep"** for MP5.
- **Only the player's own party-frame mana bar** (never other members, pets or raid frames), and only while the player's power
  type is mana (rechecked on `UNIT_DISPLAYPOWER`: a druid in bear/cat form shows nothing).
- Right side: "142 mp5" = `GetManaRegen()` per second x 5, rounded. A 2 px gold line along the top of the bar shrinks from full
  width to 0 over the 5 s after the player spends mana (no API for the 5-second rule: started when a readable mana reading drops);
  while it runs the number is the casting value in light blue, then the not-casting value in white again.
- Second option **"Show my current mana on my mana bar"**: the current mana number on the left. If the two texts don't fit, the mana
  number is shortened ("4.2k"), then " mp5" is dropped; they never overlap.
- **All power bars grow equally** (rage and energy too, 6 -> 12 px) while either option is on, so the frames line up. Both off =
  exactly the old 6 px bar and the old frame layout.
- Hover breakdown goes into the frame's existing tooltip (no mouse region on the mana bar: it would steal click-casting clicks):
  not casting, while casting, from gear, from Spirit + buffs. "?" for anything unknown.
- Secret / missing values: last readable MP5 is kept (like the threat strip); a missing API hides the MP5 text silently.
- **Real client (owner, 2026-12-04):** in combat `UnitPower("player")` and `GetManaRegen()` are both SECRET, so the mana-drop
  trigger never fires in a fight. The rule therefore also starts on the player's own `UNIT_SPELLCAST_SUCCEEDED` when the spell
  costs mana (`C_Spell.GetSpellPowerCost`); a secret spellID or cost counts as mana, a readable cost without mana doesn't.
  The mana drop stays as the out-of-combat backup. In combat the MP5 numbers are the last readable ones (accepted).
- **Overheal look stays as today**: the same mockup offered new overheal looks; the owner did not pick one.

## Overheal look kept, now works in combat (2026-12-04)
- Same mockup (`mockup/mp5-overheal.html`): the owner kept the **"Today" look** (light green incoming bar, dark green strip at
  the right end of the health bar, max 30 %, "+500 (1500 over)") and wants it to work in combat, where UnitHealth and heal
  values are secret.
- **Readable values** (out of combat): the original Lua maths, unchanged (same look, same golden snapshot).
- **Secret values:** no Lua arithmetic. The strip is drawn by mirrored reverse-fill status bars the game positions:
  an invisible helper bar right of the health bar filled with the health (its fill's left edge = the end of the missing
  health), a 30 % clip frame at the bar's right end, and a reverse-fill bar of the whole incoming heal ending at that edge;
  what stays visible inside the bar is exactly the overheal. A 2 px marker shows while the calculator says "clamped"
  (replaces the old 2 px minimum width). The widgets (hidden) are created with each member button, out of combat
  (nothing may be created in combat); this adds hidden frames to the party golden snapshot, the visible look is unchanged.
- **Colours only in combat (owner scope, 2026-12-04):** no numbers when values are secret; the "+500 (1500 over)" text
  stays exactly as before, readable values only. No "Show heal numbers" option. A second calculator (clamped to the
  missing health, "player" as healer) is kept only for the marker's "clamped" flag.
- Both calculators get every mode set explicitly (the defaults are undocumented); the incoming amount for the bars now
  comes from a calculator clamped to the MAXIMUM health.
- Party frames only; the raid frames are unchanged.


## Pet bars: dispellable debuffs + incoming heals (2026-12-06)
- Owner's choice: pet bars (party frames only, never raid) show **debuffs I can dispel only**, fixed, **no option**
  (filter `HARMFUL|RAID_PLAYER_DISPELLABLE`, ignores the party aura settings). Small game-drawn icons (raid icon template, no
  mouse) bottom-right of the pet health bar: 4 px smaller than the bar, 8-14 px; 3 icons on wide bars, 2 on narrow.
- Incoming heal + overheal like members (same "Show incoming heals" option). Text is "+N" only, no "(x over)", placed left of the
  icon row. No buffs, power bar, threat or role on pet bars.
- Raid layout active (hard suspend): pet containers go to "none".

## MP5 includes buff MP5 (2026-12-17)
- Owner's in-game test: `GetManaRegen` on WoW Forever **includes gear MP5** (trinket off = both values -6) but **ignores MP5
  buffs** (Blessing of Wisdom on / off = identical numbers). So the addon adds buff MP5 itself, to both values.
- Read from buff tooltip text out of combat (`C_UnitAuras.GetAuraDataByIndex` + `C_TooltipInfo.GetUnitAura`), patterns
  "N mana every S sec", "N mana regen every S sec", "N mana per S sec" (scaled to 5 s). In combat the last value is kept.
- Warchief's Blessing IS in GetManaRegen (it fell off: game values 146/63 -> 136/53), so it and Might of Stormwind are listed
  but never added (`M.IN_GAME_NUMBER`). Camp Mana Well: not verified yet (assumed left out, like Wisdom).
- Mana Well and Blessing of Wisdom don't stack: only the bigger counts. "No effect while in a raid" buffs count 0 in a raid instance.
- Tooltip: Not casting / While casting (shown totals), From gear, From Spirit / Intellect, then each buff by name.

## Hide party frames when solo (0.13.4)
- Asked for by a CurseForge user. Checkbox in General, right under "Show player"; off by default.
- Done with a secure visibility driver on the party anchor ("[group] show; hide"; in the soft raid suspend
  "[group:raid] hide; [group] show; hide"), so it switches in combat with no addon code in the protected path.
- No mockup (a single checkbox), approved by the owner.
