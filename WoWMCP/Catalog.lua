local _, M = ...
local sections = {"spells", "quests", "inventory", "equipment", "professions", "merchant"}
local kinds = {spells="S", quests="Q", inventory="I", equipment="E", professions="P", merchant="M"}

local frame = CreateFrame("Frame")
local clock = GetTimePreciseSec or function() return debugprofilestop()/1000 end
local records, dirty = {}, {}
local session, sessionHex, worker, working, limit
local jobCursor, sectionCursor, pageCursor, serial = 1, 1, 1, 0
local priorityQuestPage, priorityPagesSent = nil, 0
local maxCachedDetailPages = 128 -- per section, for the current revision only
local function checkpoint() if clock() >= limit then coroutine.yield() end end

local function invalidate(section)
    dirty[section] = (dirty[section] or 0)+1
    -- A suspended inventory scan owns only its unfinished document. Resume the
    -- scheduler with the latest bag contents instead of finishing stale slots.
    if working=="inventory" and section==working and worker and coroutine.status(worker)=="suspended" then
        worker, working = nil, nil
    end
end

local function build(section, generation)
    local old = records[section]
    local doc = M.collectors[section](checkpoint, old and old.rows)
    if dirty[section] ~= generation then return end
    local data, codec, length, checksum = M.packDocument(doc, checkpoint)
    if dirty[section] ~= generation then return end
    assert(length <= 16*1024*1024, "清单过大")
    local observed = M.read(GetServerTime) or time()
    local retry = old and old.pendingItems and math.min(60,(old.retry or 2)*2) or 2
    if old and old.data==data and old.meta.codec==codec then
        -- The manifest dates the latest scan. The wire pages still describe
        -- exactly the same revision and retain their original timestamp.
        old.meta.at, old.retry = observed, retry
        dirty[section] = nil
        return
    end
    local revision = (old and old.meta.revision or 0)+1
    if section=="quests" then priorityQuestPage=1 end
    local meta = {revision=revision, at=observed, count=#doc.entries, status=doc.status,
                  parts=math.ceil(#data/M.frameChunk), codec=codec, length=length, checksum=checksum}
    records[section] = {meta=meta, data=data, pendingItems=doc.info.pending_items, retry=retry,
                        revisionAt=observed, packets={}, codes={},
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
        dirty[working] = nil
    end
    if not ok or coroutine.status(worker)=="dead" then worker, working = nil, nil end
end

local changes = {
    BAG_UPDATE_DELAYED={"inventory","professions"}, PLAYER_EQUIPMENT_CHANGED={"equipment","inventory"},
    UPDATE_INVENTORY_DURABILITY={"equipment","inventory"}, QUEST_LOG_UPDATE={"quests"}, QUEST_WATCH_UPDATE={"quests"},
    SPELLS_CHANGED={"spells"}, SPELL_TEXT_UPDATE={"spells"}, PLAYER_LEVEL_UP={"spells","quests"},
    SKILL_LINES_CHANGED={"professions"}, TRADE_SKILL_SHOW={"professions"}, TRADE_SKILL_CLOSE={"professions"},
    TRADE_SKILL_LIST_UPDATE={"professions"}, TRADE_SKILL_DATA_SOURCE_CHANGED={"professions"},
    TRADE_SKILL_ITEM_UPDATE={"professions"}, MERCHANT_SHOW={"merchant"}, MERCHANT_UPDATE={"merchant"},
    MERCHANT_CLOSED={"merchant"}, GET_ITEM_INFO_RECEIVED={}, ITEM_DATA_LOAD_RESULT={},
}
for event in pairs(changes) do frame:RegisterEvent(event) end
frame:SetScript("OnEvent",function(_,event)
    if not session then return end
    if event=="MERCHANT_SHOW" or event=="MERCHANT_CLOSED" then M.merchantOpen = event=="MERCHANT_SHOW" end
    if event=="TRADE_SKILL_SHOW" or event=="TRADE_SKILL_CLOSE" then M.tradeOpen = event=="TRADE_SKILL_SHOW" end
    for _,key in ipairs(changes[event]) do
        if key ~= "professions" or event ~= "BAG_UPDATE_DELAYED" or M.tradeOpen then invalidate(key) end
    end
    if event=="GET_ITEM_INFO_RECEIVED" or event=="ITEM_DATA_LOAD_RESULT" then
        for _,key in ipairs({"inventory","equipment","merchant"}) do
            if records[key] and records[key].pendingItems then invalidate(key) end
        end
    end
    if next(dirty) then frame:SetScript("OnUpdate",advance) end
end)

local function isShown(widget) return widget and M.read(widget.IsShown,widget) or false end
function M.setCollectionActive(enabled)
    if enabled == (session~=nil) then return end
    records, dirty, worker, working = {}, {}, nil, nil
    jobCursor, sectionCursor, pageCursor = 1,1,1
    priorityQuestPage, priorityPagesSent = nil,0
    if enabled then
        serial = serial+1
        local stamp = M.read(GetServerTime) or time()
        local _,_,_,nonce = M.packDocument({realm=M.read(GetRealmName),name=M.read(UnitName,"player"),
                                          clock=math.floor(clock()*1000),serial=serial})
        session = M.uint32(stamp)..M.uint32(nonce)
        sessionHex = session:gsub(".", function(c) return string.format("%02x",c:byte()) end)
        M.merchantOpen, M.tradeOpen = isShown(MerchantFrame), isShown(ProfessionsFrame) or isShown(TradeSkillFrame)
        for _, key in ipairs(sections) do invalidate(key) end
        frame:SetScript("OnUpdate",advance)
    else
        session = nil
        if WoWMCPSettings and not WoWMCPSettings.enabled then M.clearProfessionBooks() end
        frame:SetScript("OnUpdate",nil)
    end
end

function M.sample(step)
    local state = M.snapshot()
    local book = not dirty.spells and records.spells
    if book and book.meta.status == "unavailable" then book = nil end
    M.addLive(state, book and book.rows, book and book.meta.revision, step)
    state.player.money_copper = M.read(GetMoney)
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
    local maximum = 0
    for _, key in ipairs(sections) do
        local r = available(key, skip)
        if r then maximum=math.max(maximum,r.meta.parts) end
    end
    if maximum==0 then return end
    if pageCursor > maximum then pageCursor = 1 end
    for _=1,#sections*2 do
        local key, page = sections[sectionCursor], pageCursor
        sectionCursor = sectionCursor+1
        if sectionCursor>#sections then sectionCursor=1; pageCursor=pageCursor%maximum+1 end
        local record = available(key, skip)
        if record and page<=record.meta.parts then return detailPage(key,record,page) end
    end
end

function M.nextDetailFrame()
    local quests = priorityQuestPage and available("quests")
    if not quests or priorityPagesSent>=2 then
        local regular, codes, page = nextRegularDetail(quests and "quests")
        if regular then
            priorityPagesSent=0
            return regular, codes, page
        end
    end
    if quests then
        local page = priorityQuestPage
        priorityQuestPage = page<quests.meta.parts and page+1 or nil
        priorityPagesSent = math.min(2,priorityPagesSent+1)
        return detailPage("quests",quests,page)
    end
end

function M.liveFrames(step)
    local state = M.sample(step)
    return M.livePackets(state, session, step), state.in_combat
end
