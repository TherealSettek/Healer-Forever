-- Buff reminders while the game hides some auras out of combat (WoW Forever locks aura data in some instances).
-- A hidden aura is skipped instead of failing the whole read; "missing" is only trusted for buffs whose aura the
-- game reports as readable (C_Secrets.ShouldSpellAuraBeSecret(spellId) == false). Otherwise no button (never nag
-- for a buff that might be one of the hidden auras).
local L = require("loader")
local mock = require("wow_mock")
local Fx = require("fixtures")

local toc = L.parseToc()
if not toc then it("TOC present", function() error("no TOC") end) return end

local S
local function errstr() return table.concat(mock.errors, "\n---\n") end
local function st(f) return rawget(f, "__s") end
local function unit(name, class, role)
    return { name = name, class = class, health = 500, maxHealth = 500, power = 100, maxPower = 100, powerType = 0, role = role or "NONE" }
end
local PARTY = { party1 = unit("TankPal", "PALADIN", "TANK"), party2 = unit("HealPal", "PALADIN", "HEALER") }

local function boot(opts)
    opts = opts or {}
    mock.install(); S = mock.state
    for k, v in pairs(PARTY) do local c = {}; for kk, vv in pairs(v) do c[kk] = vv end; S.units[k] = c end
    if opts.setup then opts.setup() end
    local ns = {}
    for _, rel in ipairs(toc.files) do
        if rel:lower():match("%.lua$") then assert(pcall(L.loadFile, rel, ns)) end
    end
    mock.fire("ADDON_LOADED", "HealerForever"); mock.flushTimers()
    Fx.seed(ns, { presets = 4 })
    mock.fire("PLAYER_LOGIN"); mock.flushTimers()
    mock.setGroup(2)
    mock.fire("PLAYER_ENTERING_WORLD", true, false); mock.flushTimers()
    mock.fire("GROUP_ROSTER_UPDATE"); mock.flushTimers(); mock.runOnUpdate(2, 0.5); mock.flushTimers()
    return ns
end
local function refresh() mock.fire("GROUP_ROSTER_UPDATE"); mock.flushTimers(); mock.tick(); mock.flushTimers() end
local function buff(u) for _, f in ipairs(mock.frames) do local n = st(f).name; if n and n:match("^HealerForeverBuff%d$") and f.unit == u then return f end end end
local function active(b) return b ~= nil and b:GetAlpha() > 0 and st(b).mouse == true end
local function wantedDef(ns, u)
    local _, token = UnitClass(u)
    local key = ns.Presets.ResolveBuff(ns.db.presets[ns.db.activePreset], token, ns.Roles.Get(u), u == "player")
    return key, ns.Classes.BUFFS[key]
end
local function hiddenAura(id)
    return { spellId = id or 99001, name = "Hidden Thing", icon = 1, duration = 600, expirationTime = 0, applications = 0, isHelpful = true, __secret = true }
end
local function setSecrecy(fn) mock.setGlobal("C_Secrets", { ShouldSpellAuraBeSecret = fn }) end
local function debug()
    mock.printed = {}
    local fn
    for _, f in pairs(_G.SlashCmdList) do fn = f end
    local ok, err = pcall(fn, "debug buffs")
    assertTrue(ok, tostring(err))
    return table.concat(mock.printed, "\n")
end

