-- Render the real addon through a small WoW UI double, for the Python reader tests.
local addon = {}
local clock = tonumber(arg[1])
local objective = arg[3] == "long" and string.rep("物资 2/5 ", 175) .. "\n终点" or "物资 2/5"
local secret = setmetatable({}, { __tostring = function() error("inspected a restricted value") end })
function issecretvalue(value) return rawequal(value, secret) end
function GetServerTime() return clock end
function UnitName(unit) return unit == "player" and "测试萨满" or "训练假人" end
function UnitClass() return "萨满祭司", "SHAMAN" end
function UnitLevel() return 38 end
function UnitHealth(unit) if unit == "target" then return secret end return 700 end
function UnitHealthMax() return 900 end
function UnitExists() return true end
function UnitAffectingCombat() return false end
function GetZoneText() return "艾尔文森林" end
function GetSubZoneText() return '金闪镇 "入口"' end
C_Map = {
    GetBestMapForUnit = function() return 1429 end,
    GetPlayerMapPosition = function() return { GetXY = function() return 0.425, 0.653 end } end,
}
C_QuestLog = {
    GetNumQuestWatches = function() return 2 end,
    GetQuestIDForQuestWatchIndex = function(i) return 41 + i end,
    GetTitleForQuestID = function(id) return id == 42 and "找回物资" or "返回旅店" end,
    GetQuestObjectives = function() return {
        { finished = true, text = "已完成" }, { finished = false, text = objective }
    } end,
}
local events, panel, textures = nil, nil, {}
local pendingTimer, timersScheduled = nil, 0
local function ticker()
    local fn = pendingTimer
    pendingTimer = nil
    if fn then fn() end
end
local noop = function() end
local profileTime, profileStep, writes = 0, .00002, 0
function GetTimePreciseSec() profileTime = profileTime + profileStep; return profileTime end
function geterrorhandler() return error end
UIParent = { width = 1920, height = 1080, GetWidth = function(p) return p.width end,
             GetHeight = function(p) return p.height end, GetEffectiveScale = function() return 1 end,
             GetLeft = function() return 0 end, GetTop = function(p) return p.height end }
