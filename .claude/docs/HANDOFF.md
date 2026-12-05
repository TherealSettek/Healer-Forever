# Handoff: threat bar (written 2026-11-19 evening)

Owner will say "continue yesterday's work". Read this, then `git status`, then ask which next step to start.

## Where we are
- Branch **feature/threat-bar** (from main @ d470097 = 0.11.0). **Nothing committed yet.** Commit/merge only when the owner says so.
- **Threat bar, style A, is done and works in game.** Owner confirmed: tank red, attacked player red, yellow before a mob switches;
  colours update during combat; `/hf errors` empty.
  - Thin strip above each party member's health bar (not pets, not raid), from `UnitThreatSituation(unit)` (worst status over all mobs):
    1 yellow, 2 orange, 3 red, 0 hidden. Secret value → keep last known state.
  - Options in Frames & Bars → "Threat bar": Show threat bar (default **off**), Bar height 2-6 (default 3), Only in combat (default on).
  - Code: `Frames/UnitFrames.lua` (THREAT_COLORS, UF:UpdateThreat, UF:RefreshThreatStrip, UF.ThreatReserve, PLAYER_REGEN handlers),
    `Core.lua` defaults/sanitize, `Options/Panes.lua`. Tests: `tests/test_threat_bar.lua` (46), 18 mutants (#408-425),
    `HF_MUTANT_ONLY=<text>` filter in `tests/test_mutation.lua`. Quick suite green, lint clean. Full mutation run NOT done.
  - Decision recorded in `.claude/docs/decisions.md` ("Threat bar on party frames"); CHANGELOG has an "Unreleased" entry.
  - Mockup: `mockup/threat-bar.html` (untracked, keep for reference).
- Owner chose **option 4**: style A now, **threat % later** (vs tank's target / focus / boss1 via `UnitDetailedThreatSituation`,
  needs a real-client check for secret values first). Not started.

## Uncommitted changes (`git status`)
- Threat bar code, tests, docs, mockup (above).
- This file was deleted then re-created; delete it again when the owner says the work is finished.

## Screenshots: done
`media/screenshots/options-threat-bar.png` (new, shows v0.12.0). Owner: old screenshots stay as they are; no bars screenshot.

## Next steps (owner picks the order)
1. **Help text:** tooltip on "Show threat bar" with the 3 colours; one line in the Help tab.
2. **Screenshots** (one at a time when the owner says "now"; `screencapture -x` needs the sandbox off; crop options with
   `sips -c 621 886 --cropOffset 227 516`): retake `options-frames-bars` with the Threat bar section, and `bars-party-preview`
   with strips. There is no party preview in the addon (only raid) → either a real group, or add sample threat to a dev preview.
3. **Commit** on feature/threat-bar, merge to main, push (only on the owner's OK; attribution lines from the session reminder).
4. **Release** (0.12.0?) with `scripts/release-tests.sh` (full suite incl. mutations, ~2 h) → CurseForge file + changelog;
   description: add a "Threat bar" bullet with colour legend + new image under "Party frames". Owner clicks Save/Upload.
5. Optional small fix: `/hf perf` shows "mem 0 KB" for every addon in combat → show "?" instead.

## Later backlog (only when asked)
See memory `backlog-after-0-11-0`: cosmetic options fixes, two minor raid bugs (RaidStyle.lua ~584 and ~409-412), Greater Blessings for raids.
