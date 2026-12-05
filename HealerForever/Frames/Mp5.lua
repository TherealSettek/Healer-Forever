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
end

-- Current mana (may be secret; nil when unavailable).
function M.ReadMana()
    if not UnitPower then return nil end
    local ok, v = pcall(UnitPower, "player", manaEnum())
    if not ok then return nil end
    return v
end

-- Readable (mana, max mana) of the player, or nil when either is secret / unavailable.
function M.ReadManaPair()
    local cur = M.ReadMana()
    if issecret(cur) or type(cur) ~= "number" or not UnitPowerMax then return nil end
    local ok, mx = pcall(UnitPowerMax, "player", manaEnum())
    if not ok or issecret(mx) or type(mx) ~= "number" then return nil end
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
        shown = inRule and (M.casting or M.base) or M.base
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
    tooltip:AddLine("Not casting: " .. n(M.base) .. " MP5", 1, 1, 1)
    tooltip:AddLine("While casting: " .. n(M.casting) .. " MP5", CASTING_COLOR[1], CASTING_COLOR[2], CASTING_COLOR[3])
    tooltip:AddLine("From gear: " .. n(M.gear), 0.8, 0.8, 0.8)
    tooltip:AddLine("From Spirit + buffs: " .. n(M.SpiritPart(M.base, M.gear)), 0.8, 0.8, 0.8)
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
    say("  MP5 stored: not casting=" .. tostring(M.base) .. " casting=" .. tostring(M.casting))
    say("  gear MP5: " .. tostring(M.gear) .. " (status " .. tostring(M.gearStatus) .. ", stats API "
        .. (statsFunction() and "yes" or "missing") .. ")")
    for _, s in ipairs(M.gearSlots or {}) do
        say("    slot " .. s.slot .. ": " .. (s.value and tostring(s.value) or ("? (" .. tostring(s.why) .. ")")))
    end
    say("  Spirit + buffs: " .. tostring(M.SpiritPart(M.base, M.gear)))
    say("  mana now: " .. show(M.ReadMana()) .. ", last readable: " .. tostring(M.lastMana) .. ", deficit: "
        .. tostring(M.lastDeficit) .. ", listening: " .. tostring(M.listening))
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
