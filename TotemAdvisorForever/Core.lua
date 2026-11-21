local _, ns = ...
local public, Readable = ns.Public, ns.Readable
local T = ns.totem
local events = CreateFrame("Frame")
local marked, ticker
local overlays, buttons = {}, {}
local indexedBar, childCount
local area, outdoors, pve, inCombat, instanceID, encounter, cleared
local targetRule, bossRule, encounterRule, rules
local targetKey, bossKey, encounterKey
local targetUnit = "target"
local trackedUnit, trackedGUID
local progressByKey = {}
local completed
local combined, included = {}, {}
local order = { T.tremor, T.poison, T.disease, T.fire, T.frost, T.nature, T.grounding }
local water = { [T.poison] = true, [T.disease] = true, [T.fire] = true }
local air = { [T.nature] = true, [T.grounding] = true }
local resistance = { [T.fire] = true, [T.frost] = true, [T.nature] = true }
local settlingUntil = 0
local auraRescanPending = false
local partyRetryPending

local function HideMark()
    if marked then marked:Hide(); marked = nil end
end

local function MakeOverlay(button)
    -- Inherit the button's visibility and scale, including instantaneous fly-out changes.
    local frame = CreateFrame("Frame", nil, button)
    frame:Hide()
    frame:EnableMouse(false)
    frame:SetMouseMotionEnabled(false)
    frame:SetPoint("TOPLEFT", button, "TOPLEFT", -2, 2)
    frame:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", 2, -2)
    for _, corner in ipairs({ "TOPLEFT", "TOPRIGHT", "BOTTOMLEFT", "BOTTOMRIGHT" }) do
        for side = 1, 2 do
            local edge = frame:CreateTexture(nil, "OVERLAY")
            edge:SetColorTexture(1, 1, 1, 1)
            edge:SetSize(side == 1 and 9 or 2, side == 1 and 2 or 9)
            edge:SetPoint(corner)
        end
    end
    return frame
end

local function Mark(button)
    local overlay = overlays[button]
    if not overlay then overlay = MakeOverlay(button); overlays[button] = overlay end
    if marked ~= overlay then
        HideMark()
        marked = overlay
        marked:Show()
    end
end

-- Simple Totems 1.3 builds one direct child per spell and reuses it on layout changes.
local function IndexButtons()
    local bar = SimpleTotemsForeverBar
    if not bar then return end
    local count = bar:GetNumChildren()
    if bar ~= indexedBar or count ~= childCount then
        wipe(buttons)
        for _, button in ipairs({ bar:GetChildren() }) do
            local t = button.totem
            if t and t.name and button.GetAttribute then buttons[t.name] = button end
        end
        indexedBar, childCount = bar, count
    end
    return bar
end

local function OffCooldown(id)
    local cd = C_Spell.GetSpellCooldown(id)
    return Readable(cd) and public(cd.isEnabled) and cd.isEnabled == true
        and public(cd.isActive) and cd.isActive == false
end

local function Clickable(name)
    local b = buttons[name]
    if not b or not b:IsVisible() or b.totem.name ~= name then return end
    local kind, macro = b:GetAttribute("type1"), b:GetAttribute("macrotext1")
    if not public(kind) or kind ~= "macro" or not public(macro) or macro ~= "/cast " .. name then return end
    local id = b.totem.id -- highest rank behind the original button
    local known = C_SpellBook.IsSpellInSpellBook(id)
    if not public(known) or not known then return end
    if C_Spell.GetSpellLossOfControlCooldownInfo then
        local control = C_Spell.GetSpellLossOfControlCooldownInfo(id)
        if not Readable(control) or not public(control.isActive) or control.isActive ~= false then return end
    end
    local usable, short = C_Spell.IsSpellUsable(id)
    if public(usable) and usable and public(short) and not short and OffCooldown(id) then return b end
end

local function PlayerReady()
    if GetTime() < settlingUntil or IsMounted() then return false end
    local dead = UnitIsDeadOrGhost("player")
    local cast, channel = UnitCastingInfo("player"), UnitChannelInfo("player")
    return public(dead) and not dead and public(cast) and cast == nil and public(channel) and channel == nil
        and OffCooldown(T.gcd)
end

local function LiveEnemy(unit)
    local exists = UnitExists(unit)
    if not public(exists) or not exists then return false end
    local enemy, dead = UnitCanAttack("player", unit), UnitIsDeadOrGhost(unit)
    return public(enemy) and enemy and public(dead) and not dead
end

local function Refresh()
    local bar = IndexButtons()
    if rules and bar and bar:IsVisible() and PlayerReady() then
        for _, id in ipairs(rules) do
            if not completed[id] then
                local button = Clickable(ns.RuleName(id))
                if button then Mark(button); return end
            end
        end
    end
    HideMark()
