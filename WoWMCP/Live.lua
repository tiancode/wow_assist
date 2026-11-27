local _, M = ...
local read, field, public, exposed, list = M.read, M.field, M.public, M.exposed, M.list

local function round1(v) return math.floor(v * 10 + 0.5) / 10 end
local function indexTable(t, key) return t[key] end
local function readRaw(t, key)
    if not t then return nil, true end
    local ok, v = pcall(indexTable, t, key)
    if not ok then return nil, false end
    return public(v), exposed(v)
end

local elements = {"火", "土", "水", "风"}
local function totems(now)
    local slots = list()
    for slot, element in ipairs(elements) do
        local entry = {slot=slot, element=element, status="unknown"}
        if GetTotemInfo then
            local ok, have, name, start, duration, _, rate, id = pcall(GetTotemInfo, slot)
            have, name, start, duration = public(have), public(name), public(start), public(duration)
            if ok and have ~= nil then
                if not have then
                    entry.status = "empty"
                else
                    local modRate = public(rate)
                    local rem
                    if now and start and duration and exposed(rate) and (not modRate or modRate == 1) then
                        rem = start + duration - now
                    end
                    if rem and rem <= 0 then
                        entry.status = "empty"
                    else
                        entry.status = "active"
                        entry.name, entry.id, entry.duration = name, public(id), duration
                        if modRate ~= nil then entry.mod_rate = modRate end
                        if rem then entry.remaining = round1(math.max(0, rem)) end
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

local function harmful(unit, now, checkpoint, aurasSecret)
    local entries = list()
    if not C_UnitAuras or not C_UnitAuras.GetAuraDataByIndex then return entries, "unavailable" end
    if aurasSecret then return entries, "restricted" end
    local index = 1
    while index <= 40 do
        if not permits(C_Secrets and C_Secrets.ShouldUnitAuraIndexBeSecret, unit, index, "HARMFUL") then
            return entries, "restricted"
        end
        local ok, aura = pcall(C_UnitAuras.GetAuraDataByIndex, unit, index, "HARMFUL")
        if not ok or not exposed(aura) then return entries, "restricted" end
        if not aura then return entries, "ready" end
        local entry = {id=field(aura,"spellId"), name=field(aura,"name"), dispel=field(aura,"dispelName"),
                       duration=field(aura,"duration")}
        local stacks = field(aura,"applications")
        if type(stacks) == "number" and stacks > 0 then entry.stacks = stacks end
        local exp = field(aura,"expirationTime")
        if now and type(exp) == "number" and exp > 0 then
            entry.remaining = round1(math.max(0, exp - now))
        end
        if not entry.id and not entry.name then return entries, "restricted" end
        entries[#entries+1] = entry
        index = index+1
        if index%8 == 0 then checkpoint() end
    end
    return entries, "ready"
end

local function group(now, checkpoint)
    local raid = read(IsInRaid)
    local party = read(GetNumSubgroupMembers) or math.max(0, (read(GetNumGroupMembers) or 1)-1)
    local count = raid and (read(GetNumGroupMembers) or 0) or party+1
    local result = {kind=raid and "raid" or (party>0 and "party" or "solo"), members=list()}
    local aurasSecret = not permits(C_Secrets and C_Secrets.ShouldAurasBeSecret)
    for i=1,count do
        local token = raid and ("raid"..i) or (i==1 and "player" or ("party"..(i-1)))
        local member = M.unit(token)
        member.unit = token
        local role = read(UnitGroupRolesAssigned, token)
        if role and role ~= "NONE" and role ~= "" then member.role = role end
        member.online, member.dead = read(UnitIsConnected, token), read(UnitIsDeadOrGhost, token)
        local near, checked = read(UnitInRange, token)
        if checked then member.in_range = near end
        local debuffs, status = harmful(token, now, checkpoint, aurasSecret)
        if #debuffs > 0 then member.debuffs = debuffs end
        if status ~= "ready" then member.debuff_status = status end
        result.members[#result.members+1] = member
        checkpoint()
    end
    return result
end

local function cooldowns(book, revision, now, checkpoint)
    local api = C_Spell and C_Spell.GetSpellCooldown
    if not book or not api then return {status="unavailable"} end
    local result = {status="ready", revision=revision, groups=list()}
    local gcdStart, gcdDur, gcdRate
    local gcd = read(api, 61304)
    if field(gcd,"isActive") == true and field(gcd,"isEnabled") ~= false then
        local gs, gd = field(gcd,"startTime"), field(gcd,"duration")
        local gr, grPub = readRaw(gcd,"modRate")
        if type(gs) == "number" and gs > 0 and type(gd) == "number" and gd > 0 and grPub then
            gcdStart, gcdDur, gcdRate = gs, gd, gr
            result.gcd = {
                duration = gcdDur,
                mod_rate = gcdRate,
                remaining = (now and (not gcdRate or gcdRate == 1)) and round1(math.max(0, gcdStart + gcdDur - now)) or nil,
            }
        end
    end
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
                local start, duration, rate, ratePublic = nil, nil, nil, true
                if status == "active" then
                    start, duration = field(cd,"startTime"), field(cd,"duration")
                    rate, ratePublic = readRaw(cd,"modRate")
                end
                if not (status == "active" and gcdStart and start == gcdStart and duration == gcdDur and ratePublic and (rate or 1) == (gcdRate or 1)) then
                    local key = status .. "/" .. tostring(start) .. "/" .. tostring(duration) .. "/" .. (ratePublic and tostring(rate) or "secret")
                    local item = seen[key]
                    if not item then
                        item = {status=status, ids=list(), duration=duration, mod_rate=rate}
                        if status == "active" and start and duration and now and ratePublic and (not rate or rate==1) then
                            item.remaining = round1(math.max(0, start+duration-now))
                        end
                        seen[key], result.groups[#result.groups+1] = item, item
                    end
                    item.ids[#item.ids+1] = spell.id
                end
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
    state.group = group(now, checkpoint)
    state.cooldowns = cooldowns(book, bookRevision, now, checkpoint)
end
