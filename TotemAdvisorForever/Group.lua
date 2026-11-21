local _, ns = ...
local public, Readable = ns.Public, ns.Readable
local units, nextUnits, byGUID, provisional, provisionalByGUID = {}, {}, {}, {}, {}
local scratchVeto, partyBlocked, dueUnits = {}, {}, {}
local aurasReadable, rosterRetryAt
local PRESENT, FROM_NPC = 1, 2
local ROSTER_RETRY, FULL_UPDATE_RETRY = .5, 2
local rosterRetryDelay = ROSTER_RETRY
local fullUpdate = { isFullUpdate = true }

local function MemberGUID(unit)
    local guid = unit == "player" and "player" or UnitGUID(unit)
    if public(guid, "string") then return guid end
end

local function CopyVeto(dst, src)
    if not src then return dst end
    dst = dst or {}
    for totem in pairs(src) do dst[totem] = true end
    return dst
end

local function SameVeto(a, b)
    if a then
        for totem in pairs(a) do if not (b and b[totem]) then return false end end
    end
    if b then
        for totem in pairs(b) do if not (a and a[totem]) then return false end end
    end
    return true
end

local function MemberFor(unit, guid)
    local known = guid and (provisionalByGUID[guid] or byGUID[guid])
    local slot = provisional[unit] or units[unit]
    local uncertain = slot and slot.effects and slot.effects.veto
    if guid and slot and (slot.guid or (slot.vetoGUID and slot.vetoGUID ~= guid)) then uncertain = nil end
    if known and known.guid and not uncertain then return known end

    local member = { guid = guid }
    local previous = known or (not guid and slot)
    if previous then member.retryAt, member.fullPending = previous.retryAt, previous.fullPending end
    -- A veto follows its known owner. A danger first seen on an anonymous slot needs a fresh scan.
    local veto = CopyVeto(CopyVeto(nil, known and known.effects and known.effects.veto), uncertain)
    if veto then
        member.vetoGUID = guid or (slot and slot.vetoGUID)
        member.effects = { poison = 0, disease = 0, veto = veto }
    end
    return member
end

local function ProvisionalFor(unit, guid)
    local arriving = provisional[unit]
    if arriving and arriving.guid == guid and (not guid or arriving == provisionalByGUID[guid]) then
        return arriving
    end
    arriving = MemberFor(unit, guid)
    provisional[unit] = arriving
    if guid then
        provisionalByGUID[guid] = arriving
        byGUID[guid] = arriving
    end
    return arriving
end

local function ValidSubgroup(group)
    return public(group, "number") and group >= 1 and group <= 8
end

local function CollectParty()
    nextUnits.player = MemberFor("player", "player")
    local raid = false
    if IsInRaid then
        raid = IsInRaid()
        if not public(raid, "boolean") then return false end
    end
    if raid then
        local mine, count = UnitInRaid("player"), GetNumGroupMembers()
        if not public(mine, "number") or not public(count, "number")
            or mine < 1 or mine > count or count > 40 then return false end
        local subgroup = select(3, GetRaidRosterInfo(mine))
        if not ValidSubgroup(subgroup) then return false end
        local size, missingGroup = 1, false
        for i = 1, count do
            if i ~= mine then
                local group = select(3, GetRaidRosterInfo(i))
                if not ValidSubgroup(group) then
                    missingGroup = true
                elseif group == subgroup then
                    size = size + 1
                    if size > 5 then return false end
                    local unit = "raid" .. i
                    nextUnits[unit] = MemberFor(unit, MemberGUID(unit))
                end
            end
        end
        -- Four confirmed teammates fill the subgroup even if another row is unavailable.
        return not missingGroup or size == 5
    end
    for i = 1, 4 do
        local unit = "party" .. i
        nextUnits[unit] = MemberFor(unit, MemberGUID(unit))
    end
    return true
end

local function IndexMembers(members)
    for _, member in pairs(members) do
        if member.guid then byGUID[member.guid] = member
        elseif member.vetoGUID and not byGUID[member.vetoGUID] then byGUID[member.vetoGUID] = member end
    end
end