end

local ReadTargets, SelectRules
local function RefreshCurrent()
    if partyRetryPending and (ns.RetryParty() or not ns.PartyNeedsRetry()) then SelectRules(); return end
    if not rules then return end
    if not encounter and trackedGUID then
        local guid = UnitGUID(trackedUnit)
        if not public(guid) or guid ~= trackedGUID or not LiveEnemy(trackedUnit) then
            ReadTargets()
            return
        end
    end
    Refresh()
end

local function Context(eligibleDispel)
    if not pve or cleared then return end
    if encounter then return encounterRule, encounterKey or encounter end
    if bossKey then return bossRule, bossKey end
    if targetKey then return targetRule, targetKey end
    if inCombat and (not outdoors or eligibleDispel) then return nil, "combat" end
end

local function ProgressFor(key)
    local progress = progressByKey[key]
    -- Join any casts made before the encounter acquired a public identity with its pre-pull casts.
    local unidentified = encounter and key ~= -1 and progressByKey[-1]
    if unidentified then
        if progress then
            for id in pairs(unidentified.completed) do progress.completed[id] = true end
            for id in pairs(unidentified.observed) do progress.observed[id] = true end
            progress.lastResistance = unidentified.lastResistance or progress.lastResistance
        else
            progress = unidentified
            progressByKey[key] = progress
        end
        progressByKey[-1] = nil
    end
    if not progress then
        -- Outside a pull only the most recent pre-pull recommendation needs to survive.
        if not inCombat and not encounter then wipe(progressByKey) end
        progress = { completed = {}, observed = {} }
        progressByKey[key] = progress
    end
    return progress
end

