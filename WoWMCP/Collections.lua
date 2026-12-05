local _, M = ...
local read, field, public, list = M.read, M.field, M.public, M.list
local collectors = {}
M.collectors = collectors

local function document(state)
    return {status=state or "ready", entries=list(), info={}}
end
M.document = document

local function itemID(link)
    return type(link) == "string" and tonumber(link:match("item:(%d+)")) or nil
end

local function itemName(id, link)
    return (type(link)=="string" and link:match("|h%[(.-)%]|h")) or
           (id and C_Item and read(C_Item.GetItemNameByID, id))
end

local nonEquip = {[""]=true, INVTYPE_NON_EQUIP=true, INVTYPE_NON_EQUIP_IGNORE=true, INVTYPE_BAG=true}

local function details(entry, link)
    local ref = link or entry.id
    if not ref then return false end
    local api = C_Item or {}
    local get = api.GetItemInfo or GetItemInfo
    local uncached = false
    if get then
        local ok, name, _, quality, level, required, kind, sub, _, slot, _, price, class, subclass = pcall(get, ref)
        if ok then
            local title = public(name)
            if title == nil then uncached = true end
            entry.name, entry.quality = title or entry.name, public(quality) or entry.quality
            entry.item_level, entry.required_level = public(level), public(required)
            entry.item_type, entry.subtype = public(kind), public(sub)
            entry.class_id, entry.subclass_id, entry.sell_copper = public(class), public(subclass), public(price)
            slot = public(slot)
            if slot and not nonEquip[slot] then entry.equip_slot = slot end
        end
    end
    if entry.equipped or entry.equip_slot then
        if type(link) == "string" then entry.item_string = link:match("|H(item:[^|]+)|h") end
        entry.item_level = read(api.GetDetailedItemLevelInfo, ref) or entry.item_level
        local stats = read(api.GetItemStats or GetItemStats, link or entry.item_string)
        if stats then
            local s = {}
            for k, v in pairs(stats) do
                local key, value = public(k), public(v)
                if type(key) == "string" and type(value) == "number" then s[key] = value end
            end
            if next(s) then entry.stats = s end
        end
    end
    entry.name = entry.name or itemName(entry.id, link)
    return uncached
end

