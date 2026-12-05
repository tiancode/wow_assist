-- Drive the production sampling, event, and wire code with individual client returns.
local M, clock, uiClock = {}, 1800000000, 0
local secret = setmetatable({}, {__tostring=function() error("restricted value inspected") end})
function issecretvalue(v) return rawequal(v,secret) end
function GetTimePreciseSec() uiClock=uiClock+.00005; return uiClock end
function GetServerTime() return clock end
function GetTime() return clock-1800000000 end
function UnitClass() return "萨满祭司","SHAMAN" end
function UnitName(u) return u=="player" and "萨满" or u end
function UnitLevel() return 44 end
function UnitExists() return true end
function UnitHealth(u) return u=="party2" and secret or 70 end
function UnitHealthMax() return 100 end
function UnitPower() return 220 end
function UnitPowerMax() return 666 end
local combat=false
function UnitAffectingCombat() return combat end
function UnitGroupRolesAssigned(u) return u=="party1" and "TANK" or "NONE" end
function UnitIsConnected() return true end
function UnitIsDeadOrGhost() return false end
function IsInRaid() return false end
function GetNumSubgroupMembers() return 2 end
function UnitInRange() return true,true end
local aurasSecretCalls = 0
local largeProf, largeMerchant, pendingMode, item555Cached = false, false, false, false
local gcdMode, spellRankMode, bagFixMode, questCollapsed, profMode = false, false, false, false, nil
local equipDurability = 48
function GetTotemInfo(i)
    if i==1 then return true,"火图腾",GetTime()-10,60,nil,1,5174 end
    if i==3 then return secret,secret,secret,secret end
    if i==4 then return true,"过期图腾",GetTime()-70,60,nil,1,5175 end
    return false
end
C_Secrets={ShouldAurasBeSecret=function() aurasSecretCalls=aurasSecretCalls+1; return false end,
    ShouldUnitAuraIndexBeSecret=function(unit) return unit=="party2" end}
C_UnitAuras={GetAuraDataByIndex=function(unit,i)
    if unit=="party1" and i==1 then
        return {name="毒",spellId=3358,dispelName="Poison",applications=2,duration=20,expirationTime=GetTime()+12.34}
    end
    if unit=="party1" and i==2 then
        return {name="虚弱",spellId=3359,applications=0,duration=10,expirationTime=GetTime()+4.56}
    end
end}
local questProgress = 2
C_QuestLog={
    GetNumQuestLogEntries=function() if questCollapsed then return 1,5 end return 6,5 end,
    GetNumQuestWatches=function() return 1 end,
    GetQuestIDForQuestWatchIndex=function() return 11 end, GetTitleForQuestID=function(id) return "任务"..id end,
    GetInfo=function(i) return i==1 and {isHeader=true,title="荒芜之地"} or {questID=i+9,title="任务"..(i+9),level=44} end,
    GetQuestObjectives=function(id) return {{text="寻找"..string.rep("材料",35)..id,numFulfilled=questProgress,numRequired=7,finished=false},
        {text="已交谈",numFulfilled=1,numRequired=1,finished=true}} end,
    IsComplete=function() return false end, ReadyForTurnIn=function() return false end,
    IsOnQuest=function(id) return not questCollapsed or id==11 end,
}
NUM_BAG_SLOTS=4
local stack=7
C_Container={
    GetContainerNumSlots=function(b)
        if bagFixMode then
            if b==-2 or b==1 then return 4 end
            return (b==0 or b==4) and 2 or 0
        end
        return (b==0 or b==4) and 2 or 0
    end,
    GetContainerNumFreeSlots=function(b)
        if bagFixMode then
            if b==-2 then return 3,256 end
            if b==1 then return 4,32 end
            if b==4 then return 2,0 end
            return 1,0
        end
        return 1,0
    end,
    GetContainerItemInfo=function(b,s)
        if pendingMode then
            if b==0 and s==1 then return {itemID=555,stackCount=1,hyperlink="|Hitem:555:0|h[未缓存护腕]|h"} end
            return nil
        end
        if bagFixMode then
            if b==0 and s==1 then return {itemID=201,stackCount=1,hyperlink="|Hitem:201:0:44|h[任务信件]|h"} end
            if b==0 and s==2 then return {itemID=202,stackCount=1,hyperlink="|Hitem:202:0:44|h[空白护符]|h"} end
            return nil
        end
        if s==1 then return {itemID=100+b,itemName="饮水"..b,stackCount=stack} end
    end,
}
function GetMoney() return 12345 end
function GetInventoryItemID(_,s)
    if s==16 then return 900 end
    if bagFixMode and s==17 then return 901 end
