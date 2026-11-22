local addonName, M = ...
local quiet = 4 -- White QR quiet zone, in modules on each side.
local panel = CreateFrame("Frame", "WoWMCPSharedPanel", UIParent)
panel:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 8, -8)
panel:SetFrameStrata("HIGH")
panel:SetMovable(true)
panel:SetClampedToScreen(true)
panel:EnableMouse(true)
panel:RegisterForDrag("LeftButton")
panel:Hide()
local background = panel:CreateTexture(nil, "BACKGROUND")
background:SetAllPoints()
background:SetColorTexture(1, 1, 1, 1)

local moving = false
local lastTravelX, lastTravelY
local function travel()
    local scale = panel:GetScale()
    return math.max(0, UIParent:GetWidth() / scale - panel:GetWidth()),
           math.max(0, UIParent:GetHeight() / scale - panel:GetHeight())
end

local function place(force)
    if moving then return end
    local dx, dy = travel()
    if not force and dx == lastTravelX and dy == lastTravelY then return end
    lastTravelX, lastTravelY = dx, dy
    local pos = WoWMCPSettings.position
    local pixels = WoWMCPSettings.modulePixels
    local x, y = 8 / pixels, 8 / pixels
    if type(pos) == "table" and type(pos.x) == "number" and type(pos.y) == "number"
            and pos.x >= 0 and pos.x <= 1 and pos.y >= 0 and pos.y <= 1 then
        x, y = dx * pos.x, dy * pos.y
    end
    -- Place module edges on physical pixels after a drag.
    x = math.floor(math.min(x, dx) * pixels + 0.5) / pixels
    y = math.floor(math.min(y, dy) * pixels + 0.5) / pixels
    panel:ClearAllPoints()
    panel:SetPoint("TOPLEFT", UIParent, "TOPLEFT", x, -y)
end

local function finishDrag()
    if not moving then return end
    panel:StopMovingOrSizing()
    moving = false
    panel:SetUserPlaced(false)
    local left, top = panel:GetLeft(), panel:GetTop()
    if left and top then
        local dx, dy = travel()
        local scale = panel:GetScale()
        local x = left - UIParent:GetLeft() / scale
        local y = UIParent:GetTop() / scale - top
        WoWMCPSettings.position = {
            x = dx > 0 and math.max(0, math.min(1, x / dx)) or 0,
            y = dy > 0 and math.max(0, math.min(1, y / dy)) or 0,
        }
        place(true)
    end
end

panel:SetScript("OnDragStart", function()
    moving = true
    panel:StartMoving()
end)
panel:SetScript("OnDragStop", finishDrag)
panel:SetScript("OnHide", finishDrag)

-- Each entry in the atlas is eight black/white modules repeated on four scanlines.
-- Sampling its middle rows keeps neighbouring patterns outside the texture coordinates.
local atlas = "Interface\\AddOns\\WoWMCP\\QRStrips.tga"
local function newLayer()
    local layer = CreateFrame("Frame", nil, panel)
    layer:SetAllPoints(panel)
    layer:EnableMouse(false)
    layer.textures, layer.used = {}, 0
    layer:Hide()
    return layer
end

local front, back = newLayer(), newLayer()
local function drawStrip(index, x, y, width, pattern)
    local tex = back.textures[index]
    if not tex then
        tex = back:CreateTexture(nil, "ARTWORK")
        tex:SetTexture(atlas, "CLAMP", "CLAMP", "NEAREST")
        back.textures[index] = tex
    end
    if tex.stripX ~= x or tex.stripY ~= y then
        tex:SetPoint("TOPLEFT", back, "TOPLEFT", x, -y)
        tex.stripX, tex.stripY = x, y
    end
    local resized = tex.stripWidth ~= width
    if resized then tex:SetSize(width, 1); tex.stripWidth = width end
    if resized or tex.pattern ~= pattern then
        local u, v = pattern % 8 / 8, math.floor(pattern / 8) / 32
        tex:SetTexCoord(u, u + width / 64, v + 1 / 128, v + 3 / 128)
        tex.pattern = pattern
    end
    if index > back.used then tex:Show(); back.used = index end
end

local function prepare(code, checkpoint)
    assert(code.size == 53, "Unexpected WoWMCP QR version")
    local strips = 0
    for y = 0, code.size - 1 do
        for x = 0, code.size - 1, 8 do
            strips = strips + 1
            drawStrip(strips, quiet + x, quiet + y, math.min(8, code.size - x), code.rows:byte(strips))
        end
        if y % 4 == 3 then checkpoint() end
    end
    while back.used > strips do
        back.textures[back.used]:Hide()
        back.used = back.used - 1
        if back.used % 32 == 0 then checkpoint() end
    end
    return code.size + 2 * quiet, code.size + 2 * quiet
end