function collectors.inventory(step)
    local api = C_Container
    if not api or not api.GetContainerNumSlots or not api.GetContainerItemInfo then return document("unavailable") end
    local doc, bags, indexes, pendingIDs = document(), list(), {}, nil
    for bag=0,NUM_BAG_SLOTS or 4 do indexes[#indexes+1] = bag end
    local enum = Enum and Enum.BagIndex or {}
    for _, bag in pairs({reagent=enum.ReagentBag, keys=enum.Keyring or KEYRING_CONTAINER}) do
        local seen = false
        for _, other in ipairs(indexes) do if other == bag then seen = true end end
        if not seen then indexes[#indexes+1] = bag end
    end
    table.sort(indexes)
    doc.info.bags = bags
    local totalFree = 0
    for _, bag in ipairs(indexes) do
        local slots = read(api.GetContainerNumSlots, bag)
        if slots and slots > 0 then
            local free, family = read(api.GetContainerNumFreeSlots, bag)
            bags[#bags+1] = {bag=bag, name=read(api.GetBagName,bag), slots=slots, free=free, family=family}
            if bag >= 0 and (not family or family == 0) then
                if totalFree and free then totalFree = totalFree+free else totalFree = nil end
            end
            for slot=1,slots do
                local ok, info = pcall(api.GetContainerItemInfo, bag, slot)
                if not ok or not M.exposed(info) then doc.status = "partial"
                elseif info then
                    local row = {bag=bag, slot=slot, id=field(info,"itemID"), count=field(info,"stackCount"),
                                 name=field(info,"itemName"), quality=field(info,"quality"), bound=field(info,"isBound")}
                    local uncached = details(row, field(info,"hyperlink"))
                    row.durability, row.max_durability = read(api.GetContainerItemDurability, bag, slot)
                    if uncached or not row.name then
                        doc.info.pending_items = true
                        doc.status = "partial"
                        if row.id then pendingIDs = pendingIDs or {}; pendingIDs[row.id] = true end
                    end
                    doc.entries[#doc.entries+1] = row
                end
                step()
            end
        end
    end
    doc.info.free_slots = totalFree
    return doc, pendingIDs
end

local slotNames = {"头","颈","肩","衬衣","胸","腰","腿","脚","腕","手","戒指一","戒指二",
                   "饰品一","饰品二","背","主手","副手","远程","战袍"}
function collectors.equipment(step)
    local locations = ItemLocation and ItemLocation.CreateFromEquipmentSlot
    if not (GetInventoryItemID or GetInventoryItemLink or (locations and C_Item)) then return document("unavailable") end
    local doc, pendingIDs = document(), nil
    for slot=1,INVSLOT_LAST_EQUIPPED or 19 do
        local id, link = read(GetInventoryItemID,"player",slot), read(GetInventoryItemLink,"player",slot)
        if not (id or link) and locations and C_Item then
            local loc = read(locations, ItemLocation, slot)
            if loc and read(C_Item.DoesItemExist, loc) then
                id, link = read(C_Item.GetItemID, loc), read(C_Item.GetItemLink, loc)
            end
        end
        if id or link then
            local row = {slot=slot, slot_name=slotNames[slot], equipped=true, id=id or itemID(link)}
            local uncached = details(row, link)
            row.durability, row.max_durability = read(GetInventoryItemDurability, slot)
            if uncached or not row.name then
                doc.info.pending_items = true
                doc.status = "partial"
                if row.id then pendingIDs = pendingIDs or {}; pendingIDs[row.id] = true end
            end
            doc.entries[#doc.entries+1] = row
        end
        step()
    end
    return doc, pendingIDs
end

function collectors.quests(step, previous)
    local api = C_QuestLog or {}
    local shown, expected = read(api.GetNumQuestLogEntries)
    if not shown or not api.GetInfo then return document("unavailable") end
    local doc, seen, zone = document(), {}
    doc.info.accepted_count = expected
    local function add(id, title, level, area)
        if not id or id <= 0 or seen[id] then return end
        seen[id] = true
        local row = {id=id, title=title or read(api.GetTitleForQuestID,id), level=level, zone=area,
                     complete=read(api.IsComplete,id), ready_for_turn_in=read(api.ReadyForTurnIn,id)}
        local objectives = read(api.GetQuestObjectives,id)
        if type(objectives) == "table" then
            row.objectives = list()
            for i=1,#objectives do
                local obj = field(objectives,i)
                if obj then
                    row.objectives[#row.objectives+1] = {text=field(obj,"text"), kind=field(obj,"type"),
                        finished=field(obj,"finished"), current=field(obj,"numFulfilled"), required=field(obj,"numRequired")}
                else doc.status = "partial" end
            end
        else doc.status = "partial" end
        doc.entries[#doc.entries+1] = row
    end
    for index=1,shown do
        local info = read(api.GetInfo,index)
        if not info then doc.status = "partial"
        elseif field(info,"isHeader") then zone = field(info,"title")
        elseif not field(info,"isHidden") and not field(info,"isInternalOnly") then
            add(field(info,"questID"),field(info,"title"),field(info,"level"),zone)
        end
        step()
    end
    if expected and #doc.entries < expected then
        for _, row in ipairs(previous or {}) do
            if read(api.IsOnQuest,row.id) then add(row.id,row.title,row.level,row.zone) end
            step()
        end
        for watch=1,read(api.GetNumQuestWatches) or 0 do
            add(read(api.GetQuestIDForQuestWatchIndex,watch))
            step()
        end
        if #doc.entries < expected then doc.status = "partial"; doc.info.expand_quest_headers = true end
    end
    return doc
end

function collectors.spells(step)
    local api = C_SpellBook or {}
    local lines = read(api.GetNumSpellBookSkillLines)
    if not lines then return document("unavailable") end
    local doc, seen = document(), {}
    local bank = Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player or 0
    local types = Enum and Enum.SpellBookItemType or {}
    local function add(id, name, rank, passive, line)
        if not id or id <= 0 or seen[id] then return end
        seen[id] = true
        doc.entries[#doc.entries+1] = {id=id, name=name or read(C_Spell and C_Spell.GetSpellName,id),
            rank=rank, passive=passive, skill_line=line}
    end
    for line=1,lines do
        local info = read(api.GetSpellBookSkillLineInfo,line)
        local start, count = field(info,"itemIndexOffset"), field(info,"numSpellBookItems")
        if start and count then
            for index=start+1,start+count do
                local item = read(api.GetSpellBookItemInfo,index,bank)
                local kind = field(item,"itemType")
                if item and not field(item,"isOffSpec") then
                    if kind == types.Spell or (not types.Spell and field(item,"spellID")) then
                        local name, rank = read(api.GetSpellBookItemName,index,bank)
                        if rank == "" then rank = nil end
                        local sub = field(item,"subName")
                        if sub == "" then sub = nil end
                        add(field(item,"spellID") or field(item,"actionID"),name or field(item,"name"),
                            rank or sub,field(item,"isPassive"),field(info,"name"))
                    elseif types.Flyout and kind == types.Flyout and GetFlyoutInfo and GetFlyoutSlotInfo then
                        local flyout = field(item,"actionID")
                        local ok, _, _, num = pcall(GetFlyoutInfo,flyout)
                        if ok then
                            for slot=1,public(num) or 0 do
                                local valid, id, override, known = pcall(GetFlyoutSlotInfo,flyout,slot)
                                if valid and public(known) then add(public(override) or public(id),nil,nil,false,field(info,"name")) end
                            end
                        end
                    end
                elseif not item then doc.status = "partial" end
                step()
            end
        else doc.status = "partial" end
    end
    return doc
end

function collectors.merchant(step)
    if not M.merchantOpen then return document("closed") end
    local n = read(GetMerchantNumItems)
    local api = C_MerchantFrame or {}
    if not n or not api.GetItemInfo then return document("unavailable") end
    local doc, pendingIDs = document(), nil
    doc.info.name = read(UnitName,"npc")
    for i=1,n do
        local info, link = read(api.GetItemInfo,i), read(GetMerchantItemLink,i)
        local row = {slot=i, id=read(GetMerchantItemID,i) or itemID(link), name=field(info,"name"),
            price_copper=field(info,"price"), bundle=field(info,"stackCount"), stock=field(info,"numAvailable"),
            purchasable=field(info,"isPurchasable"), extended_cost=field(info,"hasExtendedCost")}
        row.name = row.name or itemName(row.id,link)
        if not row.name then
            doc.info.pending_items = true
            doc.status = "partial"
            if row.id then pendingIDs = pendingIDs or {}; pendingIDs[row.id] = true end
        end
        if not info then doc.status = "partial" end
        if row.extended_cost then
            local count = read(GetMerchantItemCostInfo,i)
            if count and GetMerchantItemCostItem then
                row.costs = list()
                for j=1,count do
                    local ok, _, amount, costLink, name = pcall(GetMerchantItemCostItem,i,j)
                    if ok then
                        costLink = public(costLink)
                        row.costs[#row.costs+1] = {amount=public(amount), id=itemID(costLink),
                            name=public(name) or itemName(itemID(costLink),costLink), link=costLink}
                    end
                end
            end
        end
        doc.entries[#doc.entries+1] = row
        step()
    end
    return doc, pendingIDs
end

local WORLD_CHANNEL = "大脚世界频道"
local MAX_WORLD_CHAT = 20
local MAX_WORLD_CHAT_BYTES = 120
local worldChatLog = {}

local function sanitizeUtf8(s, maxBytes)
    local out, n, i, len = {}, 0, 1, #s
    while i <= len do
        local b1 = s:byte(i)
        local step
        if b1 >= 0x20 and b1 < 0x7F then
            step = 1
        elseif b1 >= 0xC2 and b1 <= 0xDF and i + 1 <= len then
            local b2 = s:byte(i + 1)
            if b2 >= 0x80 and b2 <= 0xBF then step = 2 end
        elseif b1 >= 0xE0 and b1 <= 0xEF and i + 2 <= len then
            local b2, b3 = s:byte(i + 1), s:byte(i + 2)
            if b2 >= 0x80 and b2 <= 0xBF and b3 >= 0x80 and b3 <= 0xBF
                and not (b1 == 0xE0 and b2 < 0xA0)
                and not (b1 == 0xED and b2 >= 0xA0) then
                step = 3
            end
        elseif b1 >= 0xF0 and b1 <= 0xF4 and i + 3 <= len then
            local b2, b3, b4 = s:byte(i + 1), s:byte(i + 2), s:byte(i + 3)
            if b2 >= 0x80 and b2 <= 0xBF and b3 >= 0x80 and b3 <= 0xBF and b4 >= 0x80 and b4 <= 0xBF
                and not (b1 == 0xF0 and b2 < 0x90)
                and not (b1 == 0xF4 and b2 >= 0x90) then
                step = 4
            end
        end
        if step then
            if maxBytes and n + step > maxBytes then break end
            out[#out + 1] = s:sub(i, i + step - 1)
            n = n + step
            i = i + step
        else
            i = i + 1
        end
    end
    return table.concat(out)
end

local function cleanChatText(s)
    s = s:gsub("|cn[%w_]+:", ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
    s = s:gsub("|H[^|]+|h(.-)|h", "%1")
    s = s:gsub("%s+", " "):gsub("[%z\001-\031\127]+", "")
    s = s:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
    s = sanitizeUtf8(s, MAX_WORLD_CHAT_BYTES)
    s = s:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
    return s
end

function M.recordWorldChat(text, sender, channelName, channelBaseName, at)
    text, sender = public(text), public(sender)
    channelName, channelBaseName = public(channelName), public(channelBaseName)
    if type(text) ~= "string" or text == "" then return false end
    local matched = channelBaseName == WORLD_CHANNEL
        or (type(channelName) == "string" and channelName:find(WORLD_CHANNEL, 1, true) ~= nil)
    if not matched then return false end
    local cleaned = cleanChatText(text)
    if cleaned == "" then return false end
    sender = type(sender) == "string" and (sanitizeUtf8(sender, 64):gsub("^%s+", ""):gsub("%s+$", "")) or ""
    if sender ~= "" then
        for i = #worldChatLog, 1, -1 do
            if worldChatLog[i].sender == sender then
                table.remove(worldChatLog, i)
            end
        end
    end
    local entry = {
        at = type(at) == "number" and at or (M.now and M.now() or read(GetServerTime) or time()),
        sender = sender,
        text = cleaned,
    }
    table.insert(worldChatLog, 1, entry)
    if #worldChatLog > MAX_WORLD_CHAT then
        table.remove(worldChatLog)
    end
    return true
end

function M.clearWorldChat()
    worldChatLog = {}
end

function collectors.world_chat()
    local doc = document("ready")
    doc.info.channel = WORLD_CHANNEL
    doc.info.max_messages = MAX_WORLD_CHAT
    for i = 1, #worldChatLog do
        local m = worldChatLog[i]
        doc.entries[#doc.entries+1] = {at = m.at, sender = m.sender, text = m.text}
    end
    return doc
end
