local ADDON_NAME, ns = ...

-- "Show my MP5 on my mana bar" and "Show my current mana on my mana bar" (owner option D, decisions.md 2026-12-04).
-- Only on the PLAYER's own party-frame mana bar (never other members, pets or raid frames) and only while the
-- player's power type is mana. Right side: "142 mp5" (GetManaRegen per second x 5, rounded); left side: current mana.
-- A 2 px gold sweep along the top of the bar shrinks over the 5 s after the player spends mana (the 5-second rule);
-- while it runs the number shows the casting value in light blue, then the not-casting value in white again.
--
-- Secret values: GetManaRegen, UnitPower and UnitPowerType may be secret (or GetManaRegen nil / missing) on this
-- Midnight-based client. A secret is never compared, formatted or used in arithmetic: the MP5 numbers keep their last
-- readable values (like the threat strip), a secret mana value goes straight into FontString:SetText, and a mana drop
-- (the 5-second rule) is only detected from readable readings. Missing APIs hide the text silently.
--
-- The regions (two font strings, the sweep texture) are created on the player's button only once an option is on
-- and the party layout has made the power bar tall enough (UF.powerTextReserved, set out of combat by UF:Layout), so
-- with both options off nothing on the frames changes. The sweep's OnUpdate runs only while the 5 s timer is active.
local M = { gearSlots = {} }
ns.Mp5 = M

local issecret = ns.issecret
local floor = math.floor

local RULE_SECONDS = 5
local THROTTLE = 0.5          -- GetManaRegen is read at most every 0.5 s
local GEAR_RESCAN = 5         -- an incomplete gear scan is repeated from the tooltip at most every 5 s
local FONT = "Fonts\\FRIZQT__.TTF"
local FONT_SIZE = 9
local TEXT_PAD = 3            -- px between a text and the bar end
local TEXT_GAP = 6            -- min px between the two texts
local NARROW_BAR = 130        -- bars this wide or less use the short forms when a text width can't be measured
local SWEEP_HEIGHT = 2
local WHITE = "Interface\\Buttons\\WHITE8X8"
local CASTING_COLOR = { 0.62, 0.77, 1 }
local BASE_COLOR = { 1, 1, 1 }
local SWEEP_COLOR = { 1, 0.82, 0 }
-- Stat keys from GetItemStats for "mana per 5 sec" (retail name, plus older / classic spellings; unverified on Forever)
local GEAR_KEYS = { "ITEM_MOD_MANA_REGENERATION_SHORT", "ITEM_MOD_MANA_REGENERATION", "ITEM_MOD_POWER_REGEN0_SHORT" }

M.GEAR_RESCAN, M.NARROW_BAR = GEAR_RESCAN, NARROW_BAR
M.RULE_SECONDS, M.THROTTLE, M.FONT_SIZE, M.TEXT_PAD, M.TEXT_GAP = RULE_SECONDS, THROTTLE, FONT_SIZE, TEXT_PAD, TEXT_GAP
M.CASTING_COLOR, M.BASE_COLOR, M.SWEEP_COLOR, M.SWEEP_HEIGHT, M.GEAR_KEYS = CASTING_COLOR, BASE_COLOR, SWEEP_COLOR, SWEEP_HEIGHT, GEAR_KEYS

-- Runtime state (never saved). base / casting = last READABLE MP5 values (whole numbers) or nil.
M.base, M.casting = nil, nil
M.regenStatus = "unread"     -- ok | secret | nil | missing | error | unread
M.manaUser = nil             -- last readable "power type is mana" answer (nil = never readable: hidden)
M.lastMana = nil             -- last readable mana (nil after a secret reading or a combat change)
M.lastDeficit = nil          -- last readable (max - mana): the 5-second rule starts when it GROWS, so a max-mana drop
                             -- (gear / buff off) that lowers the current mana with it is never taken for spending
M.lastGearScan = nil         -- GetTime() of the last gear scan (tooltip rescans at most every GEAR_RESCAN s)
M.listening = false          -- unit events registered on M.eventFrame (only while an option is on)
M.costCache = {}             -- spellID -> { kind = "mana" | "none", cost = n } (readable answers only)
M.lastCast = nil             -- { id = spellID or "SECRET", kind = "mana" | "none" | "unknown", cost = n, at = GetTime() }
M.ruleUntil = nil            -- GetTime() when the 5 s window ends
M.gear = nil                 -- MP5 from equipped gear (nil = unknown / API missing)
M.gearStatus = "unread"      -- ok | partial | missing | unread
M.lastRegenAt = nil
M.buffMp5 = 0                -- flat MP5 from the player's buffs (read from their tooltips; the game's GetManaRegen leaves
                             -- them out on WoW Forever: owner's test 2026-12-17, Blessing of Wisdom on / off = same numbers)
M.buffList = {}              -- { { name =, mp5 =, counted = bool, why = "" }, ... } for the tooltip and /hf debug regen
M.buffStatus = "unread"      -- ok | missing | error | combat (kept from before) | unread
M.MAX_BUFFS = 40

-- Pure helpers --------------------------------------------------------------------------------------------------

-- Mana per second -> MP5 (whole number). Anything that isn't a readable finite number -> nil.
function M.ToMp5(perSecond)
    if issecret(perSecond) or type(perSecond) ~= "number" or perSecond ~= perSecond
        or perSecond == math.huge or perSecond == -math.huge then
        return nil
    end
    if perSecond < 0 then perSecond = 0 end
    return floor(perSecond * 5 + 0.5)