function GetPhysicalScreenSize() return 3840, 2160 end
SlashCmdList = {}
C_Timer = {
    After = function(delay, fn)
        assert(type(delay) == "number" and delay > 0, "invalid C_Timer.After delay")
        timersScheduled = timersScheduled + 1
        pendingTimer = fn
    end,
}
function CreateFrame(_, name, parent)
    local frame = { scripts = {}, SetFrameStrata = noop, RegisterEvent = noop, ClearAllPoints = noop, SetAllPoints = noop }
    function frame:SetScript(script, callback) self.scripts[script] = callback end
    function frame:SetPoint(point, parent, relative, x, y)
        assert(point == "TOPLEFT" and parent == UIParent and relative == "TOPLEFT")
        assert(not self.moving, "refresh interrupted drag")
        self.x, self.y = x, y
    end
    function frame:SetSize(w, h) self.width, self.height = w, h end
    function frame:SetScale(value) self.scale = value end
    function frame:GetScale() return self.scale end
    function frame:GetLeft() return self.x end
    function frame:GetTop() return UIParent:GetTop() / self.scale + self.y end
    function frame:GetWidth() return self.width end
    function frame:GetHeight() return self.height end
    function frame:SetClampedToScreen(value) self.clamped = value end
    function frame:SetUserPlaced(value) self.userPlaced = value end
    function frame:SetMovable(value) self.movable = value end
    function frame:EnableMouse(value) self.mouse = value end
    function frame:RegisterForDrag(button) self.dragButton = button end
    function frame:StartMoving()
        assert(self.movable and self.clamped and self.mouse and self.dragButton == "LeftButton")
        self.moving = true
    end
    function frame:StopMovingOrSizing() self.moving = false end
    function frame:Hide()
        if self.visible then
            self.visible = false
            if self.scripts.OnHide then self.scripts.OnHide(self) end
        end
    end
    function frame:Show() self.visible = true end
    function frame:IsShown() return not not self.visible end
    function frame:CreateTexture(_, layer)
        local tex = { SetAllPoints = noop, layer = self }
        function tex:Show() self.visible = true end
        function tex:Hide() self.visible = false end
        function tex:SetSize(w, h) assert(h == 1); self.w = w end
        function tex:SetPoint(_, _, _, x, y) self.x, self.y = x, -y end
        function tex:SetColorTexture(r, g, b) assert(r == g and g == b and r == (layer == "ARTWORK" and 0 or 1)) end
        function tex:SetTexture(path, wrapX, wrapY, filter)
            assert(path == "Interface\\AddOns\\WoWMCP\\QRStrips.tga" and filter == "NEAREST")
        end
        function tex:SetTexCoord(u1, u2, v1, v2)
            assert(not self.layer.visible, "part of a visible code was modified")
            writes = writes+1
            self.u1, self.u2, self.v = u1, u2, (v1+v2)/2
        end
        if layer == "ARTWORK" then textures[#textures + 1] = tex end
        return tex
    end
    if name then panel = frame elseif not parent then events = frame end
    return frame
end

assert(loadfile("WoWMCP/Libs/luaqrcode/qrencode.lua"))("WoWMCP", addon)
assert(loadfile("WoWMCP/Snapshot.lua"))("WoWMCP", addon)
-- This fixture isolates QR rendering; the catalog fixture drives the real collection scheduler.
addon.setCollectionActive = noop
local session = string.rep("a",8)
addon.liveFrames = function(step)
    local state = addon.snapshot()
    state.catalog = {session=string.rep("61",8),manifest={}}
    return addon.livePackets(state,session,step), arg[3]=="battle"
end
addon.nextDetailFrame = function()
    if arg[3]=="mixed" or arg[3]=="battle" then
        return addon.fixedFrame("Q",session,1,clock,"{}", "K",2,2,1)
    end
end
local detailEncodes, detailCache = 0, {}
if arg[3]=="pagecache" then
    -- Drive more distinct live packets than the old shared 64-entry cache.
    local _, bitmap = addon.qrcode(string.rep("x",176),2,nil,nil,true)
    local serial = 0
    addon.liveFrames = function()
        serial = serial+1
        return {"live"..serial}, false
    end
    addon.nextDetailFrame = function() return "detail", detailCache, 1 end
    addon.qrcode = function(message)
        if message=="detail" then detailEncodes=detailEncodes+1 end
        return true, bitmap
    end
elseif arg[3]=="dedup" then
    local single = addon.fixedFrame("L", session, clock, clock, "{}", "K", 2, 1, 1)
    addon.liveFrames = function() return {single}, false end
end
local function flush()
    for i = 1, 150 do
        if not events.scripts.OnUpdate then return end
        events.scripts.OnUpdate()
    end
    error("QR generation did not finish")
end
local function login()
    textures, pendingTimer = {}, nil
    assert(loadfile("WoWMCP/Panel.lua"))("WoWMCP", addon)
    events.scripts.OnEvent(nil, "ADDON_LOADED", "WoWMCP")
    events.scripts.OnEvent(nil, "PLAYER_ENTERING_WORLD")
    flush()
end
local sizes = { small = 2, normal = 3, large = 4 }
local size = sizes[arg[2]] or 2
WoWMCPSettings = {enabled=true,modulePixels=size}
login()
if arg[3]=="pagecache" then
    for i=1,400 do
        -- Alternate resampling and transmitting detail slots within the live batch.
        profileTime=profileTime+.52; ticker(); flush()
    end
    assert(detailEncodes==1 and detailCache[1], "stable detail QR was re-encoded or never sent")
    return
elseif arg[3]=="dedup" then
    print = noop
    assert(panel.visible and panel:IsShown())
    local afterFirst = writes
    assert(afterFirst > 0)
    for i = 1, 3 do
        profileTime = profileTime + .2
        assert(pendingTimer ~= nil, "active panel did not schedule next refresh")
        ticker(); flush()
        assert(writes == afterFirst, "identical live replay rewrote textures")
    end
    SlashCmdList.WOWMCPSHARE("size normal")
    flush()
    assert(writes > afterFirst, "size change did not redraw panel")
    assert(panel.scale * GetPhysicalScreenSize() / UIParent.width == 3)
    local beforeOff = timersScheduled
    SlashCmdList.WOWMCPSHARE("off")
    assert(timersScheduled == beforeOff, "disabled panel scheduled a timer")
    ticker()
    assert(pendingTimer == nil and timersScheduled == beforeOff and not panel.visible and not panel:IsShown())
    return
end
assert(panel.visible and panel.x == 8/size and panel.y == -8/size)
print = noop
assert(panel.scale * GetPhysicalScreenSize() / UIParent.width == size)
if arg[3] == "cancel" then
    local before, original = writes, objective
    objective, profileStep = string.rep("新目标", 35), .002
    SlashCmdList.WOWMCPSHARE("off")
    SlashCmdList.WOWMCPSHARE("on")
    for i = 1, 2000 do
        if writes > before + 10 then break end
        assert(events.scripts.OnUpdate, "render completed before cancellation")
        events.scripts.OnUpdate(events, 1/60)
    end
    assert(writes > before + 10 and events.scripts.OnUpdate)
    SlashCmdList.WOWMCPSHARE("off")
    assert(not events.scripts.OnUpdate and not panel.visible)
    objective, profileStep = original, .00002
    SlashCmdList.WOWMCPSHARE("on")
    flush()
end
-- Sample the shipped uncompressed RGB TGA using the coordinates emitted by the addon.
local file = assert(io.open("WoWMCP/QRStrips.tga", "rb"))
local tga = file:read("*a")
file:close()
local atlasWidth, atlasHeight = tga:byte(13), tga:byte(15)
assert(tga:byte(3) == 2 and atlasWidth == 64 and atlasHeight == 128 and tga:byte(17) == 24)
local frames = #addon.liveFrames(noop)
if arg[3]=="mixed" or arg[3]=="battle" then frames=20 end
io.write(string.format("%d %d %d\n",panel.width*size,panel.height*size,frames))
for index=1,frames do
if index>1 then profileTime=profileTime+.25; ticker(); flush() end
assert(panel.width==61 and panel.height==61)
local pixels = {}
for y=1,panel.height do pixels[y]={} end
for _, tex in ipairs(textures) do
    if tex.visible and tex.layer.visible then
        local sy = math.floor(tex.v * atlasHeight)
        if tga:byte(18) < 32 then sy = atlasHeight - 1 - sy end
        for x = 1, tex.w do
            local sx = math.floor((tex.u1 + (tex.u2-tex.u1)*(x-.5)/tex.w) * atlasWidth)
            pixels[tex.y + 1][tex.x + x] = tga:byte(19 + tga:byte(1) + 3*(sy*atlasWidth+sx)) == 0
        end
    end
end
for _, row in ipairs(pixels) do
    local line = {}
    for x = 1, panel.width do line[x] = string.rep(row[x] and "\0" or "\255", size) end
    io.write(string.rep(table.concat(line), size))
end
end
if arg[3] == "long" then return end
panel.scripts.OnDragStart(panel)
panel.x, panel.y = 800, -370
profileTime = profileTime + .25
ticker()
flush()
panel.scripts.OnDragStop(panel)
assert(not panel.moving and panel.userPlaced == false and WoWMCPSettings.position.x > 0)
local x, y = panel.x, panel.y
login()
assert(math.abs(panel.x - x) <= 0.5 and math.abs(panel.y - y) <= 0.5, "drag position lost on reload")
panel.scripts.OnDragStart(panel)
panel.x, panel.y = 99999, -99999
local beforeOff = timersScheduled
SlashCmdList.WOWMCPSHARE("off")
assert(timersScheduled == beforeOff, "disabled panel scheduled a timer")
ticker()
assert(pendingTimer == nil and timersScheduled == beforeOff, "stale timer rescheduled while off")
assert(not panel.visible and not panel:IsShown() and not panel.moving)
assert(WoWMCPSettings.position.x == 1 and WoWMCPSettings.position.y == 1, "edge not clamped")
UIParent.width, UIParent.height = 1280, 720
SlashCmdList.WOWMCPSHARE("on")
flush()
assert(panel.visible and panel:IsShown())
assert(math.abs(panel.x - (UIParent.width / panel.scale - panel.width)) <= 0.5)
assert(math.abs(panel.y + (UIParent.height / panel.scale - panel.height)) <= 0.5)
local beforeLeave = timersScheduled
events.scripts.OnEvent(nil, "PLAYER_LEAVING_WORLD")
assert(timersScheduled == beforeLeave, "PLAYER_LEAVING_WORLD scheduled a timer")
ticker()
assert(pendingTimer == nil and timersScheduled == beforeLeave, "stale timer rescheduled after leaving world")
assert(not panel.visible and not panel:IsShown())