SelectRules = function()
    local poison, disease, partyBlocked
    if pve and inCombat then
        local requireNPC = outdoors and not (encounter or bossKey or targetKey)
        poison, disease, partyBlocked = ns.PartyDispels(requireNPC)
    end
    local base, key = Context(poison or disease)
    rules, completed = nil, nil
    if key then
        local progress = ProgressFor(key)
        completed = progress.completed
        local observed = progress.observed
        wipe(combined)
        wipe(included)
        local blocked = ns.encounterBlocks[key]
        local pending = false
        local function Add(id)
            if included[id] or (water[id] and included.water) or (air[id] and included.air) then return end
            if (blocked and blocked[id]) or (partyBlocked and partyBlocked[id]) then return end
            if id == T.fire and (completed[T.poison] or completed[T.disease]) then return end
            included[id] = true
            if water[id] then included.water = true end
            if air[id] then included.air = true end
            combined[#combined + 1] = id
            if not completed[id] then pending = true end
        end
        -- Active party dispels take priority over previously observed enemy casts.
        if poison then Add(T.poison) end
        if disease then Add(T.disease) end
        if observed[T.poison] then Add(T.poison) end
        if observed[T.disease] then Add(T.disease) end
        if base then for _, id in ipairs(base) do Add(id) end end
        for _, id in ipairs(order) do
            if observed[id] and (not ns.changingSchool[key] or not resistance[id] or id == progress.lastResistance) then
                Add(id)
            end
        end
        if pending then rules = combined end
    end
    partyRetryPending = pve and inCombat and not cleared and ns.PartyNeedsRetry()
    if rules or partyRetryPending then
        if not ticker then ticker = C_Timer.NewTicker(0.20, RefreshCurrent) end
    elseif ticker then
        ticker:Cancel()
        ticker = nil
    end
    if rules then Refresh() else HideMark() end
end

local function CreatureRule(unit)
    if not pve or not LiveEnemy(unit) then return end
    local player = UnitIsPlayer(unit)
    if not public(player) or player then return end
    if UnitPlayerControlled then
        local controlled = UnitPlayerControlled(unit)
        if not public(controlled) or controlled then return end
    end
    local guid = UnitGUID(unit)
    if not public(guid, "string") then return end
    local id = tonumber(guid:match("^Creature%-%d+%-%d+%-%d+%-%d+%-(%d+)%-"))
    if not id then return end
    local entry = area and area.creatures[id]
    if type(entry) == "number" then return area.encounters[entry], entry, guid end
    local specific = entry or (outdoors and ns.world[id])
    if not specific and not ns.instanceBoss[id] then specific = ns.creatureRules[id] end
    return specific, guid, guid
end

ReadTargets = function()
    targetUnit = "target"
    targetRule, targetKey, trackedGUID = CreatureRule("target")
    if pve and inCombat and not targetKey and UnitCanAssist then
        local friendly = UnitCanAssist("player", "target")
        if public(friendly) and friendly then
            targetUnit = "targettarget"
            targetRule, targetKey, trackedGUID = CreatureRule(targetUnit)
        end
    end
    trackedUnit = targetUnit
    bossRule, bossKey = nil, nil
    if pve and not outdoors then
        for i = 1, MAX_BOSS_FRAMES or 5 do
            local unit = "boss" .. i
            local candidate, key, guid = CreatureRule(unit)
            local mapped = type(key) == "number"
            if candidate and mapped then
                bossRule, bossKey, trackedUnit, trackedGUID = candidate, key, unit, guid
                break
            end
            if key and not bossRule and (candidate or not bossKey or (mapped and type(bossKey) ~= "number")) then
                bossRule, bossKey, trackedUnit, trackedGUID = candidate, key, unit, guid
            end
        end
    end
    if encounter == -1 then
        if type(bossKey) == "number" then
            encounterRule, encounterKey = bossRule, bossKey
        elseif encounterKey == -1 or type(encounterKey) == "string" then
            if ns.encounterBlocks[targetKey] then encounterRule, encounterKey = targetRule, targetKey
            elseif bossRule then encounterRule, encounterKey = bossRule, bossKey end
        end
    elseif encounter and not encounterRule and bossRule and (encounter == bossKey or type(bossKey) == "string") then
        encounterRule, encounterKey = bossRule, bossKey
    end
    SelectRules()
end

local function ClearTargets()
    encounter, encounterRule, bossRule, targetRule = nil, nil, nil, nil
    encounterKey, targetKey, bossKey = nil, nil, nil
    trackedUnit, trackedGUID = nil, nil
end

local function SetCombat(active)
    if inCombat and not active and not encounter then wipe(progressByKey) end
    inCombat = active
end

local function AfterRestrictionChange()
    auraRescanPending = false
    if pve and inCombat and ns.ScanParty(true) then SelectRules() end
end

local function EnterArea(reset)
    local _, kind, _, _, _, _, _, map = GetInstanceInfo()
    if not public(map) then map = nil end
    if not public(kind) then kind = nil end
    local newArea = reset or map ~= instanceID
    if newArea then
        encounter, encounterRule, encounterKey = nil, nil, nil
        wipe(progressByKey)
        cleared, settlingUntil = false, 0
    end
    instanceID, outdoors = map, kind == "none"
    pve = outdoors or kind == "party" or kind == "raid" or kind == "scenario"
    area = (kind == "party" or kind == "raid") and ns.instances[map] or nil
    local combat = UnitAffectingCombat and UnitAffectingCombat("player")
    SetCombat(public(combat) and combat == true)
    ns.PartyChanged(newArea)
    if pve and inCombat then ns.ScanParty() end
    ReadTargets()
end

local function IsEncounterBoss(unit)
    if not encounter or not UnitIsUnit then return false end
    for i = 1, MAX_BOSS_FRAMES or 5 do
        local same = UnitIsUnit(unit, "boss" .. i)
        if public(same) and same then return true end
    end
    return false
end

local function EnemyCast(unit, spell)
    if not pve or cleared or not (inCombat or encounter) or not public(spell) then return end
    local bossUnit = type(unit) == "string" and unit:match("^boss%d+$")
    if unit ~= "target" and unit ~= "targettarget" and not bossUnit then return end
    local options = ns.castRules[spell]
    if not options then return end
    local _, source, guid = CreatureRule(unit)
    if not source then return end
    -- A tank's new target can begin a cast before UNIT_TARGET is dispatched.
    if not encounter and (unit ~= trackedUnit or guid ~= trackedGUID) then ReadTargets() end
    if unit ~= targetUnit and not bossUnit then return end
    local _, key = Context()
    if not key then return end
    if source ~= key and not (encounter and bossUnit) and not IsEncounterBoss(unit) then return end
    local progress = ProgressFor(key)
    for _, id in ipairs(options) do
        if resistance[id] then progress.lastResistance = id end
        progress.observed[id] = true
    end
    SelectRules()
end

local LOGIN_EVENTS = {
    "PLAYER_ENTERING_WORLD", "PLAYER_LEAVING_WORLD", "ZONE_CHANGED_NEW_AREA", "PLAYER_TARGET_CHANGED",
    "INSTANCE_ENCOUNTER_ENGAGE_UNIT", "ENCOUNTER_START", "ENCOUNTER_END",
    "PLAYER_REGEN_ENABLED", "PLAYER_REGEN_DISABLED", "SPELLS_CHANGED", "PLAYER_DEAD", "PLAYER_ALIVE",
    "SPELL_UPDATE_COOLDOWN", "SPELL_UPDATE_USABLE", "GROUP_ROSTER_UPDATE", "UNIT_AURA", "ADDON_RESTRICTION_STATE_CHANGED",
    "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_CHANNEL_START", "UNIT_SPELLCAST_SUCCEEDED",
}

local function OnCombatOrRoster(combatState)
    if combatState ~= nil then SetCombat(combatState) end
    ns.PartyChanged(combatState ~= nil)
    if pve and inCombat then ns.ScanParty() end
    ReadTargets()
end

local function OnCastStart(unit, _, spell)
    if not public(unit) then return end
    if unit == "player" then HideMark() else EnemyCast(unit, spell) end
end

local handlers = {
    PLAYER_LOGIN = function()
        if select(2, UnitClass("player")) ~= "SHAMAN" then return end
        for _, name in ipairs(LOGIN_EVENTS) do events:RegisterEvent(name) end
        events:RegisterUnitEvent("UNIT_FLAGS", "target", "targettarget")
        events:RegisterUnitEvent("UNIT_TARGET", "target")
    end,
    PLAYER_LEAVING_WORLD = function()
        area, outdoors, pve, inCombat = nil, false, false, false
        ClearTargets()
        wipe(progressByKey)
        SelectRules()
    end,
    PLAYER_ENTERING_WORLD = function() EnterArea(true) end,
    ZONE_CHANGED_NEW_AREA = function() EnterArea(false) end,
    PLAYER_TARGET_CHANGED = ReadTargets,
    INSTANCE_ENCOUNTER_ENGAGE_UNIT = ReadTargets,
    UNIT_TARGET = function()
        if pve and inCombat and targetUnit == "targettarget" then ReadTargets() end
    end,
    PLAYER_REGEN_DISABLED = function() OnCombatOrRoster(true) end,
    PLAYER_REGEN_ENABLED = function() OnCombatOrRoster(false) end,
    GROUP_ROSTER_UPDATE = function() OnCombatOrRoster(nil) end,
    UNIT_AURA = function(unit, update)
        if pve and inCombat and ns.ReadPartyAura(unit, update) then SelectRules() end
    end,
    ADDON_RESTRICTION_STATE_CHANGED = function()
        -- Activation is announced before the client enforces the new restriction.
        if pve and not auraRescanPending then
            auraRescanPending = true
            C_Timer.After(0, AfterRestrictionChange)
        end
    end,
    UNIT_FLAGS = function()
        if targetKey and not LiveEnemy(targetUnit) then ReadTargets() end
    end,
    ENCOUNTER_START = function(first)
        encounter = public(first) and first or -1
        encounterKey = encounter
        -- The pre-pull boss may already have become unreadable when the encounter starts.
        if encounter == -1 then
            if type(bossKey) == "number" then encounterKey = bossKey
            elseif ns.encounterBlocks[targetKey] then encounterKey = targetKey end
        end
        encounterRule = area and area.encounters[encounterKey]
        ReadTargets()
    end,
    ENCOUNTER_END = function(first, _, _, _, success)
        if encounter and encounter ~= -1 and public(first) and first and first ~= encounter then return end
        local ended = public(first) and first or encounterKey
        if area and area.finalEncounter and ended and area.finalEncounter == ended
            and public(success) and success == 1 then cleared = true end
        if inCombat then
            if encounter then progressByKey[encounter] = nil end
            if encounterKey then progressByKey[encounterKey] = nil end
        else
            wipe(progressByKey)
        end
        ClearTargets()
        if pve and inCombat and not cleared then ns.ScanParty() end
        SelectRules()
    end,
    UNIT_SPELLCAST_START = OnCastStart,
    UNIT_SPELLCAST_CHANNEL_START = OnCastStart,
    UNIT_SPELLCAST_SUCCEEDED = function(unit, _, spell)
        if not public(unit) then return end
        if unit ~= "player" then EnemyCast(unit, spell); return end
        local recall = public(spell) and spell == T.recall
        if recall then
            for _, progress in pairs(progressByKey) do wipe(progress.completed) end
        end
        if recall or ns.RecordCast(spell, rules, completed) then
            settlingUntil = GetTime() + 0.65
            SelectRules()
        elseif rules then RefreshCurrent() end
    end,
    SPELLS_CHANGED = function()
        childCount = nil
        IndexButtons()
        if rules then RefreshCurrent() end
    end,
}

events:RegisterEvent("PLAYER_LOGIN")
events:SetScript("OnEvent", function(_, event, ...)
    local handler = handlers[event]
    if handler then handler(...)
    elseif rules then RefreshCurrent() end
end)