end
function GetInventoryItemLink(_,s)
    if s==16 then return bagFixMode and "|Hitem:900:0:44|h[法杖]|h" or "|Hitem:900:0|h[法杖]|h" end
    if bagFixMode and s==17 then return "|Hitem:901:0:44|h[空白副手]|h" end
end
function GetInventoryItemDurability(s) if s==16 then return equipDurability,60 end end
C_Item={GetItemNameByID=function(i) return "材料"..i end,GetItemCount=function() return 10 end,
    GetItemStats=function(link)
        if bagFixMode and type(link)=="string" and (link:find("item:202:") or link:find("item:901:")) then return {} end
        return {ITEM_MOD_INTELLECT_SHORT=4}
    end}
Enum={SpellBookSpellBank={Player=0},SpellBookItemType={Spell=1,FutureSpell=3}}
C_SpellBook={GetNumSpellBookSkillLines=function() return 1 end,
    GetSpellBookSkillLineInfo=function() return {itemIndexOffset=0,numSpellBookItems=5,name="恢复"} end,
    GetSpellBookItemInfo=function(i)
        local row = {itemType=i==5 and 3 or 1,spellID=1000+i,isPassive=i==4,isOffSpec=false}
        if spellRankMode and i==1 then row.subName="火焰"
        elseif spellRankMode and i==2 then row.subName="" end
        return row
    end,
    GetSpellBookItemName=function(i)
        if spellRankMode and (i==1 or i==2) then return "技能"..i, "" end
        return "技能"..i, "等级 "..i
    end}
C_Spell={GetSpellCooldown=function(id)
    if gcdMode then
        if id==61304 or id==1001 or id==1003 then
            return {isActive=true,isEnabled=true,startTime=GetTime()-0.4,duration=1.5,modRate=1}
        end
        if id==1002 then
            return {isActive=true,isEnabled=true,startTime=GetTime()-2,duration=7,modRate=secret}
        end
        return {isActive=false,isEnabled=true,duration=0}
    end
    if id==1002 then return {isActive=true, isEnabled=true,startTime=GetTime()-2,duration=7,modRate=1} end
    if id==1003 then return secret end
    return {isActive=false,isEnabled=true,duration=0}
end}
function GetProfessions()
    if profMode then return 1,2 end
    return 1,nil,3
end
function GetProfessionInfo(i)
    if profMode=="herb" and i==2 then return "草药学",nil,150,225,nil,nil,182 end
    if profMode=="mining" and i==2 then return "采矿",nil,150,225,nil,nil,186 end
    return i==1 and "炼金" or "烹饪",nil,125,225,nil,nil,i==1 and 171 or 185
