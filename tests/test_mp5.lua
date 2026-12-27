-- MP5 and current mana on the player's own party mana bar (Frames/Mp5.lua, decisions.md "MP5 and current mana on own
-- mana bar", owner option D): frames.showMp5 / frames.showManaText. Covers defaults, sanitizing, sparse save and reload,
-- "both off = exactly as before" (golden snapshot, no regions), geometry (every member's power bar 12 px, pets and raid
-- untouched, threat bar still placed right, texts never overlap), toggling in combat (no protected calls), the power type
-- rule (mana only, secret keeps the last answer), the 5-second rule sweep, GetManaRegen secret / nil / error / missing,
-- everything secret, the read throttle, ShortNumber / Fit, the gear scan, the tooltip, the options pane, Help and
-- /hf debug regen.
local mock = require("wow_mock")
local H = require("raid_helpers")
local Fx = require("fixtures")
local L = require("loader")
local G = require("aura_geo")
local PS = require("party_snapshot")

if not L.parseToc() then it("TOC present", function() error("no TOC") end) return end
local st, deepcopy = H.st, H.deepcopy
local MEMBERS = { "player", "party1", "party2", "party3", "party4" }
local PETS = { "pet", "partypet1", "partypet2", "partypet3", "partypet4" }
local KEYS = { "showMp5", "showManaText" }
local CASTING = { 0.62, 0.77, 1 }
local WHITE = { 1, 1, 1 }

