local _, ns = ...
local public = ns.Public
local events = CreateFrame("Frame")
local marked, ticker
local overlays = {}
local buttons = {}
local indexedBar, childCount
local area, outdoors, pve, inCombat, instanceID, encounter, cleared
local targetRule, bossRule, encounterRule, rules
local targetKey, bossKey, encounterKey
local targetUnit = "target"
local progressByKey = {}
local completed
local combined, included = {}, {}
local order = { 8143, 8166, 8170, 8184, 8181, 10595, 8177 }
local water = { [8166] = true, [8170] = true, [8184] = true }
local air = { [10595] = true, [8177] = true }
local resistance = { [8184] = true, [8181] = true, [10595] = true }
local settlingUntil = 0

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
            if t and t.name and button.GetAttribute then
                buttons[t.name] = button
            end
        end
        indexedBar, childCount = bar, count
    end
    return bar
end

local function OffCooldown(id)
    local cd = C_Spell.GetSpellCooldown(id)
    return public(cd) and cd and public(cd.isEnabled) and cd.isEnabled == true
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
        if not public(control) or not control or not public(control.isActive) or control.isActive ~= false then return end
    end
    local usable, short = C_Spell.IsSpellUsable(id)
    if public(usable) and usable and public(short) and not short and OffCooldown(id) then return b end
end

local function PlayerReady()
    if GetTime() < settlingUntil or IsMounted() then return false end
    local dead = UnitIsDeadOrGhost("player")
    local cast, channel = UnitCastingInfo("player"), UnitChannelInfo("player")
    return public(dead) and not dead and public(cast) and cast == nil and public(channel) and channel == nil
        and OffCooldown(61304)
end

local function LiveEnemy(unit)
    local exists = UnitExists(unit)
    if not public(exists) or not exists then return false end
    local enemy, dead = UnitCanAttack("player", unit), UnitIsDeadOrGhost(unit)
    return public(enemy) and enemy and public(dead) and not dead
end

