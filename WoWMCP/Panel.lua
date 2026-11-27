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

local frontCode, lastModulePixels, lastScale, frontShown = nil, nil, nil, false

panel:SetScript("OnDragStart", function()
    moving = true
    panel:StartMoving()
end)
panel:SetScript("OnDragStop", finishDrag)
panel:SetScript("OnHide", function()
    frontCode, frontShown = nil, false
    finishDrag()
end)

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

local function desiredScale()
    local screenWidth = GetPhysicalScreenSize and GetPhysicalScreenSize()
    local scale = screenWidth and screenWidth > 0 and UIParent:GetWidth() / screenWidth
                  or 1 / UIParent:GetEffectiveScale()
    return scale * WoWMCPSettings.modulePixels
end

local function publish(width, height, code)
    local scale = desiredScale()
    if scale ~= panel:GetScale() then panel:SetScale(scale) end
    if width ~= panel:GetWidth() or height ~= panel:GetHeight() then panel:SetSize(width, height) end
    place()
    front:Hide()
    back:Show()
    front, back = back, front
    panel:Show()
    frontCode = code
    lastModulePixels = WoWMCPSettings.modulePixels
    lastScale = scale
    frontShown = true
end

local events = CreateFrame("Frame")
local inWorld, worker = false, nil
local clock = GetTimePreciseSec or function() return debugprofilestop() / 1000 end
local deadline, lastPublish, lastSample, liveFrames, combat
local liveIndex, replayIndex, highSinceDetail, detailSentThisBatch = 1, 1, 0, false
local liveCodes
local timerToken, timerPending = 0, false
local refresh
local function checkpoint()
    if clock() >= deadline then coroutine.yield() end
end

local function scheduleNext(delay)
    if not inWorld or not WoWMCPSettings or not WoWMCPSettings.enabled or timerPending then return end
    timerPending = true
    local token = timerToken
    C_Timer.After(delay, function()
        if token ~= timerToken then return end
        timerPending = false
        refresh()
    end)
end

local function advance(_, elapsed)
    -- Spend about a tenth of a frame on the worker, with a small bound even
    -- when the client is in the background. The visible layer is immutable.
    deadline = clock() + math.max(.0015, math.min(.004, (elapsed or 1/60) * .1))
    local ok, width, height, publishedCode = coroutine.resume(worker)
    if not ok or coroutine.status(worker) == "dead" then
        worker = nil
        events:SetScript("OnUpdate", nil)
        if ok then
            if width then publish(width, height, publishedCode) else place() end
            lastPublish = clock()
            scheduleNext(.12)
        else
            if not panel.IsShown or panel:IsShown() then panel:Hide() end
            frontCode, frontShown = nil, false
            geterrorhandler()(tostring(width))
            scheduleNext(.5)
        end
    end
end

function refresh()
    M.setCollectionActive(not not (inWorld and WoWMCPSettings and WoWMCPSettings.enabled))
    if not inWorld or not WoWMCPSettings or not WoWMCPSettings.enabled then
        timerToken = timerToken + 1
        timerPending = false
        frontCode, frontShown = nil, false
        liveCodes = nil
        worker, liveFrames, lastPublish, lastSample = nil, nil, nil, nil
        liveIndex, replayIndex, highSinceDetail, detailSentThisBatch = 1, 1, 0, false
        events:SetScript("OnUpdate", nil)
        if not panel.IsShown or panel:IsShown() then panel:Hide() end
        return
    end
    if worker then return end
    if lastPublish then
        local elapsed = clock() - lastPublish
        if elapsed < .12 then
            scheduleNext(math.max(.01, .12 - elapsed))
            return
        end
    end
    timerToken = timerToken + 1
    timerPending = false
    worker = coroutine.create(function()
        local now = clock()
        if not liveFrames or (liveIndex > #liveFrames and now - lastSample >= 1) then
            liveFrames, combat = M.liveFrames(checkpoint)
            liveCodes = {}
            liveIndex, replayIndex, lastSample = 1, 1, now
            detailSentThisBatch = false
        end
        local message, codes, page
        local threshold = (liveIndex > #liveFrames and detailSentThisBatch) and (combat and 3 or 1)
                          or (combat and 5 or 2)
        if highSinceDetail >= threshold and liveIndex ~= 1 then
            message, codes, page = M.nextDetailFrame()
        end
        if message then
            highSinceDetail = 0
            detailSentThisBatch = true
        else
            if liveIndex <= #liveFrames then
                page = liveIndex
                liveIndex = liveIndex + 1
            else
                page = replayIndex
                replayIndex = replayIndex % #liveFrames + 1
            end
            message = liveFrames[page]
            if page <= 64 then codes = liveCodes end
            highSinceDetail = highSinceDetail + 1
        end
        local code = codes and codes[page]
        if not code then
            local ok
            ok, code = M.qrcode(message, 2, nil, checkpoint, true)
            assert(ok, code)
            if codes then codes[page] = code end
        end
        if code == frontCode and frontShown
                and lastModulePixels == WoWMCPSettings.modulePixels
                and desiredScale() == lastScale then
            return nil
        end
        local width, height = prepare(code, checkpoint)
        return width, height, code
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
        if inWorld then refresh() end
    elseif event == "PLAYER_LOGOUT" then
        finishDrag()
    else
        inWorld = event == "PLAYER_ENTERING_WORLD"
        refresh()
    end
end)
SLASH_WOWMCPSHARE1 = "/wowmcp"
SlashCmdList.WOWMCPSHARE = function(message)
    if not WoWMCPSettings then return end
    local cmd = (message or ""):lower():match("^%s*(.-)%s*$")
    if cmd == "on" or cmd == "off" then WoWMCPSettings.enabled = cmd == "on" end
    local sizes = { small = 2, normal = 3, large = 4 }
    local size = sizes[cmd:match("^size%s+(%a+)$")]
    if size then WoWMCPSettings.modulePixels = size; frontCode = nil; lastPublish = nil end
    refresh()
    print("WoW MCP 实时共享" .. (WoWMCPSettings.enabled and "已开启" or "已关闭")
          .. "。左键拖动二维码，/wowmcp size small、normal 或 large 调整大小，/wowmcp on 或 off 切换共享。")
end
