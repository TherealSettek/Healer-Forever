-- Pet bars (party frames only): debuffs I can dispel, as small game-drawn icons bottom-right of the pet health bar.
-- Fixed behaviour, no option (owner's choice): always "HARMFUL|RAID_PLAYER_DISPELLABLE", whatever the party aura
-- settings say. Never in raids: the raid layout shows no pets, and the pet containers go to "none" while it is active.
local mock = require("wow_mock")
local H = require("raid_helpers")
local st, errstr = H.st, H.errstr

local FILTER = "HARMFUL|RAID_PLAYER_DISPELLABLE"
local PETS = { "pet", "partypet1", "partypet2", "partypet3", "partypet4" }

local PARTY = {
    party1 = H.unit("Tankard", "WARRIOR", "TANK", 900, 1000),
    party2 = H.unit("Glimmer", "PRIEST", "HEALER"),
    party3 = H.unit("Fizzle", "HUNTER", "DAMAGER"),
    party4 = H.unit("Shade", "ROGUE", "DAMAGER"),
    partypet3 = H.unit("Wolfie", "WARRIOR", nil, 300, 400),
}

local function boot(opts)
    opts = opts or {}
    opts.group = opts.group or 4
    opts.party = opts.party or PARTY
    return H.boot(opts)
end
local function btn(ns, u) return ns.UnitFrames.byUnit[u] end
local function cont(ns, u) return rawget(btn(ns, u).petDebuffs.frame, "__container") end
local function group(ns, u) return cont(ns, u).groups.debuff end
local function clean(label)
    assertEquals(#mock.errors, 0, (label or "") .. " errors:\n" .. errstr())
    assertEquals(H.violations(), "", (label or "") .. " protected calls in combat")
end
local function debuff(id, dispelName)
    return { spellId = id, name = "Debuff" .. id, icon = 300 + id, duration = 30, expirationTime = mock.state.now + 20,
        isHarmful = true, isHelpful = false, dispelName = dispelName, auraInstanceID = id }
end

describe("pet debuffs: the containers", function()
    it("every pet bar has one debuff container: dispellable only, raid icon template (no mouse), bottom-right of the health bar", function()
        local ns = boot()
        for _, u in ipairs(PETS) do
            local b = btn(ns, u)
            assertNotNil(b.petDebuffs, u .. " container")
            local g = group(ns, u)
            assertEquals(g.filter, FILTER, u .. " filter")
            assertEquals(g.templateNames[1], ns.Auras.RAID_BUTTON_TEMPLATE, u .. " template without mouse")
            local zp = st(b.petDebuffZone).points[1]
            assertEquals(zp[1], "BOTTOMRIGHT"); assertEquals(zp[2], b.health)
            assertFalse(st(b.petDebuffZone).mouse == true, u .. " zone takes no mouse")
            assertEquals(cont(ns, u).flow.anchor, "BOTTOMRIGHT")
        end
        -- member bars keep their own two containers and no pet container
        for _, u in ipairs({ "player", "party1", "party2", "party3", "party4" }) do
            assertNil(btn(ns, u).petDebuffs, u)
            assertNotNil(btn(ns, u).auraContainers, u)
        end
        clean()
    end)

    it("follows the pet token while the pet exists, 'none' for an empty pet slot", function()
        local ns = boot()
        assertEquals(cont(ns, "partypet3").unit, "partypet3")
        assertEquals(cont(ns, "partypet1").unit or "none", "none")
        assertEquals(cont(ns, "pet").unit or "none", "none")
        clean()
    end)

    it("shows only debuffs I can dispel (a Magic debuff on the pet yes, an undispellable one no)", function()
        local ns = boot()
        mock.state.auras.partypet3 = { debuff(1, "Magic"), debuff(2, nil) }
        mock.state.dispellable = mock.state.dispellable or {}
        mock.refreshContainers()
        local shown = 0
        for _, f in ipairs(group(ns, "partypet3").frames) do if st(f).shown then shown = shown + 1 end end
        local expect = 0
        for _, a in ipairs(mock.state.auras.partypet3) do if mock.auraPassesFilter(a, FILTER) then expect = expect + 1 end end
        assertEquals(shown, expect, "exactly the auras the dispellable filter lets through")
        assertTrue(expect < 2, "the undispellable debuff is filtered out")
        clean()
    end)

    it("is fixed: the party aura options (debuffs off, all debuffs) never change the pet filter", function()
        local ns = boot()
        ns.db.auras.showDebuffs = false; ns:Changed("auras"); mock.flushTimers()
        assertEquals(group(ns, "partypet3").filter, FILTER)
        assertEquals(cont(ns, "partypet3").unit, "partypet3", "still on")
        ns.db.auras.showDebuffs = true; ns.db.auras.onlyDispellable = false; ns:Changed("auras"); mock.flushTimers()
        assertEquals(group(ns, "partypet3").filter, FILTER)
        clean()
    end)
end)

describe("pet debuffs: size", function()
    it("PetDebuffGeometry: icons 8..14 px, 4 px smaller than the health bar; 3 icons on wide bars, 2 on narrow", function()
        local G = (boot()).UnitFrames.PetDebuffGeometry
        local s, n = G(172, 24); assertEquals(s, 14); assertEquals(n, 3)
        s, n = G(86, 16); assertEquals(s, 12); assertEquals(n, 2)
        s = G(86, 12); assertEquals(s, 8)
        s = G(300, 60); assertEquals(s, 14)
        clean()
    end)

    it("the layout applies it, the icons fit inside the pet health bar, and the '+N' text sits left of them", function()
        for _, layout in ipairs({ "horizontal", "vertical" }) do
            local ns = boot({ char = { version = 4, frames = { layout = layout } } })
            local b = btn(ns, "partypet3")
            local hw, hh = st(b.health).w, st(b.health).h
            local size, count = ns.UnitFrames.PetDebuffGeometry(hw, hh)
            local g = group(ns, "partypet3")
            assertEquals(g.maxFrameCount, count, layout .. " count")
            assertTrue(size + 1 <= hh, layout .. " icon fits the bar height")
            assertTrue(count * (size + 1) < hw * 0.5, layout .. " icons leave room for the name")
            local ip = st(b.incomingText).points[1]
            assertEquals(ip[1], "BOTTOMRIGHT"); assertEquals(ip[#ip - 1], -(4 + count * (size + 1)), layout .. " text left of the icons")
            -- member bars unchanged
            local mp = st(btn(ns, "party3").incomingText).points[1]
            assertEquals(mp[#mp - 1], -4)
            clean(layout)
        end
    end)
end)

describe("pet debuffs: combat and raids", function()
    it("a pet summoned in combat: no SetUnit in combat, applied after combat", function()
        local party = {}
        for k, v in pairs(PARTY) do party[k] = v end
        party.partypet3 = nil
        local ns = boot({ party = party })
        assertEquals(cont(ns, "partypet3").unit or "none", "none")
        H.enterCombat()
        mock.state.units.partypet3 = H.unit("Wolfie", "WARRIOR", nil, 300, 400)
        mock.fire("UNIT_PET", "party3"); mock.flushTimers()
        mock.applyUnitWatch()
        assertEquals(cont(ns, "partypet3").unit or "none", "none", "not set in combat")
        H.leaveCombat()
        assertEquals(cont(ns, "partypet3").unit, "partypet3", "set after combat")
        clean()
    end)

    it("raids: never. 'Always raid' turns the pet containers to 'none'; back to party restores them", function()
        local ns = boot({ raid = 10, afterLoad = function(n) n.db.raid.layoutMode = "raid" end })
        for _, u in ipairs(PETS) do assertEquals(cont(ns, u).unit or "none", "none", u .. " in the raid layout") end
        ns.db.raid.layoutMode = "party"; ns:Changed("raid"); mock.flushTimers(); mock.applyUnitWatch(); mock.flushTimers()
        assertEquals(cont(ns, "partypet3").unit, "partypet3", "party layout again")
        clean()
    end)

    it("the raid bars get no pet containers (no pets in raids)", function()
        local ns = boot({ raid = 10 })
        for _, b in ipairs(ns.RaidFrames.buttons) do assertNil(b.petDebuffs) end
        clean()
    end)
end)