local SelectRules
local function Refresh()
    if not encounter and not bossKey and targetKey and not LiveEnemy(targetUnit) then
        targetRule, targetKey = nil, nil
        SelectRules()
        return
    end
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
    local poison, disease, unsafePoison, unsafeDisease, unsafeSleep
    if pve and inCombat then
        local requireNPC = outdoors and not (encounter or bossKey or targetKey)
        poison, disease, unsafePoison, unsafeDisease, unsafeSleep = ns.PartyDispels(requireNPC)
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
            if included[id] or (water[id] and included.water) or (air[id] and included.air) or (blocked and blocked[id]) then return end
            if (id == 8166 and unsafePoison) or (id == 8143 and unsafeSleep) or (id == 8170 and unsafeDisease) then return end
            if id == 8184 and (completed[8166] or completed[8170]) then return end
            included[id] = true
            if water[id] then included.water = true end
            if air[id] then included.air = true end
            combined[#combined + 1] = id
            if not completed[id] then pending = true end
        end
        if poison then Add(8166) end
        if disease then Add(8170) end
        if observed[8166] then Add(8166) end
        if observed[8170] then Add(8170) end
        if base then for _, id in ipairs(base) do Add(id) end end
        for _, id in ipairs(order) do
            if observed[id] and (not ns.changingSchool[key] or not resistance[id] or id == progress.lastResistance) then Add(id) end
        end
        if pending then rules = combined end
    end
    if rules then
        if not ticker then ticker = C_Timer.NewTicker(0.20, Refresh) end
        Refresh()
    else
        if ticker then ticker:Cancel(); ticker = nil end
        HideMark()
    end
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
    if not public(guid) or type(guid) ~= "string" then return end
    local id = guid:match("^Creature%-%d+%-%d+%-%d+%-%d+%-(%d+)%-")
    id = tonumber(id)
    if not id then return end
    local entry = area and area.creatures[id]
    if type(entry) == "number" then return area.encounters[entry], entry end
    local specific = entry or (outdoors and ns.world[id])
    if not specific and not ns.instanceBoss[id] then specific = ns.creatureRules[id] end
    return specific, guid
end

local function ReadTargets()
    targetUnit = "target"
    targetRule, targetKey = CreatureRule("target")
    if pve and inCombat and not targetKey and UnitCanAssist then
        local friendly = UnitCanAssist("player", "target")
        if public(friendly) and friendly then
            targetUnit = "targettarget"
            targetRule, targetKey = CreatureRule(targetUnit)
        end
    end
    bossRule, bossKey = nil, nil
    if pve and not outdoors then
        for i = 1, MAX_BOSS_FRAMES or 5 do
            local candidate, key = CreatureRule("boss" .. i)
            if candidate and type(key) == "number" then bossRule, bossKey = candidate, key; break end
            if not bossRule then
                if candidate then bossRule, bossKey = candidate, key
                elseif not bossKey or (type(key) == "number" and type(bossKey) ~= "number") then bossKey = key end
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

local function SetCombat(active)
    if inCombat and not active and not encounter then wipe(progressByKey) end
    inCombat = active
end

local function EnterArea(reset)
    local _, kind, _, _, _, _, _, map = GetInstanceInfo()
    if not public(map) then map = nil end
    if not public(kind) then kind = nil end
    if reset or map ~= instanceID then
        encounter, encounterRule, encounterKey = nil, nil, nil
        wipe(progressByKey)
        cleared, settlingUntil = false, 0
    end
    instanceID, outdoors = map, kind == "none"
    pve = outdoors or kind == "party" or kind == "raid" or kind == "scenario"
    area = (kind == "party" or kind == "raid") and ns.instances[map] or nil
    local combat = UnitAffectingCombat and UnitAffectingCombat("player")
    SetCombat(public(combat) and combat == true)
    ns.PartyChanged()
    if pve and inCombat then ns.ScanParty() end
    ReadTargets()
end

local function EnemyCast(unit, spell)
    if not pve or cleared or not (inCombat or encounter) or not public(spell) then return end
    local bossUnit = type(unit) == "string" and unit:match("^boss%d+$")
    if unit ~= targetUnit and not bossUnit then return end
    local options = ns.castRules[spell]
    if not options then return end
    local _, source = CreatureRule(unit)
    if not source then return end
    local _, key = Context()
    if not key then return end
    if source ~= key and not (encounter and bossUnit) then
        if not encounter or not UnitIsUnit then return end
        local matched = false
        for i = 1, MAX_BOSS_FRAMES or 5 do
            local same = UnitIsUnit(unit, "boss" .. i)
            if public(same) and same then matched = true; break end
        end
        if not matched then return end
    end
    local progress = ProgressFor(key)
    for _, id in ipairs(options) do
        if resistance[id] then progress.lastResistance = id end
        progress.observed[id] = true
    end
    SelectRules()
end

events:RegisterEvent("PLAYER_LOGIN")
events:SetScript("OnEvent", function(self, event, ...)
    local first = ...
    if event == "PLAYER_LOGIN" then
        if select(2, UnitClass("player")) ~= "SHAMAN" then return end
        for _, name in ipairs({
            "PLAYER_ENTERING_WORLD", "PLAYER_LEAVING_WORLD", "ZONE_CHANGED_NEW_AREA", "PLAYER_TARGET_CHANGED",
            "INSTANCE_ENCOUNTER_ENGAGE_UNIT", "ENCOUNTER_START", "ENCOUNTER_END",
            "PLAYER_REGEN_ENABLED", "PLAYER_REGEN_DISABLED", "SPELLS_CHANGED", "PLAYER_DEAD", "PLAYER_ALIVE",
            "SPELL_UPDATE_COOLDOWN", "SPELL_UPDATE_USABLE", "GROUP_ROSTER_UPDATE", "UNIT_AURA",
            "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_CHANNEL_START", "UNIT_SPELLCAST_SUCCEEDED",
        }) do self:RegisterEvent(name) end
        self:RegisterUnitEvent("UNIT_FLAGS", "target", "targettarget")
        self:RegisterUnitEvent("UNIT_TARGET", "target")
    elseif event == "PLAYER_LEAVING_WORLD" then
        area, outdoors, encounter, encounterRule, targetRule, bossRule = nil, false, nil, nil, nil, nil
        pve, inCombat = false, false
        encounterKey, targetKey, bossKey = nil, nil, nil
        wipe(progressByKey)
        SelectRules()
    elseif event == "PLAYER_ENTERING_WORLD" or event == "ZONE_CHANGED_NEW_AREA" then
        EnterArea(event == "PLAYER_ENTERING_WORLD")
    elseif event == "PLAYER_TARGET_CHANGED" or event == "INSTANCE_ENCOUNTER_ENGAGE_UNIT" then
        ReadTargets()
    elseif event == "UNIT_TARGET" then
        if pve and inCombat and targetUnit == "targettarget" then ReadTargets() end
    elseif event == "PLAYER_REGEN_ENABLED" or event == "PLAYER_REGEN_DISABLED" or event == "GROUP_ROSTER_UPDATE" then
        if event ~= "GROUP_ROSTER_UPDATE" then SetCombat(event == "PLAYER_REGEN_DISABLED") end
        ns.PartyChanged()
        if pve and inCombat then ns.ScanParty() end
        ReadTargets()
    elseif event == "UNIT_AURA" then
        if pve and inCombat and ns.ReadPartyAura(first, select(2, ...)) then SelectRules() end
    elseif event == "UNIT_FLAGS" then
        if targetKey and not LiveEnemy(targetUnit) then ReadTargets() end
    elseif event == "ENCOUNTER_START" then
        encounter = public(first) and first or -1
        encounterKey = encounter
        -- The pre-pull boss may already have become unreadable when the encounter starts.
        if encounter == -1 then
            if type(bossKey) == "number" then encounterKey = bossKey
            elseif ns.encounterBlocks[targetKey] then encounterKey = targetKey end
        end
        encounterRule = area and area.encounters[encounterKey]
        ReadTargets()
    elseif event == "ENCOUNTER_END" then
        local success = select(5, ...)
        if encounter and encounter ~= -1 and public(first) and first and first ~= encounter then return end
        if area and area.finalEncounter and public(first) and area.finalEncounter == first
            and public(success) and success == 1 then cleared = true end
        if inCombat then
            if encounter then progressByKey[encounter] = nil end
            if encounterKey then progressByKey[encounterKey] = nil end
        else
            wipe(progressByKey)
        end
        encounter, encounterRule, bossRule, targetRule = nil, nil, nil, nil
        encounterKey, targetKey, bossKey = nil, nil, nil
        ns.PartyChanged()
        SelectRules()
    elseif event:match("^UNIT_SPELLCAST") and not public(first) then
        return
    elseif event:match("^UNIT_SPELLCAST") and first ~= "player" then
        EnemyCast(first, select(3, ...))
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        local spell = select(3, ...)
        settlingUntil = GetTime() + 0.65
        if public(spell) and spell == 36936 then -- Totemic Recall
            for _, progress in pairs(progressByKey) do wipe(progress.completed) end
            SelectRules()
        elseif ns.RecordCast(spell, rules, completed) then SelectRules() end
        HideMark()
    elseif event == "UNIT_SPELLCAST_START" or event == "UNIT_SPELLCAST_CHANNEL_START" then
        HideMark()
    elseif event == "SPELLS_CHANGED" then
        childCount = nil
        IndexButtons()
        if rules then Refresh() end
    elseif rules then
        Refresh()
    end
end)