-- Commit all subgroup slots together so a missing row cannot remove a known dispel exception.
function ns.PartyChanged(reset)
    if reset then
        wipe(units)
        wipe(provisional)
        wipe(provisionalByGUID)
        rosterRetryAt, rosterRetryDelay = nil, ROSTER_RETRY
    end
    wipe(nextUnits)
    wipe(byGUID)
    IndexMembers(units)
    IndexMembers(provisional)
    IndexMembers(provisionalByGUID)
    if not CollectParty() then
        local now = GetTime()
        if not rosterRetryAt or now >= rosterRetryAt then
            rosterRetryAt = now + rosterRetryDelay
            rosterRetryDelay = math.min(2, rosterRetryDelay * 2)
        end
        return false
    end
    rosterRetryAt, rosterRetryDelay = nil, ROSTER_RETRY
    units, nextUnits = nextUnits, units
    wipe(provisional)
    wipe(provisionalByGUID)
    return true
end

local function AuraQueryIsPublic(predicate, ...)
    -- A client with secret values needs an explicit public result before enumeration.
    if not predicate then return not issecretvalue end
    local ok, secret = pcall(predicate, ...)
    return ok and public(secret) and secret == false
end

local function CanScanAuras()
    return C_UnitAuras ~= nil and C_UnitAuras.GetAuraDataByIndex ~= nil
        and AuraQueryIsPublic(C_Secrets and C_Secrets.ShouldAurasBeSecret)
end

local function EmptyList(list)
    return public(list) and (list == nil or (Readable(list) and next(list) == nil))
end

local function IsFullUpdate(update)
    return Readable(update) and public(update.isFullUpdate) and update.isFullUpdate == true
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

local function AuraSourceLevel(source)
    if not public(source, "string") then return PRESENT end
    local controlled = UnitPlayerControlled and UnitPlayerControlled(source)
    if not public(controlled) or controlled then return 0 end
    local guid = UnitGUID(source)
    if public(guid, "string") and guid:match("^Creature%-") then return FROM_NPC end
    return PRESENT
end

local function ScanHarmfulAuras(unit, member, retryAt)
    local poison, disease, complete = 0, 0, true
    local checkIndex = C_Secrets and C_Secrets.ShouldUnitAuraIndexBeSecret
    local index = 1
    while true do
        if not AuraQueryIsPublic(checkIndex, unit, index, "HARMFUL") then return poison, disease, false end
        local ok, aura = pcall(C_UnitAuras.GetAuraDataByIndex, unit, index, "HARMFUL")
        if not ok then
            -- Allow the next full update, then space out further rejections from the same unit.
            member.retryAt = GetTime() + (retryAt and FULL_UPDATE_RETRY or 0)
            return poison, disease, false
        end
        if not Readable(aura) then
            return poison, disease, complete and public(aura) and aura == nil
        end
        local id, kind = aura.spellId, aura.dispelName
        if public(id, "number") and id > 0 then
            local blocked = ns.unsafeDispel[id]
            if blocked then
                CopyVeto(scratchVeto, blocked)
            elseif public(kind) and (kind == "Poison" or kind == "Disease") then
                local level = AuraSourceLevel(aura.sourceUnit)
                if kind == "Poison" then poison = math.max(poison, level)
                else disease = math.max(disease, level) end
            end
        else
            complete = false
        end
        index = index + 1
    end
end

local function ReadMember(unit, member, update, readable)
    local retryAt = member.retryAt
    if readable and retryAt then
        if not IsFullUpdate(update) then return false end
        if GetTime() < retryAt then
            local queued = member.fullPending
            member.fullPending = true
            return not queued
        end
        member.retryAt, member.fullPending = nil, nil
    end
    if readable and HelpfulOnly(update) then return false end

    local exists, dead = readable and UnitExists(unit), readable and UnitIsDeadOrGhost(unit)
    local complete = readable and public(exists) and public(dead)
    local poison, disease = 0, 0
    wipe(scratchVeto)
    if complete and exists and not dead then
        poison, disease, complete = ScanHarmfulAuras(unit, member, retryAt)
    end

    local old = member.effects
    if next(scratchVeto) ~= nil then member.vetoGUID = member.guid
    elseif complete then member.vetoGUID = nil end
    if not complete then
        -- Only a complete scan can recommend a dispel or confirm a dangerous aura has gone.
        poison, disease = 0, 0
        CopyVeto(scratchVeto, old and old.veto)
    end

    local hasVeto = next(scratchVeto) ~= nil
    if poison == 0 and disease == 0 and not hasVeto then
        member.effects = nil
        return old ~= nil
    end
    if old and old.poison == poison and old.disease == disease and SameVeto(old.veto, scratchVeto) then
        return false
    end
    member.effects = { poison = poison, disease = disease, veto = hasVeto and CopyVeto(nil, scratchVeto) or nil }
    return true
