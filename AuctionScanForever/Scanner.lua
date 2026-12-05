local addonName, addon = ...
local events = CreateFrame("Frame")
local db, active, button, archiveJob
local houseOpen = false
local REQUEST_INTERVAL = 15 * 60
local RESPONSE_TIMEOUT = 120
local CACHE_DELAYS = {2, 5}
local FRAME_BUDGET = 0.002
local MAX_ROWS_PER_FRAME = 250

local function say(message)
    print("|cffffd100拍卖行扫描|r " .. message)
end

local function refreshButton()
    if not button then return end
    local label = "扫描拍卖行"
    if active then
        if not active.total then
            label = "等待返回 · 停止"
        elseif active.loader then
            label = "加载物品 · 停止"
        else
            local length = active.indices and #active.indices or active.total
            local progress = 100 * active.cursor / math.max(1, length)
            local phase = active.pass > 0 and "补读 " or ""
            label = ("%s%.1f%% · 停止"):format(phase, progress)
        end
    end
    if button:GetText() ~= label then button:SetText(label) end
end

local function stopScan(message)
    local scan = active
    if not scan then return end
    active = nil
    events:SetScript("OnUpdate", nil)
    events:UnregisterEvent("REPLICATE_ITEM_LIST_UPDATE")
    if scan.timer then scan.timer:Cancel() end
    if scan.loader then scan.loader:Cancel() end
    refreshButton()
    if message then say(message) end
end

local function schedule(scan, delay, callback)
    local timer
    timer = C_Timer.NewTimer(delay, function()
        if active == scan and scan.timer == timer then
            scan.timer = nil
            callback(scan)
        end
    end)
    scan.timer = timer
end

local function finish(scan)
    local snapshot = scan.snapshot
    addon.FillLocation(snapshot)
    local key, unassigned = addon.SnapshotKey(snapshot)
    db.snapshots[key] = snapshot
    db.latestKey = key
    if addon.InvalidatePriceCache then addon.InvalidatePriceCache() end
    stopScan()
    local message = ("扫描完成，共 %d 条挂单、%d 件物品。"):format(snapshot.listings, snapshot.quantity)
    if unassigned then
        message = message .. "市场信息不全，本次行情已单独保存。"
    end
    if snapshot.unlinkedListings > 0 then
        message = message .. ("其中 %d 条缺少原挂单链接，%d 条已取得基础物品链接。"):format(
            snapshot.unlinkedListings, snapshot.baseLinkedListings or 0)
    end
    say(message .. "输入 /reload 或正常退出角色即可写入本地文件。")
end