end

-- 4200 -> "4.2k", 12345 -> "12k", 1500000 -> "1.5m"; below 1000 unchanged. Always cut, never rounded up
-- (1960 -> "1.9k", 1960000 -> "1.9m"), so a shortened number is never more than the real one.
function M.ShortNumber(n)
    n = floor(n)
    if n >= 1000000 then return (string.format("%.1fm", floor(n / 100000) / 10):gsub("%.0m$", "m")) end
    if n >= 10000 then return string.format("%dk", floor(n / 1000)) end
    if n >= 1000 then return (string.format("%.1fk", floor(n / 100) / 10):gsub("%.0k$", "k")) end
    return tostring(n)
end

-- Not-casting MP5 minus gear MP5, floored at 0. nil when either part is unknown.
function M.SpiritPart(base, gear)
    if type(base) ~= "number" or type(gear) ~= "number" then return nil end
    local v = base - gear
    if v < 0 then v = 0 end
    return v
end

-- MP5 named in one line of buff tooltip text, or nil. Understands "Restores 30 mana every 5 seconds", "10 mana regen
-- every 5 seconds", "25 mana per 5 sec" and other intervals ("10 mana every 2 seconds" = 25 MP5). Several effects in
-- one text (Camp Benefits lists all its parts) are added up.
local BUFF_PATTERNS = {
    "(%d+) mana every (%d+) sec",
    "(%d+) mana regen every (%d+) sec",
    "(%d+) mana regeneration every (%d+) sec",
    "(%d+) mana per (%d+) sec",
}
function M.ParseBuffMp5(text)
    if issecret(text) or type(text) ~= "string" or text == "" then return nil end
    local t = text:lower()
    local total, found = 0, false
    for _, pat in ipairs(BUFF_PATTERNS) do
        for n, secs in t:gmatch(pat) do
            n, secs = tonumber(n), tonumber(secs)
            if n and secs and secs > 0 then
                total = total + floor(n * 5 / secs + 0.5)
                found = true
            end
        end
    end
    return found and total or nil
end

-- Buffs that don't stack with each other (only the biggest counts): the camp's Mana Well and Blessing of Wisdom.
function M.BuffGroup(name, text)
    local n = type(name) == "string" and name:lower() or ""
    local t = type(text) == "string" and text:lower() or ""
    if n:find("wisdom", 1, true) or t:find("mana well", 1, true) then return "wisdom" end
    return nil
end

-- Buffs the game already puts into GetManaRegen (owner's test 2026-12-17: Warchief's Blessing fell off and the game's
-- own numbers dropped by exactly its 10 MP5). Listed in the tooltip, never added again. Alliance twin by analogy.
local IN_GAME_NUMBER = { "warchief's blessing", "might of stormwind" }
M.IN_GAME_NUMBER = IN_GAME_NUMBER
function M.InGameNumber(name)
    if type(name) ~= "string" then return false end
    local n = name:lower()
    for _, k in ipairs(IN_GAME_NUMBER) do
        if n:find(k, 1, true) then return true end
    end
    return false
end

-- Pure: the counted total from a list of { name, mp5, group, raidOff, inGame } entries. Marks each entry's counted / why.
function M.SumBuffs(list, inRaid)
    local best = {}
    for i, e in ipairs(list) do
        if e.inGame then
            e.counted, e.why = false, "already in the game's number"
        elseif e.raidOff and inRaid then
            e.counted, e.why = false, "no effect in a raid"
        elseif e.group then
            local b = best[e.group]
            if b == nil or e.mp5 > list[b].mp5 then best[e.group] = i end
        else
            e.counted = true
        end
    end
    for i, e in ipairs(list) do
        if e.group and not e.inGame and not (e.raidOff and inRaid) then
            e.counted = best[e.group] == i
            if not e.counted then e.why = "doesn't stack" end
        end
    end
    local total = 0
    for _, e in ipairs(list) do if e.counted then total = total + e.mp5 end end
    return total
end

local function manaEnum()
    return Enum and Enum.PowerType and Enum.PowerType.Mana or 0
end

local function frames()
    return ns.db and ns.db.frames
end

-- Either option on (and the power bar itself shown).
function M.Wanted()
    local f = frames()
    return f ~= nil and f.showPower and (f.showMp5 or f.showManaText) and true or false
end

local function mp5On()
    local f = frames()
    return f ~= nil and f.showPower and f.showMp5 and true or false
end

local function playerButton()
    local UF = ns.UnitFrames
    return UF and UF.byUnit and UF.byUnit.player or nil
end

-- Reading the game ---------------------------------------------------------------------------------------------

-- Is the player's power type mana? Keeps the last readable answer when UnitPowerType is secret or fails.
function M.ReadManaUser()
    if not UnitPowerType then M.manaUser = false; return false end
    local ok, ptype = pcall(UnitPowerType, "player")
    if ok and not issecret(ptype) and type(ptype) == "number" then
        M.manaUser = ptype == manaEnum()
    end
    return M.manaUser and true or false
end

