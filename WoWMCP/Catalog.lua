local _, M = ...
local sections = {"spells", "quests", "inventory", "equipment", "professions", "merchant", "world_chat"}
local kinds = {spells="S", quests="Q", inventory="I", equipment="E", professions="P", merchant="M", world_chat="C"}

local frame = CreateFrame("Frame")
local clock = GetTimePreciseSec or function() return debugprofilestop()/1000 end
local records, dirty = {}, {}
local session, sessionHex, worker, working, limit
local jobCursor, sectionCursor, serial = 1, 1, 0
local priorityQuestPage, priorityMerchantPage, priorityWorldChatPage, priorityWorldChatPasses, priorityPagesSent = nil, nil, nil, 0, 0
local worldChatPending, worldChatNextAt = false, 0
local maxCachedDetailPages = 128 -- per section, for the current revision only
local function checkpoint() if clock() >= limit then coroutine.yield() end end
local function now() return M.now and M.now() or M.read(GetServerTime) or time() end

local function invalidate(section)
    dirty[section] = (dirty[section] or 0)+1
    -- A suspended scan owns only its unfinished document. Restart the
    -- scheduler with the latest state instead of finishing stale work.
    if section == working and worker and coroutine.status(worker) == "suspended" then
        worker, working = nil, nil
    end
end