end
C_TradeSkillUI={GetBaseProfessionInfo=function() return {professionID=171,professionName="炼金"} end,
    GetAllRecipeIDs=function()
        if largeProf then
            local ids = {}
            for id=210,225 do ids[#ids+1]=id end
            return ids
        end
        return {210,211}
    end,
    GetRecipeInfo=function(id)
        if largeProf then return {learned=true,name="长名称炼金配方"..string.rep("药剂",8)..id} end
        return {learned=id==210,name="治疗药水"}
    end,
    GetCraftableCount=function() return 5 end,
    GetRecipeSchematic=function() return {outputItemID=118,quantityMin=1,quantityMax=1,reagentSlotSchematics={
        {quantityRequired=2,required=true,reagents={{itemID=42},{itemID=43}}}}} end}
function GetMerchantNumItems() return largeMerchant and 10 or 1 end
function GetMerchantItemID(i) return largeMerchant and (500+i) or 100 end
C_MerchantFrame={GetItemInfo=function(i)
    if largeMerchant then
        return {name="远行商队补给品"..string.rep("货物",8)..i,price=50*i,stackCount=5,numAvailable=-1,hasExtendedCost=false}
    end
    return {name="饮水",price=50,stackCount=5,numAvailable=-1,hasExtendedCost=true}
end}
function GetMerchantItemCostInfo() return 1 end
function GetMerchantItemCostItem() return nil,2,"|Hitem:99|h[代币]|h" end
local frame
function CreateFrame()
    frame={scripts={},RegisterEvent=function() end,SetScript=function(self,k,v) self.scripts[k]=v end}
    return frame
end
for _,file in ipairs({"Snapshot","Live","Collections","Professions","Catalog"}) do
    assert(loadfile("WoWMCP/"..file..".lua"))("WoWMCP",M)
end
WoWMCPSettings={enabled=true}
local function flush()
    for i=1,1000 do if not frame.scripts.OnUpdate then return end; frame.scripts.OnUpdate() end
    error("background collection did not finish")
end
local function emit(phase,n)
    for i=1,n do
        local beforeCalls = aurasSecretCalls
        local msgs=M.liveFrames(function() end)
        assert(aurasSecretCalls - beforeCalls == 1, "ShouldAurasBeSecret called more than once per snapshot")
        local detail=M.nextDetailFrame()
        if detail then msgs[#msgs+1]=detail end
        io.write(phase," ",#msgs,"\n")
        for _,s in ipairs(msgs) do io.write(#s,"\n",s) end
        clock=clock+1
    end
end
local function event(name, ...) frame.scripts.OnEvent(frame, name, ...) end
M.setCollectionActive(true)
emit("startup",1)
flush(); emit("field",75)
event("TRADE_SKILL_SHOW"); event("MERCHANT_SHOW"); flush(); emit("shops",75)
event("MERCHANT_CLOSED"); event("TRADE_SKILL_CLOSE"); stack=9; event("BAG_UPDATE_DELAYED")
emit("changing",1); flush(); emit("after",75)
combat=true; emit("combat",12)
questProgress=3; event("QUEST_LOG_UPDATE"); flush(); emit("questchange",2)
event("QUEST_LOG_UPDATE"); flush(); emit("questchange",73)
for i=4,9 do
    questProgress=i; event("QUEST_LOG_UPDATE"); flush(); emit("rapidquests",1)
end
M.setCollectionActive(false); M.setCollectionActive(true); flush(); emit("relogin",1)

local function firstInventoryPage()
    for i=1,1000 do
        local packet, codes, page = M.nextDetailFrame()
        if packet and packet:sub(8,8)=="I" and page==1 then return packet, codes end
    end
    error("missing inventory page")
end
local packet, codes = firstInventoryPage()
codes[1] = "cached QR"
event("BAG_UPDATE_DELAYED"); flush()
local unchanged, sameCodes = firstInventoryPage()
assert(unchanged==packet and sameCodes[1]=="cached QR", "identical rescan evicted the stable QR")

-- Interrupt a suspended pickup scan at its first slot, then send multiple bag
-- updates before the next frame. Only the newest scan should finish and pack.
local originalInventory = M.collectors.inventory
local started, finished = 0, 0
M.collectors.inventory = function(step)
    started = started+1
    local doc = originalInventory(function()
        if started==1 then coroutine.yield() end
        step()
    end)
    finished = finished+1
    return doc
end
stack=10; event("BAG_UPDATE_DELAYED")
frame.scripts.OnUpdate()
assert(started==1 and finished==0)
stack=11; event("BAG_UPDATE_DELAYED")
stack=12; event("BAG_UPDATE_DELAYED")
assert(M.sample(function() end).catalog.manifest.inventory.status=="updating")
flush()
assert(started==2 and finished==1, "obsolete inventory scan ran to completion")
local changed, newCodes = firstInventoryPage()
assert(changed~=packet and newCodes[1]==nil, "a new revision used an obsolete QR")
emit("pickupburst",75)
M.collectors.inventory = originalInventory

-- UPDATE_INVENTORY_DURABILITY invalidates equipment without invalidating inventory.
local invScans = 0
M.collectors.inventory = function(step)
    invScans = invScans + 1
    return originalInventory(step)
end
local beforeDur = M.sample(function() end).catalog.manifest
local invRevBefore, eqRevBefore = beforeDur.inventory[1], beforeDur.equipment[1]
equipDurability = 36
event("UPDATE_INVENTORY_DURABILITY")
local midDur = M.sample(function() end).catalog.manifest
assert(midDur.equipment.status == "updating", "UPDATE_INVENTORY_DURABILITY did not invalidate equipment")
assert(type(midDur.inventory[1]) == "number" and midDur.inventory[1] == invRevBefore,
       "UPDATE_INVENTORY_DURABILITY invalidated inventory")
flush()
assert(invScans == 0, "UPDATE_INVENTORY_DURABILITY rescanned inventory")
local afterDur = M.sample(function() end).catalog.manifest
assert(afterDur.equipment[1] == eqRevBefore + 1 and afterDur.inventory[1] == invRevBefore)
M.collectors.inventory = originalInventory

-- Interrupt a suspended non-inventory (quests) scan when invalidated mid-scan.
local originalQuests = M.collectors.quests
local qStarted, qFinished = 0, 0
M.collectors.quests = function(step, previous)
    qStarted = qStarted + 1
    local doc = originalQuests(function()
        if qStarted == 1 then coroutine.yield() end
        step()
    end, previous)
    qFinished = qFinished + 1
    return doc
end
questProgress = 5; event("QUEST_LOG_UPDATE")
frame.scripts.OnUpdate()
assert(qStarted == 1 and qFinished == 0, "quests scan did not suspend")
questProgress = 6; event("QUEST_LOG_UPDATE")
assert(M.sample(function() end).catalog.manifest.quests.status == "updating")
flush()
assert(qStarted == 2 and qFinished == 1, "obsolete quests scan ran to completion")
M.collectors.quests = originalQuests
emit("questabort", 35)

-- Per-section independent cursors: small equipment update is not starved by a large professions section.
largeProf = true
event("TRADE_SKILL_SHOW"); flush()
equipDurability = 30
event("UPDATE_INVENTORY_DURABILITY"); flush()
emit("fairness", 24)

-- Newly opened multi-page merchant gets 2:1 first-pass priority without starving other sections.
largeMerchant = true
event("MERCHANT_SHOW"); flush()
emit("merchantprio", 25)
largeMerchant = false; largeProf = false
event("MERCHANT_CLOSED"); event("TRADE_SKILL_CLOSE"); flush()

-- pendingIDs filtering: uncached GetItemInfo marks partial even when hyperlink has a name;
-- unrelated GET_ITEM_INFO_RECEIVED is ignored, matching ID invalidates and resolves.
C_Item.GetItemInfo = function(ref)
    local s = tostring(ref)
    if ref == 555 or s:find("item:555:", 1, true) then
        if not item555Cached then return nil end
        return "未缓存护腕", "|Hitem:555:0|h[未缓存护腕]|h", 2, 40, 35, "护甲", "皮甲", 1, "INVTYPE_WRIST", nil, 100, 4, 2
    end
    if ref == 201 or s:find("item:201:", 1, true) then
        return "任务信件", "|Hitem:201:0:44|h[任务信件]|h", 1, 1, 0, "任务", "任务", 1, "INVTYPE_NON_EQUIP_IGNORE", nil, 0, 12, 0
    end
    if ref == 202 or s:find("item:202:", 1, true) then
        return "空白护符", "|Hitem:202:0:44|h[空白护符]|h", 2, 35, 30, "护甲", "其他", 1, "INVTYPE_TRINKET", nil, 50, 4, 0
    end
    if ref == 900 or s:find("item:900:", 1, true) then
        return "法杖", "|Hitem:900:0:44|h[法杖]|h", 3, 45, 40, "武器", "法杖", 1, "INVTYPE_2HWEAPON", nil, 500, 2, 10
    end
    if ref == 901 or s:find("item:901:", 1, true) then
        return "空白副手", "|Hitem:901:0:44|h[空白副手]|h", 2, 42, 38, "护甲", "其他", 1, "INVTYPE_HOLDABLE", nil, 200, 4, 0
    end
    return "物品", nil, 1, 20, 1, "消耗品", "其他", 20, "", nil, 5, 0, 0
end
pendingMode, item555Cached = true, false
event("BAG_UPDATE_DELAYED"); flush()
local mPartial = M.sample(function() end).catalog.manifest
assert(mPartial.inventory[6] == "partial", "uncached GetItemInfo did not mark inventory partial")
event("GET_ITEM_INFO_RECEIVED", 99999)
assert(frame.scripts.OnUpdate == nil, "unrelated GET_ITEM_INFO_RECEIVED scheduled rescan")
local mStillPartial = M.sample(function() end).catalog.manifest
assert(mStillPartial.inventory[6] == "partial" and mStillPartial.inventory[1] == mPartial.inventory[1],
       "unrelated GET_ITEM_INFO_RECEIVED invalidated inventory")
for i = 1, 25 do
    emit("pending_partial", 1)
    flush()
end
item555Cached = true
event("GET_ITEM_INFO_RECEIVED", 555)
assert(frame.scripts.OnUpdate ~= nil, "matching GET_ITEM_INFO_RECEIVED did not schedule rescan")
assert(M.sample(function() end).catalog.manifest.inventory.status == "updating",
       "matching GET_ITEM_INFO_RECEIVED did not invalidate inventory")
flush()
assert(M.sample(function() end).catalog.manifest.inventory[6] == "ready",
       "resolved item did not clear partial status")
emit("pending_resolved", 25)
pendingMode = false

-- Live GCD compaction + secret modRate, Collections/Professions fixes (Herbalism 182 vs Mining 186).
M.clearProfessionBooks()
event("TRADE_SKILL_SHOW"); flush(); event("TRADE_SKILL_CLOSE"); flush()
KEYRING_CONTAINER = -2
gcdMode, spellRankMode, bagFixMode, questCollapsed, profMode = true, true, true, true, "herb"
event("SPELLS_CHANGED")
event("BAG_UPDATE_DELAYED")
event("PLAYER_EQUIPMENT_CHANGED")
event("QUEST_LOG_UPDATE")
event("SKILL_LINES_CHANGED")
flush()
emit("fixes_herb", 40)

profMode = "mining"
event("SKILL_LINES_CHANGED"); flush()
emit("fixes_mining", 30)

-- Two recipes share both uncached reagents. Their names arrive separately after closing the book.
profMode = "herb"
M.clearProfessionBooks()
local names, itemInfoNames, requested = {}, {}, {}
C_Item.GetItemNameByID = function(id) return names[id] end
C_Item.GetItemInfo = function(id) return itemInfoNames[id] end
C_Item.RequestLoadItemDataByID = function(id) requested[id] = (requested[id] or 0) + 1 end
local recipeReads = 0
C_TradeSkillUI.GetRecipeInfo = function(id)
    recipeReads = recipeReads + 1
    return {learned=true, name="配方"..id}
end
event("TRADE_SKILL_SHOW"); flush()
assert(requested[42] == 1 and requested[43] == 1)
emit("late_reagents_open", 1)
C_Item.GetItemCount = function() return 99 end
event("TRADE_SKILL_CLOSE"); flush()
names[42] = "银叶草"
event("GET_ITEM_INFO_RECEIVED", 42)
assert(frame.scripts.OnUpdate, "closing the profession lost its pending reagents")
flush()
event("GET_ITEM_INFO_RECEIVED", 42)
assert(not frame.scripts.OnUpdate, "a resolved reagent still triggers a scan")
itemInfoNames[43] = "宁神花"
event("ITEM_DATA_LOAD_RESULT", 43)
assert(frame.scripts.OnUpdate, "resolving the first reagent lost the second")
flush()
assert(recipeReads == 2, "resolving names reopened or rescanned a closed book")
emit("late_reagents_closed", 45)

-- World chat filtering, hyperlink/color cleanup, UTF-8 truncation, sender dedup, and throttle.
event("CHAT_MSG_CHANNEL", "交易频道噪音", "商人", "", "2. 交易", "", "", 0, 2, "交易")
event("CHAT_MSG_CHANNEL", secret, "保密人", "", "4. 大脚世界频道", "", "", 0, 4, "大脚世界频道")
event("CHAT_MSG_CHANNEL", "|cnIQ4:|Hitem:17741::::::::53|h[自然的拥抱]|h|r 黑石深渊来1奶\228\184", "张三", "", "4. 大脚世界频道", "", "", 0, 4, "大脚世界频道")
flush()
emit("world_chat_first", 12)
-- Burst during cooldown should buffer without interrupting current revision until cooldown expires.
event("CHAT_MSG_CHANNEL", "玛拉顿公主车来DPS", "李四", "", "4. 大脚世界频道", "", "", 0, 4, "大脚世界频道")
event("CHAT_MSG_CHANNEL", "黑石深渊竞技场来DPS " .. string.rep("刷屏", 40), "张三", "", "4. 大脚世界频道", "", "", 0, 4, "大脚世界频道")
assert(not frame.scripts.OnUpdate, "world_chat cooldown should hold burst messages")
uiClock = uiClock + 16
clock = clock + 16
M.sample(function() end)
assert(frame.scripts.OnUpdate, "world_chat pending messages should flush after cooldown")
flush()
emit("world_chat_second", 12)

-- collectors.world_chat must copy atomically without invoking step() mid-loop.
local atomicDoc = M.collectors.world_chat(function() error("world_chat collector must not yield") end)
assert(#atomicDoc.entries == 2, "atomic world_chat copy lost entries")

-- Double-15s cooldown fix: priority broadcast completing 10s after build must NOT push cooldown out to +25s.
uiClock = uiClock + 16
clock = clock + 16
M.sample(function() end)
event("CHAT_MSG_CHANNEL", "  \000\007|cn not a color: 保留\027文本\n\t\127 \228\184  ", "王五\000\127", "", "4. 大脚世界频道", "", "", 0, 4, "大脚世界频道")
assert(not M.recordWorldChat("  \000\007\127\228\184  ", "空人", "4. 大脚世界频道", "大脚世界频道"),
       "control-char-only world chat should be rejected")
flush()
-- Simulate priority passes finishing 10s after build.
uiClock = uiClock + 10
clock = clock + 10
emit("world_chat_hardened", 12)
-- Queue another shout and advance only 6s (16s since build, 6s since priority finish).
event("CHAT_MSG_CHANNEL", "15秒节流回归测试", "赵六", "", "4. 大脚世界频道", "", "", 0, 4, "大脚世界频道")
assert(not frame.scripts.OnUpdate, "world_chat should still wait remaining 5s before 15s build mark")
uiClock = uiClock + 6
clock = clock + 6
M.sample(function() end)
assert(frame.scripts.OnUpdate, "world_chat should flush 15s after build without double-15s cooldown")
flush()

-- /wowmcp off clears worldChatLog and stops recording new CHAT_MSG_CHANNEL events.
WoWMCPSettings.enabled = false
M.setCollectionActive(false)
assert(#M.collectors.world_chat().entries == 0, "disabling addon did not clear worldChatLog")
event("CHAT_MSG_CHANNEL", "关闭后不应记录的消息", "路人甲", "", "4. 大脚世界频道", "", "", 0, 4, "大脚世界频道")
assert(#M.collectors.world_chat().entries == 0, "CHAT_MSG_CHANNEL recorded while WoWMCPSettings.enabled is false")
WoWMCPSettings.enabled = true
M.setCollectionActive(true)
flush()
assert(#M.collectors.world_chat().entries == 0, "stale messages leaked across /wowmcp off -> on")
event("CHAT_MSG_CHANNEL", "重新开启后的消息", "路人乙", "", "4. 大脚世界频道", "", "", 0, 4, "大脚世界频道")
assert(#M.collectors.world_chat().entries == 1, "CHAT_MSG_CHANNEL did not resume after /wowmcp on")