local function publish(width, height)
    local screenWidth = GetPhysicalScreenSize and GetPhysicalScreenSize()
    local scale = screenWidth and screenWidth > 0 and UIParent:GetWidth() / screenWidth
                  or 1 / UIParent:GetEffectiveScale()
    scale = scale * WoWMCPSettings.modulePixels
    if scale ~= panel:GetScale() then panel:SetScale(scale) end
    if width ~= panel:GetWidth() or height ~= panel:GetHeight() then panel:SetSize(width, height) end
    place()
    front:Hide()
    back:Show()
    front, back = back, front
    panel:Show()
end

local events = CreateFrame("Frame")
local inWorld, worker = false, nil
local clock = GetTimePreciseSec or function() return debugprofilestop() / 1000 end
local deadline, lastPublish, lastSample, liveFrames, combat
local liveIndex, replayIndex, highSinceDetail = 1,1,0
local codeCache, cacheKeys, cacheSlot = {}, {}, 1
local function checkpoint()
    if clock() >= deadline then coroutine.yield() end
end

local function advance(_, elapsed)
    -- Spend about a tenth of a frame on the worker, with a small bound even
    -- when the client is in the background. The visible layer is immutable.
    deadline = clock() + math.max(.0015, math.min(.004, (elapsed or 1/60) * .1))
    local ok, width, height = coroutine.resume(worker)
    if not ok or coroutine.status(worker) == "dead" then
        worker = nil
        events:SetScript("OnUpdate", nil)
        if ok then publish(width, height); lastPublish=clock() else
            panel:Hide()
            geterrorhandler()(tostring(width))
        end
    end
end

local function refresh()
    M.setCollectionActive(not not (inWorld and WoWMCPSettings and WoWMCPSettings.enabled))
    if not inWorld or not WoWMCPSettings or not WoWMCPSettings.enabled then
        if liveFrames then codeCache, cacheKeys, cacheSlot = {}, {}, 1 end
        worker, liveFrames, lastPublish, lastSample = nil,nil,nil,nil
        liveIndex, replayIndex, highSinceDetail = 1,1,0
        events:SetScript("OnUpdate", nil)
        panel:Hide()
        return
    end
    if worker or (lastPublish and clock()-lastPublish < .12) then return end
    worker = coroutine.create(function()
        local now = clock()
        if not liveFrames or (liveIndex>#liveFrames and now-lastSample>=1) then
            liveFrames, combat = M.liveFrames(checkpoint)
            liveIndex, replayIndex, lastSample = 1,1,now
        end
        local message
        if highSinceDetail >= (combat and 5 or 2) and liveIndex ~= 1 then message = M.nextDetailFrame() end
        if message then
            highSinceDetail = 0
        elseif liveIndex<=#liveFrames then
            message = liveFrames[liveIndex]
            liveIndex, highSinceDetail = liveIndex+1, highSinceDetail+1
        else
            message = liveFrames[replayIndex]
            replayIndex, highSinceDetail = replayIndex%#liveFrames+1, highSinceDetail+1
        end
        local code = codeCache[message]
        if not code then
            local ok
            ok, code = M.qrcode(message, 2, nil, checkpoint, true)
            assert(ok, code)
            if cacheKeys[cacheSlot] then codeCache[cacheKeys[cacheSlot]] = nil end
            codeCache[message], cacheKeys[cacheSlot] = code, message
            cacheSlot = cacheSlot%64+1
        end
        return prepare(code, checkpoint)
    end)
    events:SetScript("OnUpdate", advance)
end

events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:RegisterEvent("PLAYER_LEAVING_WORLD")
events:RegisterEvent("PLAYER_LOGOUT")
events:SetScript("OnEvent", function(_, event, name)
    if event == "ADDON_LOADED" then
        if name ~= addonName then return end
        WoWMCPSettings = WoWMCPSettings or {}
        if WoWMCPSettings.enabled == nil then WoWMCPSettings.enabled = true end
        local pixels = WoWMCPSettings.modulePixels
        if pixels ~= 2 and pixels ~= 3 and pixels ~= 4 then WoWMCPSettings.modulePixels = 2 end
    elseif event == "PLAYER_LOGOUT" then
        finishDrag()
    else
        inWorld = event == "PLAYER_ENTERING_WORLD"
        refresh()
    end
end)
C_Timer.NewTicker(.08, refresh)
SLASH_WOWMCPSHARE1 = "/wowmcp"
SlashCmdList.WOWMCPSHARE = function(message)
    if not WoWMCPSettings then return end
    local cmd = message:lower():match("^%s*(.-)%s*$")
    if cmd == "on" or cmd == "off" then WoWMCPSettings.enabled = cmd == "on" end
    local sizes = { small = 2, normal = 3, large = 4 }
    local size = sizes[cmd:match("^size%s+(%a+)$")]
    if size then WoWMCPSettings.modulePixels = size; lastPublish=nil end
    refresh()
    print("WoW MCP 实时共享" .. (WoWMCPSettings.enabled and "已开启" or "已关闭")
          .. "。左键拖动二维码，/wowmcp size small、normal 或 large 调整大小，/wowmcp on 或 off 切换共享。")
end