local function build(section, generation)
    local old = records[section]
    local doc, pendingIDs = M.collectors[section](checkpoint, old and old.rows)
    if dirty[section] ~= generation then return end
    local data, codec, length, checksum = M.packDocument(doc, checkpoint)
    if dirty[section] ~= generation then return end
    assert(length <= 16*1024*1024, "清单过大")
    local observed = now()
    local retry = old and old.pendingItems and math.min(60,(old.retry or 2)*2) or 2
    if old and old.data==data and old.meta.codec==codec then
        -- The manifest dates the latest scan. The wire pages still describe
        -- exactly the same revision and retain their original timestamp.
        old.pendingItems = doc.info.pending_items
        old.pendingIDs = pendingIDs
        old.meta.at, old.retry = observed, retry
        dirty[section] = nil
        return
    end
    local revision = (old and old.meta.revision or 0)+1
    local parts = math.ceil(#data/M.frameChunk)
    if section=="quests" then
        priorityQuestPage = parts>0 and 1 or nil
    elseif section=="merchant" then
        priorityMerchantPage = (doc.status~="closed" and parts>0) and 1 or nil
    elseif section=="world_chat" then
        priorityWorldChatPage = (#doc.entries>0 and parts>0) and 1 or nil
        priorityWorldChatPasses = priorityWorldChatPage and 2 or 0
        worldChatNextAt = #doc.entries>0 and (clock() + 15) or 0
    end
    local meta = {revision=revision, at=observed, count=#doc.entries, status=doc.status,
                  parts=parts, codec=codec, length=length, checksum=checksum}
    records[section] = {meta=meta, data=data, pendingItems=doc.info.pending_items, pendingIDs=pendingIDs,
                        retry=retry, revisionAt=observed, cursor=1, packets={}, codes={},
                        rows=(section=="spells" or section=="quests") and doc.entries or nil}
    dirty[section] = nil
end

local function advance()
    if not worker then
        for _=1,#sections do
            local key = sections[jobCursor]
            jobCursor = jobCursor % #sections + 1
            if dirty[key] then
                local generation = dirty[key]
                working = key
                worker = coroutine.create(function() build(key,generation) end)
                break
            end
        end
        if not worker then frame:SetScript("OnUpdate",nil); return end
    end
    limit = clock() + .001
    local ok, err = coroutine.resume(worker)
    if not ok then
        local old = records[working]
        records[working] = {meta={status="unavailable", revision=(old and old.meta.revision or 0)+1, parts=0,
                                  reason=tostring(err)}}
        if working=="quests" then priorityQuestPage = nil
        elseif working=="merchant" then priorityMerchantPage = nil
        elseif working=="world_chat" then priorityWorldChatPage, priorityWorldChatPasses = nil, 0 end
        dirty[working] = nil
    end
    if not ok or coroutine.status(worker)=="dead" then worker, working = nil, nil end
end

local changes = {
    BAG_UPDATE_DELAYED={"inventory","professions"}, PLAYER_EQUIPMENT_CHANGED={"equipment","inventory"},
    UPDATE_INVENTORY_DURABILITY={"equipment"}, QUEST_LOG_UPDATE={"quests"}, QUEST_WATCH_UPDATE={"quests"},
    SPELLS_CHANGED={"spells"}, SPELL_TEXT_UPDATE={"spells"}, PLAYER_LEVEL_UP={"spells","quests"},
    SKILL_LINES_CHANGED={"professions"}, TRADE_SKILL_SHOW={"professions"}, TRADE_SKILL_CLOSE={"professions"},
    TRADE_SKILL_LIST_UPDATE={"professions"}, TRADE_SKILL_DATA_SOURCE_CHANGED={"professions"},
    TRADE_SKILL_ITEM_UPDATE={"professions"}, MERCHANT_SHOW={"merchant"}, MERCHANT_UPDATE={"merchant"},
    MERCHANT_CLOSED={"merchant"}, GET_ITEM_INFO_RECEIVED={}, ITEM_DATA_LOAD_RESULT={},
    CHAT_MSG_CHANNEL={},
}
local itemSections = {"inventory", "equipment", "merchant", "professions"}
for event in pairs(changes) do frame:RegisterEvent(event) end
frame:SetScript("OnEvent",function(_,event,arg1,arg2,arg3,arg4,arg5,arg6,arg7,arg8,arg9)
    if event=="CHAT_MSG_CHANNEL" then
        if not (WoWMCPSettings and WoWMCPSettings.enabled) then return end
        if M.recordWorldChat and M.recordWorldChat(arg1, arg2, arg4, arg9) and session then
            if not dirty.world_chat and not priorityWorldChatPage and clock() >= worldChatNextAt then
                worldChatPending = false
                worldChatNextAt = clock() + 15
                invalidate("world_chat")
                frame:SetScript("OnUpdate",advance)
            else
                worldChatPending = true
            end
        end
        return
    end
    if not session then return end
    if event=="MERCHANT_SHOW" or event=="MERCHANT_CLOSED" then
        M.merchantOpen = event=="MERCHANT_SHOW"
        if event=="MERCHANT_CLOSED" then priorityMerchantPage = nil end
    end
    if event=="TRADE_SKILL_SHOW" or event=="TRADE_SKILL_CLOSE" then M.tradeOpen = event=="TRADE_SKILL_SHOW" end
    for _,key in ipairs(changes[event]) do
        if key ~= "professions" or event ~= "BAG_UPDATE_DELAYED" or M.tradeOpen then invalidate(key) end
    end
    if event=="GET_ITEM_INFO_RECEIVED" or event=="ITEM_DATA_LOAD_RESULT" then
        local itemID = M.public(arg1)
        if type(itemID) ~= "number" then itemID = nil end
        for _,key in ipairs(itemSections) do
            local record = records[key]
            if record and record.pendingItems and (not itemID or not record.pendingIDs or record.pendingIDs[itemID]) then
                invalidate(key)
            end
        end
    end
    if next(dirty) then frame:SetScript("OnUpdate",advance) end
end)

local function isShown(widget) return widget and M.read(widget.IsShown,widget) or false end
function M.setCollectionActive(enabled)
    if enabled == (session~=nil) then return end
    records, dirty, worker, working = {}, {}, nil, nil
    jobCursor, sectionCursor = 1, 1
    priorityQuestPage, priorityMerchantPage, priorityWorldChatPage, priorityWorldChatPasses, priorityPagesSent = nil, nil, nil, 0, 0
    worldChatPending, worldChatNextAt = false, 0
    if enabled then
        serial = serial+1
        local stamp = now()
        local _,_,_,nonce = M.packDocument({realm=M.read(GetRealmName),name=M.read(UnitName,"player"),
                                          clock=math.floor(clock()*1000),serial=serial})
        session = M.uint32(stamp)..M.uint32(nonce)
        sessionHex = session:gsub(".", function(c) return string.format("%02x",c:byte()) end)
        M.merchantOpen, M.tradeOpen = isShown(MerchantFrame), isShown(ProfessionsFrame) or isShown(TradeSkillFrame)
        for _, key in ipairs(sections) do invalidate(key) end
        frame:SetScript("OnUpdate",advance)
    else
        session = nil
        if WoWMCPSettings and not WoWMCPSettings.enabled then
            M.clearProfessionBooks()
            if M.clearWorldChat then M.clearWorldChat() end
        end
        frame:SetScript("OnUpdate",nil)
    end
end

function M.sample(step)
    local state = M.snapshot()
    local book = not dirty.spells and records.spells
    if book and book.meta.status == "unavailable" then book = nil end
    M.addLive(state, book and book.rows, book and book.meta.revision, step)
    state.player.money_copper = M.read(GetMoney)
    if worldChatPending and not dirty.world_chat and not priorityWorldChatPage and clock() >= worldChatNextAt then
        worldChatPending = false
        worldChatNextAt = clock() + 15
        invalidate("world_chat")
        frame:SetScript("OnUpdate",advance)
    end
    local directory = {session=sessionHex, manifest={}}
    for _, key in ipairs(sections) do
        local record = records[key]
        if record and record.pendingItems and not dirty[key] and state.at >= record.meta.at+record.retry then
            invalidate(key)
            frame:SetScript("OnUpdate",advance)
        end
        if record and not dirty[key] then
            local m = record.meta
            directory.manifest[key] = m.parts>0 and {m.revision,m.parts,m.length,m.checksum,m.count,m.status,m.at,m.codec} or m
        else
            directory.manifest[key] = {status="updating"}
        end
    end
    state.catalog = directory
    return state
end

local function available(key, skip)
    local record = records[key]
    if key~=skip and record and not dirty[key] and record.meta.status~="closed" and record.meta.parts>0 then
        return record
    end
end

local function detailPage(key, record, page)
    local packet = record.packets[page]
    if not packet then
        local m = record.meta
        packet = M.fixedFrame(kinds[key],session,m.revision,record.revisionAt,record.data,m.codec,m.length,m.checksum,page)
        if page>maxCachedDetailPages then return packet end
        record.packets[page] = packet
    end
    return packet, record.codes, page
end

local function nextRegularDetail(skip)
    for _ = 1, #sections do
        local key = sections[sectionCursor]
        sectionCursor = sectionCursor % #sections + 1
        local record = available(key, skip)
        if record then
            local page = record.cursor or 1
            if page > record.meta.parts then page = 1 end
            record.cursor = page % record.meta.parts + 1
            return detailPage(key, record, page)
        end
    end
end

function M.nextDetailFrame()
    local key, page, record
    if priorityQuestPage then
        local quests = available("quests")
        if quests then key, page, record = "quests", priorityQuestPage, quests end
    end
    if not record and priorityMerchantPage then
        local merchant = available("merchant")
        if merchant then key, page, record = "merchant", priorityMerchantPage, merchant end
    end
    if not record and priorityWorldChatPage then
        local worldChat = available("world_chat")
        if worldChat then key, page, record = "world_chat", priorityWorldChatPage, worldChat end
    end
    if not record or priorityPagesSent >= 2 then
        local regular, codes, regularPage = nextRegularDetail(key)
        if regular then
            priorityPagesSent = 0
            return regular, codes, regularPage
        end
    end
    if record then
        local nextPage = page < record.meta.parts and page + 1 or nil
        if key == "quests" then
            priorityQuestPage = nextPage
        elseif key == "merchant" then
            priorityMerchantPage = nextPage
        else
            if nextPage then
                priorityWorldChatPage = nextPage
            elseif priorityWorldChatPasses > 1 then
                priorityWorldChatPasses = priorityWorldChatPasses - 1
                priorityWorldChatPage = 1
            else
                priorityWorldChatPage, priorityWorldChatPasses = nil, 0
                worldChatNextAt = math.max(worldChatNextAt, clock() + 2)
            end
        end
        priorityPagesSent = math.min(2, priorityPagesSent + 1)
        return detailPage(key, record, page)
    end
end

function M.liveFrames(step)
    local state = M.sample(step)
    return M.livePackets(state, session, step), state.in_combat
end