-- GetManaRegen() -> (base, casting) mana per second. Readable numbers update M.base / M.casting; anything else keeps
-- the last known values and only records why (for /hf debug regen).
function M.ReadRegen()
    local fn = _G.GetManaRegen
    if type(fn) ~= "function" then M.regenStatus = "missing"; return end
    local ok, b, c = pcall(fn)
    if not ok then M.regenStatus = "error"; return end
    if issecret(b) or issecret(c) then M.regenStatus = "secret"; return end
    local base = M.ToMp5(b)
    if base == nil then M.regenStatus = "nil"; return end
    M.base = base
    M.casting = M.ToMp5(c)
    M.regenStatus = "ok"
    M.restored = nil
    M.Remember()
end

local function inRaidInstance()
    if not IsInInstance then return false end
    local ok, inside, kind = pcall(IsInInstance)
    if not ok or issecret(inside) or issecret(kind) then return false end
    return inside and kind == "raid" or false
end

-- Reads the MP5 of the player's buffs from their tooltip text. Out of combat only (aura data is locked for addons in
-- combat): in combat the last known value is kept. Missing APIs = 0 and a status for /hf debug regen.
-- True while addons may not read aura data: combat lockdown, the player flagged in combat, or the game saying auras
-- are secret right now (C_Secrets.ShouldAurasBeSecret, used the same way by DBM / Questie / ForeverCast on Forever).
-- Real error (2026-12-17, blessing swapped right after combat): "GetAuraDataByIndex(): Auras cannot be accessed when
-- secret while tainted by 'HealerForever'": reported by the game even inside pcall, so the call must not happen.
function M.AurasLocked()
    if ns.InCombat() then return true end
    if UnitAffectingCombat then
        local ok, v = pcall(UnitAffectingCombat, "player")
        if not ok or issecret(v) or v then return true end
    end
    local cs = C_Secrets
    local fn = type(cs) == "table" and cs.ShouldAurasBeSecret or nil
    if type(fn) == "function" then
        local ok, v = pcall(fn)
        if not ok or issecret(v) or v then return true end
    end
    return false
end

local LOCK_RETRY = 2   -- s between re-tries while auras are locked outside combat lockdown
M.LOCK_RETRY = LOCK_RETRY

function M.ScanBuffs()
    if M.AurasLocked() then
        if M.buffStatus ~= "unread" then M.buffStatus = "combat" end
        -- locked without combat lockdown (just after combat, or the game says auras are secret): try again shortly.
        -- In lockdown PLAYER_REGEN_ENABLED re-reads.
        if not ns.InCombat() and not M.buffRetry and C_Timer and C_Timer.After then
            M.buffRetry = true
            C_Timer.After(LOCK_RETRY, function()
                M.buffRetry = nil
                ns.Safe("mp5 buffs", function()
                    if mp5On() then
                        M.ScanBuffs()
                        M.Render()
                    end
                end)
            end)
        end
        return
    end
    local auras = C_UnitAuras and C_UnitAuras.GetAuraDataByIndex
    local tips = C_TooltipInfo and C_TooltipInfo.GetUnitAura
    if type(auras) ~= "function" or type(tips) ~= "function" then
        M.buffMp5, M.buffList, M.buffStatus = 0, {}, "missing"
        return
    end
    local list = {}
    local ok, err = pcall(function()
        for i = 1, M.MAX_BUFFS do
            local a = auras("player", i, "HELPFUL")
            if a == nil or issecret(a) then break end
            local name = a.name
            if issecret(name) or type(name) ~= "string" then name = "?" end
            local okTip, data = pcall(tips, "player", i, "HELPFUL")
            local lines = okTip and not issecret(data) and type(data) == "table" and data.lines or nil
            if type(lines) == "table" and not issecret(lines) then
                local mp5, raidOff, text = 0, false, {}
                for li = 2, #lines do   -- line 1 is the buff's name
                    local l = lines[li]
                    local s = type(l) == "table" and not issecret(l) and l.leftText or nil
                    if type(s) == "string" and not issecret(s) then
                        text[#text + 1] = s
                        local v = M.ParseBuffMp5(s)
                        if v then mp5 = mp5 + v end
                        if s:lower():find("no effect while in a raid", 1, true) then raidOff = true end
                    end
                end
                if mp5 > 0 then
                    local joined = table.concat(text, " ")
                    list[#list + 1] = { name = name, mp5 = mp5, group = M.BuffGroup(name, joined), raidOff = raidOff,
                        inGame = M.InGameNumber(name) }
                end
            end
        end
    end)
    if not ok then
        M.buffStatus = "error"
        ns.LogError("mp5 buffs", err)
        return
    end
    M.buffMp5 = M.SumBuffs(list, inRaidInstance())
    M.buffList, M.buffStatus = list, "ok"
    M.Remember()
end

-- Last readable values, saved per character (ns.db.mp5Last), so a /reload where the game keeps the regen secret
-- (seen in a dungeon, out of combat) still shows the last known MP5 instead of nothing.
function M.Remember()
    local last = ns.db and ns.db.mp5Last
    if type(last) ~= "table" then return end
    last.base, last.casting = M.base, M.casting
    if M.buffStatus == "ok" then last.buff = M.buffMp5 end
end

-- Restores the saved values while nothing was read yet this session. M.restored marks them for /hf debug regen.
function M.Restore()
    local last = ns.db and ns.db.mp5Last
    if type(last) ~= "table" then return end
    if M.base == nil and type(last.base) == "number" then
        M.base = last.base
        M.casting = type(last.casting) == "number" and last.casting or nil
        M.restored = true
    end
    if M.buffStatus == "unread" and type(last.buff) == "number" then
        M.buffMp5 = last.buff
    end
end

-- Shown values: the game's numbers plus the buff MP5 (flat MP5 also ticks during the 5-second rule).
function M.ShownBase()
    if M.base == nil then return nil end
    return M.base + (M.buffMp5 or 0)
end
function M.ShownCasting()
    if M.casting == nil then return nil end
    return M.casting + (M.buffMp5 or 0)
end

-- Current mana (may be secret; nil when unavailable).
function M.ReadMana()
    if not UnitPower then return nil end
    local ok, v = pcall(UnitPower, "player", manaEnum())
    if not ok then return nil end
    return v
end

-- Readable (mana, max mana) of the player, or nil when either is secret / unavailable.
local function readManaPair()
    local cur = M.ReadMana()
    if issecret(cur) or type(cur) ~= "number" or not UnitPowerMax then return nil end
    local ok, mx = pcall(UnitPowerMax, "player", manaEnum())
    if not ok or issecret(mx) or type(mx) ~= "number" then return nil end
    return cur, mx
end

-- Out-of-combat probe for /hf debug regen: does the game EVER let us read the player's mana out of combat? (A low-mana
-- party message after a fight needs a readable percentage.) Counts only; never decides anything from it.
M.manaProbe = { readable = 0, secret = 0 }
function M.ReadManaPair()
    local cur, mx = readManaPair()
    if not ns.InCombat() then
        local p = M.manaProbe
        if cur and mx > 0 then
            p.readable = p.readable + 1
            p.lastPct = floor(cur * 100 / mx + 0.5)
            p.lastAt = GetTime and GetTime() or 0
        else
            p.secret = p.secret + 1
        end
    end
    return cur, mx