describe("buffs: some auras hidden by the game out of combat", function()
    it("buff readable per the game: the missing buff still gets its button", function()
        local ns = boot()
        setSecrecy(function() return false end)
        S.auras.party1 = { hiddenAura() }
        refresh()
        local key = wantedDef(ns, "party1")
        assertNotNil(key, "preset must assign a buff to the tank")
        assertTrue(active(buff("party1")), "Kings readable and missing: button must show")
        assertEquals(#mock.errors, 0, errstr())
    end)
    it("buff aura hidden per the game: no button (it might be one of the hidden auras)", function()
        boot()
        setSecrecy(function() return true end)
        S.auras.party1 = { hiddenAura() }
        refresh()
        assertFalse(active(buff("party1")))
        local out = debug()
        assertNotNil(out:find("can't check", 1, true), out)
        assertNotNil(out:find("hidden by game: 1", 1, true), out)
        assertEquals(#mock.errors, 0, errstr())
    end)
    it("secret or failing per-spell answer, or no C_Secrets: treated as hidden (no button)", function()
        for _, setup in ipairs({
            function() setSecrecy(function() return mock.newSecret() end) end,
            function() setSecrecy(function() error("boom") end) end,
            function() mock.setGlobal("C_Secrets", nil) end,
        }) do
            boot()
            setup()
            S.auras.party1 = { hiddenAura() }
            refresh()
            assertFalse(active(buff("party1")))
            assertEquals(#mock.errors, 0, errstr())
        end
    end)
    it("readable buff present next to a hidden aura: counted as present (no button)", function()
        local ns = boot()
        setSecrecy(function() return false end)
        local _, def = wantedDef(ns, "party1")
        S.auras.party1 = { hiddenAura(), { spellId = def.spellIds[1], name = def.names[1], icon = 1, duration = 600, expirationTime = 0,
            applications = 0, isHelpful = true, sourceUnit = "player" } }
        refresh()
        assertFalse(active(buff("party1")))
        assertNotNil(debug():find("has all assigned buffs", 1, true))
    end)
    it("no hidden auras: buttons work as before even if the game calls the spell secret", function()
        boot()
        setSecrecy(function() return true end)
        S.auras.party1 = {}
        refresh()
        assertTrue(active(buff("party1")))
    end)
    it("other members are not affected by one member's hidden aura", function()
        boot()
        setSecrecy(function() return true end)
        S.auras.party1 = { hiddenAura() }
        refresh()
        assertFalse(active(buff("party1")))
        assertTrue(active(buff("party2")))
    end)
    it("Auras.Snapshot without partial still fails on a hidden aura; with partial it skips and counts it", function()
        local ns = boot()
        S.auras.party1 = { hiddenAura(), { spellId = 1, name = "Seen", icon = 1, duration = 0, expirationTime = 0, isHelpful = true } }
        local _, ok = ns.Auras.Snapshot("party1")
        assertFalse(ok)
        local list, ok2, skipped = ns.Auras.Snapshot("party1", true)
        assertTrue(ok2); assertEquals(skipped, 1); assertEquals(#list, 1); assertEquals(list[1].name, "Seen")
    end)
    it("in combat nothing is read, partial or not", function()
        local ns = boot()
        S.combat = true
        local list, ok = ns.Auras.Snapshot("party1", true)
        assertFalse(ok); assertEquals(#list, 0)
        S.combat = false
    end)
end)

describe("buffs: /hf debug buffs shows the game's lock", function()
    it("prints the aura lock, the restriction states and per-spell secrecy", function()
        local ns = boot()
        setSecrecy(function(id) return id == ns.Classes.BUFFS.kings.spellIds[1] end)
        mock.setGlobal("C_RestrictedActions", { GetAddOnRestrictionState = function(t) return t == 5 and 1 or 0 end })
        mock.setGlobal("Enum", setmetatable({ AddOnRestrictionType = { Combat = 1, Encounter = 2, ChallengeMode = 3, PvPMatch = 4, Map = 5 } },
            { __index = _G.Enum }))
        local out = debug()
        assertNotNil(out:find("game lock: auras secret=missing", 1, true), out)
        assertNotNil(out:find("Map=1", 1, true), out)
        assertNotNil(out:find("Combat=0", 1, true), out)
        assertNotNil(out:find("kings(" .. ns.Classes.BUFFS.kings.spellIds[1] .. "=yes", 1, true), out)
        assertNotNil(out:find("might(" .. ns.Classes.BUFFS.might.spellIds[1] .. "=no", 1, true), out)
        assertEquals(#mock.errors, 0, errstr())
    end)
    it("missing or failing APIs never break the debug", function()
        boot()
        mock.setGlobal("C_Secrets", nil); mock.setGlobal("C_RestrictedActions", nil)
        local out = debug()
        assertNotNil(out:find("game lock: auras secret=missing", 1, true), out)
        mock.setGlobal("C_RestrictedActions", { GetAddOnRestrictionState = function() error("x") end })
        mock.setGlobal("Enum", setmetatable({ AddOnRestrictionType = { Combat = 1, Map = 5 } }, { __index = _G.Enum }))
        setSecrecy(function() return mock.newSecret() end)
        out = debug()
        assertNotNil(out:find("=error", 1, true), out)
        assertNotNil(out:find("=unknown", 1, true), out)
    end)
end)
