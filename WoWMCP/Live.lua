local _, M = ...
local read, field, public, exposed, list = M.read, M.field, M.public, M.exposed, M.list

local elements = {"火", "土", "水", "风"}
local function totems(now)
    local slots = list()
    for slot, element in ipairs(elements) do
        local entry = {slot=slot, element=element, status="unknown"}
        if GetTotemInfo then
            local ok, have, name, start, duration, _, rate, id = pcall(GetTotemInfo, slot)
            have, name, start, duration = public(have), public(name), public(start), public(duration)
            if ok and have ~= nil then
                entry.status = have and "active" or "empty"
                if have then
                    entry.name, entry.id, entry.duration, entry.mod_rate = name, public(id), duration, public(rate)
                    if now and start and duration and exposed(rate) and (not entry.mod_rate or entry.mod_rate == 1) then
                        entry.remaining = math.max(0, start + duration - now)
                        if entry.remaining == 0 then entry.status = "empty" end
                    end
                end
            end
        end
        slots[#slots+1] = entry
    end
    return slots
end

local function permits(predicate, ...)
    if not predicate then return true end
    return read(predicate, ...) == false
end

local function harmful(unit, checkpoint)
    local entries = list()
    if not C_UnitAuras or not C_UnitAuras.GetAuraDataByIndex then return entries, "unavailable" end
    if not permits(C_Secrets and C_Secrets.ShouldAurasBeSecret) then return entries, "restricted" end
    local index = 1
    while true do
        if not permits(C_Secrets and C_Secrets.ShouldUnitAuraIndexBeSecret, unit, index, "HARMFUL") then
            return entries, "restricted"
        end
        local ok, aura = pcall(C_UnitAuras.GetAuraDataByIndex, unit, index, "HARMFUL")
        if not ok or not exposed(aura) then return entries, "restricted" end
        if not aura then return entries, "ready" end
        local entry = {id=field(aura,"spellId"), name=field(aura,"name"), dispel=field(aura,"dispelName"),
                       stacks=field(aura,"applications"), duration=field(aura,"duration")}
        if not entry.id and not entry.name then return entries, "restricted" end
        entries[#entries+1] = entry
        index = index+1
        if index%8 == 0 then checkpoint() end
    end
end

local function group(checkpoint)
    local raid = read(IsInRaid)
    local party = read(GetNumSubgroupMembers) or math.max(0, (read(GetNumGroupMembers) or 1)-1)
    local count = raid and (read(GetNumGroupMembers) or 0) or party+1
    local result = {kind=raid and "raid" or (party>0 and "party" or "solo"), members=list()}
    for i=1,count do
        local token = raid and ("raid"..i) or (i==1 and "player" or ("party"..(i-1)))
        local member = M.unit(token)
        member.unit, member.role = token, read(UnitGroupRolesAssigned, token)
        member.online, member.dead = read(UnitIsConnected, token), read(UnitIsDeadOrGhost, token)
        local near, checked = read(UnitInRange, token)
        if checked then member.in_range = near end
        member.debuffs, member.debuff_status = harmful(token, checkpoint)
        result.members[#result.members+1] = member
        checkpoint()
    end
    return result
end

local function cooldowns(book, revision, now, checkpoint)
    local api = C_Spell and C_Spell.GetSpellCooldown
    if not book or not api then return {status="unavailable"} end
    local result = {status="ready", revision=revision, groups=list()}
    local seen = {}
    for i, spell in ipairs(book) do
        if not spell.passive and spell.id then
            local cd = read(api, spell.id)
            local active, enabled = field(cd,"isActive"), field(cd,"isEnabled")
            local status
            if enabled == false then status = "disabled"
            elseif active == true then status = "active"
            elseif active == nil or enabled == nil then status = "unknown" end
            -- Ready spells are implicit in this exact revision of the player's book.
            if status then
                local start, duration, rate
                if status == "active" then
                    start, duration, rate = field(cd,"startTime"), field(cd,"duration"), field(cd,"modRate")
                end
                local key = table.concat({status, tostring(start), tostring(duration), tostring(rate)}, "/")
                local item = seen[key]
                if not item then
                    item = {status=status, ids=list(), duration=duration, mod_rate=rate}
                    if status == "active" and start and duration and now and (not rate or rate==1) then
                        item.remaining = math.max(0, start+duration-now)
                    end
                    seen[key], result.groups[#result.groups+1] = item, item
                end
                item.ids[#item.ids+1] = spell.id
            end
        end
        if i%8 == 0 then checkpoint() end
    end
    return result
end

function M.addLive(state, book, bookRevision, checkpoint)
    local now = read(GetTime)
    state.player.mana, state.player.max_mana = read(UnitPower, "player", 0), read(UnitPowerMax, "player", 0)
    local _, class = read(UnitClass, "player")
    if class == "SHAMAN" then state.totems = totems(now) end
    state.group = group(checkpoint)
    state.cooldowns = cooldowns(book, bookRevision, now, checkpoint)
end