end

local function RescanParty(readable, retryDenied, fullUnit)
    retryDenied = retryDenied or readable ~= aurasReadable
    aurasReadable = readable
    local changed = false
    for unit, member in pairs(units) do
        if retryDenied then member.retryAt, member.fullPending = nil, nil end
        if ReadMember(unit, member, unit == fullUnit and fullUpdate or nil, readable) then changed = true end
    end
    return changed
end

function ns.ScanParty(retryDenied)
    if rosterRetryAt then
        if retryDenied then aurasReadable = nil end
        return false
    end
    return RescanParty(CanScanAuras(), retryDenied)
end

local function RetryRoster(fullUnit)
    if GetTime() < rosterRetryAt or not ns.PartyChanged() then return false end
    RescanParty(CanScanAuras(), false, fullUnit)
    return true
end

function ns.ReadPartyAura(unit, update)
    local publicUnit = public(unit)
    if rosterRetryAt and RetryRoster(publicUnit and IsFullUpdate(update) and unit or nil) then return true end
    local member = publicUnit and units[unit]
    if publicUnit and not member then return false end
    local readable = CanScanAuras()
    local active = member and (provisional[unit] or member)
    if active and unit ~= "player" and (readable or active.effects or active.retryAt) then
        local guid = MemberGUID(unit)
        if guid ~= member.guid then
            local wasPending = rosterRetryAt ~= nil
            if not wasPending and ns.PartyChanged() then
                RescanParty(readable, false, IsFullUpdate(update) and unit or nil)
                return true
            end
            -- This known slot changed before the roster was ready. Bind its evidence to the new occupant.
            ReadMember(unit, ProvisionalFor(unit, guid), update, readable)
            return not wasPending
        end
        if rosterRetryAt and (provisional[unit] or (guid and provisionalByGUID[guid])) then
            ReadMember(unit, ProvisionalFor(unit, guid), update, readable)
            return false
        end
    end
    if rosterRetryAt then
        if member then ReadMember(unit, member, update, readable) end
        return false
    end
    if readable ~= aurasReadable then return RescanParty(readable) end
    if not readable or not publicUnit then return false end
    return ReadMember(unit, member, update, true)
end

function ns.PartyNeedsRetry()
    if rosterRetryAt then return true end
    for _, member in pairs(units) do
        if member.fullPending then return true end
    end
    return false
end

function ns.RetryParty()
    if rosterRetryAt then return RetryRoster() end
    local now = GetTime()
    wipe(dueUnits)
    for unit, member in pairs(units) do
        if member.fullPending and now >= member.retryAt then dueUnits[#dueUnits + 1] = unit end
    end
    -- An identity check can rebuild the roster during a retry. Revalidate each queued slot.
    for _, unit in ipairs(dueUnits) do
        local member = units[unit]
        if member and member.fullPending and now >= member.retryAt then
            member.fullPending = nil
            ns.ReadPartyAura(unit, fullUpdate)
        end
    end
    return #dueUnits > 0
end

function ns.PartyDispels(requireNPC)
    -- Until the shaman's subgroup is known, withhold totems that can remove a party member's aura.
    if rosterRetryAt then return false, false, ns.allDispelBlocks end
    local minimum = requireNPC and FROM_NPC or PRESENT
    local poison, disease = false, false
    wipe(partyBlocked)
    for _, member in pairs(units) do
        local effects = member.effects
        if effects then
            poison = poison or effects.poison >= minimum
            disease = disease or effects.disease >= minimum
            CopyVeto(partyBlocked, effects.veto)
        end
    end
    return poison, disease, partyBlocked
end
