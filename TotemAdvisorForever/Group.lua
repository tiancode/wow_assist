local _, ns = ...
local public = ns.Public
local units, effects = {}, {}
local PRESENT, FROM_NPC = 1, 2

-- A cleansing pulse affects the shaman's own party, including in a raid.
function ns.PartyChanged()
    wipe(units)
    wipe(effects)
    units.player = true
    local raid = IsInRaid and IsInRaid()
    if not public(raid) then return end
    if raid then
        local mine = UnitInRaid("player")
        if not public(mine) or type(mine) ~= "number" then return end
        local subgroup = select(3, GetRaidRosterInfo(mine))
        if not public(subgroup) or not subgroup then return end
        local count = GetNumGroupMembers()
        if not public(count) or type(count) ~= "number" then return end
        for i = 1, count do
            local group = select(3, GetRaidRosterInfo(i))
            if i ~= mine and public(group) and group == subgroup then units["raid" .. i] = true end
        end
    else
        for i = 1, 4 do units["party" .. i] = true end
    end
end

local function Readable(value)
    return public(value) and type(value) == "table" and (not canaccesstable or canaccesstable(value))
end

local function EmptyList(list)
    return public(list) and (list == nil or (Readable(list) and next(list) == nil))
end

-- A purely beneficial addition cannot change a previously scanned harmful aura.
local function HelpfulOnly(update)
    if not Readable(update) or not public(update.isFullUpdate) or update.isFullUpdate then return false end
    local added, removed, updated = update.addedAuras, update.removedAuraInstanceIDs, update.updatedAuraInstanceIDs
    if not Readable(added) or not EmptyList(removed) or not EmptyList(updated) then return false end
    for _, aura in ipairs(added) do
        if not Readable(aura) or not public(aura.isHelpful) or not aura.isHelpful then return false end
    end
    return true
end

function ns.ReadPartyAura(unit, update)
    if not public(unit) or not units[unit] then return false end
    if HelpfulOnly(update) then return false end
    local get = C_UnitAuras and C_UnitAuras.GetAuraDataByIndex
    local exists, dead = UnitExists(unit), UnitIsDeadOrGhost(unit)
    local poison, disease = 0, 0
    local unsafePoison, unsafeDisease, unsafeSleep = false, false, false
    if get and public(exists) and exists and public(dead) and not dead then
        local index = 1
        while true do
            local aura = get(unit, index, "HARMFUL")
            if not Readable(aura) then break end
            local id, kind, source = aura.spellId, aura.dispelName, aura.sourceUnit
            if public(id) and type(id) == "number" and id > 0 then
                if ns.unsafeDispel[id] == 8166 then
                    unsafePoison = true
                    if id == 26180 then unsafeSleep = true end
                elseif ns.unsafeDispel[id] == 8170 then unsafeDisease = true
                elseif public(kind) and (kind == "Poison" or kind == "Disease") then
                    local controlled, guid
                    if public(source) and type(source) == "string" then
                        controlled = UnitPlayerControlled and UnitPlayerControlled(source)
                        guid = UnitGUID(source)
                    end
                    if public(controlled) and not controlled then
                        local sourceLevel = PRESENT
                        if public(guid) and type(guid) == "string" and guid:match("^Creature%-") then sourceLevel = FROM_NPC end
                        if kind == "Poison" then poison = math.max(poison, sourceLevel)
                        else disease = math.max(disease, sourceLevel) end
                    end
                end
            end
            index = index + 1
        end
    end
    local old = effects[unit]
    if poison == 0 and disease == 0 and not unsafePoison and not unsafeDisease then
        effects[unit] = nil
        return old ~= nil
    end
    if old and old.poison == poison and old.disease == disease and old.unsafePoison == unsafePoison
        and old.unsafeDisease == unsafeDisease and old.unsafeSleep == unsafeSleep then return false end
    effects[unit] = { poison = poison, disease = disease, unsafePoison = unsafePoison,
        unsafeDisease = unsafeDisease, unsafeSleep = unsafeSleep }
    return true
end

function ns.ScanParty()
    for unit in pairs(units) do ns.ReadPartyAura(unit) end
end

function ns.PartyDispels(requireNPC)
    local minimum = requireNPC and FROM_NPC or PRESENT
    local poison, disease, unsafePoison, unsafeDisease, unsafeSleep = false, false, false, false, false
    for _, member in pairs(effects) do
        poison = poison or member.poison >= minimum
        disease = disease or member.disease >= minimum
        unsafePoison = unsafePoison or member.unsafePoison
        unsafeDisease = unsafeDisease or member.unsafeDisease
        unsafeSleep = unsafeSleep or member.unsafeSleep
    end
    return poison, disease, unsafePoison, unsafeDisease, unsafeSleep
end