local function clean(label)
    assertEquals(#mock.errors, 0, (label or "") .. " errors:\n" .. H.errstr())
    assertEquals(H.violations(), "", (label or "") .. ": protected calls in combat")
end
local function errorLogEmpty(ns, label)
    local n = type(ns.db.errorLog) == "table" and #ns.db.errorLog or 0
    assertEquals(n, 0, (label or "") .. " errorLog: " .. (n > 0 and tostring(ns.db.errorLog[1].message or ns.db.errorLog[1].text) or ""))
end

-- A party with every power type: rage warrior, mana priest, energy rogue, mana mage, plus a pet.
local function member(name, class, role, ptype, power, maxPower)
    local u = H.unit(name, class, role)
    u.powerType, u.power, u.maxPower = ptype, power, maxPower
    return u
end
local PARTY = {
    party1 = member("Tankard", "WARRIOR", "TANK", 1, 40, 100),
    party2 = member("Glimmer", "PRIEST", "HEALER", 0, 3000, 4000),
    party3 = member("Fizzle", "ROGUE", "DAMAGER", 3, 80, 100),
    party4 = member("Shade", "MAGE", "DAMAGER", 0, 2000, 5000),
    partypet1 = H.unit("Wolfie", "WARRIOR", nil, 300, 400),
}

-- Boots with opts.frames merged into a schema-4 save (opts.mp5 / opts.mana switch the two options on).
local function boot(opts)
    opts = opts or {}
    local char = opts.char
    if not char then
        char = { version = 4, frames = {} }
        if opts.mp5 then char.frames.showMp5 = true end
        if opts.mana then char.frames.showManaText = true end
        for k, v in pairs(opts.frames or {}) do char.frames[k] = v end
    end
    return H.boot({ group = 4, char = char, party = opts.party or PARTY, setup = opts.setup, raid = opts.raid })
end

local function btn(ns, u) return ns.UnitFrames.byUnit[u] end
local function apply(ns) ns:Changed("frames"); mock.flushTimers() end
local function save() mock.fire("PLAYER_LOGOUT"); return deepcopy(_G.HealerForeverCharDB) end
local function shown(f) return f ~= nil and st(f).shown == true end
local function text(f) return st(f).text end
local function color(f) local c = st(f).textColor; return c and { c.r, c.g, c.b } end
local function same(c, want) return c ~= nil and math.abs(c[1] - want[1]) < 1e-6 and math.abs(c[2] - want[2]) < 1e-6 and math.abs(c[3] - want[3]) < 1e-6 end
local function powerH(b) return st(b.power).h end
local function setMana(v) mock.state.units.player.power = v end
-- the client sends UNIT_POWER_FREQUENT for every mana tick (Mp5 listens to that one only, registered for "player")
local function powerEvent(unit, kind) mock.fire("UNIT_POWER_FREQUENT", unit or "player", kind or "MANA"); mock.flushTimers() end
-- moves the clock past the read throttle (no OnUpdate) so the next request reads at once
local function pastThrottle() mock.state.now = mock.state.now + 1 end
local function sweepW(b) return st(b.mp5Sweep).w end
local function barW(b) return st(b.power).w end

-- ====================================================================================================================
describe("mp5: settings defaults, sanitizing, sparse save and reload", function()
    it("defaults are off (DEFAULTS and a fresh character), no schema bump", function()
        local ns = H.boot({ group = 4 })
        assertEquals(ns.DEFAULTS.frames.showMp5, false)
        assertEquals(ns.DEFAULTS.frames.showManaText, false)
        assertEquals(ns.db.frames.showMp5, false)
        assertEquals(ns.db.frames.showManaText, false)
        assertEquals(ns.DEFAULTS.version, 4)
        clean()
    end)
    it("wrong types fall back to false and are not written back", function()
        for _, v in ipairs({ "yes", 1, 0, {}, "true" }) do
            local ns = boot({ frames = { showMp5 = v, showManaText = v } })
            assertEquals(ns.db.frames.showMp5, false, "showMp5 saved as " .. type(v))
            assertEquals(ns.db.frames.showManaText, false, "showManaText saved as " .. type(v))
            local out = ns:BuildSaveTable()
            assertNil(out.frames and out.frames.showMp5, "bad showMp5 not written (" .. type(v) .. ")")
            assertNil(out.frames and out.frames.showManaText, "bad showManaText not written (" .. type(v) .. ")")
            assertNil(btn(ns, "player").mp5Holder, "a bad value draws nothing")
            clean()
        end
        local ns = boot({ mp5 = true, mana = true })
        assertEquals(ns.db.frames.showMp5, true, "a good value is kept"); assertEquals(ns.db.frames.showManaText, true)
    end)
    it("sparse save: untouched options are not written; one changed key saves only that key", function()
        local ns = H.boot({ group = 4 })
        local before = ns:BuildSaveTable()
        for _, k in ipairs(KEYS) do assertNil(before.frames and before.frames[k], k .. " written although unchanged") end
        ns.db.frames.showMp5 = true
        local after = ns:BuildSaveTable()
        assertEquals(after.frames.showMp5, true)
        assertNil(after.frames.showManaText)
        after.frames.showMp5 = nil
        if next(after.frames) == nil then after.frames = nil end
        assertDeepEquals(after, before, "only frames.showMp5 differs")
        ns.db.frames.showMp5 = false
        ns.db.frames.showManaText = true
        after = ns:BuildSaveTable()
        assertEquals(after.frames.showManaText, true); assertNil(after.frames.showMp5)
    end)
    it("save -> reload keeps both options and they apply (12 px bars, texts shown), stable after a second save", function()
        local ns = boot()
        ns.db.frames.showMp5 = true; ns.db.frames.showManaText = true; apply(ns)
        local saved = save()
        assertEquals(saved.frames.showMp5, true); assertEquals(saved.frames.showManaText, true)
        local ns2 = boot({ char = saved })
        clean()
        assertEquals(ns2.db.frames.showMp5, true); assertEquals(ns2.db.frames.showManaText, true)
        local b = btn(ns2, "player")
        assertEquals(powerH(b), 12)
        assertTrue(shown(b.mp5Holder)); assertTrue(shown(b.mp5Text)); assertTrue(shown(b.manaText))
        assertEquals(text(b.mp5Text), "142 mp5")
        assertEquals(text(b.manaText), "500")
        assertDeepEquals(save(), saved, "stable after a second save")
    end)
    it("the owner's real saves load with both off and never write the keys", function()
        local raw = Fx.userChar()
        for _, k in ipairs(KEYS) do assertNil(raw.frames and raw.frames[k], "fixture has no " .. k) end
        local ns = H.boot({ group = 4, char = raw, party = PARTY })
        clean()
        assertEquals(ns.db.frames.showMp5, false); assertEquals(ns.db.frames.showManaText, false)
        local out = ns:BuildSaveTable()
        for _, k in ipairs(KEYS) do assertNil(out.frames and out.frames[k], k .. " written for an old save") end
        for _, b in ipairs(ns.UnitFrames.buttons) do assertNil(b.mp5Holder, "no regions for an old save") end
        local v101 = Fx.loadSaved(HF_TESTS .. "/fixtures/settings-v0.10.1.lua", "HealerForeverCharDB")
        local ns3 = H.boot({ group = 4, char = v101, party = PARTY })
        assertDeepEquals(ns3:BuildSaveTable().frames, v101.frames, "0.10.1 frames written back exactly as loaded")
        clean()
    end)
end)

-- ====================================================================================================================
describe("mp5: both options off = exactly as before", function()
    it("the party golden snapshot is identical with both options explicitly off (and the new APIs present)", function()
        local golden = PS.loadGolden()
        assertNotNil(golden, "golden fixture missing")
        for _, name in ipairs({ "party4_v0.10.1_save", "party3_paladin_example" }) do
            local ns = PS.boot(PS.scenario(name), { afterLoad = function(n) n.db.frames.showMp5 = false; n.db.frames.showManaText = false end })
            assertEquals(#mock.errors, 0, H.errstr())
            assertNotNil(GetManaRegen, "the mock offers GetManaRegen")
            local d = PS.diff(golden[name], PS.snapshotParty(ns))
            assertNil(d, name .. ": party frames changed with both options off:\n" .. tostring(d))
            for _, b in ipairs(ns.UnitFrames.buttons) do assertNil(b.mp5Holder, "no regions with both off") end
            assertNil(ns.Mp5.driver, "no OnUpdate driver created")
        end
    end)
    it("no regions, 6 px power bars and no GetManaRegen reads while off, whatever events arrive", function()
        local ns = boot()
        mock.manaRegenCalls = 0
        setMana(300); powerEvent(); mock.fire("UNIT_AURA", "player"); mock.fire("UNIT_STATS", "player")
        mock.fire("PLAYER_EQUIPMENT_CHANGED", 5, true); mock.fire("UNIT_MAXPOWER", "player"); mock.fire("UNIT_DISPLAYPOWER", "player")
        mock.flushTimers()
        assertEquals(mock.manaRegenCalls, 0, "GetManaRegen is not read while the MP5 option is off")
        for _, u in ipairs(MEMBERS) do
            assertEquals(powerH(btn(ns, u)), 6, u)
            assertNil(btn(ns, u).mp5Holder, u)
        end
        assertNil(ns.UnitFrames.powerTextReserved)
        assertEquals(ns.UnitFrames.PowerHeight({ showPower = true }), 6)
        assertEquals(ns.UnitFrames.PowerHeight({ showPower = false, showMp5 = true, showManaText = true }), 0)
        clean()
    end)
    it("unit events are registered for the player only while an option is on (RegisterUnitEvent), and dropped when off", function()
        local ns = boot()
        local M = ns.Mp5
        assertFalse(M.listening)
        local function registered()
            local f = M.eventFrame
            if not f then return {} end
            local out = {}
            for _, e in ipairs(M.UNIT_EVENTS) do if st(f).events[e] then out[#out + 1] = e end end
            return out
        end
        assertEquals(#registered(), 0, "nothing registered with both off")
        assertNil(M.eventFrame, "the event frame is not even created while both are off")
        ns.db.frames.showManaText = true; apply(ns)
        assertTrue(M.listening)
        assertEquals(#registered(), #M.UNIT_EVENTS, "every unit event registered")
        for _, e in ipairs(M.UNIT_EVENTS) do
            local f = st(M.eventFrame).unitFilter and st(M.eventFrame).unitFilter[e]
            assertNotNil(f, e .. " registered per unit"); assertTrue(f.player == true, e .. " for the player")
            local n = 0
            for _ in pairs(f) do n = n + 1 end
            assertEquals(n, 1, e .. " for the player only")
        end
        ns.db.frames.showManaText = false; apply(ns)
        assertFalse(M.listening)
        assertEquals(#registered(), 0, "unregistered when both are off again")
        ns.db.frames.showMp5 = true; ns.db.frames.showPower = false; apply(ns)
        assertFalse(M.listening, "not while the power bar is off")
        clean()
    end)
    it("on, then off again live: the old heights come back and every region is hidden", function()
        local ns = boot()
        local before = {}
        for _, u in ipairs(MEMBERS) do before[u] = st(btn(ns, u)).h end
        ns.db.frames.showMp5 = true; ns.db.frames.showManaText = true; apply(ns)
        local b = btn(ns, "player")
        assertTrue(shown(b.mp5Holder))
        ns.db.frames.showMp5 = false; ns.db.frames.showManaText = false; apply(ns)
        for _, u in ipairs(MEMBERS) do
            assertEquals(st(btn(ns, u)).h, before[u], u .. " height restored")
            assertEquals(powerH(btn(ns, u)), 6, u .. " power bar back to 6 px")
        end
        assertFalse(shown(b.mp5Holder)); assertFalse(shown(b.mp5Text)); assertFalse(shown(b.manaText)); assertFalse(shown(b.mp5Sweep))
        assertNil(ns.UnitFrames.powerTextReserved)
        clean()
    end)
end)

-- ====================================================================================================================
describe("mp5: geometry", function()
    local function rects(ns)
        local root, out = ns.UnitFrames.anchor, {}
        for _, u in ipairs(MEMBERS) do out[u] = G.rect(btn(ns, u), root) end
        return out
    end
    for _, case in ipairs({ { "MP5 only", { mp5 = true } }, { "current mana only", { mana = true } }, { "both", { mp5 = true, mana = true } } }) do
        it(case[1] .. ": every member's power bar is 12 px (rage and energy too), members 6 px taller, pets unchanged", function()
            local off = boot()
            local offH, offPet = {}, {}
            for _, u in ipairs(MEMBERS) do offH[u] = st(btn(off, u)).h end
            for _, u in ipairs(PETS) do if btn(off, u) then offPet[u] = { h = st(btn(off, u)).h, w = st(btn(off, u)).w } end end
            local ns = boot(case[2])
            clean(case[1])
            assertTrue(ns.UnitFrames.powerTextReserved == true)
            for _, u in ipairs(MEMBERS) do
                local b = btn(ns, u)
                assertEquals(powerH(b), 12, u .. " power bar 12 px")
                assertEquals(st(b).h, offH[u] + 6, u .. " frame grows by 6")
                assertTrue(shown(b.power), u .. " power bar shown")
                if u ~= "player" then assertNil(b.mp5Holder, u .. " (not the player) gets no texts") end
            end
            for u, want in pairs(offPet) do
                local p = btn(ns, u)
                assertEquals(st(p).h, want.h, u .. " pet height unchanged"); assertEquals(st(p).w, want.w)
                assertNil(p.mp5Holder, u .. " pets get no texts")
            end
            local b = btn(ns, "player")
            assertNotNil(b.mp5Holder, "the player's bar gets the regions")
            assertEquals(st(b.mp5Text).shown, case[2].mp5 == true, "MP5 text only with showMp5")
            assertEquals(st(b.manaText).shown, case[2].mana == true, "mana text only with showManaText")
        end)
    end
    it("frames stay evenly spaced: gaps between members unchanged, nothing overlaps, regions sit inside the bar", function()
        for _, layout in ipairs({ "vertical", "horizontal" }) do
            local off = boot({ frames = { layout = layout } })
            local ro = rects(off)
            local ns = boot({ mp5 = true, mana = true, frames = { layout = layout } })
            local rn = rects(ns)
            local function gaps(r)
                local list = {}
                for _, u in ipairs(MEMBERS) do list[#list + 1] = r[u] end
                table.sort(list, function(a, b) if a.t ~= b.t then return a.t < b.t end return a.l < b.l end)
                local g = {}
                for i = 2, #list do g[#g + 1] = (layout == "vertical") and (list[i].t - list[i - 1].b) or (list[i].l - list[i - 1].r) end
                return g
            end
            assertDeepEquals(gaps(rn), gaps(ro), layout .. ": gaps between members unchanged")
            for i, u in ipairs(MEMBERS) do
                for j = i + 1, #MEMBERS do
                    assertFalse(G.overlap(rn[u], rn[MEMBERS[j]]), layout .. ": " .. u .. " overlaps " .. MEMBERS[j])
                end
                local b = btn(ns, u)
                local rp = G.rect(b.power, ns.UnitFrames.anchor)
                assertTrue(G.inside(rp, rn[u]), layout .. ": " .. u .. " power bar inside its frame")
                assertFalse(G.overlap(rp, G.rect(b.health, ns.UnitFrames.anchor)), layout .. ": power bar overlaps the health bar")
            end
            local problems = G.check(ns, MEMBERS, layout)
            assertEquals(#problems, 0, table.concat(problems, "\n"))
            local b = btn(ns, "player")
            local rp = G.rect(b.power, ns.UnitFrames.anchor)
            local rs = G.rect(b.mp5Sweep, ns.UnitFrames.anchor)
            assertTrue(G.inside(rs, rp), "sweep inside the power bar")
            assertEquals(st(b.mp5Sweep).h, 2, "2 px line")
            assertTrue(b.mp5Holder:GetFrameLevel() > b.power:GetFrameLevel(), "texts above the bar")
            assertTrue(st(b.mp5Text).font[2] <= 12 - 2, "size 9 text fits the 12 px bar")
            assertEquals(st(b.mp5Text).font[2], 9)
            clean(layout)
        end
    end)
    it("no mouse region on the mana bar: the holder takes no clicks (click-casting stays on the unit button)", function()
        local ns = boot({ mp5 = true, mana = true })
        local b = btn(ns, "player")
        assertFalse(st(b.mp5Holder).mouse == true)
        assertFalse(b.mp5Holder:IsMouseEnabled())
        assertNil(st(b.mp5Holder).scripts.OnEnter)
        clean()
    end)
    it("with the threat bar on too: strip above the health bar, power bar below it, both inside the frame, no overlaps", function()
        for _, opts in ipairs({ {}, { layout = "horizontal" }, { threatBarHeight = 6 }, { border = { style = "gold", width = 4, color = "gold" } } }) do
            local frames = { showThreatBar = true, threatBarOnlyCombat = false }
            for k, v in pairs(opts) do frames[k] = v end
            local th = boot({ frames = deepcopy(frames) })
            local ns = boot({ mp5 = true, mana = true, frames = deepcopy(frames) })
            local root = ns.UnitFrames.anchor
            for _, u in ipairs(MEMBERS) do
                local b, bt = btn(ns, u), btn(th, u)
                assertEquals(st(b).h, st(bt).h + 6, u .. " threat + mp5 = threat height + 6")
                assertEquals(st(b.health).points[1][3], st(bt.health).points[1][3], u .. " health bar where the threat bar put it")
                local rb, rh, rp, re = G.rect(b, root), G.rect(b.health, root), G.rect(b.power, root), G.rect(b.threatEdge, root)
                assertTrue(G.inside(re, rb), u .. " threat edge inside its frame")
                assertTrue(G.inside(rp, rb), u .. " power bar inside its frame")
                assertTrue(re.b <= rh.t, u .. " strip above the health bar")
                assertTrue(rp.t >= rh.b - 1e-6, u .. " power bar below the health bar")
                assertFalse(G.overlap(re, rp), u .. " strip overlaps the power bar")
                assertEquals(powerH(b), 12)
            end
            local problems = G.check(ns, MEMBERS, "threat+mp5")
            assertEquals(#problems, 0, table.concat(problems, "\n"))
            mock.state.threat = { party1 = 3 }
            mock.fire("UNIT_THREAT_SITUATION_UPDATE", "party1"); mock.flushTimers()
            assertTrue(shown(btn(ns, "party1").threatStrip), "the strip still works")
            clean()
        end
    end)
    it("raid layout: no texts on raid buttons, raid geometry identical, raid tooltips without MP5 lines", function()
        local function geo(ns)
            local out = {}
            for i, b in ipairs(ns.RaidFrames.buttons) do
                local s = st(b)
                out[i] = { w = s.w, h = s.h, shown = s.shown, p = s.points[#s.points] and { s.points[#s.points][1], s.points[#s.points][4], s.points[#s.points][5] } }
            end
            return out
        end
        local off = boot({ raid = 25 })
        assertEquals(off.RaidFrames.active, "raid")
        local want = geo(off)
        local ns = boot({ raid = 25, mp5 = true, mana = true })
        assertEquals(ns.RaidFrames.active, "raid")
        assertDeepEquals(geo(ns), want, "raid geometry unchanged")
        for _, b in ipairs(ns.RaidFrames.buttons) do assertNil(b.mp5Holder); assertNil(b.mp5Text); assertNil(b.manaText) end
        setMana(100); powerEvent()
        local pb = btn(ns, "player")
        if pb.mp5Holder then assertFalse(mock.isVisible(pb.mp5Holder), "the hidden party bar's texts are not visible in the raid layout") end
        local lines = {}
        local gt = _G.GameTooltip
        gt.SetOwner = function() lines = {} end
        gt.AddLine = function(_, t) lines[#lines + 1] = mock.isSecret(t) and "<secret>" or tostring(t) end
        gt.AddDoubleLine = function() end; gt.AddTexture = function() end; gt.Show = function() end
        for _, b in ipairs(H.shownRaidButtons(ns)) do
            ns.UnitFrames:ShowTooltip(b)
            assertNil(table.concat(lines, "\n"):find("Mana regen", 1, true), "no MP5 lines on raid button " .. tostring(b:GetAttribute("unit")))
        end
        clean()
    end)
end)

-- ====================================================================================================================
describe("mp5: toggling in combat", function()
    it("on in combat: no protected calls, no resize, nothing drawn; the layout and texts come after combat", function()
        local ns = boot()
        local b = btn(ns, "player")
        local h = st(b).h
        H.enterCombat()
        ns.db.frames.showMp5 = true; ns.db.frames.showManaText = true; apply(ns)
        clean("on in combat")
        assertEquals(st(b).h, h, "no resize in combat"); assertEquals(powerH(b), 6, "bar stays 6 px in combat")
        assertNil(b.mp5Holder, "no regions before the space is reserved")
        setMana(400); powerEvent(); mock.fire("UNIT_AURA", "player"); mock.flushTimers()
        assertNil(b.mp5Holder, "no regions created in combat")
        H.leaveCombat()
        clean("after combat")
        assertEquals(powerH(b), 12); assertEquals(st(b).h, h + 6)
        assertTrue(shown(b.mp5Text)); assertTrue(shown(b.manaText))
        assertEquals(text(b.manaText), "400")
    end)
    it("off in combat: the texts and the sweep hide at once, the space is freed after combat", function()
        local ns = boot({ mp5 = true, mana = true })
        local b = btn(ns, "player")
        H.enterCombat()
        setMana(300); powerEvent()
        assertTrue(shown(b.mp5Sweep), "rule running")
        ns.db.frames.showMp5 = false; ns.db.frames.showManaText = false; apply(ns)
        clean("off in combat")
        assertFalse(shown(b.mp5Holder)); assertFalse(shown(b.mp5Text)); assertFalse(shown(b.manaText)); assertFalse(shown(b.mp5Sweep))
        assertFalse(shown(ns.Mp5.driver), "OnUpdate driver stopped")
        assertEquals(powerH(b), 12, "no resize in combat")
        H.leaveCombat()
        assertEquals(powerH(b), 6, "6 px after combat")
        clean()
    end)
    it("one option already on: turning the other on in combat shows it at once (space already there)", function()
        local ns = boot({ mana = true })
        local b = btn(ns, "player")
        H.enterCombat()
        ns.db.frames.showMp5 = true; apply(ns)
        assertTrue(shown(b.mp5Text)); assertEquals(text(b.mp5Text), "142 mp5")
        clean("second option in combat")
        H.leaveCombat()
        clean()
    end)
    it("turning the power bar off hides the texts and the bar; the sub options alone do nothing", function()
        local ns = boot({ mp5 = true, mana = true })
        local b = btn(ns, "player")
        H.enterCombat()
        ns.db.frames.showPower = false; apply(ns)
        assertFalse(shown(b.mp5Holder), "hidden at once in combat")
        H.leaveCombat()
        assertFalse(shown(b.power)); assertFalse(shown(b.mp5Holder))
        assertNil(ns.UnitFrames.powerTextReserved)
        assertFalse(ns.Mp5.Wanted())
        clean()
    end)
end)

-- ====================================================================================================================
describe("mp5: power type (mana only)", function()
    it("rage (or bear form) hides everything; mana again shows it; the bar stays 12 px", function()
        local ns = boot({ mp5 = true, mana = true })
        local b = btn(ns, "player")
        assertTrue(shown(b.mp5Holder))
        mock.state.units.player.powerType = 1
        mock.fire("UNIT_DISPLAYPOWER", "player"); mock.flushTimers()
        assertFalse(shown(b.mp5Holder)); assertFalse(shown(b.mp5Text)); assertFalse(shown(b.manaText))
        assertEquals(powerH(b), 12, "the frame does not jump")
        powerEvent("player", "RAGE")
        assertFalse(shown(b.mp5Holder), "a rage update draws nothing")
        setMana(200); powerEvent("player", "MANA")
        assertFalse(shown(b.mp5Holder), "mana spent in bear form draws nothing")
        mock.state.units.player.powerType = 0
        mock.fire("UNIT_DISPLAYPOWER", "player"); mock.flushTimers()
        assertTrue(shown(b.mp5Holder)); assertTrue(shown(b.mp5Text))
        assertFalse(shown(b.mp5Sweep), "switching back is not spending")
        clean()
    end)
    it("a warrior player never sees the texts but still gets the 12 px bars", function()
        local ns = boot({ mp5 = true, mana = true, setup = function(S) S.units.player.powerType = 1; S.units.player.class = "WARRIOR" end })
        local b = btn(ns, "player")
        assertEquals(powerH(b), 12)
        assertTrue(b.mp5Holder == nil or not shown(b.mp5Holder))
        clean()
    end)
    it("a secret power type keeps the last readable answer (both ways)", function()
        local ns = boot({ mp5 = true, mana = true })
        local b = btn(ns, "player")
        mock.state.secretPowerType = true
        mock.state.units.player.powerType = 1
        mock.fire("UNIT_DISPLAYPOWER", "player"); mock.flushTimers()
        assertTrue(shown(b.mp5Holder), "secret after mana: still shown")
        assertTrue(ns.Mp5.manaUser == true)
        mock.state.secretPowerType = false
        mock.fire("UNIT_DISPLAYPOWER", "player"); mock.flushTimers()
        assertFalse(shown(b.mp5Holder), "readable rage hides")
        mock.state.secretPowerType = true
        mock.state.units.player.powerType = 0
        mock.fire("UNIT_DISPLAYPOWER", "player"); mock.flushTimers()
        assertFalse(shown(b.mp5Holder), "secret after rage: still hidden")
        assertTrue(ns.Mp5.manaUser == false)
        clean()
    end)
    it("never readable (secret from the start) shows nothing, without errors", function()
        local ns = boot({ mp5 = true, mana = true, setup = function(S) S.secretPowerType = true end })
        local b = btn(ns, "player")
        assertNil(ns.Mp5.manaUser, "never readable")
        assertTrue(b.mp5Holder == nil or not shown(b.mp5Holder), "nothing shown")
        setMana(100); powerEvent()
        assertTrue(b.mp5Holder == nil or not shown(b.mp5Holder))
        assertEquals(powerH(b), 12)
        clean(); errorLogEmpty(ns)
    end)
    it("UnitPowerType raising keeps the last answer; missing reads as not mana (Mp5 alone, nothing shown)", function()
        local ns = boot({ mp5 = true, mana = true })
        local b = btn(ns, "player")
        local real = UnitPowerType
        mock.setGlobal("UnitPowerType", function() error("UnitPowerType failed") end)
        assertTrue(ns.Mp5.ReadManaUser(), "an error keeps the last readable answer")
        ns.Mp5.Refresh()
        assertTrue(shown(b.mp5Holder))
        mock.setGlobal("UnitPowerType", nil)
        assertFalse(ns.Mp5.ReadManaUser())
        ns.Mp5.Refresh()
        assertFalse(shown(b.mp5Holder))
        mock.setGlobal("UnitPowerType", real)
        clean(); errorLogEmpty(ns)
    end)
end)

-- ====================================================================================================================
describe("mp5: the 5-second rule", function()
    it("a mana drop starts the 5 s sweep: casting value in light blue, full-width gold line, driver running", function()
        local ns = boot({ mp5 = true, mana = true })
        local b = btn(ns, "player")
        assertEquals(text(b.mp5Text), "142 mp5"); assertTrue(same(color(b.mp5Text), WHITE))
        assertFalse(shown(b.mp5Sweep)); assertFalse(shown(ns.Mp5.driver))
        setMana(450); powerEvent()
        assertTrue(shown(b.mp5Sweep), "sweep shown")
        assertEquals(text(b.mp5Text), "43 mp5", "casting value while the rule runs")
        assertTrue(same(color(b.mp5Text), CASTING), "light blue")
        assertTrue(shown(ns.Mp5.driver), "OnUpdate driver runs")
        assertTrue(math.abs(sweepW(b) - barW(b)) < 1e-6, "full width at the start")
        assertTrue(math.abs(ns.Mp5.RuleRemaining() - 5) < 1e-6)
        local sv = st(b.mp5Sweep).vertex
        assertTrue(same({ sv.r, sv.g, sv.b }, { 1, 0.82, 0 }), "gold")
        assertEquals(text(b.manaText), "450")
        clean()
    end)
    it("the sweep shrinks with the time left, then stops at 0: white not-casting value, driver hidden, no more updates", function()
        local ns = boot({ mp5 = true })
        local b = btn(ns, "player")
        local w = barW(b)
        setMana(450); powerEvent()
        mock.advance(1, 0.1)
        assertTrue(math.abs(sweepW(b) - w * 4 / 5) < 0.5, "4 s left = 80 % (" .. sweepW(b) .. " of " .. w .. ")")
        mock.advance(1.5, 0.1)
        assertTrue(math.abs(sweepW(b) - w * 2.5 / 5) < 0.5, "2.5 s left = 50 %")
        assertEquals(text(b.mp5Text), "43 mp5", "still the casting value")
        mock.advance(2.4, 0.1)
        assertTrue(shown(b.mp5Sweep), "still running just before 5 s")
        assertTrue(sweepW(b) >= 1 and sweepW(b) < w * 0.05, "nearly empty")
        mock.advance(0.2, 0.1)
        assertFalse(shown(b.mp5Sweep), "sweep hidden at 0")
        assertFalse(shown(ns.Mp5.driver), "driver hidden at 0 (OnUpdate stops)")
        assertNil(ns.Mp5.ruleUntil)
        assertEquals(text(b.mp5Text), "142 mp5"); assertTrue(same(color(b.mp5Text), WHITE), "white again")
        mock.calls = {}
        mock.advance(2, 0.1)
        assertEquals(#mock.callsTo("SetWidth", function(c) return c.obj == b.mp5Sweep end), 0, "no sweep updates after the rule")
        clean()
    end)
    it("the end of the rule draws once (a regen read renders itself, no second render)", function()
        for _, throttled in ipairs({ false, true }) do
            local ns = boot({ mp5 = true })
            local b = btn(ns, "player")
            setMana(450); powerEvent()
            mock.advance(4.9, 0.1)
            if throttled then ns.Mp5.lastRegenAt = mock.state.now end   -- the end-of-rule request cannot read now
            mock.calls = {}
            mock.advance(0.2, 0.2)
            assertFalse(shown(b.mp5Sweep))
            local n = #mock.callsTo("SetTextColor", function(c) return c.obj == b.mp5Text end)
            assertEquals(n, 1, "one render at the end (throttled=" .. tostring(throttled) .. ")")
            assertTrue(same(color(b.mp5Text), WHITE))
            mock.flushTimers()
            clean()
        end
    end)
    it("another drop during the rule restarts the full 5 s", function()
        local ns = boot({ mp5 = true })
        local b = btn(ns, "player")
        setMana(450); powerEvent()
        mock.advance(3, 0.1)
        setMana(400); powerEvent()
        assertTrue(math.abs(ns.Mp5.RuleRemaining() - 5) < 1e-6)
        assertTrue(math.abs(sweepW(b) - barW(b)) < 1e-6)
        mock.advance(4.5, 0.1)
        assertTrue(shown(b.mp5Sweep), "restarted: still running 7.5 s after the first drop")
        clean()
    end)
    it("a mana rise, the same value, a max-mana change, a party member's mana or a rage update do not start it", function()
        local ns = boot({ mp5 = true, mana = true })
        local b = btn(ns, "player")
        setMana(600); powerEvent(); assertFalse(shown(b.mp5Sweep), "rise")
        powerEvent(); assertFalse(shown(b.mp5Sweep), "same value")
        assertEquals(text(b.manaText), "600")
        -- losing an Intellect buff: max mana and current mana drop together (UNIT_MAXPOWER first)
        mock.state.units.player.maxPower = 900; setMana(540)
        mock.fire("UNIT_MAXPOWER", "player"); mock.flushTimers()
        powerEvent()
        assertFalse(shown(b.mp5Sweep), "a new maximum is not spending")
        assertEquals(text(b.manaText), "540", "the mana text follows UNIT_MAXPOWER")
        -- the same, but the power tick arrives BEFORE UNIT_MAXPOWER: the deficit (max - mana) did not grow
        mock.state.units.player.maxPower = 800; setMana(440)
        powerEvent()
        assertFalse(shown(b.mp5Sweep), "max and mana dropped together: the deficit is unchanged")
        mock.fire("UNIT_MAXPOWER", "player"); mock.flushTimers()
        -- max mana up again (buff back on), UNIT_MAXPOWER first: the baseline is reset, nothing starts
        mock.state.units.player.maxPower = 1000; setMana(500)
        mock.fire("UNIT_MAXPOWER", "player"); mock.flushTimers()
        powerEvent()
        assertFalse(shown(b.mp5Sweep), "UNIT_MAXPOWER first resets the baseline")
        setMana(300)
        powerEvent("party2", "MANA"); powerEvent("party1", "RAGE")
        assertFalse(shown(b.mp5Sweep), "other units' events never start it")
        powerEvent("player", "RAGE")
        assertFalse(shown(b.mp5Sweep), "a non-mana power event for the player does not read mana")
        powerEvent("player", "MANA")
        assertTrue(shown(b.mp5Sweep), "the player's own mana event sees the drop")
        clean()
    end)
    it("only mana text on: a drop does not start the rule (no sweep, no driver)", function()
        local ns = boot({ mana = true })
        local b = btn(ns, "player")
        setMana(100); powerEvent()
        assertFalse(shown(b.mp5Sweep)); assertNil(ns.Mp5.ruleUntil)
        assertTrue(ns.Mp5.driver == nil or not shown(ns.Mp5.driver))
        assertEquals(text(b.manaText), "100")
        clean()
    end)
    it("during the rule the number follows new casting readings; with no casting value the base value is shown", function()
        local ns = boot({ mp5 = true })
        local b = btn(ns, "player")
        setMana(450); powerEvent()
        mock.state.manaRegen = { 30, 10 }
        pastThrottle(); mock.fire("UNIT_AURA", "player"); mock.flushTimers()
        assertEquals(text(b.mp5Text), "50 mp5", "new casting reading (10 / s = 50 mp5)")
        mock.state.manaRegen = { 30 }
        pastThrottle(); mock.fire("UNIT_AURA", "player"); mock.flushTimers()
        assertEquals(text(b.mp5Text), "150 mp5", "no casting value: the base value")
        mock.state.manaRegen = { 30, 0 }
        pastThrottle(); mock.fire("UNIT_AURA", "player"); mock.flushTimers()
        assertEquals(text(b.mp5Text), "0 mp5", "0 while casting is a real value")
        clean()
    end)
    it("the rule is started only from readable mana: a secret reading clears the baseline (no stale compare)", function()
        local ns = boot({ mp5 = true, mana = true })
        local b = btn(ns, "player")
        mock.state.secretAll = true
        setMana(100); powerEvent()
        assertFalse(shown(b.mp5Sweep), "a secret reading is not compared")
        assertTrue(mock.isSecret(text(b.manaText)), "the secret goes straight into SetText")
        assertNil(ns.Mp5.lastMana, "baseline cleared"); assertNil(ns.Mp5.lastDeficit)
        mock.state.secretAll = false
        setMana(90); powerEvent()
        assertFalse(shown(b.mp5Sweep), "the first readable reading after a secret only sets the baseline")
        setMana(80); powerEvent()
        assertTrue(shown(b.mp5Sweep), "the next readable drop starts it")
        -- a secret max mana alone also clears it
        mock.state.now = mock.state.now + 10; mock.advance(0.2, 0.1)
        assertFalse(shown(b.mp5Sweep))
        local realMax = UnitPowerMax
        mock.setGlobal("UnitPowerMax", function() return mock.newSecret() end)
        setMana(70); powerEvent()
        assertFalse(shown(b.mp5Sweep), "secret max: not compared"); assertNil(ns.Mp5.lastDeficit)
        mock.setGlobal("UnitPowerMax", realMax)
        clean(); errorLogEmpty(ns)
    end)
    it("combat start / end compare against the kept baseline: the opening heal starts the rule in either order", function()
        -- the cast is seen by PLAYER_REGEN_DISABLED first (mana already lower), then its power tick: starts once
        local ns = boot({ mp5 = true, mana = true })
        local b = btn(ns, "player")
        setMana(400)
        H.enterCombat()
        assertTrue(shown(b.mp5Sweep), "combat start after the cast starts the rule")
        assertTrue(math.abs(ns.Mp5.RuleRemaining() - 5) < 1e-6)
        mock.advance(1, 0.1)
        powerEvent()
        assertTrue(math.abs(ns.Mp5.RuleRemaining() - 4) < 0.05, "the power tick of the same cast does not restart it")
        H.leaveCombat(); clean()
        -- the power tick first, then combat start: starts once, not restarted
        ns = boot({ mp5 = true, mana = true })
        b = btn(ns, "player")
        setMana(400); powerEvent()
        assertTrue(shown(b.mp5Sweep))
        mock.advance(1, 0.1)
        H.enterCombat()
        assertTrue(math.abs(ns.Mp5.RuleRemaining() - 4) < 0.05, "combat start does not restart it")
        H.leaveCombat(); clean()
    end)
    it("combat start / end without spending start nothing; spending noticed only at combat end starts it", function()
        local ns = boot({ mp5 = true, mana = true })
        local b = btn(ns, "player")
        H.enterCombat()
        assertFalse(shown(b.mp5Sweep), "no drop: no rule at combat start")
        assertEquals(ns.Mp5.lastMana, 500, "baseline kept")
        H.leaveCombat()
        assertFalse(shown(b.mp5Sweep), "no drop: no rule at combat end")
        setMana(480)
        H.enterCombat(); mock.advance(5.2, 0.1)
        assertFalse(shown(b.mp5Sweep))
        setMana(470)
        H.leaveCombat()
        assertTrue(shown(b.mp5Sweep), "a drop seen at combat end starts it")
        clean()
    end)
    it("combat start with a secret reading clears the baseline (no stale compare later)", function()
        local ns = boot({ mp5 = true, mana = true })
        local b = btn(ns, "player")
        mock.state.secretAll = true
        H.enterCombat()
        assertNil(ns.Mp5.lastMana); assertFalse(shown(b.mp5Sweep))
        mock.state.secretAll = false
        setMana(300); powerEvent()
        assertFalse(shown(b.mp5Sweep), "first readable reading only sets the baseline")
        H.leaveCombat(); clean(); errorLogEmpty(ns)
    end)
    it("max-mana changes alone never start it (power tick before UNIT_MAXPOWER)", function()
        local ns = boot({ mp5 = true, mana = true })
        local b = btn(ns, "player")
        mock.state.units.player.maxPower = 1200; powerEvent()
        assertFalse(shown(b.mp5Sweep), "max up, mana unchanged: the deficit grew but nothing was spent")
        mock.state.units.player.maxPower = 1100; setMana(400); powerEvent()
        assertFalse(shown(b.mp5Sweep), "max and mana down by the same amount: deficit unchanged")
        mock.state.units.player.maxPower = 800; setMana(350); powerEvent()
        assertFalse(shown(b.mp5Sweep), "max down more than mana: the deficit shrank")
        setMana(340); powerEvent()
        assertTrue(shown(b.mp5Sweep), "a real drop still starts it")
        clean()
    end)
    it("UNIT_MAXPOWER resets the baseline: after a max drop (Intellect buff gone) the next cast still starts the rule", function()
        local ns = boot({ mp5 = true, mana = true })
        local b = btn(ns, "player")
        mock.state.units.player.maxPower = 800   -- mana stays 500: the deficit shrinks from 500 to 300
        mock.fire("UNIT_MAXPOWER", "player"); mock.flushTimers()
        assertFalse(shown(b.mp5Sweep))
        assertEquals(ns.Mp5.lastDeficit, 300, "baseline taken at the new maximum")
        setMana(450); powerEvent()   -- deficit 350: grew against 300 (not against the old 500)
        assertTrue(shown(b.mp5Sweep), "the cast after the max drop starts the rule")
        clean()
    end)
    it("GetManaRegen missing: a mana drop shows no sweep and runs no driver", function()
        local ns = boot({ mp5 = true, mana = true, setup = function() mock.setGlobal("GetManaRegen", nil) end })
        local b = btn(ns, "player")
        setMana(300); powerEvent()
        assertFalse(shown(b.mp5Sweep)); assertFalse(shown(b.mp5Text))
        assertTrue(ns.Mp5.driver == nil or not shown(ns.Mp5.driver), "driver hidden")
        assertTrue(shown(b.manaText)); assertEquals(text(b.manaText), "300")
        clean(); errorLogEmpty(ns)
    end)
end)

-- ====================================================================================================================
describe("mp5: GetManaRegen answers", function()
    local cases = {
        { "secret", function(S) S.manaRegenSecret = true end, "secret" },
        { "nil", function(S) S.manaRegen = nil end, "nil" },
        { "an error", function(S) S.manaRegenError = true end, "error" },
        { "missing", function() mock.setGlobal("GetManaRegen", nil) end, "missing" },
        { "a string", function(S) S.manaRegen = { "28", "8" } end, "nil" },
        { "NaN", function(S) S.manaRegen = { 0 / 0, 1 } end, "nil" },
        { "infinite", function(S) S.manaRegen = { math.huge, 1 } end, "nil" },
    }
    for _, c in ipairs(cases) do
        it(c[1] .. " after a readable value keeps the last readable MP5 (status " .. c[3] .. ")", function()
            local ns = boot({ mp5 = true })
            local b = btn(ns, "player")
            assertEquals(text(b.mp5Text), "142 mp5")
            c[2](mock.state)
            pastThrottle(); mock.fire("UNIT_AURA", "player"); mock.flushTimers()
            assertEquals(ns.Mp5.regenStatus, c[3])
            assertEquals(ns.Mp5.base, 142); assertEquals(ns.Mp5.casting, 43)
            assertTrue(shown(b.mp5Text)); assertEquals(text(b.mp5Text), "142 mp5")
            setMana(100); powerEvent()
            assertEquals(text(b.mp5Text), "43 mp5", "the last casting value during the rule")
            clean(c[1]); errorLogEmpty(ns, c[1])
        end)
        it(c[1] .. " from the start hides the MP5 text silently (mana text still works)", function()
            local ns = boot({ mp5 = true, mana = true, setup = c[2] })
            local b = btn(ns, "player")
            assertNil(ns.Mp5.base)
            assertFalse(shown(b.mp5Text), "no MP5 text")
            assertTrue(shown(b.manaText)); assertEquals(text(b.manaText), "500")
            clean(c[1]); errorLogEmpty(ns, c[1])
        end)
    end
    it("readable again after secret: the text updates", function()
        local ns = boot({ mp5 = true, setup = function(S) S.manaRegenSecret = true end })
        local b = btn(ns, "player")
        assertFalse(shown(b.mp5Text))
        mock.state.manaRegenSecret = false; mock.state.manaRegen = { 20, 4 }
        pastThrottle(); mock.fire("UNIT_STATS", "player"); mock.flushTimers()
        assertEquals(text(b.mp5Text), "100 mp5"); assertEquals(ns.Mp5.regenStatus, "ok")
        clean()
    end)
    it("ToMp5: per second x 5, rounded; negative = 0; anything unreadable = nil", function()
        local ns = boot()
        local T = ns.Mp5.ToMp5
        assertEquals(T(28.4), 142); assertEquals(T(0), 0); assertEquals(T(0.1), 1); assertEquals(T(0.09), 0)
        assertEquals(T(1.3), 7); assertEquals(T(-3), 0); assertEquals(T(100.5), 503)
        assertNil(T(nil)); assertNil(T("5")); assertNil(T(0 / 0)); assertNil(T(math.huge)); assertNil(T(-math.huge))
        assertNil(T(mock.newSecret()))
    end)
end)

-- ====================================================================================================================
describe("mp5: secret mana and everything secret", function()
    it("a secret UnitPower goes straight into SetText (no compare, no format)", function()
        local ns = boot({ mp5 = true, mana = true })
        local b = btn(ns, "player")
        mock.state.secretAll = true
        mock.calls = {}
        powerEvent()
        assertTrue(mock.isSecret(text(b.manaText)), "the secret itself is on the font string")
        assertTrue(shown(b.manaText))
        assertEquals(text(b.mp5Text), "142 mp5", "last readable MP5 kept")
        mock.state.secretAll = false
        clean(); errorLogEmpty(ns)
    end)
    it("S.secretAll + S.secret + combat: an event storm, toggles and the tooltip run without errors or logged errors", function()
        local ns = boot({ mp5 = true, mana = true, frames = { showThreatBar = true }, setup = function(S)
            S.inventory = { [1] = "item:1", [5] = "item:5" }
            S.itemStats = { ["item:1"] = { ITEM_MOD_MANA_REGENERATION_SHORT = 4 } }
        end })
        local b = btn(ns, "player")
        H.enterCombat()
        mock.state.secretAll = true; mock.state.secret = true
        for i = 1, 3 do
            setMana(500 - i * 10)
            for _, e in ipairs({ "UNIT_POWER_UPDATE", "UNIT_POWER_FREQUENT" }) do mock.fire(e, "player", "MANA"); mock.fire(e, "party2", "MANA") end
            mock.fire("UNIT_MAXPOWER", "player"); mock.fire("UNIT_DISPLAYPOWER", "player"); mock.fire("UNIT_AURA", "player")
            mock.fire("UNIT_STATS", "player"); mock.fire("PLAYER_EQUIPMENT_CHANGED", 1, true); mock.fire("PLAYER_LEVEL_UP", 60)
            mock.fire("UNIT_THREAT_SITUATION_UPDATE", "party1")
            mock.advance(0.6, 0.2); mock.flushTimers()
        end
        ns.db.frames.showManaText = false; apply(ns)
        ns.db.frames.showManaText = true; apply(ns)
        local gt = _G.GameTooltip
        gt.AddLine = function() end; gt.SetOwner = function() end; gt.Show = function() end; gt.AddDoubleLine = function() end; gt.AddTexture = function() end
        ns.UnitFrames:ShowTooltip(b)
        local ok, err, out = H.slash("debug regen")
        assertTrue(ok, tostring(err)); assertNil(out:find("failed:", 1, true), out)
        clean("everything secret"); errorLogEmpty(ns, "everything secret")
        H.leaveCombat()
        mock.state.secretAll = false; mock.state.secret = false
        mock.fire("UNIT_DISPLAYPOWER", "player"); mock.flushTimers()
        assertTrue(shown(b.mp5Text)); assertTrue(shown(b.manaText))
        clean(); errorLogEmpty(ns)
    end)
    it("booting with everything secret: no errors, nothing shown (power type never readable), 12 px bars", function()
        local ns = boot({ mp5 = true, mana = true, setup = function(S) S.secretAll = true end })
        local b = btn(ns, "player")
        assertTrue(b.mp5Holder == nil or not shown(b.mp5Holder))
        assertEquals(powerH(b), 12)
        clean(); errorLogEmpty(ns)
    end)
    it("secret widths: the sweep and the fit fall back without errors", function()
        local ns = boot({ mp5 = true, mana = true })
        local b = btn(ns, "player")
        mock.state.charWidth = 5
        mock.state.secret = true   -- every value (also widths) reads as secret
        setMana(10); powerEvent()
        mock.advance(1, 0.2)
        mock.state.secret = false
        clean(); errorLogEmpty(ns)
        assertNotNil(b)
    end)
end)

-- ====================================================================================================================
describe("mp5: GetManaRegen read throttle", function()
    it("a burst of UNIT_AURA: one read now and one trailing read, then nothing (no loop under flushTimers)", function()
        local ns = boot({ mp5 = true })
        pastThrottle()
        mock.manaRegenCalls = 0
        mock.timers = {}
        for _ = 1, 20 do mock.fire("UNIT_AURA", "player") end
        assertEquals(mock.manaRegenCalls, 1, "one read at once")
        mock.flushTimers()
        assertEquals(mock.manaRegenCalls, 2, "one trailing read")
        mock.flushTimers(); mock.flushTimers()
        assertEquals(mock.manaRegenCalls, 2, "no further reads")
        assertNil(ns.Mp5.regenPending)
        clean()
    end)
    it("the trailing read waits for the throttle (0.5 s) on the game clock", function()
        local ns = boot({ mp5 = true })
        pastThrottle()
        mock.manaRegenCalls = 0
        mock.fire("UNIT_AURA", "player")
        mock.state.manaRegen = { 40, 10 }
        mock.advance(0.2, 0.1)
        mock.fire("UNIT_AURA", "player"); mock.fire("UNIT_AURA", "player")
        assertEquals(mock.manaRegenCalls, 1)
        mock.advance(0.2, 0.1)
        assertEquals(mock.manaRegenCalls, 1, "not yet (0.4 s)")
        mock.advance(0.15, 0.05)
        assertEquals(mock.manaRegenCalls, 2, "after 0.5 s")
        assertEquals(text(btn(ns, "player").mp5Text), "200 mp5", "the trailing read is drawn")
        clean()
    end)
    it("other units' UNIT_AURA never read; events with the option off never read", function()
        local ns = boot({ mp5 = true })
        pastThrottle()
        mock.manaRegenCalls = 0
        for _, u in ipairs({ "party1", "party2", "target", "raid3" }) do mock.fire("UNIT_AURA", u); mock.fire("UNIT_STATS", u) end
        mock.flushTimers()
        assertEquals(mock.manaRegenCalls, 0)
        ns.db.frames.showMp5 = false; apply(ns)
        pastThrottle()
        mock.fire("UNIT_AURA", "player"); mock.fire("PLAYER_REGEN_DISABLED"); mock.fire("PLAYER_LEVEL_UP", 2); mock.flushTimers()
        assertEquals(mock.manaRegenCalls, 0, "no reads with the MP5 option off")
        clean()
    end)
    it("RequestRegen returns true only when it read (and rendered) right now", function()
        local ns = boot({ mp5 = true })
        pastThrottle()
        assertTrue(ns.Mp5.RequestRegen() == true, "read now")
        assertTrue(ns.Mp5.RequestRegen() == false, "throttled: scheduled")
        assertTrue(ns.Mp5.RequestRegen() == false, "already scheduled")
        mock.flushTimers()
        ns.db.frames.showMp5 = false; apply(ns)
        pastThrottle()
        assertTrue(ns.Mp5.RequestRegen() == false, "option off: no read")
        clean()
    end)
    it("a clock that jumps backwards still reads (no stuck throttle)", function()
        local ns = boot({ mp5 = true })
        mock.manaRegenCalls = 0
        ns.Mp5.lastRegenAt = mock.state.now + 100
        mock.fire("UNIT_AURA", "player")
        assertEquals(mock.manaRegenCalls, 1)
        clean()
    end)
end)

-- ====================================================================================================================
describe("mp5: ShortNumber and Fit", function()
    it("ShortNumber: below 1000 unchanged, k with one decimal (cut, not rounded) below 10k, whole k above, m", function()
        local ns = boot()
        local S = ns.Mp5.ShortNumber
        for _, c in ipairs({ { 0, "0" }, { 7, "7" }, { 999, "999" }, { 999.9, "999" }, { 1000, "1k" }, { 1049, "1k" }, { 1099, "1k" },
            { 1100, "1.1k" }, { 4200, "4.2k" }, { 4299, "4.2k" }, { 9999, "9.9k" }, { 10000, "10k" }, { 12345, "12k" },
            { 999999, "999k" }, { 1000000, "1m" }, { 1500000, "1.5m" }, { 12300000, "12.3m" }, { 1960, "1.9k" },
            { 1960000, "1.9m" }, { 1999999, "1.9m" }, { 1049999, "1m" } }) do
            assertEquals(S(c[1]), c[2], tostring(c[1]))
            assertEquals(type(S(c[1])), "string")
        end
    end)
    local function extents(b)
        local w = barW(b)
        local cw = mock.state.charWidth
        local lw, rw = #tostring(text(b.manaText)) * cw, #tostring(text(b.mp5Text)) * cw
        local pad = 3
        return { l = pad, r = pad + lw }, { l = w - pad - rw, r = w - pad }, w
    end
    it("texts that do not fit: the mana number is shortened first, then ' mp5' is dropped; never overlapping", function()
        local ns = boot({ mp5 = true, mana = true, frames = { width = 120 } })
        local b = btn(ns, "player")
        local w = barW(b)
        mock.state.manaRegen = { 246.8, 246.8 }   -- 1234 mp5 (casting too: same text during a rule)
        mock.state.units.player.maxPower = 200000
        mock.fire("UNIT_MAXPOWER", "player")
        pastThrottle(); mock.fire("UNIT_AURA", "player"); mock.flushTimers()
        -- pick a char width where "123456" + "1234 mp5" (14 chars) does not fit, "123k" + "1234 mp5" (12) does
        local avail = w - 3 * 2 - 6
        local cw = math.floor(avail / 13 * 100) / 100
        mock.state.charWidth = cw
        setMana(123456); powerEvent()
        assertEquals(text(b.manaText), "123k", "mana shortened")
        assertEquals(text(b.mp5Text), "1234 mp5", "mp5 kept whole")
        -- wider characters: shortening alone is not enough, so ' mp5' goes too
        mock.state.charWidth = avail / 9
        setMana(123457); powerEvent()
        assertEquals(text(b.manaText), "123k"); assertEquals(text(b.mp5Text), "1234", "' mp5' dropped")
        local l, r = extents(b)
        assertTrue(l.r + 6 <= r.l + 1e-6, "no overlap")
        -- fits easily: untouched
        mock.state.charWidth = 1
        setMana(123458); powerEvent()
        assertEquals(text(b.manaText), "123458"); assertEquals(text(b.mp5Text), "1234 mp5")
        clean()
    end)
    it("the owner's width 120 (and 100 / 180 / 260) with realistic size-9 digits: the two texts never overlap", function()
        for _, width in ipairs({ 100, 120, 180, 260 }) do
            local raw = Fx.userChar()
            raw.frames.width = width
            raw.frames.showMp5 = true; raw.frames.showManaText = true
            local ns = H.boot({ group = 4, char = raw, party = PARTY })
            local b = btn(ns, "player")
            for _, cw in ipairs({ 4, 5, 5.5, 6 }) do
                mock.state.charWidth = cw
                for _, regen in ipairs({ { 0.2, 0 }, { 28.4, 8.6 }, { 99.9, 40 }, { 246.8, 120 } }) do
                    mock.state.manaRegen = regen
                    pastThrottle(); mock.fire("UNIT_AURA", "player"); mock.flushTimers()
                    for _, mana in ipairs({ 0, 999, 4200, 23456, 123456, 1500000 }) do
                        mock.state.units.player.maxPower = math.max(mana, 1)
                        setMana(mana); mock.fire("UNIT_MAXPOWER", "player"); mock.flushTimers()
                        local l, r = extents(b)
                        local label = string.format("width %d, %.1f px/char, mana %d, %s | %s", width, cw, mana, tostring(text(b.manaText)), tostring(text(b.mp5Text)))
                        assertTrue(l.r <= r.l - 1e-6, "texts overlap: " .. label)
                        assertTrue(r.l >= 0 and l.r <= barW(b), "texts inside the bar: " .. label)
                    end
                end
            end
            clean("width " .. width)
        end
    end)
    it("unmeasurable widths: a bar <= NARROW_BAR (130) uses the short forms up front, a wider bar keeps the long ones", function()
        local ns = boot({ mp5 = true, mana = true, frames = { width = 120 } })
        local b = btn(ns, "player")
        assertEquals(ns.Mp5.NARROW_BAR, 130)
        assertTrue(barW(b) <= 130, "width 120 is a narrow bar (" .. barW(b) .. ")")
        mock.state.units.player.maxPower = 200000; mock.fire("UNIT_MAXPOWER", "player")
        mock.state.secretStringWidth = true
        setMana(123456); powerEvent()
        assertEquals(text(b.manaText), "123k"); assertEquals(text(b.mp5Text), "142")
        assertFalse(b.mp5LeftCapped == true, "nothing measurable to cap against")
        mock.state.secretStringWidth = false
        clean()
        local wide = boot({ mp5 = true, mana = true, frames = { width = 180 } })
        b = btn(wide, "player")
        assertTrue(barW(b) > 130)
        mock.state.units.player.maxPower = 200000; mock.fire("UNIT_MAXPOWER", "player")
        mock.state.secretStringWidth = true
        setMana(123456); powerEvent()
        assertEquals(text(b.manaText), "123456"); assertEquals(text(b.mp5Text), "142 mp5")
        mock.state.secretStringWidth = false
        clean()
    end)
    it("a secret mana text is capped to the space the MP5 text leaves (no wrap); the cap goes when readable again", function()
        for _, width in ipairs({ 120, 180 }) do
            local ns = boot({ mp5 = true, mana = true, frames = { width = width } })
            local b = btn(ns, "player")
            mock.state.charWidth = 5
            mock.state.secretAll = true
            powerEvent()
            mock.state.secretAll = false
            local want = width <= 130 and "142" or "142 mp5"
            assertEquals(text(b.mp5Text), want, "width " .. width)
            local avail = barW(b) - 12
            assertTrue(b.mp5LeftCapped == true, "capped")
            assertTrue(math.abs(st(b.manaText).w - (avail - #want * 5)) < 1e-6, "cap = avail - MP5 width (" .. tostring(st(b.manaText).w) .. ")")
            assertEquals(st(b.manaText).wordWrap, false, "no wrap while capped")
            setMana(450); powerEvent()
            assertNil(b.mp5LeftCapped, "readable again: cap removed")
            assertEquals(st(b.manaText).w, 0, "SetWidth(0) = as wide as the text")
            clean(); errorLogEmpty(ns)
        end
    end)
    it("still too wide after shortening and dropping ' mp5': the mana text is capped, uncapped when it fits again", function()
        local ns = boot({ mp5 = true, mana = true, frames = { width = 120 } })
        local b = btn(ns, "player")
        mock.state.manaRegen = { 246.8, 246.8 }
        mock.state.units.player.maxPower = 200000; mock.fire("UNIT_MAXPOWER", "player")
        pastThrottle(); mock.fire("UNIT_AURA", "player"); mock.flushTimers()
        local avail = barW(b) - 12
        mock.state.charWidth = avail / 6
        setMana(123456); powerEvent()
        assertEquals(text(b.manaText), "123k"); assertEquals(text(b.mp5Text), "1234")
        assertTrue(b.mp5LeftCapped == true, "capped")
        assertTrue(math.abs(st(b.manaText).w - (avail - 4 * avail / 6)) < 1e-6, "cap = avail - MP5 width")
        assertEquals(st(b.manaText).wordWrap, false)
        local l = 3 + st(b.manaText).w
        local r = barW(b) - 3 - 4 * avail / 6
        assertTrue(l <= r - 6 + 1e-6, "capped text ends before the MP5 text")
        mock.state.charWidth = 1
        setMana(123457); powerEvent()
        assertNil(b.mp5LeftCapped); assertEquals(st(b.manaText).w, 0, "cap removed")
        assertEquals(text(b.manaText), "123457")
        clean()
    end)
    it("Fit leaves a secret mana text alone and works with only one text shown", function()
        local ns = boot({ mp5 = true, mana = true })
        local b = btn(ns, "player")
        mock.state.charWidth = 50
        mock.state.secretAll = true
        powerEvent()
        mock.state.secretAll = false
        assertTrue(mock.isSecret(text(b.manaText)))
        ns.db.frames.showManaText = false; apply(ns)
        assertEquals(text(b.mp5Text), "142 mp5", "alone: never shortened")
        clean(); errorLogEmpty(ns)
    end)
end)

-- ====================================================================================================================
describe("mp5: gear scan", function()
    local function scan(ns) ns.Mp5.ScanGear(); return ns.Mp5.gear, ns.Mp5.gearStatus end
    local function bootGear(setup) return boot({ mp5 = true, setup = setup }) end
    it("sums each known key over the equipped slots (C_Item.GetItemStats); empty slots are 0", function()
        local ns = bootGear(function(S)
            S.inventory = { [1] = "item:1", [5] = "item:5", [11] = "item:11", [16] = "item:16" }
            S.itemStats = { ["item:1"] = { ITEM_MOD_MANA_REGENERATION_SHORT = 4 }, ["item:5"] = { ITEM_MOD_MANA_REGENERATION = 6 },
                ["item:11"] = { ITEM_MOD_POWER_REGEN0_SHORT = 3, ITEM_MOD_STAMINA_SHORT = 10 }, ["item:16"] = { ITEM_MOD_INTELLECT_SHORT = 12 } }
        end)
        local gear, status = scan(ns)
        assertEquals(status, "ok"); assertEquals(gear, 13)
        local slots = {}
        for _, s in ipairs(ns.Mp5.gearSlots) do slots[s.slot] = s.value end
        assertEquals(slots[1], 4); assertEquals(slots[5], 6); assertEquals(slots[11], 3); assertNil(slots[16], "no MP5 on slot 16")
        clean()
    end)
    it("one key per item: the first known key counts (no double count when an item lists two spellings)", function()
        local ns = bootGear(function(S)
            S.inventory = { [1] = "item:1" }
            S.itemStats = { ["item:1"] = { ITEM_MOD_MANA_REGENERATION_SHORT = 4, ITEM_MOD_MANA_REGENERATION = 4 } }
        end)
        assertEquals((scan(ns)), 4)
    end)
    it("the global GetItemStats is used when C_Item has none; both missing = gear unknown (status missing)", function()
        local ns = bootGear(function(S)
            S.inventory = { [3] = "item:3" }
            S.itemStats = { ["item:3"] = { ITEM_MOD_MANA_REGENERATION_SHORT = 5 } }
        end)
        local stats = C_Item.GetItemStats
        C_Item.GetItemStats = nil
        mock.setGlobal("GetItemStats", stats)
        local gear, status = scan(ns)
        assertEquals(status, "ok"); assertEquals(gear, 5)
        mock.setGlobal("GetItemStats", nil)
        gear, status = scan(ns)
        assertEquals(status, "missing"); assertNil(gear)
        mock.setGlobal("C_Item", nil)
        gear, status = scan(ns)
        assertEquals(status, "missing"); assertNil(gear)
        clean()
    end)
    it("GetInventoryItemLink missing = status missing", function()
        local ns = bootGear()
        mock.setGlobal("GetInventoryItemLink", nil)
        local gear, status = scan(ns)
        assertEquals(status, "missing"); assertNil(gear)
    end)
    local partial = {
        { "a secret link", function(S) S.inventorySecret = true end, "secret" },
        { "a link error", function(S) S.inventoryError = true end, "error" },
        { "an uncached item", function(S) S.itemStats = {} end, "not cached" },
        { "a secret stats table", function(S) S.itemStatsSecret = true end, "secret" },
        { "a stats error", function(S) S.itemStatsError = true end, "error" },
        { "a secret stat value", function(S) S.itemStats = { ["item:2"] = { ITEM_MOD_MANA_REGENERATION_SHORT = mock.newSecret() } } end, "secret" },
    }
    for _, c in ipairs(partial) do
        it(c[1] .. " makes the gear part unknown (partial) and names the slot", function()
            local ns = bootGear(function(S)
                S.inventory = { [2] = "item:2" }
                S.itemStats = { ["item:2"] = { ITEM_MOD_MANA_REGENERATION_SHORT = 7 } }
            end)
            c[2](mock.state)
            local gear, status = scan(ns)
            assertEquals(status, "partial"); assertNil(gear)
            local found
            for _, s in ipairs(ns.Mp5.gearSlots) do if s.slot == 2 then found = s end end
            assertNotNil(found, "slot 2 listed"); assertEquals(found.why, c[3])
            clean(c[1]); errorLogEmpty(ns, c[1])
        end)
    end
    it("rescanned on PLAYER_EQUIPMENT_CHANGED while on; marked unread while off and scanned when it turns on", function()
        local ns = bootGear(function(S)
            S.inventory = { [1] = "item:1" }
            S.itemStats = { ["item:1"] = { ITEM_MOD_MANA_REGENERATION_SHORT = 4 }, ["item:9"] = { ITEM_MOD_MANA_REGENERATION_SHORT = 8 } }
        end)
        assertEquals(ns.Mp5.gear, 4, "scanned when on at login")
        mock.state.inventory[9] = "item:9"
        mock.fire("PLAYER_EQUIPMENT_CHANGED", 9, false); mock.flushTimers()
        assertEquals(ns.Mp5.gear, 12)
        ns.db.frames.showMp5 = false; apply(ns)
        mock.state.inventory[9] = nil
        mock.fire("PLAYER_EQUIPMENT_CHANGED", 9, true); mock.flushTimers()
        assertEquals(ns.Mp5.gearStatus, "unread")
        ns.db.frames.showMp5 = true; apply(ns)
        assertEquals(ns.Mp5.gear, 4, "rescanned when turned on")
        clean()
    end)
    it("SpiritPart: base minus gear, floored at 0; nil when either is unknown", function()
        local ns = boot()
        local SP = ns.Mp5.SpiritPart
        assertEquals(SP(142, 40), 102); assertEquals(SP(10, 20), 0); assertEquals(SP(0, 0), 0)
        assertNil(SP(nil, 5)); assertNil(SP(5, nil)); assertNil(SP("5", 1))
    end)
end)

-- ====================================================================================================================
describe("mp5: tooltip on the player's own frame", function()
    local function capture()
        local lines = {}
        local gt = _G.GameTooltip
        gt.SetOwner = function() lines = {} end
        gt.AddLine = function(_, t, r, g, b) lines[#lines + 1] = { text = mock.isSecret(t) and "<secret>" or tostring(t), r = r, g = g, b = b } end
        gt.AddDoubleLine = function() end; gt.AddTexture = function() end; gt.Show = function() end
        return function()
            local out = {}
            for _, l in ipairs(lines) do out[#out + 1] = l.text end
            return table.concat(out, "\n"), lines
        end
    end
    local function hover(ns, u)
        local b = btn(ns, u)
        st(b).hooks.OnEnter[1](b)
        return b
    end
    it("lists not casting, while casting, from gear and from Spirit / Intellect", function()
        local ns = boot({ mp5 = true, setup = function(S)
            S.inventory = { [1] = "item:1" }
            S.itemStats = { ["item:1"] = { ITEM_MOD_MANA_REGENERATION_SHORT = 40 } }
        end })
        local get = capture()
        hover(ns, "player")
        local out, lines = get()
        assertNotNil(out:find("Mana regen", 1, true), out)
        assertNotNil(out:find("Not casting: 142 MP5", 1, true), out)
        assertNotNil(out:find("While casting: 43 MP5", 1, true), out)
        assertNotNil(out:find("From gear: 40", 1, true), out)
        assertNotNil(out:find("From Spirit / Intellect: 102", 1, true), out)
        assertNotNil(out:find("Click-casting", 1, true), "the usual lines follow")
        for _, l in ipairs(lines) do
            if l.text:find("While casting", 1, true) then assertTrue(same({ l.r, l.g, l.b }, CASTING), "casting line in light blue") end
        end
        clean()
    end)
    it("'?' for anything unknown (no regen reading, gear partial); Spirit floored at 0", function()
        local ns = boot({ mp5 = true, setup = function(S) S.manaRegen = nil; S.inventory = { [1] = "item:1" }; S.itemStats = {} end })
        local get = capture()
        hover(ns, "player")
        local out = get()
        assertNotNil(out:find("Not casting: ? MP5", 1, true), out)
        assertNotNil(out:find("While casting: ? MP5", 1, true), out)
        assertNotNil(out:find("From gear: ?", 1, true), out)
        assertNotNil(out:find("From Spirit / Intellect: ?", 1, true), out)
        local ns2 = boot({ mp5 = true, setup = function(S)
            S.manaRegen = { 2, 1 }   -- 10 mp5
            S.inventory = { [1] = "item:1" }; S.itemStats = { ["item:1"] = { ITEM_MOD_MANA_REGENERATION_SHORT = 25 } }
        end })
        get = capture()
        hover(ns2, "player")
        assertNotNil(get():find("From Spirit / Intellect: 0", 1, true), "floored at 0")
        clean()
    end)
    it("a partial gear scan is retried from the hover at most every 5 s (the item got cached)", function()
        local ns = boot({ mp5 = true, setup = function(S) S.inventory = { [1] = "item:1" }; S.itemStats = {} end })
        local get = capture()
        hover(ns, "player")
        assertNotNil(get():find("From gear: ?", 1, true))
        mock.state.itemStats["item:1"] = { ITEM_MOD_MANA_REGENERATION_SHORT = 9 }
        mock.state.now = mock.state.now + 1
        get = capture(); hover(ns, "player")
        assertNotNil(get():find("From gear: ?", 1, true), "not rescanned within 5 s")
        mock.state.now = mock.state.now + ns.Mp5.GEAR_RESCAN
        get = capture(); hover(ns, "player")
        assertNotNil(get():find("From gear: 9", 1, true), "rescanned after 5 s")
        clean()
    end)
    it("GET_ITEM_INFO_RECEIVED rescans a partial gear scan while MP5 is on (and is not listened to while off)", function()
        local ns = boot({ mp5 = true, setup = function(S) S.inventory = { [1] = "item:1" }; S.itemStats = {} end })
        assertEquals(ns.Mp5.gearStatus, "partial")
        mock.state.itemStats["item:1"] = { ITEM_MOD_MANA_REGENERATION_SHORT = 9 }
        mock.fire("GET_ITEM_INFO_RECEIVED", 1, true); mock.flushTimers()
        assertEquals(ns.Mp5.gearStatus, "ok"); assertEquals(ns.Mp5.gear, 9)
        ns.db.frames.showMp5 = false; apply(ns)
        assertFalse(st(ns.Mp5.eventFrame).events.GET_ITEM_INFO_RECEIVED == true, "unregistered while off")
        clean()
    end)
    it("only on the player's own frame: never on members, pets, with the option off or when not a mana user", function()
        local ns = boot({ mp5 = true, mana = true })
        for _, u in ipairs({ "party1", "party2", "party4", "partypet1" }) do
            local get = capture()
            if btn(ns, u) then hover(ns, u) end
            assertNil(get():find("Mana regen", 1, true), u)
        end
        -- called directly with a party member's or a pet's button: nothing
        local lines = {}
        local tip = { AddLine = function(_, t) lines[#lines + 1] = t end }
        ns.Mp5.AppendTooltip(tip, btn(ns, "party2"))
        ns.Mp5.AppendTooltip(tip, { unit = "player", isPet = true })
        ns.Mp5.AppendTooltip(tip, nil)
        assertEquals(#lines, 0, "AppendTooltip guards the unit itself")
        ns.Mp5.AppendTooltip(tip, btn(ns, "player"))
        assertTrue(#lines >= 5, "the player's own button gets the lines")
        ns.db.frames.showMp5 = false; apply(ns)
        local get = capture(); hover(ns, "player")
        assertNil(get():find("Mana regen", 1, true), "MP5 option off (mana text alone adds no lines)")
        ns.db.frames.showMp5 = true; apply(ns)
        mock.state.units.player.powerType = 1
        mock.fire("UNIT_DISPLAYPOWER", "player"); mock.flushTimers()
        get = capture(); hover(ns, "player")
        assertNil(get():find("Mana regen", 1, true), "not a mana user")
        clean()
    end)
end)

-- ====================================================================================================================
describe("mp5: Frames & Bars pane", function()
    local function checkboxFor(label)
        for _, f in ipairs(mock.frames) do
            if st(f).kind == "CheckButton" and f.label and st(f.label).text == label then return f end
        end
        error("checkbox '" .. label .. "' not found")
    end
    local function toggle(cb, v) st(cb).checked = v; st(cb).scripts.OnClick(cb, "LeftButton"); mock.flushTimers() end
    local POWER, MP5, MANA = "Show mana / rage / energy bar", "Show my MP5 on my mana bar", "Show my current mana on my mana bar"
    it("two indented checkboxes right under the power bar checkbox, unchecked, enabled; next row below them", function()
        local ns = H.boot({ group = 4 })
        ns.Options:Show("frames"); mock.flushTimers()
        local p, m, n, role = checkboxFor(POWER), checkboxFor(MP5), checkboxFor(MANA), checkboxFor("Show role icons on frames")
        local pp, mp, np, rp = st(p).points[1], st(m).points[#st(m).points], st(n).points[#st(n).points], st(role).points[1]
        assertEquals(#st(m).points, 1, "re-anchored, one point"); assertEquals(#st(n).points, 1)
        assertEquals(mp[1], "TOPLEFT")
        assertEquals(mp[2], pp[2] + 20, "MP5 indented 20 px"); assertEquals(np[2], pp[2] + 20, "mana indented 20 px")
        assertEquals(pp[3] - mp[3], 24, "MP5 one row below the power bar"); assertEquals(mp[3] - np[3], 24, "mana one row below MP5")
        assertEquals(np[3] - rp[3], 24, "the next checkbox one row below")
        assertEquals(rp[2], pp[2], "the next checkbox is not indented")
        assertFalse(st(m).checked == true); assertFalse(st(n).checked == true)
        assertTrue(m:IsEnabled()); assertTrue(n:IsEnabled())
        assertTrue(same(color(m.label), WHITE)); assertTrue(same(color(n.label), WHITE))
        assertNotNil(ns)
        clean()
    end)
    it("power bar off greys them out (disabled, label 0.5), on enables them again; a saved power-off opens greyed", function()
        local ns = H.boot({ group = 4 })
        ns.Options:Show("frames"); mock.flushTimers()
        local p, m, n = checkboxFor(POWER), checkboxFor(MP5), checkboxFor(MANA)
        toggle(p, false)
        assertEquals(ns.db.frames.showPower, false)
        assertFalse(m:IsEnabled()); assertFalse(n:IsEnabled())
        assertTrue(same(color(m.label), { 0.5, 0.5, 0.5 })); assertTrue(same(color(n.label), { 0.5, 0.5, 0.5 }))
        toggle(p, true)
        assertTrue(m:IsEnabled()); assertTrue(n:IsEnabled())
        assertTrue(same(color(m.label), WHITE))
        clean()
        local ns2 = boot({ frames = { showPower = false } })
        ns2.Options:Show("frames"); mock.flushTimers()
        assertFalse(checkboxFor(MP5):IsEnabled(), "opens greyed when the power bar is saved off")
        clean()
    end)
    it("clicking them applies live (also in combat: no protected calls, texts shown after combat)", function()
        local ns = H.boot({ group = 4 })
        ns.Options:Show("frames"); mock.flushTimers()
        local b = btn(ns, "player")
        toggle(checkboxFor(MP5), true)
        assertEquals(ns.db.frames.showMp5, true)
        assertEquals(powerH(b), 12); assertTrue(shown(b.mp5Text)); assertFalse(shown(b.manaText))
        H.enterCombat()
        toggle(checkboxFor(MANA), true)
        assertEquals(ns.db.frames.showManaText, true); assertTrue(shown(b.manaText), "space already reserved: at once")
        toggle(checkboxFor(MP5), false); toggle(checkboxFor(MANA), false)
        assertFalse(shown(b.mp5Holder), "off in combat hides at once")
        clean("pane in combat")
        H.leaveCombat()
        assertEquals(powerH(b), 6)
        clean()
    end)
    it("the MP5 checkbox has a tooltip explaining MP5 and the gold line", function()
        local ns = H.boot({ group = 4 })
        ns.Options:Show("frames"); mock.flushTimers()
        local lines, shows = {}, 0
        local gt = _G.GameTooltip
        gt.AddLine = function(_, t) lines[#lines + 1] = tostring(t) end
        gt.SetOwner = function() end; gt.Show = function() shows = shows + 1 end
        local m = checkboxFor(MP5)
        st(m).scripts.OnEnter(m)
        local out = table.concat(lines, "\n")
        assertNotNil(out:find("Show my MP5 on my mana bar", 1, true), out)
        assertNotNil(out:find("mana per 5 sec", 1, true), out)
        assertNotNil(out:find("gold line", 1, true), out)
        assertNotNil(out:find("5 seconds after you spend mana", 1, true), out)
        assertTrue(shows >= 1)
        assertNotNil(st(m).scripts.OnLeave)
        assertNotNil(ns)
        clean()
    end)
end)

-- ====================================================================================================================
describe("mp5: Help line and /hf debug regen", function()
    it("Help & Contact explains MP5 and the gold line under Good to know", function()
        local ns = H.boot({ group = 4 })
        ns.Options:Show("help"); mock.flushTimers()
        local found
        for _, f in ipairs(mock.frames) do
            local t = st(f).text
            if type(t) == "string" and t:find("- MP5 (Frames & Bars): your own mana regen on your mana bar; gold line = 5-second rule after a cast.", 1, true) then found = t end
        end
        assertNotNil(found, "help line present")
        assertNotNil(found:find("Threat bar (Frames & Bars)", 1, true), "in the Good to know block")
        clean()
    end)
    it("/hf debug regen is listed (hidden) and in the grouped debug help; plain /hf debug names it", function()
        local ns = H.boot({ group = 4 })
        local entry, grouped
        for _, c in ipairs(ns.SLASH_COMMANDS) do
            if c.cmd == "/hf debug regen" then entry = c end
            if c.cmd == "/hf debug buffs" then grouped = c end
        end
        assertNotNil(entry); assertTrue(entry.hidden == true)
        assertNotNil(entry.desc:find("GetManaRegen", 1, true))
        assertNotNil(grouped.help:find("| regen |", 1, true), grouped.help)
        local ok, err, out = H.slash("debug")
        assertTrue(ok, tostring(err))
        assertNotNil(out:find("| regen |", 1, true), out)
        clean()
    end)
    it("prints the raw answer, the stored values, gear per slot, the rule timer, the bar height and the texts", function()
        local ns = boot({ mp5 = true, mana = true, setup = function(S)
            S.inventory = { [1] = "item:1", [2] = "item:2" }
            S.itemStats = { ["item:1"] = { ITEM_MOD_MANA_REGENERATION_SHORT = 4 } }
        end })
        setMana(450); powerEvent()
        local ok, err, out = H.slash("debug regen")
        assertTrue(ok, tostring(err))
        for _, want in ipairs({ "regen debug (combat: false)", "power type: 0 / MANA (mana = 0), mana user (stored): true",
            "GetManaRegen: base=28.400 casting=8.600  (status ok)", "MP5 stored: not casting=142 casting=43",
            "gear MP5: nil (status partial, stats API yes)", "slot 1: 4", "slot 2: ? (not cached)", "Spirit / Intellect: nil",
            "mana now: 450, last readable: 450, deficit: 550, listening: true", "5-second rule: 5.0 s left", "showPower=true showMp5=true showManaText=true",
            "power bar height: 12 (wanted 12, text space reserved true)", "texts: holder shown, mana shown, mp5 shown, sweep shown" }) do
            assertNotNil(out:find(want, 1, true), "missing '" .. want .. "' in:\n" .. out)
        end
        assertNil(out:find("failed:", 1, true), out)
        local stored = ns.db.debugLog
        assertNotNil(stored, "stored for /hf copy")
        clean()
    end)
    it("says SECRET in combat with secret values and 'missing' without the API, no errors", function()
        local ns = boot({ mp5 = true })
        H.enterCombat()
        mock.state.secretAll = true
        local ok, err, out = H.slash("debug regen")
        assertTrue(ok, tostring(err))
        assertNotNil(out:find("combat: true", 1, true), out)
        assertNotNil(out:find("GetManaRegen: base=SECRET casting=SECRET", 1, true), out)
        assertNotNil(out:find("power type: SECRET / SECRET", 1, true), out)
        assertNotNil(out:find("mana now: SECRET", 1, true), out)
        mock.state.secretAll = false
        H.leaveCombat()
        mock.setGlobal("GetManaRegen", nil)
        ok, err, out = H.slash("debug regen")
        assertTrue(ok, tostring(err))
        assertNotNil(out:find("GetManaRegen: missing", 1, true), out)
        clean(); errorLogEmpty(ns)
    end)
    it("works with both options off (texts: none, bar 6 px)", function()
        boot()
        local ok, err, out = H.slash("debug regen")
        assertTrue(ok, tostring(err))
        assertNotNil(out:find("texts: none", 1, true), out)
        assertNotNil(out:find("power bar height: 6 (wanted 6, text space reserved false)", 1, true), out)
        clean()
    end)
end)

-- ====================================================================================================================
-- Cast trigger: on the real client UnitPower("player") and GetManaRegen are SECRET in combat, so the 5-second rule also
-- starts from the player's own UNIT_SPELLCAST_SUCCEEDED when the spell costs mana (C_Spell.GetSpellPowerCost).
local HOLY_LIGHT, SEAL, RAGE_SPELL, FREE, PCT, MINC, BYNAME = 19750, 20154, 7400, 7401, 7402, 7403, 7404
local function cast(id, unit) mock.fire("UNIT_SPELLCAST_SUCCEEDED", unit or "player", "Cast-1", id); mock.flushTimers() end

describe("mp5: cast trigger (UNIT_SPELLCAST_SUCCEEDED)", function()
    it("is one of the unit events: registered for the player only while an option is on, dropped when both are off", function()
        local ns = boot()
        local M = ns.Mp5
        local listed = false
        for _, e in ipairs(M.UNIT_EVENTS) do if e == "UNIT_SPELLCAST_SUCCEEDED" then listed = true end end
        assertTrue(listed, "in M.UNIT_EVENTS")
        assertNil(M.eventFrame)
        ns.db.frames.showMp5 = true; apply(ns)
        local f = st(M.eventFrame)
        assertTrue(f.events.UNIT_SPELLCAST_SUCCEEDED == true)
        assertTrue(f.unitFilter.UNIT_SPELLCAST_SUCCEEDED.player == true)
        cast(HOLY_LIGHT, "party2")
        assertNil(M.ruleUntil, "a party member's cast never starts it")
        cast(HOLY_LIGHT)
        assertNotNil(M.ruleUntil, "the player's own cast does")
        ns.db.frames.showMp5 = false; apply(ns)
        assertFalse(f.events.UNIT_SPELLCAST_SUCCEEDED == true, "unregistered when both are off")
        clean()
    end)
end)

describe("mp5: ManaCostOf", function()
    local function bootCosts(costs)
        return boot({ mp5 = true, setup = function(S) S.spellCosts = costs end })
    end
    it("a mana entry with cost > 0 is mana (cost, minCost only, costPercent only); type 0 or name MANA match; cached", function()
        local ns = bootCosts({
            [HOLY_LIGHT] = { { type = 0, name = "MANA", cost = 35, minCost = 35 } },
            [MINC] = { { type = 0, minCost = 20 } },
            [PCT] = { { type = 0, name = "MANA", costPercent = 5 } },
            [BYNAME] = { { type = 99, name = "MANA", cost = 12 } },
            [SEAL] = { { type = 0, name = "OTHER", cost = 7 } },
        })
        local C = ns.Mp5.ManaCostOf
        local k, c = C(HOLY_LIGHT); assertEquals(k, "mana"); assertEquals(c, 35)
        k, c = C(MINC); assertEquals(k, "mana"); assertEquals(c, 20)
        k, c = C(PCT); assertEquals(k, "mana"); assertNil(c, "a percent cost has no number")
        k = C(BYNAME); assertEquals(k, "mana", "matched by name")
        k = C(SEAL); assertEquals(k, "mana", "matched by type 0")
        assertNotNil(ns.Mp5.costCache[HOLY_LIGHT], "cached")
        mock.spellCostCalls = 0
        k, c = C(HOLY_LIGHT)
        assertEquals(k, "mana"); assertEquals(c, 35); assertEquals(mock.spellCostCalls, 0, "answered from the cache")
        clean()
    end)
    it("no mana: rage only and an empty list are 'none' and cached; a mana entry costing 0 is 'none' but NOT cached", function()
        local ns = bootCosts({
            [RAGE_SPELL] = { { type = 1, name = "RAGE", cost = 10 } },
            [FREE] = { { type = 0, name = "MANA", cost = 0, minCost = 0, costPercent = 0 }, { type = 1, name = "RAGE", cost = 5 } },
            [SEAL] = {},
        })
        local M = ns.Mp5
        assertEquals((M.ManaCostOf(RAGE_SPELL)), "none"); assertNotNil(M.costCache[RAGE_SPELL])
        assertEquals((M.ManaCostOf(SEAL)), "none", "empty list"); assertNotNil(M.costCache[SEAL])
        assertEquals((M.ManaCostOf(FREE)), "none", "free-cast proc"); assertNil(M.costCache[FREE], "a 0-cost mana entry is not cached")
        mock.state.spellCosts[FREE] = { { type = 0, name = "MANA", cost = 40 } }
        assertEquals((M.ManaCostOf(FREE)), "mana", "the next cast of the same spell costs mana again")
        clean()
    end)
    local unknowns = {
        { "a secret table", function(S) S.spellCostSecret = true end },
        { "a secret entry", function(S) S.spellCosts = { [HOLY_LIGHT] = { mock.newSecret() } } end },
        { "a secret type", function(S) S.spellCosts = { [HOLY_LIGHT] = { { type = mock.newSecret(), name = "MANA", cost = 5 } } } end },
        { "a secret name", function(S) S.spellCosts = { [HOLY_LIGHT] = { { type = 0, name = mock.newSecret(), cost = 5 } } } end },
        { "a secret cost", function(S) S.spellCosts = { [HOLY_LIGHT] = { { type = 0, name = "MANA", cost = mock.newSecret() } } } end },
        { "a secret list", function(S) S.spellCosts = { [HOLY_LIGHT] = mock.newSecret() } end },
        { "an error", function(S) S.spellCostError = true end },
        { "no API at all", function() _G.C_Spell.GetSpellPowerCost = nil end },
        { "a non-table answer", function(S) S.spellCosts = { [HOLY_LIGHT] = "100" } end },
    }
    for _, c in ipairs(unknowns) do
        it(c[1] .. " is 'unknown' and not cached", function()
            local ns = bootCosts(nil)
            c[2](mock.state)
            assertEquals((ns.Mp5.ManaCostOf(HOLY_LIGHT)), "unknown", c[1])
            assertNil(ns.Mp5.costCache[HOLY_LIGHT], "not cached")
            clean(c[1]); errorLogEmpty(ns, c[1])
        end)
    end
    it("a secret or missing spellID is 'unknown' without calling the API", function()
        local ns = bootCosts(nil)
        mock.spellCostCalls = 0
        assertEquals((ns.Mp5.ManaCostOf(mock.newSecret())), "unknown")
        assertEquals((ns.Mp5.ManaCostOf(nil)), "unknown")
        assertEquals((ns.Mp5.ManaCostOf("Holy Light")), "unknown")
        assertEquals(mock.spellCostCalls, 0)
    end)
    it("the global GetSpellPowerCost is used when C_Spell has none", function()
        local ns = bootCosts({ [RAGE_SPELL] = { { type = 1, name = "RAGE", cost = 10 } } })
        _G.C_Spell.GetSpellPowerCost = nil
        mock.setGlobal("GetSpellPowerCost", mock.spellPowerCost)
        assertEquals((ns.Mp5.ManaCostOf(HOLY_LIGHT)), "mana")
        assertEquals((ns.Mp5.ManaCostOf(RAGE_SPELL)), "none")
        mock.setGlobal("GetSpellPowerCost", function() error("boom") end)
        ns.Mp5.costCache = {}
        assertEquals((ns.Mp5.ManaCostOf(HOLY_LIGHT)), "unknown", "a raising global is unknown")
        clean(); errorLogEmpty(ns)
    end)
    it("SPELLS_CHANGED clears the cache (talents / ranks change costs)", function()
        local ns = bootCosts({ [RAGE_SPELL] = { { type = 1, name = "RAGE", cost = 10 } } })
        assertEquals((ns.Mp5.ManaCostOf(RAGE_SPELL)), "none")
        mock.state.spellCosts[RAGE_SPELL] = { { type = 0, name = "MANA", cost = 10 } }
        assertEquals((ns.Mp5.ManaCostOf(RAGE_SPELL)), "none", "still cached")
        mock.fire("SPELLS_CHANGED"); mock.flushTimers()
        assertNil(next(ns.Mp5.costCache), "cache emptied")
        assertEquals((ns.Mp5.ManaCostOf(RAGE_SPELL)), "mana")
        clean()
    end)
end)

describe("mp5: OnCast", function()
    it("a mana spell starts the rule at 5 s and a second one restarts it", function()
        local ns = boot({ mp5 = true, mana = true })
        local b = btn(ns, "player")
        cast(HOLY_LIGHT)
        assertTrue(math.abs(ns.Mp5.RuleRemaining() - 5) < 1e-6)
        assertTrue(shown(b.mp5Sweep)); assertTrue(same(color(b.mp5Text), CASTING))
        assertEquals(text(b.mp5Text), "43 mp5")
        mock.advance(2, 0.1)
        cast(HOLY_LIGHT)
        assertTrue(math.abs(ns.Mp5.RuleRemaining() - 5) < 1e-6, "restarted")
        mock.advance(5.2, 0.1)
        assertFalse(shown(b.mp5Sweep)); assertTrue(same(color(b.mp5Text), WHITE))
        clean()
    end)
    it("unknown cost (secret spellID, secret cost table, no API) counts as mana", function()
        for _, c in ipairs({
            { "secret spellID", function() cast(mock.newSecret()) end },
            { "secret costs", function() mock.state.spellCostSecret = true; cast(HOLY_LIGHT) end },
            { "no API", function() _G.C_Spell.GetSpellPowerCost = nil; cast(HOLY_LIGHT) end },
        }) do
            local ns = boot({ mp5 = true })
            c[2]()
            assertTrue(math.abs(ns.Mp5.RuleRemaining() - 5) < 1e-6, c[1])
            assertTrue(shown(btn(ns, "player").mp5Sweep), c[1])
            clean(c[1]); errorLogEmpty(ns, c[1])
        end
    end)
    it("a spell with no mana cost does not start it", function()
        local ns = boot({ mp5 = true, setup = function(S) S.spellCosts = { [RAGE_SPELL] = {}, [FREE] = { { type = 0, cost = 0 } } } end })
        cast(RAGE_SPELL); cast(FREE)
        assertNil(ns.Mp5.ruleUntil)
        assertFalse(shown(btn(ns, "player").mp5Sweep))
        clean()
    end)
    it("nothing when the player is not a mana user or the MP5 option is off", function()
        local ns = boot({ mp5 = true, mana = true })
        mock.state.units.player.powerType = 1
        mock.fire("UNIT_DISPLAYPOWER", "player"); mock.flushTimers()
        cast(HOLY_LIGHT)
        assertNil(ns.Mp5.ruleUntil, "bear form")
        assertNil(ns.Mp5.lastCast)
        local ns2 = boot({ mana = true })
        cast(HOLY_LIGHT)
        assertNil(ns2.Mp5.ruleUntil, "only the mana text on")
        assertFalse(shown(btn(ns2, "player").mp5Sweep))
        clean()
    end)
    it("in combat with everything secret (UnitPower, GetManaRegen, costs, spellID): a cast shows the sweep in the casting colour", function()
        local ns = boot({ mp5 = true, mana = true })
        local b = btn(ns, "player")
        H.enterCombat()
        mock.state.secretAll = true
        setMana(300); powerEvent()
        assertFalse(shown(b.mp5Sweep), "secret mana alone cannot start it")
        cast(mock.newSecret())
        assertTrue(shown(b.mp5Sweep), "the cast starts it")
        assertTrue(same(color(b.mp5Text), CASTING)); assertEquals(text(b.mp5Text), "43 mp5", "last readable casting value")
        assertTrue(shown(ns.Mp5.driver))
        mock.advance(2.5, 0.1)
        assertTrue(math.abs(sweepW(b) - barW(b) / 2) < 0.5, "the sweep shrinks with secret values too")
        mock.advance(2.7, 0.1)
        assertFalse(shown(b.mp5Sweep)); assertTrue(same(color(b.mp5Text), WHITE))
        mock.state.secretAll = false
        H.leaveCombat()
        clean(); errorLogEmpty(ns)
    end)
end)

describe("mp5: /hf debug regen last cast", function()
    local function lastCastLine(out) return out:match("last cast: [^\n]*") end
    it("none seen, mana cost, percent cost, no mana cost, unknown and a secret spell", function()
        local ns = boot({ mp5 = true, setup = function(S)
            S.spellCosts = { [PCT] = { { type = 0, costPercent = 4 } }, [RAGE_SPELL] = { { type = 1, cost = 10 } } }
        end })
        local function line() local ok, err, out = H.slash("debug regen"); assertTrue(ok, tostring(err)); return lastCastLine(out) end
        assertEquals(line(), "last cast: none seen")
        cast(HOLY_LIGHT)
        mock.state.now = mock.state.now + 1.5
        assertEquals(line(), "last cast: spell 19750, mana cost 100, 1.5 s ago")
        cast(PCT); assertEquals(line(), "last cast: spell 7402, mana cost %, 0.0 s ago")
        cast(RAGE_SPELL); assertEquals(line(), "last cast: spell 7400, no mana cost, 0.0 s ago")
        mock.state.spellCostError = true
        cast(SEAL); assertEquals(line(), "last cast: spell 20154, unknown -> assumed mana, 0.0 s ago")
        cast(mock.newSecret()); assertEquals(line(), "last cast: spell SECRET, unknown -> assumed mana, 0.0 s ago")
        assertNotNil(ns)
        clean()
    end)
end)

-- ====================================================================================================================
-- Buff MP5 (0.13.2): on WoW Forever GetManaRegen leaves out MP5 buffs (owner's test 2026-12-17: Blessing of Wisdom on /
-- off gave the same numbers; gear MP5 IS included). The addon reads them from the buff tooltips, out of combat only.
describe("mp5: buff MP5 from tooltips", function()
    -- player buffs: { name, tooltip description lines }; the mock tooltip returns the name as line 1
    local function buffs(S, list)
        S.auras = S.auras or {}
        S.auras.player = {}
        for i, b in ipairs(list) do
            S.auras.player[i] = { spellId = 9000 + i, name = b[1], icon = 1, duration = 0, expirationTime = 0,
                isHelpful = true, isHarmful = false, auraInstanceID = 9000 + i, tip = b[2] }
        end
    end
    local function installTips(S)
        mock.setGlobal("C_TooltipInfo", { GetUnitAura = function(unit, index)
            if S.tipError then error("tooltip failed") end
            local a = (S.auras[unit] or {})[index]
            if not a then return nil end
            local lines = { { leftText = a.name } }
            for _, t in ipairs(a.tip or {}) do lines[#lines + 1] = { leftText = S.tipSecret and mock.newSecret() or t } end
            return { lines = lines }
        end })
    end
    local function bootWith(list, extra)
        return boot({ mp5 = true, setup = function(S)
            S.manaRegen = { 29.2, 12.6 }   -- 146 / 63
            buffs(S, list); installTips(S)
            if extra then extra(S) end
        end })
    end
    local function auraChange()
        pastThrottle()
        mock.fire("UNIT_AURA", "player"); mock.flushTimers()
    end
    local function mp5Text(ns) return text(btn(ns, "player").mp5Text) end

    it("ParseBuffMp5: Wisdom, Mana Well, Warchief's wording, 'per 5 sec', other intervals; nothing else", function()
        local ns = boot({ mp5 = true })
        local P = ns.Mp5.ParseBuffMp5
        assertEquals(P("Restores 30 mana every 5 seconds."), 30)
        assertEquals(P("Mana Well: Restores 29 Mana every 5 seconds."), 29)
        assertEquals(P("Increases health by 300, haste by 15% and 10 mana regen every 5 seconds. No effect while in a raid instance."), 10)
        assertEquals(P("Restores 25 mana per 5 sec."), 25)
        assertEquals(P("Restores 10 mana every 2 seconds."), 25)
        assertEquals(P("Feast: +10 Stamina\nMana Well: Restores 29 Mana every 5 seconds.\nRestores 5 mana every 5 seconds."), 34)
        assertNil(P("Increases Stamina by 10."))
        assertNil(P("Restores 1000 mana over 30 sec."))
        assertNil(P(nil)); assertNil(P(mock.newSecret())); assertNil(P(""))
        clean()
    end)

    it("Blessing of Wisdom adds 30 to both numbers, in the tooltip by name; gone again when it drops", function()
        local ns = bootWith({ { "Blessing of Wisdom", { "Restores 30 mana every 5 seconds." } } })
        assertEquals(ns.Mp5.buffMp5, 30)
        assertEquals(ns.Mp5.ShownBase(), 176); assertEquals(ns.Mp5.ShownCasting(), 93)
        assertEquals(mp5Text(ns), "176 mp5")
        mock.state.auras.player = {}
        auraChange()
        assertEquals(ns.Mp5.buffMp5, 0)
        assertEquals(mp5Text(ns), "146 mp5")
        clean()
    end)

    it("during the 5-second rule the casting value includes the buff too", function()
        local ns = bootWith({ { "Blessing of Wisdom", { "Restores 30 mana every 5 seconds." } } })
        setMana(900); powerEvent(); pastThrottle()
        setMana(700); powerEvent()
        assertTrue(ns.Mp5.RuleRemaining() > 0, "rule running")
        assertEquals(mp5Text(ns), "93 mp5")
        clean()
    end)

    it("Mana Well and Blessing of Wisdom don't stack: only the bigger one counts, the other is listed as not counted", function()
        local ns = bootWith({
            { "Camp Benefits", { "Feast: +10 Stamina", "Mana Well: Restores 29 Mana every 5 seconds." } },
            { "Blessing of Wisdom", { "Restores 30 mana every 5 seconds." } },
            { "Warchief's Blessing", { "10 mana regen every 5 seconds. No effect while in a raid instance." } },
        })
        assertEquals(ns.Mp5.buffMp5, 30, "Wisdom 30; Mana Well doesn't stack; Warchief's is already in the game's number")
        local byName = {}
        for _, e in ipairs(ns.Mp5.buffList) do byName[e.name] = e end
        assertTrue(byName["Blessing of Wisdom"].counted)
        assertFalse(byName["Camp Benefits"].counted); assertEquals(byName["Camp Benefits"].why, "doesn't stack")
        assertFalse(byName["Warchief's Blessing"].counted)
        assertEquals(byName["Warchief's Blessing"].why, "already in the game's number")
        clean()
    end)

    it("a buff with 'no effect while in a raid' counts nothing inside a raid instance", function()
        local ns = bootWith({ { "Rallying Cry", { "10 mana regen every 5 seconds. No effect while in a raid instance." } } },
            function(S) S.instanceType = "raid" end)
        assertEquals(ns.Mp5.buffMp5, 0)
        assertEquals(ns.Mp5.buffList[1].why, "no effect in a raid")
        clean()
    end)

    it("Warchief's Blessing and Might of Stormwind are already in the game's number: listed, never added", function()
        local ns = bootWith({
            { "Warchief's Blessing", { "10 mana regen every 5 seconds. No effect while in a raid instance." } },
            { "Might of Stormwind", { "10 mana regen every 5 seconds." } },
        })
        assertEquals(ns.Mp5.buffMp5, 0)
        assertEquals(text(btn(ns, "player").mp5Text), "146 mp5")
        local lines = {}
        ns.Mp5.AppendTooltip({ AddLine = function(_, t) lines[#lines + 1] = tostring(t) end }, btn(ns, "player"))
        assertNotNil(table.concat(lines, "\n"):find("Warchief's Blessing: 10 (already in the game's number)", 1, true))
        clean()
    end)

    it("the tooltip lists Spirit / Intellect, gear and each buff; /hf debug regen prints them", function()
        local ns = bootWith({
            { "Camp Benefits", { "Mana Well: Restores 29 Mana every 5 seconds." } },
            { "Blessing of Wisdom", { "Restores 30 mana every 5 seconds." } },
        })
        local lines = {}
        local tip = { AddLine = function(_, t) lines[#lines + 1] = tostring(t) end }
        ns.Mp5.AppendTooltip(tip, btn(ns, "player"))
        local out = table.concat(lines, "\n")
        assertNotNil(out:find("Not casting: 176 MP5", 1, true), out)
        assertNotNil(out:find("While casting: 93 MP5", 1, true), out)
        assertNotNil(out:find("Blessing of Wisdom: 30", 1, true), out)
        assertNotNil(out:find("Camp Benefits: 29 (doesn't stack)", 1, true), out)
        local _, _, said = H.slash("debug regen")
        assertNotNil(said:find("buff MP5: 30 (status ok)", 1, true), said)
        assertNotNil(said:find("Camp Benefits: 29 not counted, doesn't stack", 1, true), said)
        assertNotNil(said:find("shown: not casting=176 casting=93", 1, true), said)
        clean()
    end)

    it("in combat: no aura or tooltip reads, the last value is kept, a fresh read after combat", function()
        local ns = bootWith({ { "Blessing of Wisdom", { "Restores 30 mana every 5 seconds." } } })
        local tipCalls = 0
        local orig = _G.C_TooltipInfo.GetUnitAura
        _G.C_TooltipInfo.GetUnitAura = function(...) tipCalls = tipCalls + 1; return orig(...) end
        H.enterCombat()
        tipCalls = 0
        mock.state.auras.player = {}
        auraChange()
        assertEquals(tipCalls, 0, "no tooltip reads in combat")
        assertEquals(ns.Mp5.buffMp5, 30, "kept")
        assertEquals(ns.Mp5.buffStatus, "combat")
        H.leaveCombat(); pastThrottle(); mock.flushTimers()
        auraChange()
        assertEquals(ns.Mp5.buffMp5, 0, "re-read after combat")
        clean()
    end)

    it("secret tooltip text, a failing tooltip API and a missing one: no errors, nothing added", function()
        local ns = bootWith({ { "Blessing of Wisdom", { "Restores 30 mana every 5 seconds." } } }, function(S) S.tipSecret = true end)
        assertEquals(ns.Mp5.buffMp5, 0)
        clean("secret")
        local ns2 = bootWith({ { "Blessing of Wisdom", { "Restores 30 mana every 5 seconds." } } }, function(S) S.tipError = true end)
        assertEquals(ns2.Mp5.buffMp5, 0)
        clean("tooltip error")
        local ns3 = boot({ mp5 = true })
        assertEquals(ns3.Mp5.buffStatus, "missing"); assertEquals(ns3.Mp5.buffMp5, 0)
        assertEquals(text(btn(ns3, "player").mp5Text), "142 mp5", "unchanged without the API")
        clean("missing")
    end)

    it("SumBuffs (pure): groups keep the biggest, ungrouped add up, raid-only-off skipped in raids", function()
        local ns = boot({ mp5 = true })
        local S = ns.Mp5.SumBuffs
        assertEquals(S({}, false), 0)
        assertEquals(S({ { mp5 = 30, group = "wisdom" }, { mp5 = 29, group = "wisdom" }, { mp5 = 10 } }, false), 40)
        assertEquals(S({ { mp5 = 10, raidOff = true }, { mp5 = 5 } }, true), 5)
        assertEquals(S({ { mp5 = 10, raidOff = true }, { mp5 = 5 } }, false), 15)
        assertEquals(S({ { mp5 = 10, inGame = true }, { mp5 = 30, group = "wisdom" } }, false), 30)
        clean()
    end)
end)

describe("mp5: buff MP5 never reads locked auras", function()
    local function setup(S)
        S.manaRegen = { 29.2, 12.6 }
        S.auras = S.auras or {}
        S.auras.player = { { spellId = 9001, name = "Blessing of Wisdom", icon = 1, duration = 0, expirationTime = 0,
            isHelpful = true, isHarmful = false, auraInstanceID = 9001 } }
        mock.setGlobal("C_TooltipInfo", { GetUnitAura = function(unit, index)
            local a = (S.auras[unit] or {})[index]
            if not a then return nil end
            return { lines = { { leftText = a.name }, { leftText = "Restores 30 mana every 5 seconds." } } }
        end })
    end
    local function countReads()
        local n = { 0 }
        local orig = _G.C_UnitAuras.GetAuraDataByIndex
        _G.C_UnitAuras.GetAuraDataByIndex = function(...) n[1] = n[1] + 1; return orig(...) end
        return n
    end
    local function auraChange()
        mock.state.now = mock.state.now + 1
        mock.fire("UNIT_AURA", "player"); mock.flushTimers()
    end

    it("C_Secrets.ShouldAurasBeSecret() true out of combat: no aura reads, value kept, re-tried until unlocked", function()
        local secret = false
        local ns = boot({ mp5 = true, setup = function(S)
            setup(S)
            mock.setGlobal("C_Secrets", { ShouldAurasBeSecret = function() return secret end })
        end })
        assertEquals(ns.Mp5.buffMp5, 30)
        local reads = countReads()
        secret = true
        mock.state.auras.player = {}   -- blessing swapped while locked
        auraChange()
        assertEquals(reads[1], 0, "no GetAuraDataByIndex while the game says auras are secret")
        assertEquals(ns.Mp5.buffMp5, 30, "kept")
        assertTrue(ns.Mp5.buffRetry == true, "a retry is scheduled")
        secret = false
        mock.state.now = mock.state.now + ns.Mp5.LOCK_RETRY; mock.flushTimers()
        assertEquals(ns.Mp5.buffMp5, 0, "re-read once unlocked")
        assertEquals(text(btn(ns, "player").mp5Text), "146 mp5")
        clean()
    end)

    it("the player flagged in combat (UnitAffectingCombat) without lockdown also blocks reads; secret / failing checks count as locked", function()
        local ns = boot({ mp5 = true, setup = setup })
        local reads = countReads()
        mock.state.unitCombat = { player = true }
        auraChange()
        assertEquals(reads[1], 0)
        mock.state.unitCombat = nil
        mock.setGlobal("C_Secrets", { ShouldAurasBeSecret = function() return mock.newSecret() end })
        assertTrue(ns.Mp5.AurasLocked(), "secret answer = locked")
        mock.setGlobal("C_Secrets", { ShouldAurasBeSecret = function() error("x") end })
        assertTrue(ns.Mp5.AurasLocked(), "failing check = locked")
        mock.setGlobal("C_Secrets", nil)
        assertFalse(ns.Mp5.AurasLocked(), "no C_Secrets: only combat decides")
        clean()
    end)
end)

-- ====================================================================================================================
-- 0.13.3: a /reload inside a locked dungeon (GetManaRegen secret even out of combat) lost the MP5 number. The last
-- readable values are now saved per character (ns.db.mp5Last) and shown until a fresh read.
describe("mp5: last known value survives a /reload while the regen is secret", function()
    local function charWith(last)
        return { version = 4, frames = { showMp5 = true }, mp5Last = last }
    end
    it("a readable read is saved (sparse save keeps it) and a buff scan adds the buff part", function()
        local ns = boot({ mp5 = true })
        assertEquals(ns.db.mp5Last.base, 142); assertEquals(ns.db.mp5Last.casting, 43)
        local saved = save()
        assertNotNil(saved.mp5Last, "mp5Last is saved")
        assertEquals(saved.mp5Last.base, 142); assertEquals(saved.mp5Last.casting, 43)
    end)
    it("reload with the regen secret: the saved values (with the saved buff MP5) are shown", function()
        local ns = H.boot({ group = 4, party = PARTY, char = charWith({ base = 146, casting = 63, buff = 30 }),
            setup = function(S)
                S.manaRegenSecret = true
                mock.setGlobal("C_Secrets", { ShouldAurasBeSecret = function() return true end })   -- locked dungeon
            end })
        local b = btn(ns, "player")
        assertEquals(ns.Mp5.regenStatus, "secret")
        assertTrue(ns.Mp5.restored == true)
        assertTrue(shown(b.mp5Text)); assertEquals(text(b.mp5Text), "176 mp5")
        setMana(100); powerEvent()
        assertEquals(text(b.mp5Text), "93 mp5", "casting value + buff during the rule")
        clean("restore"); errorLogEmpty(ns, "restore")
    end)
    it("a fresh readable read replaces the saved values and clears the restored mark", function()
        local ns = H.boot({ group = 4, party = PARTY, char = charWith({ base = 999, casting = 999 }) })
        assertEquals(ns.Mp5.base, 142)
        assertNil(ns.Mp5.restored)
        assertEquals(ns.db.mp5Last.base, 142)
    end)
    it("/hf debug regen says the value is the saved one", function()
        H.boot({ group = 4, party = PARTY, char = charWith({ base = 146, casting = 63 }),
            setup = function(S) S.manaRegenSecret = true end })
        mock.printed = {}
        local fn; for _, f in pairs(_G.SlashCmdList) do fn = f end
        assertTrue(pcall(fn, "debug regen"))
        assertNotNil(table.concat(mock.printed, "\n"):find("saved before /reload", 1, true))
    end)
    it("bad saved values are dropped (no number shown, no error)", function()
        for _, bad in ipairs({ { base = "146" }, { base = -5 }, { base = 0 / 0 }, { base = 1e9 }, "junk", { other = 1, base = 50 } }) do
            local ns = H.boot({ group = 4, party = PARTY, char = charWith(bad), setup = function(S) S.manaRegenSecret = true end })
            assertEquals(type(ns.db.mp5Last), "table")
            assertNil(ns.db.mp5Last.other)
            if type(bad) == "table" and bad.base == 50 then
                assertEquals(text(btn(ns, "player").mp5Text), "50 mp5")
            else
                assertNil(ns.Mp5.base)
                assertFalse(shown(btn(ns, "player").mp5Text))
            end
            clean("bad"); errorLogEmpty(ns, "bad")
        end
    end)
end)

describe("mp5: /hf debug regen says whether mana is ever readable out of combat", function()
    it("never, while the game keeps mana secret out of combat", function()
        local ns = boot({ mp5 = true, mana = true })
        mock.state.secret = true
        ns.Mp5.manaProbe = { readable = 0, secret = 0 }
        local ok, err, out = H.slash("debug regen")
        assertTrue(ok, tostring(err))
        assertNotNil(out:find("mana readable out of combat: never (readable 0x, secret 1x", 1, true), out)
        mock.state.secret = false
        clean(); errorLogEmpty(ns)
    end)
    it("yes with the last %, when a readable reading happened out of combat", function()
        local ns = boot({ mp5 = true, mana = true })
        ns.Mp5.manaProbe = { readable = 0, secret = 0 }
        mock.state.units.player.power, mock.state.units.player.maxPower = 750, 3000
        local ok, err, out = H.slash("debug regen")
        assertTrue(ok, tostring(err))
        assertNotNil(out:find("mana readable out of combat: yes, last 25%", 1, true), out)
        clean(); errorLogEmpty(ns)
    end)
    it("readings in combat are not counted", function()
        local ns = boot({ mp5 = true, mana = true })
        ns.Mp5.manaProbe = { readable = 0, secret = 0 }
        H.enterCombat()
        ns.Mp5.ReadManaPair()
        assertEquals(ns.Mp5.manaProbe.readable + ns.Mp5.manaProbe.secret, 0)
        H.leaveCombat()
        clean(); errorLogEmpty(ns)
    end)
end)
