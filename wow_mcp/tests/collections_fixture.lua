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
function GetTotemInfo(i)
    if i==1 then return true,"火图腾",GetTime()-10,60,nil,1,5174 end
    if i==3 then return secret,secret,secret,secret end
    return false
end
C_Secrets={ShouldAurasBeSecret=function() return false end,
    ShouldUnitAuraIndexBeSecret=function(unit) return unit=="party2" end}
C_UnitAuras={GetAuraDataByIndex=function(unit,i)
    if unit=="party1" and i==1 then return {name="毒",spellId=3358,dispelName="Poison",applications=2} end
end}
local questProgress = 2
C_QuestLog={
    GetNumQuestLogEntries=function() return 6,5 end, GetNumQuestWatches=function() return 1 end,
    GetQuestIDForQuestWatchIndex=function() return 11 end, GetTitleForQuestID=function(id) return "任务"..id end,
    GetInfo=function(i) return i==1 and {isHeader=true,title="荒芜之地"} or {questID=i+9,title="任务"..(i+9),level=44} end,
    GetQuestObjectives=function(id) return {{text="寻找"..string.rep("材料",35)..id,numFulfilled=questProgress,numRequired=7,finished=false},
        {text="已交谈",numFulfilled=1,numRequired=1,finished=true}} end,
    IsComplete=function() return false end, ReadyForTurnIn=function() return false end,
}
NUM_BAG_SLOTS=4
local stack=7
C_Container={GetContainerNumSlots=function(b) return (b==0 or b==4) and 2 or 0 end,
    GetContainerNumFreeSlots=function() return 1,0 end,
    GetContainerItemInfo=function(b,s) if s==1 then return {itemID=100+b,itemName="饮水"..b,stackCount=stack} end end}
function GetMoney() return 12345 end
function GetInventoryItemID(_,s) if s==16 then return 900 end end
function GetInventoryItemLink(_,s) if s==16 then return "|Hitem:900:0|h[法杖]|h" end end
function GetInventoryItemDurability(s) if s==16 then return 48,60 end end
C_Item={GetItemNameByID=function(i) return "材料"..i end,GetItemCount=function() return 10 end,
    GetItemStats=function() return {ITEM_MOD_INTELLECT_SHORT=4} end}
Enum={SpellBookSpellBank={Player=0},SpellBookItemType={Spell=1,FutureSpell=3}}
C_SpellBook={GetNumSpellBookSkillLines=function() return 1 end,
    GetSpellBookSkillLineInfo=function() return {itemIndexOffset=0,numSpellBookItems=5,name="恢复"} end,
    GetSpellBookItemInfo=function(i) return {itemType=i==5 and 3 or 1,spellID=1000+i,isPassive=i==4,isOffSpec=false} end,
    GetSpellBookItemName=function(i) return "技能"..i, "等级 "..i end}
C_Spell={GetSpellCooldown=function(id)
    if id==1002 then return {isActive=true, isEnabled=true,startTime=GetTime()-2,duration=7,modRate=1} end
    if id==1003 then return secret end
    return {isActive=false,isEnabled=true,duration=0}
end}
function GetProfessions() return 1,nil,3 end
function GetProfessionInfo(i) return i==1 and "炼金" or "烹饪",nil,125,225,nil,nil,i==1 and 171 or 185 end
C_TradeSkillUI={GetBaseProfessionInfo=function() return {professionID=171,professionName="炼金"} end,
    GetAllRecipeIDs=function() return {210,211} end,
    GetRecipeInfo=function(id) return {learned=id==210,name="治疗药水"} end,
    GetCraftableCount=function() return 5 end,
    GetRecipeSchematic=function() return {outputItemID=118,quantityMin=1,quantityMax=1,reagentSlotSchematics={
        {quantityRequired=2,required=true,reagents={{itemID=42},{itemID=43}}}}} end}
function GetMerchantNumItems() return 1 end
function GetMerchantItemID() return 100 end
C_MerchantFrame={GetItemInfo=function() return {name="饮水",price=50,stackCount=5,numAvailable=-1,hasExtendedCost=true} end}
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
        local msgs=M.liveFrames(function() end)
        local detail=M.nextDetailFrame()
        if detail then msgs[#msgs+1]=detail end
        io.write(phase," ",#msgs,"\n")
        for _,s in ipairs(msgs) do io.write(#s,"\n",s) end
        clock=clock+1
    end
end
local function event(name) frame.scripts.OnEvent(frame,name) end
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