local onUpdate
local function prepareRetry(scan)
    local function resume()
        if active ~= scan then return end
        scan.loader = nil
        schedule(scan, CACHE_DELAYS[scan.pass], function()
            events:SetScript("OnUpdate", onUpdate)
        end)
        refreshButton()
    end
    if scan.pass == 1 and next(scan.coldIDs) then
        local ids = {}
        for id in pairs(scan.coldIDs) do ids[#ids + 1] = id end
        scan.loader = addon.LoadBaseItems(ids, function(id, name, link)
            scan.baseItems[id] = {name = name, link = link}
        end, resume)
        scan.coldIDs = nil
    end
    if not scan.loader then resume() end
end

local function readBatch(scan)
    if C_AuctionHouse.GetNumReplicateItems() ~= scan.total then
        stopScan("挂单列表在读取中发生变化，本次扫描已停止。")
        return
    end
    local length = scan.indices and #scan.indices or scan.total
    local limit = math.min(length, scan.cursor + MAX_ROWS_PER_FRAME)
    local deadline = GetTimePreciseSec() + FRAME_BUDGET
    while scan.cursor < limit do
        local index = scan.indices and scan.indices[scan.cursor + 1] or scan.cursor
        scan.cursor = scan.cursor + 1
        local recorded, coldID = addon.ReadListing(scan.snapshot, index, scan.pass == #CACHE_DELAYS, scan.baseItems)
        if active ~= scan then return end
        if not recorded then
            if scan.pass == #CACHE_DELAYS then
                stopScan("部分挂单的物品编号、价格或数量仍未就绪，已保留上次记录。")
                return
            end
            scan.missing[#scan.missing + 1] = index
            if scan.pass == 0 and coldID then scan.coldIDs[coldID] = true end
        end
        if GetTimePreciseSec() >= deadline then break end
    end
    if scan.cursor == length then
        if #scan.missing == 0 then
            finish(scan)
            return
        end
        scan.pass = scan.pass + 1
        scan.indices, scan.missing, scan.cursor = scan.missing, {}, 0
        events:SetScript("OnUpdate", nil)
        prepareRetry(scan)
    end
    refreshButton()
end

onUpdate = function()
    -- A rejected cache read must stop the worker before another frame calls it.
    local ok = pcall(readBatch, active)
    if not ok then stopScan("客户端暂时无法读取挂单，已保留上次记录。") end
end

local function receiveResults()
    local scan = active
    if not scan or scan.total ~= nil then return end
    -- The same event also fires as individual items enter the client cache.
    events:UnregisterEvent("REPLICATE_ITEM_LIST_UPDATE")
    local ok, total = pcall(C_AuctionHouse.GetNumReplicateItems)
    if not ok or type(total) ~= "number" or total < 0 or total ~= math.floor(total) then
        stopScan("客户端未提供有效的挂单数量，已保留上次记录。")
        return
    end
    if scan.timer then
        scan.timer:Cancel()
        scan.timer = nil
    end
    local snapshot = scan.snapshot
    snapshot.scannedAt = GetServerTime()
    snapshot.items, snapshot.listings, snapshot.quantity, snapshot.unlinkedListings = {}, 0, 0, 0
    scan.total, scan.cursor, scan.pass, scan.missing = total, 0, 0, {}
    scan.coldIDs, scan.baseItems = {}, {}
    events:SetScript("OnUpdate", onUpdate)
    refreshButton()
end

local function cooldown()
    local last = db and db.lastRequestAt
    local now = GetServerTime()
    if type(last) == "number" and last <= now then
        return math.max(0, REQUEST_INTERVAL - (now - last))
    end
    return 0
end

local function showStatus()
    if active then
        if active.loader then
            say(("正在加载缺链接物品的数据，已处理 %d / %d 个物品 ID。"):format(active.loader.processed, active.loader.total))
        elseif active.total then
            if active.indices then
                say(("已补读 %d / %d 条待补挂单，共已记录 %d / %d 条。"):format(
                    active.cursor, #active.indices, active.snapshot.listings, active.total))
            else
                say(("已检查 %d / %d 条挂单，已记录 %d 条。"):format(active.cursor, active.total, active.snapshot.listings))
            end
        else
            say("已请求全量扫描，正在等待拍卖行返回。")
        end
    elseif archiveJob then
        say(("正在补全上次存档的基础物品链接，已处理 %d / %d 个物品 ID。"):format(archiveJob.processed, archiveJob.total))
    else
        local snapshot = db and db.snapshots[db.latestKey]
        if snapshot then
            local market = snapshot.realm or (snapshot.gameModeID and ("游戏模式 %d"):format(snapshot.gameModeID))
                or snapshot.character or "区服未提供"
            local place = snapshot.zone or (snapshot.mapID and ("地图 %d"):format(snapshot.mapID)) or "地点未提供"
            say(("上次完成于 %s，%s · %s，共 %d 条挂单、%d 件。"):format(
                date("%Y-%m-%d %H:%M", snapshot.scannedAt), market, place, snapshot.listings, snapshot.quantity))
        else
            say("还没有完整的扫描记录。")
        end
    end
    local remaining = cooldown()
    if remaining > 0 then
        say(("下次可请求扫描还需 %d 分 %02d 秒。"):format(math.floor(remaining / 60), remaining % 60))
    end
end

local function stopArchive()
    if archiveJob then
        archiveJob:Cancel()
        archiveJob = nil
    end
end

local function repairSavedLinks()
    if active or archiveJob then
        showStatus()
        return
    end
    local snapshot = db and db.snapshots[db.latestKey]
    if not snapshot or not snapshot.unlinkedListings or snapshot.unlinkedListings == 0 then
        say("最近一次存档没有待补的物品链接。")
        return
    end
    local ids, covered = {}, 0
    for key, item in pairs(snapshot.items) do
        if type(key) == "number" then
            if item.baseLink then
                covered = covered + item.listings
            else
                ids[#ids + 1] = key
            end
        end
    end
    snapshot.baseLinkedListings = covered
    if #ids == 0 then
        say(("这 %d 条挂单已全部取得基础物品链接。"):format(covered))
        return
    end
    archiveJob = addon.LoadBaseItems(ids, function(id, name, link)
        local item = snapshot.items[id]
        item.baseName, item.baseLink = name, link
        snapshot.baseLinkedListings = snapshot.baseLinkedListings + item.listings
    end, function()
        archiveJob = nil
        say(("原挂单链接缺失的 %d 条中，%d 条已补上基础物品链接。输入 /reload 或正常退出角色即可写入文件。"):format(
            snapshot.unlinkedListings, snapshot.baseLinkedListings))
    end)
    if archiveJob then
        say(("正在为原存档补全 %d 个物品 ID 的基础链接。"):format(#ids))
    else
        say("当前客户端未提供所需的物品资料接口。")
    end
end

local function startScan()
    if active then
        showStatus()
        return
    end
    if not houseOpen then
        say("请先与拍卖师交谈，打开拍卖行。")
        return
    end
    if not db then
        say("本地数据库格式无法识别，请保留已有文件。")
        return
    end
    local ah = C_AuctionHouse
    if not (ah and ah.ReplicateItems and ah.GetNumReplicateItems and ah.GetReplicateItemInfo
        and ah.GetReplicateItemLink and ah.IsThrottledMessageSystemReady) then
        say("当前客户端未提供所需的拍卖行扫描接口。")
        return
    end
    if cooldown() > 0 then
        showStatus()
        return
    end
    if not ah.IsThrottledMessageSystemReady() then
        say("拍卖行正在处理其他请求，请稍后再点扫描。")
        return
    end
    stopArchive()
    local scan = {snapshot = {}, requesting = true}
    active = scan
    refreshButton()
    events:RegisterEvent("REPLICATE_ITEM_LIST_UPDATE")
    schedule(scan, RESPONSE_TIMEOUT, function()
        stopScan("两分钟内未收到服务器的全量数据，已保留上次记录。可用 /ahscan status 查看下次扫描时间。")
    end)
    local requestedAt = GetServerTime()
    local sent = pcall(ah.ReplicateItems)
    scan.requesting = nil
    if sent then
        db.lastRequestAt = requestedAt
        addon.FillLocation(scan.snapshot)
        say("已请求扫描，请保持拍卖行打开。")
    else
        stopScan("客户端未接受本次扫描请求，请稍后再试。")
    end
end

-- A separate full query can replace the rows even when the listing count stays the same.
if hooksecurefunc and C_AuctionHouse and C_AuctionHouse.ReplicateItems then
    pcall(hooksecurefunc, C_AuctionHouse, "ReplicateItems", function()
        if active and active.total and not active.requesting then
            stopScan("另一个全量查询可能替换当前挂单，本次读取已停止，已保留上次记录。")
        end
    end)
end

local function ensureButton()
    local panel = AuctionHouseFrame
    if button or not panel then return end
    -- Ordinary children of the panel are drawn under the title's NineSlice artwork.
    local title = panel.TitleContainer or panel.NineSlice or panel
    button = CreateFrame("Button", nil, title, "UIPanelButtonTemplate")
    button:SetSize(120, 20)
    if panel.CloseButton then
        button:SetPoint("RIGHT", panel.CloseButton, "LEFT", -4, 0)
    else
        button:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -35, -2)
    end
    button:SetScript("OnClick", function()
        if active then stopScan("已停止扫描。") else startScan() end
    end)
    refreshButton()
end

events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("AUCTION_HOUSE_SHOW")
events:RegisterEvent("AUCTION_HOUSE_CLOSED")
events:RegisterEvent("AUCTION_HOUSE_DISABLED")
events:RegisterEvent("PLAYER_INTERACTION_MANAGER_FRAME_SHOW")
events:RegisterEvent("PLAYER_INTERACTION_MANAGER_FRAME_HIDE")
events:RegisterEvent("PLAYER_LEAVING_WORLD")
events:SetScript("OnEvent", function(_, event, arg1)
    if event == "PLAYER_INTERACTION_MANAGER_FRAME_SHOW" or event == "PLAYER_INTERACTION_MANAGER_FRAME_HIDE" then
        if arg1 ~= Enum.PlayerInteractionType.Auctioneer then return end
        event = event == "PLAYER_INTERACTION_MANAGER_FRAME_SHOW" and "AUCTION_HOUSE_SHOW" or "AUCTION_HOUSE_CLOSED"
    end
    if event == "ADDON_LOADED" then
        if arg1 == addonName then
            if AuctionScanForeverDB == nil then
                AuctionScanForeverDB = {version = 1, snapshots = {},
                    offerColumns = "quantity,minBidCopper,bidCopper,buyoutCopper"}
            end
            if type(AuctionScanForeverDB) == "table" and AuctionScanForeverDB.version == 1
                and type(AuctionScanForeverDB.snapshots) == "table" then
                db = AuctionScanForeverDB
            end
            if AuctionHouseFrame then
                houseOpen = C_PlayerInteractionManager.IsInteractingWithNpcOfType(Enum.PlayerInteractionType.Auctioneer)
                ensureButton()
            end
        elseif arg1 == "Blizzard_AuctionHouseUI" then
            ensureButton()
        end
    elseif event == "AUCTION_HOUSE_SHOW" then
        houseOpen = true
        ensureButton()
    elseif event == "REPLICATE_ITEM_LIST_UPDATE" then
        receiveResults()
    else
        houseOpen = false
        if event == "PLAYER_LEAVING_WORLD" then stopArchive() end
        stopScan("已离开拍卖行或拍卖服务已关闭，本次扫描已停止。")
    end
end)

SLASH_AUCTIONSCANFOREVER1 = "/ahscan"
SlashCmdList.AUCTIONSCANFOREVER = function(message)
    local command = (message or ""):match("^%s*(.-)%s*$"):lower()
    if command == "" then
        startScan()
    elseif command == "status" then
        showStatus()
    elseif command == "links" then
        repairSavedLinks()
    elseif command == "tooltip" or command:match("^tooltip%s+") then
        if not db then
            say("本地数据库格式无法识别，请保留已有文件。")
            return
        end
        local arg = command:match("^tooltip%s+(%S+)$")
        if command == "tooltip" then
            db.tooltipEnabled = not (db.tooltipEnabled ~= false)
            say(db.tooltipEnabled and "物品提示价格显示已开启。" or "物品提示价格显示已关闭。")
        elseif arg == "on" then
            db.tooltipEnabled = true
            say("物品提示价格显示已开启。")
        elseif arg == "off" then
            db.tooltipEnabled = false
            say("物品提示价格显示已关闭。")
        else
            local state = db.tooltipEnabled ~= false and "已开启" or "已关闭"
            say("用法：/ahscan tooltip [on|off]（当前：" .. state .. "）。")
        end
    elseif command == "stop" then
        if archiveJob then
            stopArchive()
            say("已停止补全，已取得的基础链接已保留。")
        elseif active then
            stopScan("已停止扫描。")
        else
            say("当前没有进行中的扫描。")
        end
    else
        say("/ahscan 开始扫描，/ahscan links 补全上次存档的基础链接，/ahscan status 查看进度，/ahscan tooltip [on|off] 开关提示价格，/ahscan stop 停止。")
    end
end
