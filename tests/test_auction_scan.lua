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

local function client(saved, alreadyOpen)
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
    local ns = {}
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

print(("auction scanner: %d cases passed"):format(cases))
