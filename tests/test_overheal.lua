-- Incoming heal and overheal on the party frames (Frames/UnitFrames.lua UF:UpdatePrediction). Two drawing paths:
--   readable: the light green prediction bar, "+200 (100 over)" text and the overheal texture (capped at 30 % of the bar);
--   secret (in combat on the real client): no Lua arithmetic. A mirrored reverse-fill helper bar (value = health) to the
--     right of the health bar; the overheal strip (value = raw incoming) anchored to the helper's fill edge inside a
--     30 % clip at the right end; a 2 px marker driven by SetAlphaFromBoolean(clamped). Created hidden with each member
--     button (never in combat), sized by the layout.
-- Covers both paths, switching between them, nothing known, prediction off / dead / pets, the calculator setup (explicit
-- modes, Enum fallbacks, raising setters), the incoming-heal fallbacks, everything secret in combat, resizing and
-- /hf debug heal.
local mock = require("wow_mock")
local H = require("raid_helpers")

local st = H.st
local CAP = 0.3
local GREEN = { 0.18, 0.62, 0.29 }

local function clean(label)
    assertEquals(#mock.errors, 0, (label or "") .. " errors:\n" .. H.errstr())
    assertEquals(H.violations(), "", (label or "") .. ": protected calls in combat")
end
local function errorLogEmpty(ns, label)
    local n = type(ns.db.errorLog) == "table" and #ns.db.errorLog or 0
    assertEquals(n, 0, (label or "") .. " errorLog: " .. (n > 0 and tostring(ns.db.errorLog[1].message or ns.db.errorLog[1].text) or ""))
end

local PARTY = {
    party1 = H.unit("Tankard", "WARRIOR", "TANK", 900, 1000),
    party2 = H.unit("Glimmer", "PRIEST", "HEALER", 500, 500),
    party3 = H.unit("Fizzle", "MAGE", "DAMAGER", 300, 500),
    party4 = H.unit("Shade", "ROGUE", "DAMAGER", 500, 500),
    partypet1 = H.unit("Wolfie", "WARRIOR", nil, 300, 400),
}

local ns_effective   -- EffectiveIncoming of the last booted addon
local function boot(opts)
    opts = opts or {}
    local ns0 = {}
    ns_effective = function(u) return ns0.ns.UnitFrames.EffectiveIncoming(u) end
    local char = { version = 4, frames = {} }
    for k, v in pairs(opts.frames or {}) do char.frames[k] = v end
    local ns, S = H.boot({ group = 4, char = char, party = PARTY, setup = opts.setup })
    ns0.ns = ns
    return ns, S
end
local function btn(ns, u) return ns.UnitFrames.byUnit[u] end
local function heal(u, amount)
    mock.state.incoming = mock.state.incoming or {}
    mock.state.incoming[u] = amount
    mock.fire("UNIT_HEAL_PREDICTION", u); mock.flushTimers()
end
local function shown(f) return f ~= nil and st(f).shown == true end
local function text(b) return st(b.incomingText).text end
local function path(ns, b) return ns.UnitFrames.predPath[b] end
local function apply(ns) ns:Changed("frames"); mock.flushTimers() end
local function calcs()
    local raw, eff
    for _, c in ipairs(mock.calcs) do
        local mode = rawget(c, "__setters").SetIncomingHealClampMode
        if mode == 0 then eff = c elseif mode ~= nil then raw = c end
    end
    return raw, eff
end
local function newSecretsInstalled()
    -- tagged secrets, so each setter's argument can be told apart
    local T = { hp = mock.newSecret(), mx = mock.newSecret(), raw = mock.newSecret(), eff = mock.newSecret(), clamped = mock.newSecret() }
    mock.setGlobal("UnitHealth", function() return T.hp end)
    mock.setGlobal("UnitHealthMax", function() return T.mx end)
    ns_effective("party3")   -- the effective calculator is created on first use
    local raw, eff = calcs()
    rawset(raw, "GetIncomingHeals", function() return T.raw end)
    rawset(eff, "GetIncomingHeals", function() return T.eff, 0, 0, T.clamped end)
    return T
end
local function lastCall(obj, method)
    local found
    for _, c in ipairs(mock.calls) do if c.obj == obj and c.method == method then found = c end end
    return found
end

-- ====================================================================================================================
describe("overheal: the secret widgets", function()
    it("every member and pet button has them, created hidden out of combat", function()
        local ns = boot()
        for _, u in ipairs({ "player", "party1", "party2", "party3", "party4" }) do
            local b = btn(ns, u)
            assertNotNil(b.predHelper, u); assertNotNil(b.overClip, u); assertNotNil(b.overStrip, u); assertNotNil(b.overMarker, u)
            assertFalse(shown(b.overClip), u .. " clip hidden")
            assertEquals(st(b.overMarker).alpha, 0, u .. " marker invisible")
            assertEquals(st(b.predHelper).sbColor.a, 0, u .. " helper is an invisible mirror")
        end
        for _, u in ipairs({ "pet", "partypet1", "partypet2", "partypet3", "partypet4" }) do
            local b = btn(ns, u)
            assertNotNil(b.predHelper, u); assertNotNil(b.overClip, u)
            assertFalse(shown(b.overClip), u .. " clip hidden")
            assertEquals(st(b.predHelper).w, st(b.health).w, u .. " sized to the pet health bar")
        end
        clean()
    end)
    it("geometry: helper mirrored right of the health bar, clip = 30 % at the right end, strip anchored to the helper's fill edge", function()
        local ns = boot()
        local b = btn(ns, "party3")
        local W = st(b.health).w
        assertEquals(ns.UnitFrames.predWidth[b], W)
        assertEquals(st(b.predHelper).w, W)
        assertTrue(math.abs(st(b.overClip).w - W * CAP) < 1e-9, "clip 30 %")
        assertEquals(st(b.overStrip).w, W)
        local hp = st(b.predHelper).points
        assertEquals(hp[1][1], "TOPLEFT"); assertEquals(hp[1][2], b.health); assertEquals(hp[1][3], "TOPRIGHT")
        local cp = st(b.overClip).points
        assertEquals(cp[1][1], "TOPRIGHT"); assertEquals(cp[1][2], b.health); assertEquals(cp[1][3], "TOPRIGHT")
        assertTrue(st(b.overClip).clipsChildren == true, "the clip cuts the strip")
        local edge = b.predHelper:GetStatusBarTexture()
        local sp = st(b.overStrip).points
        assertEquals(sp[1][1], "TOPRIGHT"); assertEquals(sp[1][2], edge, "strip ends where the helper's fill starts"); assertEquals(sp[1][3], "TOPLEFT")
        assertEquals(st(b.overStrip).parent, b.overClip)
        local mp = st(b.overMarker).points
        assertEquals(mp[1][1], "TOPRIGHT"); assertEquals(mp[1][2], b.overClip); assertEquals(st(b.overMarker).w, 2)
        assertTrue(b.overClip:GetFrameLevel() > b.pred:GetFrameLevel(), "above the prediction bar")
        assertFalse(b.overClip:IsMouseEnabled()); assertFalse(b.predHelper:IsMouseEnabled())
        clean()
    end)
    it("both bars fill in reverse (mirrored)", function()
        local ns = boot()
        local b = btn(ns, "party3")
        assertTrue(b.predHelper:GetReverseFill(), "helper reverse fill")
        assertTrue(b.overStrip:GetReverseFill(), "strip reverse fill")
        assertFalse(b.pred:GetReverseFill(), "the prediction bar itself is unchanged")
        assertNotNil(ns)
    end)
    it("StyleButton resizes them after a width change", function()
        local ns = boot()
        local b = btn(ns, "party3")
        local W0 = st(b.health).w
        ns.db.frames.width = ns.db.frames.width + 40; apply(ns)
        local W = st(b.health).w
        assertEquals(W, W0 + 40)
        assertEquals(ns.UnitFrames.predWidth[b], W)
        assertEquals(st(b.predHelper).w, W); assertEquals(st(b.overStrip).w, W)
        assertTrue(math.abs(st(b.overClip).w - W * CAP) < 1e-9)
        clean()
    end)
end)

-- ====================================================================================================================
describe("overheal: readable path (unchanged look)", function()
    it("text, prediction bar and the overheal texture (over / max of the bar); the secret strip stays hidden", function()
        local ns = boot()
        local b = btn(ns, "party3")   -- 300 / 500
        heal("party3", 300)
        assertEquals(path(ns, b), "readable")
        assertTrue(shown(b.pred)); assertEquals(st(b.pred).value, 300); assertEquals(st(b.pred).max, 500)
        assertEquals(text(b), "+200 (100 over)")
        assertTrue(shown(b.overheal))
        local W = b.health:GetWidth()
        assertTrue(math.abs(st(b.overheal).w - 100 / 500 * W) < 1e-9, "100 over of 500 = 20 %")
        assertFalse(shown(b.overClip), "secret strip hidden on the readable path")
        clean()
    end)
    it("the overheal texture is capped at 30 % of the bar (at least 2 px)", function()
        local ns = boot()
        local b = btn(ns, "party3")
        heal("party3", 5000)   -- clamped to the max (500): 300 over = 60 %
        assertEquals(st(b.pred).value, 500, "raw incoming clamped to max health")
        local W = b.health:GetWidth()
        assertTrue(math.abs(st(b.overheal).w - W * CAP) < 1e-9, "capped at 30 %")
        heal("party3", 201)
        assertEquals(st(b.overheal).w, 2, "1 over: at least 2 px")
        clean()
    end)
    it("no overheal: text only; showOverheal off: no texture and the short text", function()
        local ns = boot()
        local b = btn(ns, "party3")
        heal("party3", 150)
        assertEquals(text(b), "+150"); assertFalse(shown(b.overheal))
        ns.db.frames.showOverheal = false; apply(ns)
        heal("party3", 300)
        assertEquals(text(b), "+200"); assertFalse(shown(b.overheal)); assertFalse(shown(b.overClip))
        heal("party3", 0)
        assertEquals(text(b), ""); assertFalse(shown(b.overheal))
        clean()
    end)
    it("nothing known (every source answers nil): bar, texture, text and strip hidden, path none", function()
        local ns = boot()
        local b = btn(ns, "party3")
        heal("party3", 300)
        assertTrue(shown(b.pred))
        mock.state.calcIncomingNil = true; mock.state.calcNoTotal = true
        mock.setGlobal("UnitGetIncomingHeals", function() return nil end)
        heal("party3", 300)
        assertEquals(path(ns, b), "none")
        assertFalse(shown(b.pred)); assertFalse(shown(b.overheal)); assertEquals(text(b), ""); assertFalse(shown(b.overClip))
        clean()
    end)
    it("prediction off and dead members: everything hidden, path off (pets follow the same option)", function()
        local ns = boot()
        local b = btn(ns, "party3")
        heal("party3", 300)
        ns.db.frames.showPrediction = false; apply(ns)
        heal("party3", 300)
        assertEquals(path(ns, b), "off"); assertFalse(shown(b.pred)); assertFalse(shown(b.overheal)); assertEquals(text(b), "")
        assertFalse(shown(b.overClip))
        ns.db.frames.showPrediction = true; apply(ns)
        mock.state.dead.party3 = true
        ns.UnitFrames:UpdateAll(b); mock.flushTimers()
        assertTrue(b.state ~= "alive", "dead state")
        heal("party3", 300)
        assertEquals(path(ns, b), "off", "dead"); assertFalse(shown(b.pred)); assertFalse(shown(b.overClip))
        ns.db.frames.showPrediction = false; apply(ns)
        local pet = btn(ns, "partypet1")
        heal("partypet1", 100)
        assertEquals(path(ns, pet), "off", "pet, prediction off"); assertFalse(shown(pet.pred))
        clean()
    end)
    it("pets: incoming heal bar and '+N' (no '(x over)' text on the small bar; the dark strip shows the overheal)", function()
        local ns = boot()
        local pet = btn(ns, "partypet1")   -- 300 / 400
        heal("partypet1", 60)
        assertEquals(path(ns, pet), "readable"); assertTrue(shown(pet.pred)); assertEquals(text(pet), "+60")
        assertFalse(shown(pet.overheal))
        heal("partypet1", 250)
        assertEquals(text(pet), "+100", "capped at the missing health, no over text")
        assertTrue(shown(pet.overheal), "overheal strip shown")
        heal("partypet1", 0)
        assertEquals(text(pet), "")
        clean()
    end)
    it("pets: secret values in combat take the colour-only path, no text, no errors", function()
        local ns = boot()
        local pet = btn(ns, "partypet1")
        heal("partypet1", 300)
        newSecretsInstalled()
        mock.calls = {}
        mock.fire("UNIT_HEAL_PREDICTION", "partypet1"); mock.flushTimers()
        assertEquals(path(ns, pet), "secret"); assertTrue(shown(pet.overClip)); assertEquals(text(pet), "")
        errorLogEmpty(ns, "pet secret")
        clean()
    end)
end)

-- ====================================================================================================================
describe("overheal: secret path", function()
    it("helper = health (0..max), strip = raw incoming (0..max), marker from 'clamped', clip shown; old texture hidden, text empty", function()
        local ns = boot()
        local b = btn(ns, "party3")
        heal("party3", 300)
        assertTrue(shown(b.overheal))
        local T = newSecretsInstalled()
        mock.calls = {}
        mock.fire("UNIT_HEAL_PREDICTION", "party3"); mock.flushTimers()
        assertEquals(path(ns, b), "secret")
        local hs, ss = st(b.predHelper), st(b.overStrip)
        assertEquals(hs.min, 0); assertTrue(hs.max == T.mx, "helper max = max health"); assertTrue(hs.value == T.hp, "helper value = health")
        assertEquals(ss.min, 0); assertTrue(ss.max == T.mx, "strip max = max health"); assertTrue(ss.value == T.raw, "strip value = raw incoming")
        local c = lastCall(b.overMarker, "SetAlphaFromBoolean")
        assertNotNil(c, "marker driven by SetAlphaFromBoolean")
        assertTrue(c.args[1] == T.clamped, "with the secret 'clamped'"); assertEquals(c.args[2], 1); assertEquals(c.args[3], 0)
        assertTrue(shown(b.overClip), "clip shown")
        assertFalse(shown(b.overheal), "the readable texture is hidden")
        assertEquals(text(b), "", "no numbers")
        assertTrue(shown(b.pred)); assertTrue(st(b.pred).value == T.raw, "the prediction bar gets the secret")
        clean(); errorLogEmpty(ns)
    end)
    it("'clamped' unknown (nil): marker alpha 0, no SetAlphaFromBoolean", function()
        local ns = boot()
        local b = btn(ns, "party3")
        local T = newSecretsInstalled()
        local _, eff = calcs()
        rawset(eff, "GetIncomingHeals", function() return T.eff end)
        st(b.overMarker).alpha = 1
        mock.calls = {}
        mock.fire("UNIT_HEAL_PREDICTION", "party3"); mock.flushTimers()
        assertEquals(st(b.overMarker).alpha, 0)
        assertNil(lastCall(b.overMarker, "SetAlphaFromBoolean"))
        clean()
    end)
    it("showOverheal off: the clip stays hidden on the secret path", function()
        local ns = boot({ frames = { showOverheal = false } })
        local b = btn(ns, "party3")
        newSecretsInstalled()
        mock.fire("UNIT_HEAL_PREDICTION", "party3"); mock.flushTimers()
        assertEquals(path(ns, b), "secret")
        assertFalse(shown(b.overClip)); assertFalse(shown(b.overheal)); assertEquals(text(b), "")
        ns.db.frames.showOverheal = true; apply(ns)
        mock.fire("UNIT_HEAL_PREDICTION", "party3"); mock.flushTimers()
        assertTrue(shown(b.overClip))
        clean()
    end)
    it("secret, then readable again: the secret strip hides and the readable texture comes back", function()
        local ns = boot()
        local b = btn(ns, "party3")
        mock.state.secretAll = true
        heal("party3", 300)
        assertEquals(path(ns, b), "secret"); assertTrue(shown(b.overClip))
        mock.state.secretAll = false
        heal("party3", 300)
        assertEquals(path(ns, b), "readable")
        assertFalse(shown(b.overClip), "secret strip hidden"); assertTrue(shown(b.overheal)); assertEquals(text(b), "+200 (100 over)")
        clean(); errorLogEmpty(ns)
    end)
    it("a raising SetAlphaFromBoolean falls back to SetAlpha (readable bool) or 0 (secret)", function()
        local ns = boot()
        local b = btn(ns, "party3")
        local T = newSecretsInstalled()
        rawset(b.overMarker, "SetAlphaFromBoolean", function() error("nope") end)
        mock.fire("UNIT_HEAL_PREDICTION", "party3"); mock.flushTimers()
        assertEquals(st(b.overMarker).alpha, 0, "secret: hidden")
        local _, eff = calcs()
        rawset(eff, "GetIncomingHeals", function() return T.eff, 0, 0, true end)
        mock.fire("UNIT_HEAL_PREDICTION", "party3"); mock.flushTimers()
        assertEquals(st(b.overMarker).alpha, 1, "readable true: shown")
        clean(); errorLogEmpty(ns)
    end)
    it("everything secret in combat: no frames created, no protected calls, no Lua arithmetic errors, errorLog empty", function()
        local ns = boot()
        H.enterCombat()
        mock.state.secretAll = true
        mock.createdInCombat = {}
        for _, u in ipairs({ "player", "party1", "party2", "party3", "party4", "partypet1" }) do
            mock.state.incoming = mock.state.incoming or {}
            mock.state.incoming[u] = 400
            mock.fire("UNIT_HEAL_PREDICTION", u); mock.fire("UNIT_HEALTH", u); mock.fire("UNIT_MAXHEALTH", u)
        end
        mock.flushTimers()
        mock.runOnUpdate(3, 0.2)
        ns.db.frames.showOverheal = false; apply(ns)
        ns.db.frames.showOverheal = true; apply(ns)
        assertEquals(#mock.createdInCombat, 0, "nothing created in combat")
        for _, u in ipairs({ "party1", "party3" }) do
            assertEquals(path(ns, btn(ns, u)), "secret", u)
            assertTrue(shown(btn(ns, u).overClip), u)
        end
        clean("secret combat"); errorLogEmpty(ns, "secret combat")
        mock.state.secretAll = false
        H.leaveCombat()
        clean()
    end)
end)

-- ====================================================================================================================
describe("overheal: calculators and fallbacks", function()
    it("both calculators get every mode set explicitly (Enum missing = documented numbers)", function()
        local ns = boot()
        heal("party3", 100); ns.UnitFrames.EffectiveIncoming("party3")
        local raw, eff = calcs()
        assertNotNil(raw, "raw calculator (clamp to max)"); assertNotNil(eff, "effective calculator (clamp to missing)")
        local want = { SetIncomingHealClampMode = 1, SetIncomingHealOverflowPercent = 1.0, SetHealAbsorbMode = 0,
            SetHealAbsorbClampMode = 0, SetDamageAbsorbClampMode = 2, SetMaximumHealthMode = 0 }
        assertDeepEquals(rawget(raw, "__setters"), want)
        want.SetIncomingHealClampMode = 0
        assertDeepEquals(rawget(eff, "__setters"), want)
        assertNotNil(ns)
    end)
    it("Enum values are used when the client has them", function()
        boot({ setup = function()
            local E = rawget(_G, "Enum")
            E.UnitIncomingHealClampMode = { MissingHealth = 10, MaximumHealth = 11 }
            E.UnitHealAbsorbMode = { ReducedByIncomingHeals = 12 }
            E.UnitHealAbsorbClampMode = { CurrentHealth = 13 }
            E.UnitDamageAbsorbClampMode = { MaximumHealth = 14 }
            E.UnitMaximumHealthMode = { Default = 15 }
        end })
        heal("party3", 100); ns_effective("party3")
        local seen = {}
        for _, c in ipairs(mock.calcs) do seen[#seen + 1] = rawget(c, "__setters") end
        assertTrue(#seen >= 2)
        local modes = {}
        for _, s in ipairs(seen) do
            modes[s.SetIncomingHealClampMode] = true
            assertEquals(s.SetHealAbsorbMode, 12); assertEquals(s.SetHealAbsorbClampMode, 13)
            assertEquals(s.SetDamageAbsorbClampMode, 14); assertEquals(s.SetMaximumHealthMode, 15)
            assertEquals(s.SetIncomingHealOverflowPercent, 1.0)
        end
        assertTrue(modes[10] and modes[11], "one calculator per clamp mode")
    end)
    it("raising setters are tolerated (no errors, prediction still drawn)", function()
        local ns = boot({ setup = function(S) S.calcSetterError = true end })
        local b = btn(ns, "party3")
        heal("party3", 300)
        assertEquals(path(ns, b), "readable"); assertTrue(shown(b.pred))
        clean(); errorLogEmpty(ns)
    end)
    -- 300 / 500 with 900 incoming: the calculator clamps to the max (500), UnitGetIncomingHeals answers 900
    local sources = {
        { "GetIncomingHeals", nil, 500 },
        { "GetTotalIncomingHeals when GetIncomingHeals is missing", function(S) S.calcNoGetIncoming = true end, 500 },
        { "GetTotalIncomingHeals when GetIncomingHeals answers nil", function(S) S.calcIncomingNil = true end, 500 },
        { "UnitGetIncomingHeals when neither answers", function(S) S.calcIncomingNil = true; S.calcNoTotal = true end, 900 },
        { "UnitGetIncomingHeals without a calculator API", function() mock.setGlobal("CreateUnitHealPredictionCalculator", nil) end, 900 },
        { "UnitGetIncomingHeals when creating a calculator raises", function(S) S.calcCreateError = true end, 900 },
        { "UnitGetIncomingHeals when UnitGetDetailedHealPrediction raises", function(S) S.detailedError = true end, 900 },
    }
    for _, c in ipairs(sources) do
        it("incoming heal from " .. c[1], function()
            local ns = boot({ setup = c[2] })
            local b = btn(ns, "party3")
            heal("party3", 900)
            assertEquals(st(b.pred).value, c[3], c[1])
            assertEquals(path(ns, b), "readable")
            clean(c[1]); errorLogEmpty(ns, c[1])
        end)
    end
    it("RawIncoming / EffectiveIncoming: effective is clamped to the missing health with 'clamped'", function()
        local ns = boot()
        mock.state.incoming = { party3 = 300 }
        assertEquals(ns.UnitFrames.RawIncoming("party3"), 300)
        local eff, clamped = ns.UnitFrames.EffectiveIncoming("party3")
        assertEquals(eff, 200); assertEquals(clamped, true)
        mock.state.incoming = { party3 = 100 }
        eff, clamped = ns.UnitFrames.EffectiveIncoming("party3")
        assertEquals(eff, 100); assertEquals(clamped, false)
        mock.setGlobal("UnitGetDetailedHealPrediction", nil)
        eff, clamped = ns.UnitFrames.EffectiveIncoming("party3")
        assertNil(eff); assertNil(clamped)
    end)
end)

-- ====================================================================================================================
describe("overheal: /hf debug heal", function()
    it("is listed (hidden) and prints the readable path per member", function()
        local ns = boot()
        local entry
        for _, c in ipairs(ns.SLASH_COMMANDS) do if c.cmd == "/hf debug heal" then entry = c end end
        assertNotNil(entry); assertTrue(entry.hidden == true)
        heal("party3", 300)
        local ok, err, out = H.slash("debug heal")
        assertTrue(ok, tostring(err))
        assertNotNil(out:find("heal debug (combat: false, prediction true, overheal true)", 1, true), out)
        assertNotNil(out:find("party3: path=readable hp=300 max=500 raw=300 eff=200 clamped=true strip shown", 1, true), out)
        assertNotNil(out:find("party2: path=readable hp=500 max=500 raw=0 eff=0 clamped=false strip hidden", 1, true), out)
        assertNil(out:find("partypet1", 1, true), "pets skipped")
        assertNil(out:find("failed:", 1, true), out)
        clean()
    end)
    it("prints SECRET values and the secret strip state in combat", function()
        local ns = boot()
        H.enterCombat()
        mock.state.secretAll = true
        heal("party3", 300)
        local ok, err, out = H.slash("debug heal")
        assertTrue(ok, tostring(err))
        assertNotNil(out:find("combat: true", 1, true), out)
        assertNotNil(out:find("party3: path=secret hp=SECRET max=SECRET raw=SECRET eff=SECRET clamped=SECRET secret strip shown (width drawn by the game)", 1, true), out)
        mock.state.secretAll = false
        H.leaveCombat()
        clean(); errorLogEmpty(ns)
    end)
end)

-- ====================================================================================================================
describe("overheal: state changes and colours", function()
    for _, c in ipairs({ { "offline", function(S, on) S.offline.party3 = on or nil end, "UNIT_CONNECTION" },
        { "dead", function(S, on) S.dead.party3 = on or nil end, "UNIT_FLAGS" } }) do
        it("secret strip shown, then the member goes " .. c[1] .. ": strip hidden, path off; alive again redraws it", function()
            local ns = boot()
            local b = btn(ns, "party3")
            H.enterCombat()
            newSecretsInstalled()   -- health and heals secret, dead / offline readable
            mock.fire("UNIT_HEAL_PREDICTION", "party3"); mock.flushTimers()
            assertEquals(path(ns, b), "secret"); assertTrue(shown(b.overClip))
            c[2](mock.state, true)
            mock.fire(c[3], "party3"); mock.flushTimers()
            assertTrue(b.state ~= "alive", c[1] .. " state")
            assertFalse(shown(b.overClip), "no stale strip on a " .. c[1] .. " frame")
            assertEquals(path(ns, b), "off")
            assertFalse(shown(b.pred)); assertFalse(shown(b.overheal)); assertEquals(text(b), "")
            c[2](mock.state, false)
            mock.fire(c[3], "party3"); mock.flushTimers()
            assertEquals(b.state, "alive")
            assertEquals(path(ns, b), "secret", "redrawn when alive again")
            assertTrue(shown(b.overClip), "strip back")
            H.leaveCombat()
            clean(c[1]); errorLogEmpty(ns, c[1])
        end)
    end
    it("the readable overheal texture sits on the prediction bar, anchored to the health bar's right end", function()
        local ns = boot()
        local b = btn(ns, "party3")
        assertEquals(st(b.overheal).parent, b.pred, "parent = prediction bar (drawn above it)")
        local pts = st(b.overheal).points
        assertEquals(#pts, 2)
        assertEquals(pts[1][1], "TOPRIGHT"); assertEquals(pts[1][2], b.health); assertEquals(pts[1][3], "TOPRIGHT")
        assertEquals(pts[2][1], "BOTTOMRIGHT"); assertEquals(pts[2][2], b.health); assertEquals(pts[2][3], "BOTTOMRIGHT")
        clean()
    end)
    it("the marker has the strip's colour (and the readable texture's)", function()
        local ns = boot()
        local b = btn(ns, "party3")
        local m, sc, ov = st(b.overMarker).vertex, st(b.overStrip).sbColor, st(b.overheal).vertex
        for _, k in ipairs({ "r", "g", "b", "a" }) do
            assertEquals(m[k], sc[k], "marker " .. k .. " = strip " .. k)
            assertEquals(ov[k], sc[k], "readable texture " .. k .. " = strip " .. k)
        end
        assertEquals(sc.a, 0.7)
        assertNotNil(ns)
    end)
end)