end

-- Resets the spending baseline to the current reading (nil when it can't be read): the next drop is compared to it.
function M.ResetBaseline()
    local cur, mx = M.ReadManaPair()
    if cur then
        M.lastMana, M.lastDeficit = cur, mx - cur
    else
        M.lastMana, M.lastDeficit = nil, nil
    end
end

-- A new mana reading: true when the player spent mana since the last readable reading: the current mana went DOWN
-- and the deficit (max - mana) grew. Both are needed: a max-mana drop lowers the mana without growing the deficit,
-- a max-mana rise (seen before UNIT_MAXPOWER) grows the deficit without lowering the mana. Secret / unreadable
-- readings clear the baseline, so a stale value can never start a false 5-second rule.
function M.NoteMana()
    local cur, mx = M.ReadManaPair()
    if not cur then
        M.lastMana, M.lastDeficit = nil, nil
        return false
    end
    local lastMana, lastDeficit = M.lastMana, M.lastDeficit
    local deficit = mx - cur
    M.lastMana, M.lastDeficit = cur, deficit
    return type(lastMana) == "number" and type(lastDeficit) == "number" and cur < lastMana and deficit > lastDeficit
end

local function statsFunction()
    local item = _G.C_Item
    if type(item) == "table" and type(item.GetItemStats) == "function" then return item.GetItemStats end
    local g = _G.GetItemStats
    if type(g) == "function" then return g end
    return nil
end

-- MP5 from one equipped slot: number (0 = none), or nil + reason when unknown.
local function slotMp5(getLink, getStats, slot)
    local ok, link = pcall(getLink, "player", slot)
    if not ok then return nil, "error" end
    if issecret(link) then return nil, "secret" end
    if type(link) ~= "string" then return 0 end      -- empty slot
    local ok2, stats = pcall(getStats, link)
    if not ok2 then return nil, "error" end
    if issecret(stats) or (issecrettable and select(2, pcall(issecrettable, stats)) == true) then return nil, "secret" end
    if type(stats) ~= "table" then return nil, "not cached" end
    local total = 0
    for _, key in ipairs(GEAR_KEYS) do
        local okv, v = pcall(function() return stats[key] end)
        if not okv or issecret(v) then return nil, "secret" end
        if type(v) == "number" then total = total + v; break end
    end
    return total
end

-- Sums the MP5 of slots 1-19 (cached; called on PLAYER_EQUIPMENT_CHANGED and when the option turns on).
function M.ScanGear()
    M.lastGearScan = GetTime and GetTime() or 0
    local getLink, getStats = _G.GetInventoryItemLink, statsFunction()
    M.gearSlots = {}
    if type(getLink) ~= "function" or not getStats then
        M.gear, M.gearStatus = nil, "missing"
        return
    end
    local total, unknown = 0, false
    for slot = 1, 19 do
        local v, why = slotMp5(getLink, getStats, slot)
        if v == nil then
            unknown = true
            M.gearSlots[#M.gearSlots + 1] = { slot = slot, why = why }
        elseif v > 0 then
            total = total + v
            M.gearSlots[#M.gearSlots + 1] = { slot = slot, value = v }
        end
    end
    if unknown then
        M.gear, M.gearStatus = nil, "partial"
    else
        M.gear, M.gearStatus = total, "ok"
    end
end

-- 5-second rule ----------------------------------------------------------------------------------------------
-- Two triggers: the player's own successful cast with a mana cost (UNIT_SPELLCAST_SUCCEEDED; the only one that works
-- in combat on the real client, where UnitPower and GetManaRegen are secret) and, as a backup, a readable mana drop.

-- Does this spell cost mana? Returns kind, cost: "mana" (cost > 0), "none" (readable: no mana entry, or 0), or
-- "unknown" (secret / missing spellID, API or cost fields). Readable "mana" and "no mana entry" answers are cached per
-- spellID; a mana entry costing 0 (a free-cast proc) and unknown answers are not.
function M.ManaCostOf(spellID)
    if issecret(spellID) or type(spellID) ~= "number" then return "unknown" end
    local cached = M.costCache[spellID]
    if cached then return cached.kind, cached.cost end
    local api = _G.C_Spell
    local fn = type(api) == "table" and api.GetSpellPowerCost or nil
    if type(fn) ~= "function" then fn = _G.GetSpellPowerCost end
    if type(fn) ~= "function" then return "unknown" end
    local ok, costs = pcall(fn, spellID)
    if not ok or issecret(costs) or type(costs) ~= "table" then return "unknown" end
    if issecrettable and select(2, pcall(issecrettable, costs)) == true then return "unknown" end
    local okWalk, kind, cost = pcall(function()
        local sawZeroMana = false
        for _, entry in ipairs(costs) do
            if issecret(entry) or type(entry) ~= "table" then return "unknown" end
            local t, name = entry.type, entry.name
            if issecret(t) or issecret(name) then return "unknown" end
            if t == manaEnum() or name == "MANA" then
                for _, key in ipairs({ "cost", "minCost", "costPercent" }) do
                    local v = entry[key]
                    if issecret(v) then return "unknown" end
                    if type(v) == "number" and v > 0 then
                        if key == "costPercent" then return "mana", nil end   -- a percent has no mana number
                        return "mana", v
                    end
                end
                sawZeroMana = true
            end
        end
        return sawZeroMana and "zero" or "none"
    end)
    if not okWalk or kind == "unknown" then return "unknown" end
    if kind == "zero" then return "none" end
    M.costCache[spellID] = { kind = kind, cost = cost }
    return kind, cost
end

-- UNIT_SPELLCAST_SUCCEEDED (player): start / restart the rule unless the cost is readable and has no mana in it.
-- A secret spellID or cost counts as mana (a mana user's casts nearly always cost mana).
function M.OnCast(spellID)
    if not (M.manaUser and mp5On()) then return end
    local kind, cost = M.ManaCostOf(spellID)
    M.lastCast = { id = issecret(spellID) and "SECRET" or spellID, kind = kind, cost = cost, at = GetTime and GetTime() or 0 }
    if kind ~= "none" then M.StartRule() end
end

function M.RuleRemaining()
    if not M.ruleUntil or not GetTime then return 0 end
    local left = M.ruleUntil - GetTime()
    return left > 0 and left or 0
end

local function ensureDriver()
    if M.driver then return M.driver end
    local d = ns.NewFrame("Frame", nil, UIParent)
    d:Hide()
    d:SetScript("OnUpdate", function() M.Tick() end)
    M.driver = d
    return d
end

function M.StartRule()
    if not GetTime then return end
    M.ruleUntil = GetTime() + RULE_SECONDS
    M.Render()
end

-- OnUpdate while the window runs: shrink the sweep; at 0 stop the driver and switch back to the not-casting value.
function M.Tick()
    local left = M.RuleRemaining()
    if left <= 0 then
        M.ruleUntil = nil
        if M.driver then M.driver:Hide() end
        if not M.RequestRegen() then M.Render() end   -- a regen read renders itself: draw once
        return
    end
    M.PlaceSweep(left)
end

local function readNow()
    if not mp5On() then return false end
    M.lastRegenAt = GetTime and GetTime() or 0
    M.ReadRegen()
    M.ScanBuffs()
    M.Render()
    return true
end

-- Throttled GetManaRegen read (at most every THROTTLE s; a burst schedules one trailing read, which reads directly
-- and never schedules again). Returns true when it read (and rendered) right now.
function M.RequestRegen()
    if not mp5On() then return false end
    local now = GetTime and GetTime() or 0
    if M.lastRegenAt == nil or now - M.lastRegenAt >= THROTTLE or now < M.lastRegenAt then
        return readNow()
    end
    if M.regenPending then return false end
    if not (C_Timer and C_Timer.After) then return false end
    M.regenPending = true
    C_Timer.After(THROTTLE - (now - M.lastRegenAt), function()
        M.regenPending = nil
        ns.Safe("mp5 regen", readNow)
    end)
    return false
end

-- Rendering --------------------------------------------------------------------------------------------------

local function setFont(fs)
    pcall(fs.SetFont, fs, FONT, FONT_SIZE, "OUTLINE")
end

-- The holder (above the bar border), two font strings and the sweep; plain non-secure regions under the power bar.
-- Plain frames don't take the mouse, so clicks still reach the secure unit button (click-casting).
local function ensureRegions(button)
    if button.mp5Holder then return end
    local bar = button.power
    local holder = ns.NewFrame("Frame", nil, bar)
    holder:SetAllPoints(bar)
    holder:SetFrameLevel(bar:GetFrameLevel() + 9)
    local left = holder:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    setFont(left)
    left:SetPoint("LEFT", holder, "LEFT", TEXT_PAD, 0)
    left:SetJustifyH("LEFT")
    left:SetTextColor(BASE_COLOR[1], BASE_COLOR[2], BASE_COLOR[3])
    left:Hide()
    local right = holder:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    setFont(right)
    right:SetPoint("RIGHT", holder, "RIGHT", -TEXT_PAD, 0)
    right:SetJustifyH("RIGHT")
    right:Hide()
    local sweep = holder:CreateTexture(nil, "OVERLAY")
    sweep:SetTexture(WHITE)
    sweep:SetVertexColor(SWEEP_COLOR[1], SWEEP_COLOR[2], SWEEP_COLOR[3], 1)
    sweep:SetPoint("TOPLEFT", holder, "TOPLEFT", 0, 0)
    sweep:SetHeight(SWEEP_HEIGHT)
    sweep:SetWidth(1)
    sweep:Hide()
    holder:Hide()
    button.mp5Holder, button.manaText, button.mp5Text, button.mp5Sweep = holder, left, right, sweep
end

local function barWidth(button)
    local ok, w = pcall(button.power.GetWidth, button.power)
    if ok and not issecret(w) and type(w) == "number" and w > 0 then return w end
    return nil
end

local function textWidth(fs)
    local ok, w = pcall(fs.GetStringWidth, fs)
    if ok and not issecret(w) and type(w) == "number" then return w end
    return nil
end

-- Width of the sweep for `left` seconds remaining (full bar at 5 s, 0 at 0 s).
function M.PlaceSweep(left)
    local button = playerButton()
    local sweep = button and button.mp5Sweep
    if not sweep then return end
    local w = barWidth(button) or 0
    local width = w * left / RULE_SECONDS
    if width < 1 then width = 1 end
    sweep:SetWidth(width)
end

-- Caps the mana text's width (the game cuts it with "...") or removes the cap (width 0 = as wide as the text).
local function capLeft(button, width)
    local left = button.manaText
    if width then
        if width < 1 then width = 1 end
        pcall(left.SetWordWrap, left, false)
        pcall(left.SetWidth, left, width)
        button.mp5LeftCapped = true
    elseif button.mp5LeftCapped then
        pcall(left.SetWidth, left, 0)
        button.mp5LeftCapped = nil
    end
end

-- Keeps the two texts apart: if they don't fit side by side, the mana number is shortened ("4.2k"), then " mp5" is
-- dropped, and if that still isn't enough the mana text is capped to the space left. A text whose width can't be
-- measured (secret mana) gets the short forms up front on a narrow bar (<= NARROW_BAR px) and the cap.
function M.Fit(button, mana, mp5)
    local left, right = button.manaText, button.mp5Text
    if not (left:IsShown() and right:IsShown()) then capLeft(button, nil); return end
    local w = barWidth(button)
    if not w then return end
    local avail = w - TEXT_PAD * 2 - TEXT_GAP
    local lw, rw = textWidth(left), textWidth(right)
    if not lw or not rw then
        if w <= NARROW_BAR then
            if mana then left:SetText(M.ShortNumber(mana)) end
            if mp5 then right:SetText(tostring(mp5)) end
        end
        rw = textWidth(right)
        if rw and not textWidth(left) then capLeft(button, avail - rw) else capLeft(button, nil) end
        return
    end
    if lw + rw <= avail then capLeft(button, nil); return end
    if mana then
        left:SetText(M.ShortNumber(mana))
        lw = textWidth(left) or lw
    end
    if lw + rw > avail and mp5 then
        right:SetText(tostring(mp5))
        rw = textWidth(right) or rw
    end
    if lw + rw > avail then capLeft(button, avail - rw) else capLeft(button, nil) end
end

local function hideAll(button)
    if button and button.mp5Holder then
        button.mp5Holder:Hide()
        button.manaText:Hide()
        button.mp5Text:Hide()
        button.mp5Sweep:Hide()
    end
    if M.driver then M.driver:Hide() end
end

-- Shows / updates everything on the player's mana bar from the current settings and the last known values.
function M.Render()
    local button = playerButton()
    if not button or not button.power then return end
    local f = frames()
    local UF = ns.UnitFrames
    if not (M.Wanted() and UF.powerTextReserved and M.manaUser) then
        hideAll(button)
        return
    end
    ensureRegions(button)
    button.mp5Holder:Show()

    local manaNumber
    local left = button.manaText
    if f.showManaText then
        local v = M.ReadMana()
        if issecret(v) then
            pcall(left.SetText, left, v)
        elseif type(v) == "number" then
            manaNumber = floor(v)
            left:SetText(tostring(manaNumber))
        else
            left:SetText("")
        end
        left:Show()
    else
        left:Hide()
    end

    local right, sweep = button.mp5Text, button.mp5Sweep
    -- no MP5 number (GetManaRegen missing / never readable) = no sweep either
    local inRule = f.showMp5 and M.base ~= nil and M.RuleRemaining() > 0
    local shown
    if f.showMp5 and M.base then
        shown = inRule and (M.ShownCasting() or M.ShownBase()) or M.ShownBase()
        local c = inRule and CASTING_COLOR or BASE_COLOR
        right:SetText(shown .. " mp5")
        right:SetTextColor(c[1], c[2], c[3])
        right:Show()
    else
        right:Hide()
    end
    M.Fit(button, manaNumber, shown)

    if inRule then
        sweep:Show()
        M.PlaceSweep(M.RuleRemaining())
        ensureDriver():Show()
    else
        sweep:Hide()
        if M.driver then M.driver:Hide() end
    end
end

-- Full refresh: power type, gear (first time), regen, texts.
function M.Refresh()
    if not ns.db then return end
    M.ReadManaUser()
    local wanted = M.Wanted()
    M.SetListening(wanted)
    if not wanted then
        hideAll(playerButton())
        return
    end
    M.ResetBaseline()
    M.Restore()
    if mp5On() and M.gearStatus == "unread" then M.ScanGear() end
    if not M.RequestRegen() then M.Render() end   -- a regen read renders itself: draw once
end

-- Tooltip lines on the player's own frame (UF:ShowTooltip). "?" for anything unknown.
function M.AppendTooltip(tooltip, button)
    if not (tooltip and button and button.unit == "player" and not button.isPet) then return end
    if not (mp5On() and M.manaUser) then return end
    if M.gearStatus == "unread" then
        M.ScanGear()
    elseif M.gearStatus == "partial" then
        local now = GetTime and GetTime() or 0
        if M.lastGearScan == nil or now - M.lastGearScan >= GEAR_RESCAN or now < M.lastGearScan then M.ScanGear() end
    end
    local function n(v) return type(v) == "number" and tostring(v) or "?" end
    tooltip:AddLine("Mana regen", 1, 0.82, 0)
    tooltip:AddLine("Not casting: " .. n(M.ShownBase()) .. " MP5", 1, 1, 1)
    tooltip:AddLine("While casting: " .. n(M.ShownCasting()) .. " MP5", CASTING_COLOR[1], CASTING_COLOR[2], CASTING_COLOR[3])
    tooltip:AddLine("From gear: " .. n(M.gear), 0.8, 0.8, 0.8)
    tooltip:AddLine("From Spirit / Intellect: " .. n(M.SpiritPart(M.base, M.gear)), 0.8, 0.8, 0.8)
    for _, e in ipairs(M.buffList or {}) do
        if e.counted then
            tooltip:AddLine(e.name .. ": " .. e.mp5, 0.8, 0.8, 0.8)
        else
            tooltip:AddLine(e.name .. ": " .. e.mp5 .. " (" .. tostring(e.why) .. ")", 0.5, 0.5, 0.5)
        end
    end
end

-- /hf debug regen
function M.Debug()
    local f = frames() or {}
    local function say(t) ns:Print(t) end
    local function show(v)
        if issecret(v) then return "SECRET" end
        if v == nil then return "nil" end
        if type(v) == "number" then
            if v == floor(v) then return tostring(v) end
            return string.format("%.3f", v)
        end
        return tostring(v)
    end
    local ptype = "n/a"
    if UnitPowerType then
        local ok, p, token = pcall(UnitPowerType, "player")
        ptype = ok and (show(p) .. " / " .. show(token)) or "error"
    end
    say("regen debug (combat: " .. tostring(ns.InCombat()) .. ")")
    say("  power type: " .. ptype .. " (mana = " .. tostring(manaEnum()) .. "), mana user (stored): " .. tostring(M.manaUser))
    local raw = "missing"
    if type(_G.GetManaRegen) == "function" then
        local ok, b, c = pcall(_G.GetManaRegen)
        raw = ok and ("base=" .. show(b) .. " casting=" .. show(c)) or "error"
    end
    say("  GetManaRegen: " .. raw .. "  (status " .. tostring(M.regenStatus) .. ")")
    say("  MP5 stored: not casting=" .. tostring(M.base) .. " casting=" .. tostring(M.casting)
        .. (M.restored and " (last known, saved before /reload: the game keeps it secret right now)" or ""))
    say("  gear MP5: " .. tostring(M.gear) .. " (status " .. tostring(M.gearStatus) .. ", stats API "
        .. (statsFunction() and "yes" or "missing") .. ")")
    for _, s in ipairs(M.gearSlots or {}) do
        say("    slot " .. s.slot .. ": " .. (s.value and tostring(s.value) or ("? (" .. tostring(s.why) .. ")")))
    end
    say("  Spirit / Intellect: " .. tostring(M.SpiritPart(M.base, M.gear)))
    say("  buff MP5: " .. tostring(M.buffMp5) .. " (status " .. tostring(M.buffStatus) .. ")")
    for _, e in ipairs(M.buffList or {}) do
        say("    " .. tostring(e.name) .. ": " .. tostring(e.mp5) .. (e.counted and "" or (" not counted, " .. tostring(e.why))))
    end
    say("  shown: not casting=" .. tostring(M.ShownBase()) .. " casting=" .. tostring(M.ShownCasting()))
    say("  mana now: " .. show(M.ReadMana()) .. ", last readable: " .. tostring(M.lastMana) .. ", deficit: "
        .. tostring(M.lastDeficit) .. ", listening: " .. tostring(M.listening))
    M.ReadManaPair()
    local p = M.manaProbe
    local seen = p.lastAt and string.format("yes, last %d%% %.0f s ago", p.lastPct, (GetTime and GetTime() or 0) - p.lastAt)
        or "never"
    say("  mana readable out of combat: " .. seen .. " (readable " .. p.readable .. "x, secret " .. p.secret
        .. "x since /reload)")
    say(string.format("  5-second rule: %.1f s left", M.RuleRemaining()))
    local c = M.lastCast
    if c then
        local result = c.kind == "mana" and ("mana cost " .. tostring(c.cost or "%")) or c.kind == "none" and "no mana cost"
            or "unknown -> assumed mana"
        local ago = (GetTime and GetTime() or 0) - (c.at or 0)
        say(string.format("  last cast: spell %s, %s, %.1f s ago", tostring(c.id), result, ago))
    else
        say("  last cast: none seen")
    end
    local UF = ns.UnitFrames
    local button = playerButton()
    local h = "n/a"
    if button and button.power then
        local ok, v = pcall(button.power.GetHeight, button.power)
        if ok and not issecret(v) then h = tostring(v) end
    end
    say("  settings: showPower=" .. tostring(f.showPower) .. " showMp5=" .. tostring(f.showMp5)
        .. " showManaText=" .. tostring(f.showManaText))
    say("  power bar height: " .. h .. " (wanted " .. tostring(UF and UF.PowerHeight and UF.PowerHeight(f)) .. ", text space reserved "
        .. tostring(UF and UF.powerTextReserved and true or false) .. ")")
    local texts = "none"
    if button and button.mp5Holder then
        texts = "holder " .. (button.mp5Holder:IsShown() and "shown" or "hidden") .. ", mana "
            .. (button.manaText:IsShown() and "shown" or "hidden") .. ", mp5 " .. (button.mp5Text:IsShown() and "shown" or "hidden")
            .. ", sweep " .. (button.mp5Sweep:IsShown() and "shown" or "hidden")
    end
    say("  texts: " .. texts)
end

-- Events -----------------------------------------------------------------------------------------------------
-- Unit events go to Mp5's own frame, registered for "player" only (RegisterUnitEvent) and only while an option is on,
-- so with both options off this module costs nothing per event. The few global events stay on the shared frame.

local function onPower(unit, powerType)
    if unit ~= "player" or not ns.db or not M.Wanted() then return end
    if not issecret(powerType) and powerType ~= nil and powerType ~= "MANA" then return end
    if M.NoteMana() and M.manaUser and mp5On() then
        M.StartRule()   -- renders
        return
    end
    M.Render()
end

local UNIT_HANDLERS = {
    UNIT_POWER_FREQUENT = onPower,
    UNIT_MAXPOWER = function()
        if not M.Wanted() then return end
        M.ResetBaseline()   -- a new maximum is not spending
        M.Render()
    end,
    UNIT_DISPLAYPOWER = function() M.Refresh() end,
    UNIT_AURA = function() M.RequestRegen() end,
    UNIT_STATS = function() M.RequestRegen() end,
    UNIT_SPELLCAST_SUCCEEDED = function(_, _, spellID) M.OnCast(spellID) end,
}
M.UNIT_EVENTS = { "UNIT_POWER_FREQUENT", "UNIT_MAXPOWER", "UNIT_DISPLAYPOWER", "UNIT_AURA", "UNIT_STATS",
    "UNIT_SPELLCAST_SUCCEEDED" }

local function ensureEventFrame()
    if M.eventFrame then return M.eventFrame end
    local ok, frame = pcall(ns.NewFrame, "Frame")
    if not ok or not frame then return nil end
    frame:SetScript("OnEvent", function(_, event, unit, ...)
        if event == "GET_ITEM_INFO_RECEIVED" then
            if ns.db and mp5On() and M.gearStatus == "partial" then M.ScanGear() end
            return
        end
        local fn = UNIT_HANDLERS[event]
        if fn and unit == "player" and ns.db then fn(unit, ...) end
    end)
    M.eventFrame = frame
    return frame
end

-- Registers (on) or unregisters (off) the player unit events. Called from Refresh with M.Wanted().
function M.SetListening(on)
    on = on and true or false
    if on == M.listening then return end
    local frame = ensureEventFrame()
    if not frame then return end
    for _, event in ipairs(M.UNIT_EVENTS) do
        if on then
            if frame.RegisterUnitEvent then
                pcall(frame.RegisterUnitEvent, frame, event, "player")
            else
                pcall(frame.RegisterEvent, frame, event)
            end
        else
            pcall(frame.UnregisterEvent, frame, event)
        end
    end
    if on then pcall(frame.RegisterEvent, frame, "GET_ITEM_INFO_RECEIVED")
    else pcall(frame.UnregisterEvent, frame, "GET_ITEM_INFO_RECEIVED") end
    M.listening = on
end

-- Combat start / end: a new reading against the kept baseline (never a blind reset), so the opening heal of a fight
-- starts the 5-second rule whichever comes first, PLAYER_REGEN_DISABLED or the UNIT_POWER_FREQUENT of the cast.
-- An unreadable reading clears the baseline (NoteMana).
local function combatChange()
    if not ns.db then return end
    if M.Wanted() and M.NoteMana() and M.manaUser and mp5On() then M.StartRule() end
    M.RequestRegen()
end

-- spell costs change with talents / spells learned: forget the cached answers
ns:RegisterEvent("SPELLS_CHANGED", function() M.costCache = {} end)
ns:RegisterEvent("PLAYER_LEVEL_UP", function() if ns.db then M.RequestRegen() end end)
ns:RegisterEvent("PLAYER_EQUIPMENT_CHANGED", function()
    if not ns.db or not mp5On() then
        M.gearStatus = "unread"   -- rescanned when the option turns on
        return
    end
    M.ScanGear()
    M.RequestRegen()
end)
ns:RegisterEvent("PLAYER_REGEN_DISABLED", combatChange)
ns:RegisterEvent("PLAYER_REGEN_ENABLED", combatChange)
ns:RegisterEvent("PLAYER_ENTERING_WORLD", function() M.Refresh() end)
ns:On("FRAMES_LAID_OUT", function() M.Refresh() end)
ns:On("CONFIG_CHANGED", function(group)
    if group == "frames" or group == "all" then M.Refresh() end
end)
