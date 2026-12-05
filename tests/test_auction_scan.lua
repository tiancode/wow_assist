-- Run with lua tests/test_auction_scan.lua [path to the installed addon].
local root = arg[1] or "AuctionScanForever"
local name = "AuctionScanForever"
local cases = 0

local function test(title, run)
    local ok, err = pcall(run)
    assert(ok, title .. ": " .. tostring(err))
    cases = cases + 1
end

local function equal(actual, expected)
    assert(actual == expected, ("expected %s, got %s"):format(tostring(expected), tostring(actual)))
end

local function loadAddonFile(path, env, ns)
    local chunk
    if setfenv then
        chunk = assert(loadfile(path))
        setfenv(chunk, env)
    else
        chunk = assert(loadfile(path, "t", env))
    end
    chunk(name, ns)
end

local function cloth(qty, buyout)
    return {id = 2589, name = "亚麻布", link = "|cffffffff|Hitem:2589|h[亚麻布]|h|r",
        qty = qty, minBid = 0, bid = 0, buyout = buyout}
end

local function auctionPanel()
    -- PortraitFrameTemplate draws its border above ordinary children of the main panel.
    return {level = 10, NineSlice = {level = 500}, TitleContainer = {level = 510}, CloseButton = {level = 510}}
end

local function client(saved, alreadyOpen, setupEnv)
    local c = {
        clock = 1800000000, cpu = 0, cpuStep = 0, calls = 0, reads = 0, ready = true,
        zone = "奥格瑞玛", map = 1454, realm = "测试服", faction = "Horde", region = 5,
        rows = {}, timers = {}, messages = {}, frames = {},
    }
    local env = setmetatable({AuctionScanForeverDB = saved, SlashCmdList = {}}, {__index = _G})
    env._G = env
    c.env = env
    env.Enum = {PlayerInteractionType = {Auctioneer = 21}}
    env.C_PlayerInteractionManager = {IsInteractingWithNpcOfType = function(kind)
        equal(kind, env.Enum.PlayerInteractionType.Auctioneer)
        return alreadyOpen == true
    end}
    if alreadyOpen then env.AuctionHouseFrame = auctionPanel() end
    env.print = function(message) table.insert(c.messages, message) end
    env.GetCurrentRegion = function() return c.region end
    env.GetRealmName = function() return c.realm end
    env.GetRealZoneText = function() return c.zone end
    env.GetZoneText = function() return c.displayZone end
    env.C_GameRules = {GetCurrentGameModeRecordID = function() return c.mode end}
    env.UnitFullName = function(unit) equal(unit, "player"); return c.firstName, c.surname end
    env.UnitFactionGroup = function(unit) equal(unit, "player"); return c.faction end
    env.C_Map = {GetBestMapForUnit = function(unit) equal(unit, "player"); return c.map end}
    env.GetServerTime = function() return c.clock end
    env.GetTime = function() return c.clock end
    env.GetTimePreciseSec = function() c.cpu = c.cpu + c.cpuStep; return c.cpu end
    env.date = os.date
    env.C_Timer = {NewTimer = function(delay, callback)
        local timer = {due = c.clock + delay, callback = callback,
            Cancel = function(self) self.cancelled = true end}
        table.insert(c.timers, timer)
        return timer
    end}
    env.CreateFrame = function(kind, _, parent)
        local frame = {events = {}, scripts = {}, parent = parent, level = parent and parent.level + 1 or 0}
        function frame:RegisterEvent(event) self.events[event] = true end
        function frame:UnregisterEvent(event) self.events[event] = nil end
        function frame:SetScript(key, fn) self.scripts[key] = fn end
        function frame:SetText(text) self.text = text end
        function frame:GetText() return self.text end
        function frame:SetSize() end
        function frame:SetPoint(...) self.point = {...} end
        table.insert(c.frames, frame)
        if kind == "Button" then c.button = frame else c.events = frame end
        return frame
    end
    local function rowAt(index)
        assert(index >= 0 and index < (c.total or #c.rows), "invalid replicate index " .. index)
        return c.rowAt and c.rowAt(index) or assert(c.rows[index + 1])
    end
    env.C_AuctionHouse = {
        IsThrottledMessageSystemReady = function() return c.ready end,
        ReplicateItems = function()
            c.calls = c.calls + 1
            if c.reject then error("request rejected") end
            if c.immediate then c:event("REPLICATE_ITEM_LIST_UPDATE") end
        end,
        GetNumReplicateItems = function() return c.total or #c.rows end,
        GetReplicateItemInfo = function(index)
            c.reads = c.reads + 1
            if c.readError then error("cache unavailable") end
            local r = rowAt(index)
            return r.name, 134414, r.qty, 2, true, 10, "level", r.minBid, 999,
                r.buyout, r.bid, nil, nil, nil, nil, 0, r.id, r.allInfo
        end,
        GetReplicateItemLink = function(index) return rowAt(index).link end,
    }
    env.hooksecurefunc = function(api, method, callback)
        equal(api, env.C_AuctionHouse)
        equal(method, "ReplicateItems")
        local original = api[method]
        api[method] = function(...) original(...); callback(...) end
    end
    if setupEnv then setupEnv(env, c) end
    local ns = {}
    c.addon = ns
    local declared = false
    for line in io.lines(root .. "/" .. name .. ".toc") do
        line = line:gsub("\r$", "")
        if line == "## SavedVariables: AuctionScanForeverDB" then declared = true end
        if line:match("%.lua$") then loadAddonFile(root .. "/" .. line, env, ns) end
    end
    assert(declared)
    function c:event(event, ...)
        if self.events.events[event] then self.events.scripts.OnEvent(self.events, event, ...) end
    end
    function c:open()
        self.env.AuctionHouseFrame = self.env.AuctionHouseFrame or auctionPanel()
        self:event("AUCTION_HOUSE_SHOW")
    end
    function c:cmd(command) self.env.SlashCmdList.AUCTIONSCANFOREVER(command or "") end
    function c:frame()
        local update = self.events.scripts.OnUpdate
        if update then update(self.events, 1/60) end
    end
    function c:advance(seconds)
        self.clock = self.clock + seconds
        for _, timer in ipairs(self.timers) do
            if not timer.cancelled and not timer.fired and timer.due <= self.clock then
                timer.fired = true
                timer.callback()
            end
        end
    end
    function c:scan(rows)
        self.rows = rows
        self:open()
        self:cmd()
        self:event("REPLICATE_ITEM_LIST_UPDATE")
        self:frame()
    end
    function c:latest()
        return self.db.snapshots[self.db.latestKey]
    end
    c:event("ADDON_LOADED", name)
    c.db = env.AuctionScanForeverDB
    return c
end

test("only an explicit request inside the auction house starts a scan", function()
    local c = client()
    c:cmd()
    c:event("REPLICATE_ITEM_LIST_UPDATE")
    c:open()
    c:event("ADDON_LOADED", "Blizzard_AuctionHouseUI")
    equal(#c.frames, 2)
    equal(c.button.text, "扫描拍卖行")
    c:advance(1800)
    equal(c.calls, 0)
    c.ready = false
    c.button.scripts.OnClick()
    equal(c.calls, 0)
    c.ready = true
    c.button.scripts.OnClick()
    c:cmd()
    c:event("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
    c:frame()
    equal(c.calls, 1)
    equal(c.reads, 0)
    equal(c:latest(), nil)
end)

test("the scan button clears the title artwork and sits left of the close button", function()
    local c = client()
    c:open()
    local panel, button = c.env.AuctionHouseFrame, c.button
    assert(button.level > panel.NineSlice.level, "button is behind the auction house border")
    equal(button.parent, panel.TitleContainer)
    equal(button.point[1], "RIGHT")
    equal(button.point[2], panel.CloseButton)
    equal(button.point[3], "LEFT")
    assert(button.point[4] < 0)
    c:event("AUCTION_HOUSE_CLOSED")
    c:open()
    equal(c.button, button)
    button.scripts.OnClick()
    equal(c.calls, 1)
end)

test("a late-created panel can place the button without a title container or close anchor", function()
    local c = client()
    c:event("AUCTION_HOUSE_SHOW")
    equal(c.button, nil)
    local panel = auctionPanel()
    panel.TitleContainer, panel.CloseButton = nil, nil
    c.env.AuctionHouseFrame = panel
    c:event("ADDON_LOADED", "Blizzard_AuctionHouseUI")
    equal(c.button.parent, panel.NineSlice)
    assert(c.button.level > panel.NineSlice.level)
    equal(c.button.point[1], "TOPRIGHT")
    equal(c.button.point[2], panel)
end)

test("exact lot prices, bid-only auctions, duplicates and equipment variants", function()
    local c = client()
    local a = {id = 100, qty = 1, minBid = 550, bid = 625, buyout = 0,
        name = "野熊之剑", link = "|Hitem:100::::::-9|h[野熊之剑]|h"}
    local b = {id = 100, qty = 1, minBid = 10, bid = 0, buyout = 5000000001,
        name = "猛虎之剑", link = "|Hitem:100::::::-4|h[猛虎之剑]|h"}
    c:scan({cloth(20, 40000), cloth(20, 40000), cloth(1, 2500), a, b})
    local s = c:latest()
    equal(s.listings, 5)
    equal(s.quantity, 43)
    equal(s.scannedAt, c.clock)
    equal(s.playerFaction, "Horde")
    equal(s.realm, c.realm)
    local item = s.items["item:2589"]
    equal(item.name, "亚麻布")
    equal(item.listings, 3)
    equal(item.quantity, 41)
    equal(item.minUnitBuyoutCopper, 2000)
    equal(item.offers["20,0,0,40000"], 2)
    equal(s.items["item:100::::::-9"].offers["1,550,625,0"], 1)
    equal(s.items["item:100::::::-9"].minUnitBuyoutCopper, nil)
    equal(s.items["item:100::::::-4"].offers["1,10,0,5000000001"], 1)
    equal(c.events.scripts.OnUpdate, nil)
    equal(c.button.text, "扫描拍卖行")
    c:cmd(" STATUS ")
    assert(c.messages[#c.messages - 1]:find("5 条挂单、43 件", 1, true))
end)

test("the modern interaction events recognize only the auctioneer and support late load", function()
    local c = client()
    local auctioneer = c.env.Enum.PlayerInteractionType.Auctioneer
    c.env.AuctionHouseFrame = auctionPanel()
    c:event("ADDON_LOADED", "Blizzard_AuctionHouseUI")
    c:event("PLAYER_INTERACTION_MANAGER_FRAME_SHOW", 99)
    c:cmd()
    equal(c.calls, 0)
    c:event("PLAYER_INTERACTION_MANAGER_FRAME_SHOW", auctioneer)
    c.button.scripts.OnClick()
    c:event("PLAYER_INTERACTION_MANAGER_FRAME_HIDE", 99)
    equal(c.button.text, "等待返回 · 停止")
    c:event("PLAYER_INTERACTION_MANAGER_FRAME_HIDE", auctioneer)
    equal(c.button.text, "扫描拍卖行")
    c:advance(900); c:cmd()
    equal(c.calls, 1)
    c = client(nil, true)
    c.button.scripts.OnClick()
    equal(c.calls, 1)
end)

test("100,000 auctions use bounded frames and one network request", function()
    local c = client()
    local lot = cloth(3, 10)
    c.total, c.rowAt = 100000, function() return lot end
    c:scan({})
    equal(c.reads, 250)
    equal(c:latest(), nil)
    while c.events.scripts.OnUpdate do c:frame() end
    equal(c.calls, 1)
    equal(c.reads, 100000)
    local i = c:latest().items["item:2589"]
    equal(i.quantity, 300000)
    equal(i.offers["3,0,0,10"], 100000)
    equal(i.minUnitBuyoutCopper, 10/3)
end)

test("slow native reads yield before the row limit", function()
    local c = client()
    c.total, c.rowAt, c.cpuStep = 20, function() return cloth(1, 100) end, 0.001
    c:scan({})
    assert(c.reads >= 1 and c.reads <= 3)
    while c.events.scripts.OnUpdate do c:frame() end
    equal(c:latest().listings, 20)
end)

local function previousResult()
    local c = client()
    c:scan({cloth(1, 19)})
    local previous = assert(c:latest())
    c:advance(900)
    return c, previous
end

test("a cold row recovers from the same cache without duplicating other items", function()
    local c, old = previousResult()
    local cold = cloth(10, 0)
    cold.allInfo = false
    c:scan({cloth(1, 200), cold})
    equal(c:latest(), old)
    cold.allInfo, cold.buyout = true, 101
    c:advance(2)
    c:frame()
    local s = c:latest()
    equal(s.listings, 2)
    equal(s.quantity, 11)
    equal(s.items["item:2589"].offers["10,0,0,101"], 1)
    equal(s.items["item:2589"].minUnitBuyoutCopper, 10.1)
    equal(c.calls, 2)
end)

test("unavailable links keep the quoted price separate from known variants", function()
    local c = client()
    local unknown = cloth(7, 30)
    unknown.name, unknown.link = nil, nil
    local linked = cloth(2, 10)
    linked.name = nil
    c:scan({unknown, linked})
    c:advance(2); c:frame()
    c:advance(5); c:frame()
    local s = c:latest()
    equal(s.unlinkedListings, 1)
    equal(s.items[2589].offers["7,0,0,30"], 1)
    equal(s.items["item:2589"].name, "亚麻布")
    equal(c.calls, 1)
end)

local function attachItemCache(c)
    local cache, requests = {}, {}
    c.env.C_Item = {
        IsItemDataCachedByID = function(id) return cache[id] ~= nil end,
        RequestLoadItemDataByID = function(id) requests[id] = (requests[id] or 0) + 1 end,
        GetItemInfo = function(id)
            if cache[id] then return cache[id].name, cache[id].link end
        end,
    }
    return cache, requests
end

test("one item load lets two original indices recover distinct suffixes even at the same price", function()
    local c = client()
    local cache, requests = attachItemCache(c)
    local first, second = cloth(1, 25), cloth(1, 25)
    first.id, second.id = 100, 100
    first.name, second.name = nil, nil
    local links = {"|Hitem:100::::::-2|h[野熊之剑]|h", "|Hitem:100::::::-6|h[猛虎之剑]|h"}
    c.env.C_AuctionHouse.GetReplicateItemLink = function(index)
        if cache[100] then return links[index + 1] end
    end
    c:scan({first, second})
    equal(c.button.text, "加载物品 · 停止")
    c:advance(0)
    equal(requests[100], 1)
    cache[100] = {name="剑", link="|Hitem:100|h[剑]|h"}
    c:advance(1); c:advance(2); c:frame()
    local s = c:latest()
    equal(s.unlinkedListings, 0)
    equal(s.items[100], nil)
    equal(s.items["item:100::::::-2"].offers["1,0,0,25"], 1)
    equal(s.items["item:100::::::-6"].name, "猛虎之剑")
    equal(c.calls, 1)
    equal(requests[100], 1)
end)

test("a known base link never gets promoted to an exact auction variant", function()
    local c = client()
    local cache, requests = attachItemCache(c)
    cache[2589] = {name="亚麻布", link="|cffffffff|Hitem:2589|h[亚麻布]|h|r"}
    local unknown = cloth(2, 20)
    unknown.link, unknown.name = nil, nil
    c:scan({unknown, cloth(1, 90), unknown})
    c:advance(0); c:advance(2); c:frame(); c:advance(5); c:frame()
    local s = c:latest()
    equal(s.unlinkedListings, 2)
    equal(s.baseLinkedListings, 2)
    equal(s.items[2589].baseLink, cache[2589].link)
    equal(s.items[2589].name, nil)
    equal(s.items["item:2589"].offers["2,0,0,20"], nil)
    equal(s.items["item:2589"].listings, 1)
    equal(requests[2589], nil)
end)

local function storedWithoutLinks()
    local exact = {itemID=100, name="野熊之剑", listings=1, quantity=1, offers={["1,0,0,12"]=1}}
    local missing = {itemID=100, listings=2, quantity=4, minUnitBuyoutCopper=30, offers={["2,4,0,60"]=2}}
    local snapshot = {listings=3, quantity=5, unlinkedListings=2, scannedAt=80, items={
        [100]=missing, ["item:100::::::-2"]=exact,
    }}
    return {version=1, lastRequestAt=123, latestKey="original", snapshots={original=snapshot}}
end

test("historical repair outside the AH only enriches base fields and is idempotent", function()
    local c = client(storedWithoutLinks())
    local cache, requests = attachItemCache(c)
    local s = c:latest()
    local unknown, exact = s.items[100], s.items["item:100::::::-2"]
    local offers = unknown.offers
    c:cmd("links"); c:cmd("links"); c:advance(0)
    equal(requests[100], 1)
    c:event("AUCTION_HOUSE_CLOSED")
    cache[100] = {name="剑", link="|cffffffff|Hitem:100|h[剑]|h|r"}
    c:advance(1); c:cmd("links"); c:advance(2)
    equal(c:latest(), s)
    equal(c.db.latestKey, "original")
    equal(s.scannedAt, 80)
    equal(s.listings, 3)
    equal(s.quantity, 5)
    equal(s.unlinkedListings, 2)
    equal(s.baseLinkedListings, 2)
    equal(unknown.offers, offers)
    equal(offers["2,4,0,60"], 2)
    equal(unknown.minUnitBuyoutCopper, 30)
    equal(unknown.baseName, "剑")
    equal(unknown.baseLink, cache[100].link)
    equal(exact.baseLink, nil)
    equal(exact.name, "野熊之剑")
    equal(requests[100], 1)
    equal(c.calls, 0)
    equal(c.db.lastRequestAt, 123)
end)

test("a mismatched or failed item lookup leaves the old record pending for a later retry", function()
    local c = client(storedWithoutLinks())
    local cache, requests = attachItemCache(c)
    cache[100] = {name="另一个物品", link="|Hitem:1100|h[另一个物品]|h"}
    c:cmd("links"); c:advance(0); c:advance(30)
    equal(c:latest().baseLinkedListings, 0)
    equal(c:latest().items[100].baseLink, nil)
    equal(requests[100], 1)
    cache[100] = {name="剑", link="|Hitem:100|h[剑]|h"}
    c:cmd("links"); c:advance(0)
    equal(c:latest().baseLinkedListings, 2)
    equal(c.calls, 0)
end)

test("cancelling a link warmup cannot commit a staged scan or continue requesting items", function()
    local c, old = previousResult()
    local cache, requests = attachItemCache(c)
    local rows = {}
    for id=1,120 do
        local row = cloth(1, 1)
        row.id, row.name, row.link = id, nil, nil
        rows[id] = row
    end
    c:scan(rows); c:advance(0); c:advance(1); c:advance(1); c:advance(1)
    local count = 0
    for _ in pairs(requests) do count = count + 1 end
    equal(count, 48)
    c:event("AUCTION_HOUSE_CLOSED")
    for id in pairs(requests) do cache[id] = {name="物品", link="|Hitem:"..id.."|h[物品]|h"} end
    c:advance(35); c:frame()
    local after = 0
    for _ in pairs(requests) do after = after + 1 end
    equal(after, count)
    equal(c:latest(), old)
    equal(c.events.scripts.OnUpdate, nil)
end)

test("raw lot item strings remain exact while a link for another item stays unresolved", function()
    local c = client()
    local valid = cloth(1, 25)
    valid.link = "item:2589::::::-2"
    local wrong = cloth(1, 35)
    wrong.link = "|Hitem:6892|h[另一个物品]|h"
    c:scan({valid,wrong}); c:advance(2); c:frame(); c:advance(5); c:frame()
    equal(c:latest().items[valid.link].listings, 1)
    equal(c:latest().items[2589].offers["1,0,0,35"], 1)
    equal(c:latest().items["item:6892"], nil)
end)

test("missing auction values never commit a partial scan", function()
    for _, field in ipairs({"id", "qty", "buyout", "minBid", "bid", "pendingPrice"}) do
        local c, old = previousResult()
        local bad = cloth(1, 20)
        if field == "pendingPrice" then
            bad.buyout, bad.allInfo = 0, false
        else
            bad[field] = nil
        end
        c:scan({cloth(5, 10), bad})
        c:advance(2); c:frame()
        c:advance(5); c:frame()
        equal(c:latest(), old)
        equal(c.events.scripts.OnUpdate, nil)
        equal(c.calls, 2)
    end
end)

test("close, world change, disable and explicit stop discard an in-flight scan", function()
    for _, signal in ipairs({"AUCTION_HOUSE_CLOSED", "AUCTION_HOUSE_DISABLED", "PLAYER_LEAVING_WORLD", "button", "slash"}) do
        local c, old = previousResult()
        c.total, c.rowAt = 260, function() return cloth(1, 5) end
        c:scan({})
        equal(c:latest(), old)
        if signal == "button" then
            c.button.scripts.OnClick()
        elseif signal == "slash" then
            c:cmd("stop")
        else
            c:event(signal); c:event(signal)
        end
        c:event("REPLICATE_ITEM_LIST_UPDATE")
        c:advance(900); c:frame()
        equal(c:latest(), old)
        equal(c.events.scripts.OnUpdate, nil)
        equal(c.calls, 2)
    end
end)

test("timeout, a late response and cancelled cache timers preserve the old snapshot", function()
    local c, old = previousResult()
    c:cmd(); c:advance(120)
    c:event("REPLICATE_ITEM_LIST_UPDATE"); c:frame()
    equal(c:latest(), old)
    c:advance(780)
    local cold = cloth(1, 10)
    cold.link = nil
    c:scan({cold}); c:event("AUCTION_HOUSE_CLOSED"); c:advance(30); c:frame()
    equal(c.events.scripts.OnUpdate, nil)
    equal(c:latest(), old)
    equal(c.calls, 3)
end)

test("a competing full replication cannot mix prices even when both lists have the same length", function()
    local c, old = previousResult()
    local first = cloth(2, 40)
    c.total, c.rowAt = 251, function() return first end
    c:scan({})
    equal(c:latest(), old)
    local formerTimeout = c.timers[#c.timers]
    formerTimeout.callback()
    local replacement = cloth(5, 99)
    c.env.C_AuctionHouse.ReplicateItems()
    c.rowAt = function() return replacement end
    c:event("REPLICATE_ITEM_LIST_UPDATE"); c:frame(); c:frame()
    equal(c:latest(), old)
    equal(c.events.scripts.OnUpdate, nil)
    equal(c.calls, 3)
end)

test("489,662 listings advance once each across repeated item-cache notifications", function()
    local c = client()
    local lot = cloth(5, 99)
    lot.allInfo = false
    c.total, c.rowAt = 489662, function() return lot end
    c:scan({})
    for frame = 2, math.ceil(c.total / 250) do
        c:event("REPLICATE_ITEM_LIST_UPDATE")
        c:frame()
        if frame == 12 then
            equal(c.button.text, "0.6% · 停止")
        end
    end
    equal(c.calls, 1)
    equal(c.reads, c.total)
    equal(c:latest().listings, c.total)
    equal(c:latest().items["item:2589"].offers["5,0,0,99"], c.total)
end)

test("cache notifications during delayed reads keep both the retry timer and the pending indices", function()
    local c = client()
    local delayed = cloth(10, 0)
    delayed.allInfo = false
    c:scan({cloth(1, 80), delayed})
    c:event("REPLICATE_ITEM_LIST_UPDATE"); c:frame()
    equal(c.reads, 2)
    delayed.allInfo, delayed.buyout = true, 200
    c:advance(2); c:frame()
    equal(c.reads, 3)
    equal(c:latest().quantity, 11)
end)

test("a competing query inside the final row cannot commit the cancelled copy", function()
    local c, old = previousResult()
    local row = cloth(3, 45)
    c.total = 1
    c.rowAt = function()
        if c.calls == 2 then c.env.C_AuctionHouse.ReplicateItems() end
        return row
    end
    c:scan({})
    equal(c.calls, 3)
    equal(c:latest(), old)
    equal(c.events.scripts.OnUpdate, nil)
end)

test("invalid counts, unannounced cache changes and rejected reads protect existing data", function()
    for _, fault in ipairs({"count", "changed", "read"}) do
        local c, old = previousResult()
        c.total, c.rowAt = 270, function() return cloth(1, 5) end
        if fault == "count" then c.total = -1 end
        if fault == "read" then c.readError = true end
        c:scan({})
        if fault == "changed" then c.total = 268; c:frame() end
        equal(c.events.scripts.OnUpdate, nil)
        equal(c:latest(), old)
    end
end)

test("a confirmed empty auction house is a complete snapshot", function()
    local c = client()
    c.immediate = true
    c:open(); c:cmd(); c:frame()
    equal(c:latest().listings, 0)
    equal(c:latest().quantity, 0)
    equal(c.calls, 1)
end)

local function literal(value)
    if type(value) == "string" then return ("%q"):format(value) end
    if type(value) == "number" then return tostring(value) end
    assert(type(value) == "table")
    local entries = {}
    for key, v in pairs(value) do
        entries[#entries + 1] = "[" .. literal(key) .. "]=" .. literal(v)
    end
    return "{" .. table.concat(entries, ",") .. "}"
end

test("SavedVariables round trip preserves data and the account-wide request interval", function()
    local c = client()
    c:scan({cloth(1, 649)})
    local f = assert(io.tmpfile())
    assert(f:write("return ", literal(c.db)))
    assert(f:seek("set"))
    local saved = assert((loadstring or load)(f:read("*a")))()
    f:close()
    local nextSession = client(saved)
    nextSession:open()
    nextSession:advance(899); nextSession:cmd()
    equal(nextSession.calls, 0)
    equal(nextSession:latest().items["item:2589"].minUnitBuyoutCopper, 649)
    nextSession.faction, nextSession.map, nextSession.zone = "Alliance", 1434, "荆棘谷"
    nextSession:advance(1)
    nextSession:scan({cloth(1, 151)})
    equal(nextSession.calls, 1)
    equal(nextSession:latest().mapID, 1434)
    equal(nextSession.db.snapshots[c.db.latestKey].items["item:2589"].minUnitBuyoutCopper, 649)
    local lastKey = nextSession.db.latestKey
    nextSession.map, nextSession.zone = 1453, "暴风城"
    nextSession:advance(900); nextSession:scan({cloth(1, 204)})
    equal(nextSession.db.snapshots[lastKey].items["item:2589"].minUnitBuyoutCopper, 151)
end)

test("unsupported databases and missing client APIs cannot overwrite data", function()
    local saved = {version = 9, snapshots = {untouched = 13}}
    local c = client(saved)
    c:open(); c:cmd()
    equal(c.calls, 0)
    equal(saved.snapshots.untouched, 13)
    c = client()
    c.env.C_AuctionHouse.ReplicateItems = nil
    c:open(); c:cmd()
    equal(c.calls, 0)
    equal(c.events.scripts.OnUpdate, nil)
end)

test("an immediate API rejection can be retried manually", function()
    local c = client()
    c.reject = true
    c:open(); c:cmd()
    equal(c.calls, 1)
    equal(c.db.lastRequestAt, nil)
    equal(c.button.text, "扫描拍卖行")
    c.reject = false
    c:scan({cloth(1, 1)})
    equal(c:latest().zone, c.zone)
end)

test("Forever's empty realm starts a real request and each game mode has its own prices", function()
    local c = client()
    c.realm, c.mode = "", 14
    c:scan({cloth(3, 60)})
    equal(c.calls, 1)
    local firstKey = c.db.latestKey
    equal(c:latest().realm, nil)
    equal(c:latest().gameModeID, 14)
    equal(c:latest().mapID, 1454)
    c:cmd("status")
    assert(c.messages[#c.messages-1]:find("游戏模式 14", 1, true))
    c.mode = 15
    c:advance(900); c:scan({cloth(1, 75)})
    assert(c.db.latestKey ~= firstKey)
    equal(c.db.snapshots[firstKey].items["item:2589"].minUnitBuyoutCopper, 20)
    c.mode = 14
    c:advance(900); c:scan({cloth(1, 17)})
    equal(c.db.latestKey, firstKey)
    equal(c:latest().items["item:2589"].minUnitBuyoutCopper, 17)
end)

test("the complete character name is a separate fallback when no realm or mode is public", function()
    local c = client()
    c.realm, c.mode, c.firstName, c.surname = "", 0, "巨石", "大块"
    c:scan({cloth(1, 10)})
    local key = c.db.latestKey
    equal(c:latest().realm, nil)
    equal(c:latest().gameModeID, nil)
    equal(c:latest().character, "巨石-大块")
    c.surname = "石拳"
    c:advance(900); c:scan({cloth(1, 20)})
    assert(c.db.latestKey ~= key)
    equal(c.db.snapshots[key].items["item:2589"].minUnitBuyoutCopper, 10)
end)

test("when no location metadata is readable the button can still save and show the latest scan", function()
    local c, old = previousResult()
    local key = c.db.latestKey
    c.region, c.realm, c.faction, c.zone, c.map = nil, "", nil, "", 0
    c.env.C_Map = nil
    c.env.C_GameRules.GetCurrentGameModeRecordID = function() error("unavailable") end
    local secret = {}
    c.env.issecretvalue = function(value) return value == secret end
    c.env.GetRealmName = function() return secret end
    c.env.UnitFullName = function() return "巨石", secret end
    c.rows = {cloth(1, 97)}
    c.button.scripts.OnClick()
    equal(c.calls, 2)
    c:event("REPLICATE_ITEM_LIST_UPDATE"); c:frame()
    assert(c.db.latestKey ~= key)
    equal(c:latest().items["item:2589"].minUnitBuyoutCopper, 97)
    equal(c:latest().character, nil)
    equal(c.db.snapshots[key], old)
    c:cmd("status")
    assert(c.messages[#c.messages-1]:find("地点未提供", 1, true))
end)

test("late market labels fill in and existing version-one keys stay readable and reusable", function()
    local c, old = previousResult()
    local originalKey = c.db.latestKey
    equal(originalKey, "5/测试服/Horde/1454")
    c.region, c.realm, c.faction, c.map, c.zone = nil, "", nil, nil, ""
    c.rows = {cloth(10, 140)}
    c:cmd()
    equal(c.calls, 2)
    equal(c:latest(), old)
    c.region, c.realm, c.faction, c.map, c.displayZone = 5, "测试服", "Horde", 1454, "奥格瑞玛"
    c:event("REPLICATE_ITEM_LIST_UPDATE"); c:frame()
    equal(c.db.latestKey, originalKey)
    equal(c:latest().items["item:2589"].minUnitBuyoutCopper, 14)
    equal(c:latest().zone, "奥格瑞玛")
end)

test("the zone label can identify a place without a map ID, and a map alone can label status", function()
    local c = client()
    c.realm, c.mode, c.map, c.zone, c.displayZone = "", 14, 0, "", "幽暗城"
    c:scan({cloth(1, 1)})
    local key = c.db.latestKey
    equal(c:latest().mapID, nil)
    equal(c:latest().zone, "幽暗城")
    c.map, c.displayZone = 1454, nil
    c:advance(900); c:scan({cloth(1, 2)})
    assert(c.db.latestKey ~= key)
    c:cmd("status")
    assert(c.messages[#c.messages-1]:find("地图 1454", 1, true))
end)

test("incomplete market labels keep separate latest slots and cannot replace known markets", function()
    local c, known = previousResult()
    local knownKey = c.db.latestKey
    c.map, c.zone = nil, nil
    c:scan({cloth(2, 40)})
    local hordeKey = c.db.latestKey
    assert(hordeKey:match("^unassigned/"))
    c.faction = "Alliance"
    c:advance(900); c:scan({cloth(3, 90)})
    local allianceKey = c.db.latestKey
    assert(allianceKey ~= hordeKey)
    c.faction = "Horde"
    c:advance(900); c:scan({cloth(2, 50)})
    equal(c.db.latestKey, hordeKey)
    equal(c:latest().items["item:2589"].minUnitBuyoutCopper, 25)
    equal(c.db.snapshots[allianceKey].items["item:2589"].minUnitBuyoutCopper, 30)
    equal(c.db.snapshots[knownKey], known)
end)

local function stripColors(text)
    return (text or ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
end

local function makeTooltip(env, tipName)
    local tip = {
        name = tipName,
        lines = {},
        hooks = {},
        forbidden = false,
    }
    local function syncFontStrings()
        if not tip.name or not env then return end
        for i = 1, 20 do
            local line = tip.lines[i]
            if line then
                env[tip.name .. "TextLeft" .. i] = {GetText = function() return line.left end}
                env[tip.name .. "TextRight" .. i] = {GetText = function() return line.right end}
            else
                env[tip.name .. "TextLeft" .. i] = nil
                env[tip.name .. "TextRight" .. i] = nil
            end
        end
    end
    function tip:GetName() return self.name end
    function tip:IsForbidden() return self.forbidden end
    function tip:NumLines() return #self.lines end
    function tip:GetItem() return self.itemName, self.itemLink, self.itemID end
    function tip:GetOwner() return self.owner end
    function tip:AddDoubleLine(left, right)
        self.lines[#self.lines + 1] = {left = left, right = right}
        syncFontStrings()
    end
    function tip:AddLine(text)
        self.lines[#self.lines + 1] = {left = text, right = nil}
        syncFontStrings()
    end
    function tip:HookScript(script, fn)
        self.hooks[script] = self.hooks[script] or {}
        table.insert(self.hooks[script], fn)
    end
    function tip:Fire(script)
        for _, fn in ipairs(self.hooks[script] or {}) do
            fn(self)
        end
    end
    function tip:ClearLines(fireCleared)
        self.lines = {}
        syncFontStrings()
        if fireCleared ~= false then self:Fire("OnTooltipCleared") end
    end
    function tip:SetItem(itemName, itemLink, itemID)
        self:ClearLines(true)
        self.itemName, self.itemLink, self.itemID = itemName, itemLink, itemID
        self:AddLine(itemName or "物品")
    end
    function tip:PlainLines()
        local out = {}
        for _, line in ipairs(self.lines) do
            if line.right then
                out[#out + 1] = stripColors(line.left) .. " " .. stripColors(line.right)
            else
                out[#out + 1] = stripColors(line.left)
            end
        end
        return out
    end
    return tip
end

test("FormatCopper formats gold, silver, copper with colors and handles edge/secret values", function()
    local c = client()
    local fmt = c.addon.FormatCopper
    equal(fmt(0), "|cffeda55f0铜|r")
    equal(fmt(56), "|cffeda55f56铜|r")
    equal(fmt(3400), "|cffc7c7cf34银|r")
    equal(fmt(3456), "|cffc7c7cf34银|r|cffeda55f56铜|r")
    equal(fmt(120000), "|cffffd70012金|r")
    equal(fmt(123400), "|cffffd70012金|r|cffc7c7cf34银|r")
    equal(fmt(120056), "|cffffd70012金|r|cffc7c7cf0银|r|cffeda55f56铜|r")
    equal(fmt(123456), "|cffffd70012金|r|cffc7c7cf34银|r|cffeda55f56铜|r")
    equal(stripColors(fmt(123456)), "12金34银56铜")
    equal(stripColors(fmt(10.6)), "11铜")
    equal(stripColors(fmt(5000000001)), "500000金0银1铜")
    equal(fmt(nil), nil)
    equal(fmt("123"), nil)
    equal(fmt(0 / 0), nil)
    equal(fmt(math.huge), nil)

    local secret = {}
    c.env.issecretvalue = function(v) return v == secret end
    equal(fmt(secret), nil)
end)

test("bundled PriceData.lua loads cleanly with valid Lua 5.1 tuples", function()
    local c = client()
    assert(type(c.addon.PriceHistoryMeta) == "table")
    assert(type(c.addon.PriceHistory) == "table")
    local count = 0
    for itemID, tuple in pairs(c.addon.PriceHistory) do
        assert(type(itemID) == "number" and itemID > 0)
        assert(type(tuple) == "table" and tuple[1] > 0 and tuple[2] > 0 and tuple[3] >= 0 and tuple[4] >= 1)
        count = count + 1
    end
    equal(count, c.addon.PriceHistoryMeta.items)
end)

test("TooltipDataProcessor renders live scan, history, link priority, and stack totals", function()
    local postCalls = {}
    local c = client(nil, false, function(env)
        env.Enum.TooltipDataType = {Item = 0}
        env.TooltipDataProcessor = {
            AddTooltipPostCall = function(kind, fn)
                equal(kind, 0)
                postCalls[#postCalls + 1] = fn
            end,
        }
    end)
    equal(#postCalls, 1)
    equal(#c.frames, 1) -- Tooltip module must not create extra frames

    -- Seed a live scan with exact variant, level-tagged commodity, and numeric unlinked item
    local herb = {
        id = 13464, name = "黄金参",
        link = "|cffffffff|Hitem:13464::::::::49:1489:::::::::|h[黄金参]|h|r",
        qty = 20, minBid = 0, bid = 0, buyout = 240000,
    }
    local tigerSword = {
        id = 100, name = "猛虎之剑",
        link = "|Hitem:100::::::-4|h[猛虎之剑]|h",
        qty = 1, minBid = 0, bid = 0, buyout = 50000,
    }
    local unlinked = {id = 7777, name = nil, link = nil, qty = 5, minBid = 0, bid = 0, buyout = 15000}
    c:scan({herb, tigerSword, unlinked})
    c:advance(2); c:frame(); c:advance(5); c:frame()

    -- Provide controlled PriceHistory for 13464 and history-only 8888
    c.addon.PriceHistoryMeta = {version = 1, days = 7, items = 2}
    c.addon.PriceHistory = {
        [13464] = {11000, 13500, 420, 3},
        [8888] = {25000, 30000, 12, 4},
    }

    local tip = makeTooltip(c.env, "GameTooltip")

    -- 1. Hovering 黄金参 at level 60 matches normalized live scan (49 -> 60) + history + stack x20
    tip:SetItem("黄金参", "|cffffffff|Hitem:13464::::::::60:1489:::::::::|h[黄金参]|h|r", 13464)
    postCalls[1](tip, {id = 13464, hyperlink = tip.itemLink, stackCount = 20})
    local lines = tip:PlainLines()
    equal(#lines, 4)
    equal(lines[2], "拍卖行最新一口: 1金20银 (挂单 1 / 件数 20)")
    equal(lines[3], "近7天参考价: 最新 1金10银 / 中位 1金35银")
    equal(lines[4], "整组 x20: 24金")

    -- 2. Exact variant match beats base itemID when hovering 猛虎之剑
    tip:SetItem("猛虎之剑", "|Hitem:100::::::-4|h[猛虎之剑]|h", 100)
    postCalls[1](tip, {id = 100, hyperlink = tip.itemLink})
    lines = tip:PlainLines()
    equal(#lines, 2)
    equal(lines[2], "拍卖行最新一口: 5金 (挂单 1 / 件数 1)")

    -- 3. Numeric itemID fallback matches unlinked scan entry
    tip:SetItem("未知材料", "|Hitem:7777|h[未知材料]|h", 7777)
    postCalls[1](tip, {id = 7777, hyperlink = tip.itemLink})
    lines = tip:PlainLines()
    equal(#lines, 2)
    equal(lines[2], "拍卖行最新一口: 30银 (挂单 1 / 件数 5)")

    -- 4. History-only item with container stack count via C_Container.GetContainerItemInfo
    c.env.C_Container = {
        GetContainerItemInfo = function(bag, slot)
            if bag == 0 and slot == 3 then
                return {itemID = 8888, stackCount = 4}
            end
        end,
    }
    tip:SetItem("历史草药", "|Hitem:8888|h[历史草药]|h", 8888)
    tip.owner = {
        GetBagID = function() return 0 end,
        GetID = function() return 3 end,
    }
    postCalls[1](tip, {id = 8888, hyperlink = tip.itemLink})
    lines = tip:PlainLines()
    equal(#lines, 3)
    equal(lines[2], "近7天参考价: 最新 2金50银 / 中位 3金")
    equal(lines[3], "整组 x4: 10金")

    -- Mismatched bag itemID must NOT attach wrong stack count
    tip:SetItem("猛虎之剑", "|Hitem:100::::::-4|h[猛虎之剑]|h", 100)
    postCalls[1](tip, {id = 100, hyperlink = tip.itemLink})
    equal(#tip.lines, 2)

    -- 5. New scan invalidates live price cache immediately
    c:advance(900)
    local cheaperHerb = {
        id = 13464, name = "黄金参",
        link = "|cffffffff|Hitem:13464::::::::49:1489:::::::::|h[黄金参]|h|r",
        qty = 10, minBid = 0, bid = 0, buyout = 90000,
    }
    c:scan({cheaperHerb})
    tip.owner = nil
    tip:SetItem("黄金参", "|cffffffff|Hitem:13464::::::::60:1489:::::::::|h[黄金参]|h|r", 13464)
    postCalls[1](tip, {id = 13464, hyperlink = tip.itemLink})
    lines = tip:PlainLines()
    equal(lines[2], "拍卖行最新一口: 90银 (挂单 1 / 件数 10)")
end)

test("classic OnTooltipSetItem fallback hooks GameTooltip and ItemRefTooltip", function()
    local gameTip, refTip
    local c = client(nil, false, function(env)
        gameTip = makeTooltip(env, "GameTooltip")
        refTip = makeTooltip(env, "ItemRefTooltip")
        env.GameTooltip = gameTip
        env.ItemRefTooltip = refTip
    end)

    c.addon.PriceHistoryMeta = {version = 1, days = 7, items = 1}
    c.addon.PriceHistory = {[2589] = {500, 650, 200, 5}}

    -- GameTooltip with Count FontString on owner button
    gameTip:SetItem("亚麻布", "|cffffffff|Hitem:2589|h[亚麻布]|h|r", 2589)
    gameTip.owner = {Count = {GetText = function() return "10" end}}
    gameTip:Fire("OnTooltipSetItem")
    local lines = gameTip:PlainLines()
    equal(#lines, 3)
    equal(lines[2], "近7天参考价: 最新 5银 / 中位 6银50铜")
    equal(lines[3], "整组 x10: 50银")

    -- ItemRefTooltip (chat hyperlink) without owner
    refTip:SetItem("亚麻布", "|cffffffff|Hitem:2589|h[亚麻布]|h|r", 2589)
    refTip:Fire("OnTooltipSetItem")
    local refLines = refTip:PlainLines()
    equal(#refLines, 2)
    equal(refLines[2], "近7天参考价: 最新 5银 / 中位 6银50铜")
end)

test("duplicate-line guard prevents double injection and resets cleanly on clear/hide", function()
    local gameTip
    local c = client(nil, false, function(env)
        gameTip = makeTooltip(env, "GameTooltip")
        env.GameTooltip = gameTip
    end)
    c.addon.PriceHistoryMeta = {version = 1, days = 7, items = 1}
    c.addon.PriceHistory = {[2589] = {500, 650, 200, 5}}

    -- Firing OnTooltipSetItem twice without clearing adds only once
    gameTip:SetItem("亚麻布", "|cffffffff|Hitem:2589|h[亚麻布]|h|r", 2589)
    gameTip:Fire("OnTooltipSetItem")
    gameTip:Fire("OnTooltipSetItem")
    equal(#gameTip.lines, 2)

    -- Clearing lines via OnTooltipCleared allows re-rendering on next hover
    gameTip:ClearLines(true)
    gameTip:AddLine("亚麻布")
    gameTip:Fire("OnTooltipSetItem")
    equal(#gameTip.lines, 2)

    -- OnHide also resets mark
    gameTip:ClearLines(false)
    gameTip:Fire("OnHide")
    gameTip:AddLine("亚麻布")
    gameTip:Fire("OnTooltipSetItem")
    equal(#gameTip.lines, 2)

    -- Anonymous tooltip (no GetName) still blocks duplicates on same refresh and recovers when cleared
    local anonTip = makeTooltip(c.env, nil)
    anonTip:SetItem("亚麻布", "|cffffffff|Hitem:2589|h[亚麻布]|h|r", 2589)
    equal(c.addon.OnTooltipSetItem(anonTip), true)
    equal(c.addon.OnTooltipSetItem(anonTip), false)
    equal(#anonTip.lines, 2)
    anonTip:ClearLines(false) -- Drop NumLines without firing OnTooltipCleared
    anonTip:AddLine("亚麻布")
    equal(c.addon.OnTooltipSetItem(anonTip), true)
    equal(#anonTip.lines, 2)
end)

test("tooltip rendering guards every potentially secret API value without errors", function()
    local postCall
    local secret = setmetatable({}, {
        __index = function() error("indexed secret value") end,
        __eq = function() error("compared secret value") end,
        __lt = function() error("ordered secret value") end,
        __add = function() error("arithmetic on secret value") end,
        __concat = function() error("concatenated secret value") end,
    })
    local c = client(nil, false, function(env)
        env.issecretvalue = function(v) return rawequal(v, secret) end
        env.Enum.TooltipDataType = {Item = 0}
        env.TooltipDataProcessor = {
            AddTooltipPostCall = function(_, fn) postCall = fn end,
        }
    end)

    c.addon.PriceHistoryMeta = {version = 1, days = 7, items = 1}
    c.addon.PriceHistory = {[2589] = {500, 650, 200, 5}}

    -- 1. Secret tooltip / secret data
    postCall(secret, {id = 2589})
    local tip = makeTooltip(c.env, "GameTooltip")
    tip:SetItem("亚麻布", secret, secret)
    postCall(tip, secret)
    equal(#tip.lines, 1)

    -- 2. Secret id and hyperlink in data, secret GetItem returns
    postCall(tip, {id = secret, hyperlink = secret, stackCount = secret})
    equal(#tip.lines, 1)

    -- 3. Valid item with secret stackCount / owner / container info still renders unit price safely
    c.env.C_Container = {
        GetContainerItemInfo = function() return secret end,
    }
    tip:SetItem("亚麻布", "|cffffffff|Hitem:2589|h[亚麻布]|h|r", 2589)
    tip.owner = {
        count = secret,
        Count = {GetText = function() return secret end},
        GetBagID = function() return secret end,
        GetID = function() return secret end,
    }
    postCall(tip, {id = 2589, hyperlink = tip.itemLink, stackCount = secret})
    equal(#tip.lines, 2)

    -- 4. Secret IsForbidden skips tooltip safely
    tip:SetItem("亚麻布", "|cffffffff|Hitem:2589|h[亚麻布]|h|r", 2589)
    tip.forbidden = secret
    postCall(tip, {id = 2589, hyperlink = tip.itemLink})
    equal(#tip.lines, 1)
    tip.forbidden = false

    -- 5. Secret DB fields do not crash live lookup
    c.db.latestKey = secret
    tip:SetItem("亚麻布", "|cffffffff|Hitem:2589|h[亚麻布]|h|r", 2589)
    tip.owner = nil
    postCall(tip, {id = 2589, hyperlink = tip.itemLink})
    equal(#tip.lines, 2)
end)

test("/ahscan tooltip off|on persists setting, toggles cleanly, and updates help", function()
    local gameTip
    local c = client(nil, false, function(env)
        gameTip = makeTooltip(env, "GameTooltip")
        env.GameTooltip = gameTip
    end)
    c.addon.PriceHistoryMeta = {version = 1, days = 7, items = 1}
    c.addon.PriceHistory = {[2589] = {500, 650, 200, 5}}

    -- Default is enabled without mutating fresh DB
    equal(c.addon.IsTooltipEnabled(), true)
    equal(c.db.tooltipEnabled, nil)

    -- Turn off via slash command
    c:cmd("tooltip off")
    equal(c.db.tooltipEnabled, false)
    equal(c.addon.IsTooltipEnabled(), false)
    gameTip:SetItem("亚麻布", "|cffffffff|Hitem:2589|h[亚麻布]|h|r", 2589)
    gameTip:Fire("OnTooltipSetItem")
    equal(#gameTip.lines, 1) -- No price lines when disabled

    -- Reload with persisted tooltipEnabled = false stays disabled
    local reloadedTip
    local reloaded = client(c.db, false, function(env)
        reloadedTip = makeTooltip(env, "GameTooltip")
        env.GameTooltip = reloadedTip
    end)
    reloaded.addon.PriceHistoryMeta = {version = 1, days = 7, items = 1}
    reloaded.addon.PriceHistory = {[2589] = {500, 650, 200, 5}}
    equal(reloaded.addon.IsTooltipEnabled(), false)
    reloadedTip:SetItem("亚麻布", "|cffffffff|Hitem:2589|h[亚麻布]|h|r", 2589)
    reloadedTip:Fire("OnTooltipSetItem")
    equal(#reloadedTip.lines, 1)

    -- Turn back on via slash command
    reloaded:cmd("tooltip on")
    equal(reloaded.db.tooltipEnabled, true)
    equal(reloaded.addon.IsTooltipEnabled(), true)
    reloadedTip:SetItem("亚麻布", "|cffffffff|Hitem:2589|h[亚麻布]|h|r", 2589)
    reloadedTip:Fire("OnTooltipSetItem")
    equal(#reloadedTip.lines, 2)

    -- Bare /ahscan tooltip toggles off then on
    reloaded:cmd("tooltip")
    equal(reloaded.db.tooltipEnabled, false)
    reloaded:cmd("tooltip")
    equal(reloaded.db.tooltipEnabled, true)

    -- Help message mentions tooltip command
    reloaded:cmd("help")
    assert(reloaded.messages[#reloaded.messages]:find("/ahscan tooltip [on|off]", 1, true))

    -- Unsupported DB version cannot be mutated by /ahscan tooltip off
    local bad = {version = 9, snapshots = {}}
    local guarded = client(bad)
    guarded:cmd("tooltip off")
    equal(bad.tooltipEnabled, nil)
end)

test("readStackCount prevents false positives on bag bar, action bars, arbitrary frames, and stack=1 bag slots", function()
    local gameTip
    local c = client(nil, false, function(env)
        gameTip = makeTooltip(env, "GameTooltip")
        env.GameTooltip = gameTip
        env.C_Container = {
            GetContainerItemInfo = function(bag, slot)
                if bag == 0 and slot == 3 then
                    return {itemID = 2589, stackCount = 20}
                elseif bag == 0 and slot == 4 then
                    return {itemID = 2589, stackCount = 1}
                elseif bag == -1 and slot == 2 then
                    return {itemID = 2589, stackCount = 8}
                end
            end,
        }
    end)
    c.addon.PriceHistoryMeta = {version = 1, days = 7, items = 1}
    c.addon.PriceHistory = {[2589] = {500, 650, 200, 5}}

    -- 1. Authoritative container slot with stackCount == 1 NEVER falls through to owner.count / owner.Count
    gameTip:SetItem("亚麻布", "|cffffffff|Hitem:2589|h[亚麻布]|h|r", 2589)
    gameTip.owner = {
        GetBagID = function() return 0 end,
        GetID = function() return 4 end,
        count = 15,
        Count = {GetText = function() return "15" end},
    }
    gameTip:Fire("OnTooltipSetItem")
    equal(#gameTip.lines, 2) -- No bogus "整组 x15"

    -- 2. Authoritative classic ContainerFrame1Item4 with stackCount == 1 also stops immediately
    gameTip:SetItem("亚麻布", "|cffffffff|Hitem:2589|h[亚麻布]|h|r", 2589)
    gameTip.owner = {
        GetName = function() return "ContainerFrame1Item4" end,
        GetID = function() return 4 end,
        GetParent = function()
            return {GetName = function() return "ContainerFrame1" end, GetID = function() return 0 end}
        end,
        count = 12,
        Count = {GetText = function() return "12" end},
    }
    gameTip:Fire("OnTooltipSetItem")
    equal(#gameTip.lines, 2)

    -- 3. Verified classic ContainerFrame1Item3, BankFrameItem2, and ContainerFrameCombinedBags child work
    gameTip:SetItem("亚麻布", "|cffffffff|Hitem:2589|h[亚麻布]|h|r", 2589)
    gameTip.owner = {
        GetName = function() return "ContainerFrame1Item3" end,
        GetID = function() return 3 end,
        GetParent = function() return {GetID = function() return 0 end} end,
    }
    gameTip:Fire("OnTooltipSetItem")
    equal(gameTip:PlainLines()[3], "整组 x20: 1金")

    gameTip:SetItem("亚麻布", "|cffffffff|Hitem:2589|h[亚麻布]|h|r", 2589)
    gameTip.owner = {
        GetName = function() return "BankFrameItem2" end,
        GetID = function() return 2 end,
        GetParent = function() return {GetID = function() return -1 end} end,
    }
    gameTip:Fire("OnTooltipSetItem")
    equal(gameTip:PlainLines()[3], "整组 x8: 40银")

    gameTip:SetItem("亚麻布", "|cffffffff|Hitem:2589|h[亚麻布]|h|r", 2589)
    gameTip.owner = {
        GetID = function() return 3 end,
        GetParent = function()
            return {
                GetName = function() return "ContainerFrameCombinedBags" end,
                GetID = function() return 0 end,
            }
        end,
    }
    gameTip:Fire("OnTooltipSetItem")
    equal(gameTip:PlainLines()[3], "整组 x20: 1金")

    -- 4. Arbitrary frame whose parent defaults to GetID() == 0 and owner:GetID() == 3 MUST NOT read bag 0 slot 3!
    gameTip:SetItem("亚麻布", "|cffffffff|Hitem:2589|h[亚麻布]|h|r", 2589)
    gameTip.owner = {
        GetName = function() return "CharacterHeadSlot" end,
        GetID = function() return 3 end,
        GetParent = function()
            return {GetName = function() return "PaperDollItemsFrame" end, GetID = function() return 0 end}
        end,
    }
    gameTip:Fire("OnTooltipSetItem")
    equal(#gameTip.lines, 2)

    -- 5. Bag bar slots and action bar buttons are excluded from owner.Count / owner.count scraping
    local excludedNames = {
        "CharacterBag0Slot",
        "CharacterBag3Slot",
        "MainMenuBarBackpackButton",
        "KeyRingButton",
        "ActionButton1",
        "MultiBarBottomLeftButton5",
        "MultiBarRightButton12",
        "PetActionButton2",
    }
    for _, frameName in ipairs(excludedNames) do
        gameTip:SetItem("亚麻布", "|cffffffff|Hitem:2589|h[亚麻布]|h|r", 2589)
        gameTip.owner = {
            GetName = function() return frameName end,
            GetBagID = function() return 0 end,
            GetID = function() return 3 end,
            count = 16,
            Count = {GetText = function() return "16" end},
        }
        gameTip:Fire("OnTooltipSetItem")
        equal(#gameTip.lines, 2)
    end

    -- Legitimate merchant/mail slot button still reads Count
    gameTip:SetItem("亚麻布", "|cffffffff|Hitem:2589|h[亚麻布]|h|r", 2589)
    gameTip.owner = {
        GetName = function() return "MerchantItem1ItemButton" end,
        Count = {GetText = function() return "5" end},
    }
    gameTip:Fire("OnTooltipSetItem")
    equal(gameTip:PlainLines()[3], "整组 x5: 25银")
end)

test("LookupLivePrice merges normalized variants, combines plain linked+unlinked, and respects bid-only suffixes", function()
    local c = client()
    local snap = {
        region = 5,
        realm = "测试服",
        playerFaction = "Horde",
        mapID = 1454,
        zone = "奥格瑞玛",
        scannedAt = 1800000100,
        listings = 9,
        quantity = 56,
        items = {
            -- Two raw keys normalizing to the same variant (different uniqueID/scanner level)
            ["item:14320::::::::49:1489::1:1:12756:1:28:5241:::::"] = {
                itemID = 14320, name = "奥法惩戒之光辉护腕",
                listings = 1, quantity = 1, minUnitBuyoutCopper = 60000,
            },
            ["item:14320:::::::777:60:264::1:1:12756:1:28:5241:::::"] = {
                itemID = 14320, name = "奥法惩戒之光辉护腕",
                listings = 2, quantity = 2, minUnitBuyoutCopper = 50000,
            },
            -- Plain commodity split across linked and numeric unlinked entries
            ["item:13464::::::::49:1489:::::::::"] = {
                itemID = 13464, name = "黄金参",
                listings = 3, quantity = 41, minUnitBuyoutCopper = 1500,
            },
            [13464] = {
                itemID = 13464,
                listings = 1, quantity = 10, minUnitBuyoutCopper = 1000,
            },
            -- Suffixed gear: 野熊之剑 is bid-only (minUnitBuyoutCopper = nil), 猛虎之剑 has buyout
            ["item:100::::::-9"] = {
                itemID = 100, name = "野熊之剑",
                listings = 1, quantity = 1, minUnitBuyoutCopper = nil,
            },
            ["item:100::::::-4"] = {
                itemID = 100, name = "猛虎之剑",
                listings = 1, quantity = 1, minUnitBuyoutCopper = 50000,
            },
        },
    }
    c.db.snapshots["5/测试服/Horde/1454"] = snap
    c.db.latestKey = "5/测试服/Horde/1454"

    -- 1. Hovering the exact raw key of the 60k listing still returns merged 50k (3 listings / 3 qty), no raw short-circuit!
    local bracer = c.addon.LookupLivePrice(14320, "|Hitem:14320::::::::49:1489::1:1:12756:1:28:5241:::::|h[奥法惩戒之光辉护腕]|h")
    assert(bracer)
    equal(bracer.minUnitBuyoutCopper, 50000)
    equal(bracer.listings, 3)
    equal(bracer.quantity, 3)

    -- 2. Plain commodity merges linked (1500, 3/41) + numeric unlinked (1000, 1/10) -> min 1000, 4/51
    local herb = c.addon.LookupLivePrice(13464, "|cffffffff|Hitem:13464::::::::60:264:::::::::|h[黄金参]|h|r")
    assert(herb)
    equal(herb.minUnitBuyoutCopper, 1000)
    equal(herb.listings, 4)
    equal(herb.quantity, 51)

    -- 3. Bid-only suffixed variant MUST NOT silently substitute another suffix's buyout!
    local bear = c.addon.LookupLivePrice(100, "|Hitem:100::::::-9|h[野熊之剑]|h")
    equal(bear, nil)

    -- 4. Buyout suffixed variant still resolves cleanly
    local tiger = c.addon.LookupLivePrice(100, "|Hitem:100::::::-4|h[猛虎之剑]|h")
    assert(tiger)
    equal(tiger.minUnitBuyoutCopper, 50000)
    equal(tiger.listings, 1)
end)

test("lazy per-itemID indexing handles 42,000 keys rapidly without upfront string normalization", function()
    local c = client()
    local items = {}
    for i = 1, 42000 do
        local itemID = 1000 + (i % 7000)
        local key = ("item:%d:::::::%d:49:1489::1:1:%d:::::"):format(itemID, i, 100 + (i % 5))
        items[key] = {
            itemID = itemID,
            listings = 1,
            quantity = 2,
            minUnitBuyoutCopper = 10000 + (i % 500),
        }
    end
    c.db.snapshots["5/测试服/Horde/1454"] = {
        region = 5, realm = "测试服", playerFaction = "Horde", mapID = 1454, zone = "奥格瑞玛",
        scannedAt = 1800000200, listings = 42000, quantity = 84000, items = items,
    }
    c.db.latestKey = "5/测试服/Horde/1454"

    local t0 = os.clock()
    local res1 = c.addon.LookupLivePrice(1001, "|Hitem:1001::::::::60:264::1:1:101:::::|h[物品]|h")
    local firstElapsed = os.clock() - t0
    assert(res1 and res1.minUnitBuyoutCopper >= 10000)
    assert(firstElapsed < 0.35, ("first lookup on 42k keys took too long: %.3fs"):format(firstElapsed))

    local t1 = os.clock()
    local res2 = c.addon.LookupLivePrice(1001, "|Hitem:1001::::::::60:264::1:1:101:::::|h[物品]|h")
    local cachedElapsed = os.clock() - t1
    equal(res2.minUnitBuyoutCopper, res1.minUnitBuyoutCopper)
    equal(res2.listings, res1.listings)
    assert(cachedElapsed < 0.05, ("cached lookup took too long: %.3fs"):format(cachedElapsed))
end)

test("TooltipDataProcessor allowlists known tooltips and pre-installs clear hooks at load time", function()
    local postCall
    local hookCounts = {}
    local tips = {}
    local knownNames = {
        "GameTooltip", "ItemRefTooltip", "ShoppingTooltip1",
        "ShoppingTooltip2", "ItemRefShoppingTooltip1", "ItemRefShoppingTooltip2",
    }
    local c = client(nil, false, function(env)
        env.Enum.TooltipDataType = {Item = 0}
        env.TooltipDataProcessor = {
            AddTooltipPostCall = function(_, fn) postCall = fn end,
        }
        for _, tipName in ipairs(knownNames) do
            local tip = makeTooltip(env, tipName)
            local origHook = tip.HookScript
            hookCounts[tipName] = 0
            function tip:HookScript(script, fn)
                hookCounts[tipName] = hookCounts[tipName] + 1
                return origHook(self, script, fn)
            end
            env[tipName] = tip
            tips[tipName] = tip
        end
    end)

    c.addon.PriceHistoryMeta = {version = 1, days = 7, items = 1}
    c.addon.PriceHistory = {[2589] = {500, 650, 200, 5}}

    -- Every known tooltip must have OnTooltipCleared + OnHide pre-installed at load time
    for _, tipName in ipairs(knownNames) do
        equal(hookCounts[tipName], 2)
    end

    -- All 6 known tooltips render prices, and ZERO HookScript calls occur lazily during post-calls
    for _, tipName in ipairs(knownNames) do
        local tip = tips[tipName]
        tip:SetItem("亚麻布", "|cffffffff|Hitem:2589|h[亚麻布]|h|r", 2589)
        postCall(tip, {id = 2589, hyperlink = tip.itemLink})
        equal(#tip.lines, 2)
        equal(hookCounts[tipName], 2)
    end

    -- Foreign named scanning tooltip and anonymous scanning tooltip are NEVER mutated
    local foreignTip = makeTooltip(c.env, "MyHiddenScanTooltip")
    foreignTip:SetItem("亚麻布", "|cffffffff|Hitem:2589|h[亚麻布]|h|r", 2589)
    postCall(foreignTip, {id = 2589, hyperlink = foreignTip.itemLink})
    equal(#foreignTip.lines, 1)

    local anonScanTip = makeTooltip(c.env, nil)
    anonScanTip:SetItem("亚麻布", "|cffffffff|Hitem:2589|h[亚麻布]|h|r", 2589)
    postCall(anonScanTip, {id = 2589, hyperlink = anonScanTip.itemLink})
    equal(#anonScanTip.lines, 1)
end)

test("LookupLivePrice selects snapshot matching current player market and prefers capital AH outside neutral zones", function()
    local c = client()
    c.db.snapshots = {
        ["5/测试服/Horde/1454"] = {
            region = 5, realm = "测试服", playerFaction = "Horde", mapID = 1454, zone = "奥格瑞玛",
            scannedAt = 1000, listings = 1, quantity = 1,
            items = {["item:2589"] = {itemID = 2589, listings = 1, quantity = 1, minUnitBuyoutCopper = 1000}},
        },
        ["5/测试服/Horde/1458"] = {
            region = 5, realm = "测试服", playerFaction = "Horde", mapID = 1458, zone = "幽暗城",
            scannedAt = 1500, listings = 1, quantity = 1,
            items = {["item:2589"] = {itemID = 2589, listings = 1, quantity = 1, minUnitBuyoutCopper = 1200}},
        },
        ["5/测试服/Horde/1434"] = {
            region = 5, realm = "测试服", playerFaction = "Horde", mapID = 1434, zone = "藏宝海湾",
            scannedAt = 2000, listings = 1, quantity = 1,
            items = {["item:2589"] = {itemID = 2589, listings = 1, quantity = 1, minUnitBuyoutCopper = 9900}},
        },
        ["5/测试服/Alliance/1453"] = {
            region = 5, realm = "测试服", playerFaction = "Alliance", mapID = 1453, zone = "暴风城",
            scannedAt = 3000, listings = 1, quantity = 1,
            items = {["item:2589"] = {itemID = 2589, listings = 1, quantity = 1, minUnitBuyoutCopper = 4400}},
        },
        ["mode/5/14/Horde/1458"] = {
            region = 5, gameModeID = 14, playerFaction = "Horde", mapID = 1458, zone = "幽暗城",
            scannedAt = 2500, listings = 1, quantity = 1,
            items = {["item:2589"] = {itemID = 2589, listings = 1, quantity = 1, minUnitBuyoutCopper = 2200}},
        },
    }
    -- latestKey points to Alliance even while player is Horde!
    c.db.latestKey = "5/测试服/Alliance/1453"

    -- 1. Horde player in Orgrimmar picks most recent Horde capital AH (Undercity 1200), NOT Booty Bay (9900) or Alliance (4400)
    c.region, c.realm, c.faction, c.map, c.zone = 5, "测试服", "Horde", 1454, "奥格瑞玛"
    equal(c.addon.LookupLivePrice(2589, "|Hitem:2589|h[亚麻布]|h").minUnitBuyoutCopper, 1200)

    -- 2. Horde player in Booty Bay prefers neutral AH (9900)
    c.map, c.zone = 1434, "藏宝海湾"
    equal(c.addon.LookupLivePrice(2589, "|Hitem:2589|h[亚麻布]|h").minUnitBuyoutCopper, 9900)

    -- 3. Alliance player in Stormwind gets Alliance snapshot (4400)
    c.faction, c.map, c.zone = "Alliance", 1453, "暴风城"
    equal(c.addon.LookupLivePrice(2589, "|Hitem:2589|h[亚麻布]|h").minUnitBuyoutCopper, 4400)

    -- 4. Forever mode-based matching (empty realm + gameModeID = 14) picks mode 14 Horde (2200)
    c.realm, c.mode, c.faction, c.map, c.zone = "", 14, "Horde", 1454, "奥格瑞玛"
    equal(c.addon.LookupLivePrice(2589, "|Hitem:2589|h[亚麻布]|h").minUnitBuyoutCopper, 2200)

    -- 5. Player on another realm/mode with NO matching snapshot does NOT leak another economy
    c.mode = 15
    equal(c.addon.LookupLivePrice(2589, "|Hitem:2589|h[亚麻布]|h"), nil)

    -- 6. Only when player location metadata is unavailable does it fall back to db.latestKey (Alliance 4400)
    c.region, c.realm, c.mode, c.faction = nil, "", nil, nil
    equal(c.addon.LookupLivePrice(2589, "|Hitem:2589|h[亚麻布]|h").minUnitBuyoutCopper, 4400)
end)

test("extractTooltipItem resolves guid links, discards mismatched tipLink, handles refreshed named tooltips, and falls back if AddTooltipPostCall fails", function()
    -- 1. GUID resolution + stale tipLink rejection + named tooltip refresh without OnTooltipCleared
    local postCall, gameTip
    local c = client(nil, false, function(env)
        gameTip = makeTooltip(env, "GameTooltip")
        env.GameTooltip = gameTip
        env.Enum.TooltipDataType = {Item = 0}
        env.TooltipDataProcessor = {
            AddTooltipPostCall = function(_, fn) postCall = fn end,
        }
        env.C_Item = {
            GetItemLinkByGUID = function(guid)
                if guid == "Item-GUID-TIGER" then
                    return "|Hitem:100::::::-4|h[猛虎之剑]|h"
                end
            end,
        }
    end)

    c.addon.PriceHistory = {}
    c.db.snapshots["5/测试服/Horde/1454"] = {
        region = 5, realm = "测试服", playerFaction = "Horde", mapID = 1454, zone = "奥格瑞玛",
        scannedAt = 1800000300, listings = 3, quantity = 3,
        items = {
            ["item:100::::::-4"] = {itemID = 100, listings = 1, quantity = 1, minUnitBuyoutCopper = 50000},
            ["item:100::::::-9"] = {itemID = 100, listings = 1, quantity = 1, minUnitBuyoutCopper = 10000},
            ["item:2589"] = {itemID = 2589, listings = 1, quantity = 1, minUnitBuyoutCopper = 500},
        },
    }
    c.db.latestKey = "5/测试服/Horde/1454"

    -- Resolve exact suffix via data.guid when data.hyperlink is nil
    gameTip:SetItem("猛虎之剑", nil, nil)
    postCall(gameTip, {id = 100, guid = "Item-GUID-TIGER"})
    equal(gameTip:PlainLines()[2], "拍卖行最新一口: 5金 (挂单 1 / 件数 1)")

    -- Discard stale tipLink when its itemID (100) mismatches data.id (2589)
    gameTip:SetItem("猛虎之剑", "|Hitem:100::::::-4|h[猛虎之剑]|h", 100)
    postCall(gameTip, {id = 2589})
    equal(gameTip:PlainLines()[2], "拍卖行最新一口: 5银 (挂单 1 / 件数 1)")

    -- Refreshed named tooltip with MORE lines and NO price lines (without OnTooltipCleared) is NOT blocked by markedTooltips
    gameTip:ClearLines(false)
    gameTip:AddLine("亚麻布")
    gameTip:AddLine("物品等级 5")
    gameTip:AddLine("材料")
    postCall(gameTip, {id = 2589})
    equal(#gameTip.lines, 4)
    equal(gameTip:PlainLines()[4], "拍卖行最新一口: 5银 (挂单 1 / 件数 1)")

    -- dataInstanceID blocks same-instance duplicates and permits new instances even on anonymous tooltips
    local anonTip = makeTooltip(c.env, nil)
    anonTip:SetItem("亚麻布", "|Hitem:2589|h[亚麻布]|h", 2589)
    equal(c.addon.OnTooltipData(anonTip, {id = 2589, hyperlink = anonTip.itemLink, dataInstanceID = 101}), true)
    equal(c.addon.OnTooltipData(anonTip, {id = 2589, hyperlink = anonTip.itemLink, dataInstanceID = 101}), false)
    equal(#anonTip.lines, 2)
    anonTip:ClearLines(false)
    anonTip:AddLine("亚麻布")
    anonTip:AddLine("额外行")
    equal(c.addon.OnTooltipData(anonTip, {id = 2589, hyperlink = anonTip.itemLink, dataInstanceID = 102}), true)
    equal(#anonTip.lines, 3)

    -- 2. If AddTooltipPostCall throws an error, InstallTooltipHooks falls back to classic OnTooltipSetItem hooks
    local fallbackTip
    local cFallback = client(nil, false, function(env)
        fallbackTip = makeTooltip(env, "GameTooltip")
        env.GameTooltip = fallbackTip
        env.Enum.TooltipDataType = {Item = 0}
        env.TooltipDataProcessor = {
            AddTooltipPostCall = function() error("processor unavailable") end,
        }
    end)
    cFallback.addon.PriceHistoryMeta = {version = 1, days = 7, items = 1}
    cFallback.addon.PriceHistory = {[2589] = {500, 650, 200, 5}}
    fallbackTip:SetItem("亚麻布", "|Hitem:2589|h[亚麻布]|h", 2589)
    fallbackTip:Fire("OnTooltipSetItem")
    equal(#fallbackTip.lines, 2)
    equal(fallbackTip:PlainLines()[2], "近7天参考价: 最新 5银 / 中位 6银50铜")
end)

print(("auction scanner: %d cases passed"):format(cases))
