-- Pass an AddOns/NaiMaAssist directory to exercise the installed copy.
local addonDirectory = arg[1] or "NaiMaAssist"
local function noop() end
local listeners, cards, combat, connected, dead, rangeTick
local raidSize, unitData, messages, shiftDown
local instanceType, raidSubgroups, playerRaidIndex
local cursorX, cursorY
local now, timers
local secureHandlerActive = false
local Frame = {}
Frame.__index = Frame

local function widget()
    return setmetatable({ attributes = {} }, Frame)
end

for method in ([[
    SetFrameStrata SetMovable
    SetFont SetJustifyH SetTextColor
    SetWordWrap SetSpacing SetTexture SetTexCoord
    SetStatusBarTexture SetHighlightTexture SetMouseMotionEnabled SetUnit
    SetIcon SetDrawEdge SetReverse SetDurationCooldown
]]):gmatch("%S+") do Frame[method] = noop end
local function createRegion(parent, _, layer)
    local region = widget()
    region.parent, region.layer = parent, layer
    parent.regions = parent.regions or {}
    table.insert(parent.regions, region)
    return region
end
Frame.CreateTexture = createRegion
Frame.CreateFontString = createRegion
function Frame:GetStatusBarTexture()
    if not self.statusBarTexture then self.statusBarTexture = createRegion(self) end
    return self.statusBarTexture
end
function Frame:SetFrameLevel(level) self.frameLevel = level end
function Frame:GetFrameLevel() return self.frameLevel or (self.parent and self.parent:GetFrameLevel() + 1 or 0) end
local function checkGeometry(frame)
    assert(not (combat and (frame.protected or frame == NaiMaAssistAnchor) and not secureHandlerActive),
        "changed protected geometry in combat")
end
function Frame:SetSize(w, h) checkGeometry(self); self.width, self.height = w, h end
function Frame:SetWidth(w) checkGeometry(self); self.width = w end
function Frame:SetHeight(h) checkGeometry(self); self.height = h end
function Frame:GetWidth() return self.width or 132 end
function Frame:GetHeight() return self.height or 52 end
function Frame:SetScale(scale) checkGeometry(self); self.scale = scale end
function Frame:GetScale() return self.scale or 1 end
function Frame:GetParent() return self.parent end
function Frame:GetEffectiveScale() return self:GetScale() * (self.parent and self.parent:GetEffectiveScale() or 1) end
function Frame:SetClampedToScreen(value) checkGeometry(self); self.clamped = value end
function Frame:SetClampRectInsets(_, _, top) checkGeometry(self); self.clampTop = top end
function Frame:GetClampRectInsets() return 0, 0, self.clampTop or 0, 0 end
function Frame:SetClipsChildren(value) self.clipsChildren = value end
function Frame:ClearAllPoints() checkGeometry(self); self.point, self.allPoints = nil, nil end
function Frame:SetAllPoints(relative) self.allPoints = relative or self.parent end
function Frame:SetPoint(...)
    checkGeometry(self)
    self.point = { ... }
end
function Frame:GetPoint() return unpack(self.point) end
local function pointFractions(point)
    local x = point:find("LEFT") and 0 or point:find("RIGHT") and 1 or .5
    local y = point:find("BOTTOM") and 0 or point:find("TOP") and 1 or .5
    return x, y
end
local function screenRect(frame)
    if frame.allPoints then return screenRect(frame.allPoints) end
    local scale = frame:GetEffectiveScale()
    local w, h = frame:GetWidth() * scale, frame:GetHeight() * scale
    if frame == UIParent then return 0, 0, w, h end
    local point, parent, relative, dx, dy = frame:GetPoint()
    if type(parent) == "number" then dx, dy, parent, relative = parent, relative, frame.parent, point end
    local pl, pb, pr, pt = screenRect(parent)
    local px, py = pointFractions(relative)
    local fx, fy = pointFractions(point)
    local left = pl + px * (pr - pl) + (dx or 0) * scale - fx * w
    local bottom = pb + py * (pt - pb) + (dy or 0) * scale - fy * h
    if frame.clamped then
        local _, _, right, top = screenRect(UIParent)
        left = math.max(0, math.min(left, right - w))
        bottom = math.max(0, math.min(bottom, top - h - (frame.clampTop or 0) * scale))
    end
    return left, bottom, left + w, bottom + h
end
function Frame:GetLeft() return screenRect(self) / self:GetEffectiveScale() end
function Frame:GetBottom() return select(2, screenRect(self)) / self:GetEffectiveScale() end
function Frame:GetTop() return select(4, screenRect(self)) / self:GetEffectiveScale() end
function Frame:SetFlowLayoutAxis(axis) self.flowAxis = axis end
function Frame:SetFlowLayoutAnchorPoint(point) self.flowAnchor = point end
function Frame:SetFlowLayoutGrowthDirection(horizontal, vertical)
    self.flowHorizontal, self.flowVertical = horizontal, vertical
end
function Frame:StartMoving() checkGeometry(self); self.moving = true end
function Frame:StopMovingOrSizing() checkGeometry(self); self.moving = false end
function Frame:RegisterForClicks(...) self.clicks = { ... } end
function Frame:RegisterForDrag(...) self.dragButtons = { ... } end
function Frame:SetMouseClickEnabled(value) self.mouseEnabled = value end
function Frame:AddAuraGroup(_, _, options) self.auraOptions = options end
function Frame:RegisterEvent(event) listeners[event] = self end
function Frame:RegisterUnitEvent(event, unit) assert(unit == "player"); self:RegisterEvent(event) end
function Frame:SetScript(name, callback) self[name] = callback end
function Frame:SetAttribute(key, value) checkGeometry(self); self.attributes[key] = value end
function Frame:GetAttribute(key) return self.attributes[key] end
function Frame:SetText(value) self.text = value end
function Frame:SetFormattedText(format, ...) self.text = string.format(format, ...) end
function Frame:SetMinMaxValues(minimum, maximum) self.minimum, self.maximum = minimum, maximum end
function Frame:SetValue(value, interpolation) self.value, self.interpolation = value, interpolation end
function Frame:SetEnabled(value) self.enabled = value end
function Frame:EnableMouse(value) self.mouseEnabled = value end
function Frame:SetStatusBarColor(r, g, b) self.color = { r, g, b } end
function Frame:SetColorTexture(r, g, b, a) self.color = { r, g, b, a } end
function Frame:SetAlpha(value) self.alpha = value end
function Frame:IsShown() return not self.hidden end
function Frame:IsVisible()
    if self.hidden or self.visibility == "hide" then return false end
    if combat and self.visibility == "[combat] hide; show" then return false end
    if self.visibility == "[group:raid] show; hide" and not IsInRaid() then return false end
    if self.visibility == "[group:raid] hide; show" and IsInRaid() then return false end
    if self.parent and not self.parent:IsVisible() then return false end
    -- Explicit UnitWatch transitions let tests advance the roster and frame visibility separately.
    return self.manualUnitWatch or not self.unit or UnitExists(self.unit)
end
function Frame:SetShown(value)
    local wasVisible = self:IsVisible()
    self.hidden = not value
    if wasVisible ~= self:IsVisible() then
        local handler = self[value and "OnShow" or "OnHide"]
        if handler then handler(self) end
    end
end
function Frame:Hide() self:SetShown(false) end
function Frame:Show() self:SetShown(true) end

unpack = unpack or table.unpack
print = function(message) messages[#messages + 1] = message end
function CreateFrame(kind, name, parent, template)
    local frame = widget()
    frame.parent = parent
    frame.mouseEnabled = kind == "Button"
    frame.protected = template == "SecureUnitButtonTemplate" or template == "SecureHandlerStateTemplate"
    if parent then
        parent.children = parent.children or {}
        table.insert(parent.children, frame)
    end
    if name then _G[name] = frame end
    return frame
end
UIParent, GameTooltip = widget(), widget()
SlashCmdList, C_Timer = {}, {
    NewTicker = function(_, callback) rangeTick = callback end,
    After = function(delay, callback) timers[#timers + 1] = { at = now + delay, run = callback } end,
}
function RegisterUnitWatch(card) cards[card.unit] = card end
function RegisterStateDriver(frame, state, rule) frame[state] = rule end
function SecureHandlerWrapScript(frame, script, header, preBody)
    local compile = loadstring or load
    local run = assert(compile("return function(self, control) " .. preBody .. " end"))()
    local normal = frame[script]
    frame[script] = function(self, ...)
        secureHandlerActive = true
        local ok, err = pcall(run, self, header)
        secureHandlerActive = false
        assert(ok, err)
        if normal then normal(self, ...) end
    end
end
function InCombatLockdown() return combat end
function GetTime() return now end
function GetCursorPosition() return cursorX, cursorY end
function IsInRaid() return raidSize > 0 end
function IsInInstance() return instanceType ~= "none", instanceType end
function GetNumGroupMembers() return raidSize end
function UnitInRaid(unit)
    if unit == "player" and IsInRaid() then return playerRaidIndex end
end
function GetRaidRosterInfo(index)
    if index > raidSize then return end
    local subgroup = math.ceil(index / 5)
    if raidSubgroups then subgroup = raidSubgroups[index] end
    return UnitName("raid" .. index), 0, subgroup
end
function UnitExists(unit)
    if unit == "player" or unit == "party1" then return true end
    if unit:match("^party[1-4]$") then return unitData[unit] ~= nil end
    local index = tonumber(unit:match("^raid(%d+)$"))
    return index ~= nil and index <= raidSize
end
function UnitIsUnit(a, b) return a == b or (b == "player" and IsInRaid() and a == "raid" .. playerRaidIndex) end
function UnitName(unit) return unitData[unit] and unitData[unit].name or unit end
local function defaultGUID(unit)
    if UnitExists(unit) then return unitData[unit] and unitData[unit].guid or ("Player-" .. unit) end
end
function UnitClass() return "萨满祭司", "SHAMAN" end
function UnitLevel() return 60 end
function UnitGroupRolesAssigned(unit) return unitData[unit] and unitData[unit].role or "HEALER" end
function UnitIsConnected() return connected end
function UnitIsDeadOrGhost() return dead end
function UnitHealth(unit) return unitData[unit] and unitData[unit].health or 60 end
function UnitHealthMax(unit) return unitData[unit] and unitData[unit].maxHealth or 100 end
function UnitPower(unit) return unitData[unit] and unitData[unit].power or 80 end
function UnitPowerMax(unit) return unitData[unit] and unitData[unit].maxPower or 100 end
function IsShiftKeyDown() return shiftDown end
function IsControlKeyDown() return false end
function IsAltKeyDown() return false end
local spells = { { "治疗波", 331 }, { "次级治疗波", 8004 }, { "治疗链", 1064 }, { "消毒术", 526 }, { "祛病术", 2870 } }
local spellbook
function GetNumSpellTabs() return 1 end
function GetSpellTabInfo() return nil, nil, 0, #spellbook end
function GetSpellBookItemInfo(index) return "SPELL", spellbook[index][2] end
function GetSpellBookItemName(index) return spellbook[index][1] end

Enum = { LuaCurveType = { Linear = 0 }, UnitIncomingHealClampMode = { MissingHealth = 0 } }
AnchorUtil = { FlowDirection = { Left = "left", Right = "right", Up = "up" }, FlowLayoutAxis = { Horizontal = "horizontal" } }
function CreateColor(r, g, b) return { GetRGB = function() return r, g, b end } end
local function calculator()
    return {
        SetIncomingHealClampMode = function(self, mode) self.clampMode = mode end,
        SetIncomingHealOverflowPercent = function(self, value) self.overflow = value end,
        GetCurrentHealth = function(self) return self.health end,
        GetMaximumHealth = function(self) return self.maximum end, GetIncomingHeals = function() return 10 end,
        EvaluateCurrentHealthPercent = function() return CreateColor(0.85, 0.60, 0.16) end,
    }
end

local function fire(event, ...)
    assert(listeners[event], "missing event " .. event):OnEvent(event, ...)
    assert(#NaiMaAssistDB.errors == 0, table.concat(NaiMaAssistDB.errors, "\n"))
end

local function advance(seconds)
    now = now + seconds
    for i = #timers, 1, -1 do
        if timers[i].at <= now then table.remove(timers, i).run() end
    end
    assert(#NaiMaAssistDB.errors == 0, table.concat(NaiMaAssistDB.errors, "\n"))
end

local function drawFrame()
    local frame = listeners.UNIT_HEALTH
    if frame.OnUpdate then frame:OnUpdate(1 / 60) end
    assert(#NaiMaAssistDB.errors == 0, table.concat(NaiMaAssistDB.errors, "\n"))
end

local function login(options)
    listeners, cards = {}, {}
    now, timers = 100, {}
    SPELL_FAILED_LINE_OF_SIGHT = "目标不在视野中"
    combat, connected, dead = false, true, false
    UIParent:SetSize(options.screenWidth or 1920, options.screenHeight or 1080)
    UIParent:SetScale(options.uiScale or 1)
    raidSize, unitData, messages, shiftDown = options.raidSize or 0, {}, {}, false
    instanceType, raidSubgroups, playerRaidIndex = options.instanceType or "none", options.subgroups, options.playerIndex or 1
    spellbook, C_Spell, issecretvalue = options.spells or spells, options.spellAPI, nil
    CurveConstants, UnitHealthPercent = nil, nil
    C_AddOns = { GetAddOnMetadata = function(name, key)
        if name == "NaiMaAssist" and key == "Version" then return "test-version" end
    end }
    NaiMaAssistDB, NaiMaAssistCharDB = {}, options.saved or {}
    CreateUnitHealPredictionCalculator = options.calculator
    UnitGetDetailedHealPrediction = options.readPrediction or (options.calculator and function(unit, _, result)
        local data = unitData[unit]
        result.health, result.maximum = data and data.health or 60, data and data.maxHealth or 100
    end)
    C_CurveUtil = options.curve and {
        CreateColorCurve = function() return { SetType = noop, AddPoint = noop } end,
    } or nil
    UnitInRange, UnitIsVisible = options.inRange, options.visible
    UnitGUID = options.unitGUID or defaultGUID
    local addon = {}
    for line in io.lines(addonDirectory .. "/NaiMaAssist.toc") do
        local file = line:match("^%s*([%w_]+%.lua)%s*$")
        if file then assert(loadfile(addonDirectory .. "/" .. file))("NaiMaAssist", addon) end
    end
    fire("ADDON_LOADED", "NaiMaAssist")
    fire("PLAYER_LOGIN")
    assert(NaiMaAssistCharDB.diagnostics.initialized, "unit cards did not initialize")
    return cards.party1, addon
end

local function hitTest(frame, x, y)
    if not frame:IsVisible() then return end
    for i = #(frame.children or {}), 1, -1 do
        local child = hitTest(frame.children[i], x, y)
        if child then return child end
    end
    if frame.mouseEnabled then
        local left, bottom, right, top = screenRect(frame)
        if x >= left and x <= right and y >= bottom and y <= top then return frame end
    end
end

local function clickTarget(frame, fx, fy)
    local left, bottom, right, top = screenRect(frame)
    return hitTest(NaiMaAssistAnchor, left + fx * (right - left), bottom + fy * (top - bottom))
end

local function startDragging(bar)
    local left, bottom, right, top = screenRect(bar)
    cursorX, cursorY = left + (right - left) / 4, (bottom + top) / 2
    assert(clickTarget(bar, .25, .5) == bar)
    bar:OnDragStart()
end

local function moveCursor(bar, dx, dy)
    cursorX, cursorY = cursorX + dx, cursorY + dy
    if bar.OnUpdate then bar:OnUpdate(1 / 60) end
end

local failures = 0
local function test(name, run)
    local ok, message = pcall(run)
    if ok then
        io.write("PASS ", name, "\n")
    else
        failures = failures + 1
        io.stderr:write("FAIL " .. name .. " — " .. tostring(message) .. "\n")
    end
end

test("both halves of every visible bar route all clicks to the same unit in each lock and combat state", function()
    local _, addon = login({ calculator = calculator })
    for i = 2, 4 do unitData["party" .. i] = {} end
    for _, card in pairs(cards) do
        local icon = CreateFrame("Button", nil, card.auras)
        icon:SetPoint("BOTTOMLEFT", card.auras, "BOTTOMLEFT", 0, 0)
        card.auras.auraOptions.initializeFrame(icon)
    end
    for _, size in ipairs({ 0, 40 }) do
        raidSize, instanceType = size, size == 0 and "party" or "raid"
        fire("GROUP_ROSTER_UPDATE")
        for _, command in ipairs({ "unlock", "lock" }) do
            SlashCmdList.NAIMAASSIST(command)
            for _, fighting in ipairs({ false, true }) do
                combat = fighting
                fire(fighting and "PLAYER_REGEN_DISABLED" or "PLAYER_REGEN_ENABLED")
                local visible = 0
                for unit, card in pairs(cards) do
                    if card:IsVisible() then
                        visible = visible + 1
                        for _, fx in ipairs({ .08, .45, .92 }) do
                            for _, fy in ipairs({ .05, .32, .78, .97 }) do
                                assert(clickTarget(card, fx, fy) == card, ("%s click blocked at %.2f, %.2f"):format(unit, fx, fy))
                            end
                        end
                        assert(not card.dragButtons and card.attributes.type3 == "target")
                        assert(card.clicks[1] == "AnyDown" and card.clicks[2] == "AnyUp")
                        for _, binding in ipairs(addon.bindings) do
                            assert(card.attributes[binding.modifier .. "type" .. binding.button] == "macro")
                            assert(card.attributes[binding.modifier .. "macrotext" .. binding.button]
                                == "/cast [@" .. unit .. ",help,nodead] " .. binding.name)
                        end
                    end
                end
                assert(visible == (size == 0 and 5 or 40))
            end
            combat = false
            fire("PLAYER_REGEN_ENABLED")
        end
    end
end)

test("only the visible group's top strip moves the panel and its lock button hides it", function()
    login({})
    local party, raid = cards.player.groupRoot.dragBar, cards.raid1.groupRoot.dragBar
    for _, size in ipairs({ 0, 40 }) do
        raidSize, instanceType = size, size == 0 and "party" or "raid"
        fire("GROUP_ROSTER_UPDATE")
        local bar = size == 0 and party or raid
        local other = size == 0 and raid or party
        local movable = size == 0 and NaiMaAssistAnchor or cards.raid1.groupRoot
        SlashCmdList.NAIMAASSIST("unlock")
        assert(bar:IsVisible() and not other:IsVisible() and clickTarget(bar, .25, .5) == bar)
        assert(bar.dragButtons[1] == "LeftButton" and not bar.dragButtons[2])
        local lock = clickTarget(bar, .85, .5)
        assert(lock and lock.text == "锁定" and not lock.dragButtons)
        local left = screenRect(movable)
        startDragging(bar)
        moveCursor(bar, 30, 0)
        assert(math.abs(screenRect(movable) - left - 30) < .00001)
        lock:OnClick()
        assert(not bar.OnUpdate and NaiMaAssistCharDB.position and NaiMaAssistCharDB.locked)
        assert(not bar:IsVisible() and not other:IsVisible() and not clickTarget(bar, .85, .5))
        SlashCmdList.NAIMAASSIST("lock")
        assert(not bar:IsVisible(), "a repeated lock should keep the strip hidden")
        SlashCmdList.NAIMAASSIST("unlock")
        combat = true
        fire("PLAYER_REGEN_DISABLED")
        assert(not bar:IsVisible() and not other:IsVisible())
        SlashCmdList.NAIMAASSIST("lock")
        assert(not NaiMaAssistCharDB.locked)
        combat = false
        fire("PLAYER_REGEN_ENABLED")
        assert(bar:IsVisible() and clickTarget(bar, .25, .5) == bar)
    end
end)

test("saved lock hides both strips through login and combat while the bars remain clickable", function()
    for _, saved in ipairs({ { locked = true, framesOnly = true }, { locked = true } }) do
        local card = login({ saved = saved })
        assert(NaiMaAssistCharDB.locked and not card.groupRoot.dragBar:IsVisible())
        assert(clickTarget(card, .3, .8) == card)
        raidSize, instanceType, combat = 40, "raid", true
        fire("PLAYER_REGEN_DISABLED")
        fire("GROUP_ROSTER_UPDATE")
        SlashCmdList.NAIMAASSIST("unlock")
        combat = false
        fire("PLAYER_REGEN_ENABLED")
        assert(NaiMaAssistCharDB.locked and not cards.raid40.groupRoot.dragBar:IsVisible())
        assert(clickTarget(cards.raid40, .3, .8) == cards.raid40)
        SlashCmdList.NAIMAASSIST("unlock")
        login({ raidSize = 40, saved = NaiMaAssistCharDB })
        assert(not NaiMaAssistCharDB.locked and cards.raid40.groupRoot.dragBar:IsVisible())
    end
end)

test("a partially applied lock restores both strips to the latest requested state", function()
    for _, undo in ipairs({ false, true }) do
        login({})
        local party, raid = cards.player.groupRoot.dragBar, cards.raid1.groupRoot.dragBar
        local register = RegisterStateDriver
        RegisterStateDriver = function(frame, state, rule)
            if frame == raid then error("interrupted raid strip") end
            register(frame, state, rule)
        end
        SlashCmdList.NAIMAASSIST("lock")
        RegisterStateDriver = register
        assert(#NaiMaAssistDB.errors == 1 and not party:IsVisible())
        NaiMaAssistDB.errors = {}
        if undo then SlashCmdList.NAIMAASSIST("unlock") end
        rangeTick()
        assert(party:IsVisible() == undo)
        raidSize, instanceType = 40, "raid"
        fire("GROUP_ROSTER_UPDATE")
        assert(raid:IsVisible() == undo and clickTarget(cards.raid40, .45, .78) == cards.raid40)
    end
end)

test("combat during a drag freezes the last visible position and saves it after combat", function()
    for _, size in ipairs({ 0, 40 }) do
        local options = { raidSize = size, instanceType = size == 0 and "party" or "raid",
            uiScale = .8, saved = { scale = 1.3 } }
        login(options)
        local unit = size == 0 and "player" or "raid1"
        local card = cards[unit]
        local bar = card.groupRoot.dragBar
        local startLeft, startBottom = screenRect(card)
        startDragging(bar)
        moveCursor(bar, 45, -23)
        local left, bottom = screenRect(card)
        assert(math.abs(left - startLeft - 45) < .00001 and math.abs(bottom - startBottom + 23) < .00001)
        combat = true
        fire("PLAYER_REGEN_DISABLED")
        moveCursor(bar, 220, -160)
        bar:OnDragStop()
        assert(not bar:IsVisible() and clickTarget(card, .4, .8) == card)
        assert(left == screenRect(card) and bottom == select(2, screenRect(card)))
        combat = false
        fire("PLAYER_REGEN_ENABLED")
        moveCursor(bar, 50, 10)
        assert(bar:IsVisible() and not bar.OnUpdate)
        options.saved = NaiMaAssistCharDB
        login(options)
        local restoredLeft, restoredBottom = screenRect(cards[unit])
        assert(math.abs(restoredLeft - left) < .00001 and math.abs(restoredBottom - bottom) < .00001)
    end
end)

test("dispel icons are left-aligned on party and raid cards", function()
    login({})
    for _, card in pairs(cards) do
        local auras = assert(card.auras)
        local point, parent, relativePoint, x, y = auras:GetPoint()
        assert(point == "BOTTOMLEFT" and relativePoint == point and parent == card and x > 0 and y > 0)
        assert(auras.flowAnchor == point and auras.flowAxis == "horizontal")
        assert(auras.flowHorizontal == "right" and auras.flowVertical == "up")
    end
end)

test("dispel icons initialize when the client omits the flow direction constants", function()
    local directions = AnchorUtil.FlowDirection
    AnchorUtil.FlowDirection = nil
    local ok, card = pcall(login, {})
    AnchorUtil.FlowDirection = directions
    assert(ok, card)
    assert(card.auras.enabled and card.auras.flowAnchor == "BOTTOMLEFT")
end)

local function visibleRaidTitle(text)
    for _, region in ipairs(cards.raid1.groupRoot.regions) do
        if region.text == text and region:IsVisible() then return region end
    end
end

local function onScreen(frame)
    local l, b, r, t = screenRect(frame)
    local _, _, screenRight, screenTop = screenRect(UIParent)
    local eps = .00001
    assert(l >= -eps and b >= -eps and r <= screenRight + eps and t <= screenTop + eps,
        ("%s off screen: %.1f, %.1f, %.1f, %.1f"):format(frame.unit or "panel", l, b, r, t))
    return l, b, r, t
end

test("an unlocked strip fits above the first row at either top corner, including a height-limited raid", function()
    for _, size in ipairs({ 0, 40 }) do
        for _, point in ipairs({ "TOPLEFT", "TOPRIGHT" }) do
            login({ raidSize = size, instanceType = size == 0 and "party" or "raid",
                screenWidth = 800, screenHeight = 600, uiScale = .8, saved = { scale = 1.6,
                    position = { point = point, relativePoint = point, x = 0, y = 0, screenUnits = true } } })
            local root = (size == 0 and cards.player or cards.raid1).groupRoot
            local bar = root.dragBar
            local function checkUnlocked()
                local _, bottom, _, top = onScreen(bar)
                assert(math.abs(top - select(4, screenRect(UIParent))) < .00001)
                assert(bottom > select(4, screenRect(root)) and clickTarget(bar, .2, .5) == bar)
                assert(clickTarget(bar, .85, .5).text == "锁定")
                for _, card in pairs(cards) do
                    if card:IsVisible() then onScreen(card); assert(clickTarget(card, .4, .85) == card) end
                end
            end
            checkUnlocked()
            local scale = root:GetEffectiveScale()
            SlashCmdList.NAIMAASSIST("lock")
            assert(not bar:IsVisible() and math.abs(select(4, onScreen(root)) - select(4, screenRect(UIParent))) < .00001)
            if size == 40 then assert(root:GetEffectiveScale() > scale, "hidden strip consumed raid height") end
            SlashCmdList.NAIMAASSIST("unlock")
            checkUnlocked()
        end
    end
end)

local function visibleHighlight(title)
    if title then
        for _, region in ipairs(cards.raid1.groupRoot.regions) do
            if region.point and region.point[2] == title and region:IsVisible() then return region end
        end
    end
end

test("entering a two-subgroup raid at the right edge keeps both targets on screen", function()
    local position = { point = "TOPLEFT", relativePoint = "TOPRIGHT", x = -132, y = -40 }
    login({ saved = { position = position }, subgroups = { 1, 2 } })
    local originalLeft = screenRect(cards.player)
    raidSize, instanceType = 2, "raid"
    fire("PLAYER_ENTERING_WORLD")
    local _, _, right1 = onScreen(cards.raid1)
    local left2, _, right2 = onScreen(cards.raid2)
    local _, _, screenRight = screenRect(UIParent)
    assert(left2 > right1 and screenRight - right2 < 5, "empty raid slots pushed the panel away from the edge")
    onScreen(assert(visibleHighlight(visibleRaidTitle("第 1 小队 · 我的小队"))))
    raidSize, instanceType = 0, "party"
    fire("PLAYER_ENTERING_WORLD")
    assert(NaiMaAssistCharDB.position == position and screenRect(cards.player) == originalLeft)
end)

test("a full raid stays visible through zoom, drag, resolution change and reset", function()
    local position = { point = "BOTTOMRIGHT", relativePoint = "BOTTOMRIGHT", x = 0, y = 0 }
    login({ raidSize = 40, instanceType = "raid", screenWidth = 800, screenHeight = 600, uiScale = .8,
        playerIndex = 40, saved = { position = position } })
    local root = cards.raid40.groupRoot
    SlashCmdList.NAIMAASSIST("scale 1.6")
    for i = 1, 40 do onScreen(cards["raid" .. i]) end
    onScreen(assert(visibleHighlight(visibleRaidTitle("第 8 小队 · 我的小队"))))
    assert(root:GetScale() < 1 and NaiMaAssistCharDB.scale == 1.6)
    startDragging(root.dragBar)
    local oldLeft, _, _, oldTop = screenRect(root)
    local _, _, _, screenTop = screenRect(UIParent)
    moveCursor(root.dragBar, 12 - oldLeft, screenTop - 6 - oldTop)
    local left, bottom = screenRect(root)
    root.dragBar:OnDragStop()
    local newLeft, newBottom = screenRect(root)
    assert(math.abs(left - newLeft) < .00001 and math.abs(bottom - newBottom) < .00001, "jump after dragging")
    local saved = NaiMaAssistCharDB.position
    login({ raidSize = 40, instanceType = "raid", screenWidth = 800, screenHeight = 600, uiScale = .8,
        saved = { position = saved, scale = 1.6 } })
    root = cards.raid40.groupRoot
    newLeft, newBottom = screenRect(root)
    assert(math.abs(left - newLeft) < .00001 and math.abs(bottom - newBottom) < .00001, "jump after login")
    UIParent:SetSize(1920, 1080)
    fire("DISPLAY_SIZE_CHANGED")
    assert(root:GetScale() == 1 and NaiMaAssistAnchor:GetScale() == 1.6, "lost the preferred zoom")
    UIParent:SetSize(700, 500)
    fire("UI_SCALE_CHANGED")
    for i = 1, 40 do onScreen(cards["raid" .. i]) end
    SlashCmdList.NAIMAASSIST("reset")
    onScreen(cards.raid40)
    assert(NaiMaAssistCharDB.position == nil and NaiMaAssistCharDB.scale == 1)
end)

test("a parked button joining in combat expands the clamped panel", function()
    local groups = { 1, 2 }
    login({ raidSize = 2, instanceType = "raid", subgroups = groups,
        saved = { position = { point = "BOTTOMRIGHT", relativePoint = "BOTTOMRIGHT", x = 0, y = 0 } } })
    local card, root = cards.raid3, cards.raid3.groupRoot
    card:Hide()
    local oldHeight, target = root:GetHeight(), card.point
    combat = true
    fire("PLAYER_REGEN_DISABLED")
    raidSize, groups[3] = 3, 1
    card:Show()  -- UnitWatch can fire before GROUP_ROSTER_UPDATE.
    assert(root:GetHeight() > oldHeight and card.point == target)
    for i = 1, 3 do onScreen(cards["raid" .. i]) end
    assert(card.attributes.macrotext1 == "/cast [@raid3,help,nodead] 治疗波")
    fire("GROUP_ROSTER_UPDATE")
    combat = false
    fire("PLAYER_REGEN_ENABLED")
    onScreen(card)
end)

test("a single occupied subgroup uses the requested scale in every column and band", function()
    for group = 1, 8 do
        login({ raidSize = 5, subgroups = { group, group, group, group, group }, instanceType = "raid",
            screenWidth = 800, screenHeight = 600, saved = { scale = 1.6 } })
        assert(math.abs(cards.raid1:GetEffectiveScale() - 1.6) < .00001, "empty groups shrank group " .. group)
        onScreen(assert(visibleHighlight(visibleRaidTitle("第 " .. group .. " 小队 · 我的小队"))))
        for i = 1, 5 do onScreen(cards["raid" .. i]) end
    end
end)

test("a newly visible subgroup above and left of a compact raid stays on screen", function()
    local groups = { 8 }
    login({ raidSize = 1, subgroups = groups, instanceType = "raid", screenWidth = 800, screenHeight = 600,
        saved = { scale = 1.6, position = { point = "TOPRIGHT", relativePoint = "TOPRIGHT", x = 0, y = 0 } } })
    assert(cards.raid1:GetEffectiveScale() == 1.6)
    cards.raid2:Hide()
    combat = true
    fire("PLAYER_REGEN_DISABLED")
    raidSize, groups[2] = 2, 1
    cards.raid2:Show()
    local left8, _, _, top8 = onScreen(cards.raid1)
    local _, bottom1, right1 = onScreen(cards.raid2)
    assert(right1 < left8 and bottom1 > top8, "subgroup order changed after expanding to the upper left")
    fire("GROUP_ROSTER_UPDATE")
    assert(visibleRaidTitle("第 1 小队"))
    onScreen(assert(visibleHighlight(visibleRaidTitle("第 8 小队 · 我的小队"))))
end)

test("a narrow auto-scaled raid stays at its right-edge drop position through login", function()
    local options = { raidSize = 10, subgroups = { 1, 1, 1, 1, 1, 5, 5, 5, 5, 5 }, instanceType = "raid",
        screenWidth = 800, screenHeight = 600, saved = { scale = 1.6 } }
    login(options)
    local card = cards.raid1
    assert(card:GetEffectiveScale() < 1.6)
    startDragging(card.groupRoot.dragBar)
    local _, _, right, top = screenRect(card.groupRoot)
    local _, _, screenRight, screenTop = screenRect(UIParent)
    moveCursor(card.groupRoot.dragBar, screenRight - right, screenTop - top)
    local dropped = onScreen(card)
    card.groupRoot.dragBar:OnDragStop()
    assert(math.abs(onScreen(card) - dropped) < .00001, "right-edge drop snapped left")
    options.saved = NaiMaAssistCharDB
    login(options)
    assert(math.abs(onScreen(cards.raid1) - dropped) < .00001, "right-edge drop shifted at login")
end)

test("an absolute offset for a narrow raid follows the right edge after a resize and login", function()
    local options = { raidSize = 10, subgroups = { 1, 1, 1, 1, 1, 5, 5, 5, 5, 5 }, instanceType = "raid",
        screenWidth = 800, screenHeight = 600, saved = { scale = 1.6,
            position = { point = "TOPLEFT", relativePoint = "BOTTOMLEFT", x = 412.45644599, y = 373.69337979 } } }
    login(options)
    local _, _, droppedRight = onScreen(cards.raid1.groupRoot)
    assert(math.abs(droppedRight - 800) < .001, "the saved offset did not reach the right edge")
    UIParent:SetSize(1152, 600)
    fire("DISPLAY_SIZE_CHANGED")
    local _, _, resizedRight = onScreen(cards.raid1.groupRoot)
    assert(math.abs(resizedRight - 1152) < .001, "the right margin changed on resize")
    options.screenWidth, options.saved = 1152, NaiMaAssistCharDB
    login(options)
    local _, _, restoredRight = onScreen(cards.raid1.groupRoot)
    assert(math.abs(restoredRight - resizedRight) < .001)
end)

test("absolute offsets are converted only when the raid's visible slots match its roster", function()
    local offset = { point = "TOPLEFT", relativePoint = "BOTTOMLEFT", x = 600, y = 600 }
    login({ screenWidth = 1024, screenHeight = 768, subgroups = { 1, 2, 3 }, saved = { position = offset } })
    cards.raid3:Hide()
    cards.raid4.manualUnitWatch = true
    raidSize, instanceType = 3, "raid"
    fire("PLAYER_ENTERING_WORLD")
    assert(NaiMaAssistCharDB.position == offset, "an incomplete set of visible slots changed the saved position")
    assert(cards.raid3.raidGroup == 3, "the incoming member's slot was not prepared before it became visible")
    cards.raid4:Hide()
    rangeTick()
    assert(NaiMaAssistCharDB.position == offset, "the third member's bar is still hidden")
    cards.raid3:Show()
    rangeTick()
    assert(NaiMaAssistCharDB.position.screenUnits, "the complete raid did not convert the offset")
    UIParent:SetSize(1366, 768)
    fire("DISPLAY_SIZE_CHANGED")
    local _, _, right = onScreen(cards.raid1.groupRoot)
    assert(math.abs(1366 - right - 18) < .001, "lost the full raid's 18-pixel right margin")
end)

test("a delayed UnitWatch hide refits the raid panel after the roster event", function()
    login({ raidSize = 2, subgroups = { 1, 1 }, instanceType = "raid" })
    local departing, root = cards.raid2, cards.raid1.groupRoot
    departing.manualUnitWatch = true
    local twoRows = root:GetHeight()
    raidSize = 1
    fire("GROUP_ROSTER_UPDATE")
    assert(root:GetHeight() == twoRows, "the departing bar should still be visible")
    departing:Hide()
    rangeTick()
    assert(root:GetHeight() < twoRows, "the hidden row still takes up space")
    onScreen(assert(visibleHighlight(visibleRaidTitle("第 1 小队 · 我的小队"))))
end)

test("a dragged raid keeps its top and right margins on a wider window and on login", function()
    local options = { raidSize = 1, subgroups = { 1 }, instanceType = "raid", screenWidth = 1024, screenHeight = 768 }
    login(options)
    local card = cards.raid1
    startDragging(card.groupRoot.dragBar)
    local _, _, oldRight, oldTop = screenRect(card.groupRoot)
    moveCursor(card.groupRoot.dragBar, 1024 - 12 - oldRight, 768 - 24 - oldTop)
    card.groupRoot.dragBar:OnDragStop()
    local _, _, right, top = onScreen(card)
    UIParent:SetSize(1366, 900)
    fire("DISPLAY_SIZE_CHANGED")
    local function checkMargins()
        local _, _, newRight, newTop = onScreen(cards.raid1)
        assert(math.abs((1366 - newRight) - (1024 - right)) < .00001, "right margin changed")
        assert(math.abs((900 - newTop) - (768 - top)) < .00001, "top margin changed")
    end
    checkMargins()
    options.screenWidth, options.screenHeight, options.saved = 1366, 900, NaiMaAssistCharDB
    login(options)
    checkMargins()
end)

test("a full raid uses eight numbered subgroups and highlights the player's subgroup", function()
    local groups = {}
    for index = 1, 40 do groups[index] = (index - 1) % 8 + 1 end
    login({ raidSize = 40, instanceType = "raid", subgroups = groups, playerIndex = 19 })
    local positions = {}
    for index, subgroup in ipairs(groups) do
        local card = cards["raid" .. index]
        local title = assert(visibleRaidTitle("第 " .. subgroup .. " 小队" .. (subgroup == 3 and " · 我的小队" or "")))
        local _, _, _, x, y = card:GetPoint()
        local _, _, _, titleX, titleY = title:GetPoint()
        assert(x == titleX - 4 and y < titleY, "member in the wrong subgroup column")
        local key = x .. "," .. y
        assert(not positions[key], "overlapping raid buttons")
        positions[key] = true
        if index > 8 then assert(y < cards["raid" .. (index - 8)].point[5], "unstable in-group order") end
        assert(card.attributes.macrotext1 == "/cast [@raid" .. index .. ",help,nodead] 治疗波")
    end
    assert(cards.raid1.point[4] == cards.raid5.point[4] and cards.raid5.point[5] < cards.raid33.point[5])
    assert(cards.raid1.point[4] < cards.raid2.point[4] and cards.raid3.point[4] < cards.raid4.point[4])
    assert(visibleHighlight(visibleRaidTitle("第 3 小队 · 我的小队")), "missing highlight for the player's own column")
end)

test("combat roster changes retain assigned slots and hide mismatched subgroup titles", function()
    local groups = { 1, 2, 7 }
    login({ raidSize = 3, instanceType = "raid", subgroups = groups })
    local before = cards.raid1.point
    assert(visibleRaidTitle("第 1 小队 · 我的小队") and not visibleRaidTitle("第 3 小队"))
    combat = true
    fire("PLAYER_REGEN_DISABLED")
    groups[1], groups[2], groups[4], raidSize = 2, 1, 8, 4
    fire("GROUP_ROSTER_UPDATE")
    rangeTick()
    assert(cards.raid1.point == before and cards.raid1.attributes.macrotext1 == "/cast [@raid1,help,nodead] 治疗波")
    assert(not visibleRaidTitle("第 1 小队 · 我的小队") and not visibleRaidTitle("第 2 小队"))
    assert(visibleRaidTitle("第 7 小队"), "an unaffected group lost its title")
    for i = 1, 3 do
        local other = cards["raid" .. i]
        assert(other.point[4] ~= cards.raid4.point[4] or other.point[5] ~= cards.raid4.point[5], "new member overlaps")
    end
    combat = false
    fire("PLAYER_REGEN_ENABLED")
    assert(cards.raid1.point[4] > before[4] and visibleRaidTitle("第 2 小队 · 我的小队"))
    assert(visibleRaidTitle("第 1 小队") and visibleRaidTitle("第 8 小队"))
end)

test("entering and leaving a raid instance switches layouts automatically", function()
    login({ raidSize = 3, subgroups = { 3, 8, 1 } })
    unitData.raid3 = { role = "TANK" }
    fire("PLAYER_ROLES_ASSIGNED")
    assert(cards.raid1.point[4] == cards.raid3.point[4] and cards.raid1.point[5] > cards.raid3.point[5])
    assert(cards.raid3.point[5] > cards.raid2.point[5] and not visibleRaidTitle("第 1 小队"))
    instanceType = "raid"
    fire("PLAYER_ENTERING_WORLD")
    assert(visibleRaidTitle("第 3 小队 · 我的小队") and cards.raid3.point[4] < cards.raid1.point[4])
    instanceType = "pvp"
    fire("PLAYER_ENTERING_WORLD")
    assert(not visibleRaidTitle("第 3 小队 · 我的小队") and cards.raid1.point[4] == cards.raid3.point[4])
    raidSize, instanceType = 0, "party"
    unitData.party2 = { role = "TANK" }
    fire("GROUP_ROSTER_UPDATE")
    assert(cards.player.point[5] > cards.party2.point[5] and cards.party2.point[5] > cards.party1.point[5])
end)

test("a partial or restricted roster recovers without guessing subgroup numbers", function()
    local groups = { 8 }
    login({ raidSize = 2, instanceType = "raid", subgroups = groups })
    assert(not visibleRaidTitle("第 8 小队 · 我的小队"))
    local restricted = {}
    issecretvalue = function(value) return value == restricted end
    groups[2] = restricted
    rangeTick()
    assert(not visibleRaidTitle("第 8 小队 · 我的小队"))
    groups[2] = 3
    rangeTick()
    assert(visibleRaidTitle("第 8 小队 · 我的小队") and visibleRaidTitle("第 3 小队"))
    assert(#NaiMaAssistDB.errors == 0)
end)

local baseGreen, offlineGray = { 0.12, 0.63, 0.43 }, { 0.30, 0.32, 0.36 }
local function expectColor(bar, expected, state)
    local actual = bar.color
    assert(actual[1] == expected[1] and actual[2] == expected[2] and actual[3] == expected[3],
        state .. " expected " .. table.concat(expected, ",") .. ", got " .. table.concat(actual, ","))
end

local function checkRecovery(options, liveColor)
    local card = login(options)
    expectColor(card.health, liveColor, "online")
    connected = false
    fire("UNIT_CONNECTION", "party1")
    expectColor(card.health, offlineGray, "offline")
    assert(card.alpha == 0.5, "offline card should fade")
    connected = true
    fire("UNIT_CONNECTION", "party1")
    expectColor(card.health, liveColor, "reconnected")
    expectColor(card.power, { 0.2, 0.48, 1 }, "reconnected power")
    assert(card.alpha == 1, "reconnected card is still faded without a range API")
    dead = true
    fire("UNIT_FLAGS", "party1")
    expectColor(card.health, offlineGray, "dead")
    dead = false
    fire("UNIT_FLAGS", "party1")
    expectColor(card.health, liveColor, "revived")
end

test("reconnect and revive without prediction", function()
    checkRecovery({}, baseGreen)
end)
test("reconnect and revive with prediction but no curve", function()
    checkRecovery({ calculator = calculator }, baseGreen)
end)
test("reconnect and revive with a health gradient", function()
    checkRecovery({ calculator = calculator, curve = true }, { 0.85, 0.60, 0.16 })
end)

test("out-of-range health bars turn gray and retain their click-cast targets", function()
    local card, addon = login({})
    local inRange, checked = false, true
    UnitInRange = function(unit)
        if unit == card.unit then return inRange, checked end
        return true, true
    end
    rangeTick()
    assert(card.alpha == 1 and card.rangeShade.alpha == 1 and cards.player.rangeShade.alpha == 0)
    assert(clickTarget(card, .42, .8) == card and clickTarget(card, .42, .22) == card)
    connected = false
    fire("UNIT_CONNECTION", card.unit)
    assert(card.alpha == .5 and card.rangeShade.alpha == 0 and card.healthText.text == "离线")
    connected = true
    fire("UNIT_CONNECTION", card.unit)
    expectColor(card.health, baseGreen, "reconnected out of range")
    assert(card.alpha == 1 and card.rangeShade.alpha == 1)
    assert(card.nameText.text == UnitName(card.unit), "displayed teammate and bound unit differ")
    for unit, frame in pairs(cards) do
        assert(frame.attributes.unit == unit, "wrong unit on " .. unit)
        for _, binding in ipairs(addon.bindings) do
            local key = binding.modifier .. "macrotext" .. binding.button
            local expected = "/cast [@" .. unit .. ",help,nodead] " .. binding.name
            assert(frame.attributes[key] == expected, "unexpected target for " .. unit .. " " .. binding.key)
        end
    end
    checked = false
    rangeTick()
    assert(card.rangeShade.alpha == 0, "unknown range should clear the previous shade")
    inRange, checked = true, true
    rangeTick()
    assert(card.rangeShade.alpha == 0)
    assert(#NaiMaAssistDB.errors == 0, table.concat(NaiMaAssistDB.errors, "\n"))
end)

test("an unloaded teammate turns gray even with unknown or nearby range and clears as soon as visible", function()
    local card = login({})
    local visible, near, checked = false, true, true
    UnitIsVisible = function(unit) if unit == card.unit then return visible end return true end
    UnitInRange = function() return near, checked end
    rangeTick()
    assert(card.rangeShade.alpha == 1 and cards.player.rangeShade.alpha == 0)
    checked = false
    rangeTick()
    assert(card.rangeShade.alpha == 1)
    visible = nil
    rangeTick()
    assert(card.rangeShade.alpha == 0)
    near, checked = false, true
    rangeTick()
    assert(card.rangeShade.alpha == 1)
    visible, near = true, true
    rangeTick()
    assert(card.rangeShade.alpha == 0)
    UnitInRange = nil
    visible = false
    rangeTick()
    assert(card.rangeShade.alpha == 1)
    UnitIsVisible = nil
    rangeTick()
    assert(card.rangeShade.alpha == 0)
end)

test("restricted visibility, range and range validity reach native alpha without Lua testing their values", function()
    local card = login({})
    local sealed = {}
    local function seal(value)
        local token = {}
        sealed[token] = value
        return token
    end
    issecretvalue = function(value) return sealed[value] ~= nil end
    local function read(value)
        if issecretvalue(value) then return sealed[value] end
        return value
    end
    local near, checked, visible = seal(false), true, true
    UnitInRange = function() return near, checked end
    UnitIsVisible = function() return visible end
    rangeTick()
    assert(card.rangeShade.alpha == 0, "an unreadable flag without a native helper is unknown")
    C_CurveUtil = { EvaluateColorValueFromBoolean = function(flag, yes, no)
        assert(issecretvalue(flag))
        if read(flag) then return seal(read(yes)) end
        return seal(read(no))
    end }
    for _, inView in ipairs({ false, true }) do
        for _, valid in ipairs({ false, true }) do
            for _, close in ipairs({ false, true }) do
                visible, checked, near = seal(inView), seal(valid), seal(close)
                rangeTick()
                assert(read(card.rangeShade.alpha) == ((not inView or valid and not close) and 1 or 0))
            end
        end
    end
    local writes = 0
    card.rangeShade.SetAlpha = function(self, value)
        writes = writes + 1
        Frame.SetAlpha(self, value)
    end
    rangeTick()
    rangeTick()
    assert(issecretvalue(card.rangeShade.alpha) and writes == 2)
    visible, checked, near = true, false, false
    rangeTick()
    rangeTick()
    assert(card.rangeShade.alpha == 0 and writes == 3, "public opacity must be restored once after a restricted sample")
end)

test("a sight error leaves party and raid bars shaded only by confirmed range and client visibility", function()
    local function deliver(event, ...)
        if listeners[event] then fire(event, ...) end
    end
    for _, size in ipairs({ 0, 40 }) do
        local loaded, near, checked = true, true, true
        login({ raidSize = size, instanceType = size == 0 and "party" or "raid",
            visible = function() return loaded end, inRange = function() return near, checked end })
        local card = size == 0 and cards.party1 or cards.raid35
        unitData[card.unit] = { name = "山风", guid = "G1" }
        fire("GROUP_ROSTER_UPDATE")
        combat = true
        fire("PLAYER_REGEN_DISABLED")
        local function blockedHeal(expectedShade)
            deliver("UNIT_SPELLCAST_SENT", "player", "山风", "cast", 331)
            if size == 0 then deliver("UI_ERROR_MESSAGE", 1, SPELL_FAILED_LINE_OF_SIGHT) end
            deliver("UNIT_SPELLCAST_FAILED", "player", "cast", 331)
            if size == 40 then deliver("UI_ERROR_MESSAGE", 1, SPELL_FAILED_LINE_OF_SIGHT) end
            advance(.4)
            rangeTick()
            assert(card.rangeShade.alpha == expectedShade, "sight error overrode the range result for " .. card.unit)
            assert(clickTarget(card, .4, .8) == card)
        end
        blockedHeal(0)
        near, checked = false, false
        blockedHeal(0)
        checked = true
        blockedHeal(1)
        near, loaded = true, false
        blockedHeal(1)
        loaded = true
        blockedHeal(0)
    end
end)

test("cast macros and shortcut help agree with the character's spellbook", function()
    local card, addon = login({ spells = { spells[1] }, spellAPI = {
        GetSpellName = function(id) if id == 331 then return "Healing Wave" end end,
    } })
    assert(card.attributes.macrotext1 == "/cast [@party1,help,nodead] 治疗波", "macro used an unmatched spell name")
    assert(addon.version == "test-version", "status should use the TOC version")
    messages = {}
    SlashCmdList.NAIMAASSIST("")
    local help = table.concat(messages, "\n")
    assert(help:find("治疗波", 1, true) and help:find("治疗链（未学）", 1, true))
end)

test("C_SpellBook ignores FutureSpell and Flyout entries while binding learned spells", function()
    local savedSpellBook, savedEnum = C_SpellBook, Enum
    local ok, err = pcall(function()
        Enum = {
            LuaCurveType = savedEnum.LuaCurveType,
            UnitIncomingHealClampMode = savedEnum.UnitIncomingHealClampMode,
            SpellBookSpellBank = { Player = 0 },
            SpellBookItemType = { Spell = 1, FutureSpell = 3, Flyout = 4 },
        }
        local items = {
            { name = "治疗波", itemType = Enum.SpellBookItemType.Spell, spellID = 331, isPassive = false, isOffSpec = false },
            { name = "次级治疗波", itemType = Enum.SpellBookItemType.FutureSpell, spellID = 8004, isPassive = false, isOffSpec = false },
            { name = "治疗链", itemType = Enum.SpellBookItemType.Flyout, actionID = 1064, isPassive = false, isOffSpec = false },
            { name = "消毒术", itemType = Enum.SpellBookItemType.Spell, spellID = 526, isPassive = true, isOffSpec = false },
            { name = "祛病术", itemType = Enum.SpellBookItemType.Spell, spellID = 2870, isPassive = false, isOffSpec = true },
        }
        C_SpellBook = {
            GetNumSpellBookSkillLines = function() return 1 end,
            GetSpellBookSkillLineInfo = function(tab)
                assert(tab == 1)
                return { itemIndexOffset = 0, numSpellBookItems = #items }
            end,
            GetSpellBookItemInfo = function(index, bank)
                assert(bank == Enum.SpellBookSpellBank.Player)
                return items[index]
            end,
            GetSpellBookItemName = function(index, bank)
                assert(bank == Enum.SpellBookSpellBank.Player)
                return items[index] and items[index].name
            end,
        }
        local card, addon = login({})
        assert(addon.resolvedBindings[1].available, "learned Spell should be available")
        assert(card.attributes.type1 == "macro" and card.attributes.macrotext1 == "/cast [@party1,help,nodead] 治疗波")
        assert(not addon.resolvedBindings[2].available, "FutureSpell should not be available")
        assert(card.attributes.type2 == "none" and card.attributes.macrotext2 == nil)
        assert(not addon.resolvedBindings[3].available, "Flyout should not be available")
        assert(card.attributes["shift-type1"] == "none" and card.attributes["shift-macrotext1"] == nil)
        assert(not addon.resolvedBindings[4].available and not addon.resolvedBindings[5].available)
        assert(card.attributes["ctrl-type1"] == "none" and card.attributes["ctrl-macrotext1"] == nil)
        assert(card.attributes["ctrl-type2"] == "none" and card.attributes["ctrl-macrotext2"] == nil)
        local lessons = addon.TrainingLessons(addon.resolvedBindings)
        assert(#lessons == 1 and lessons[1].action.id == 331, "only learned Spell should appear in trainer lessons")
        assert(NaiMaAssistCharDB.diagnostics.trainingLessons == 1)
        messages = {}
        SlashCmdList.NAIMAASSIST("")
        local help = table.concat(messages, "\n")
        assert(help:find("左键 治疗波", 1, true) and not help:find("左键 治疗波（未学）", 1, true))
        assert(help:find("次级治疗波（未学）", 1, true) and help:find("治疗链（未学）", 1, true))

        items[2].itemType = Enum.SpellBookItemType.Spell
        fire("SPELLS_CHANGED")
        assert(addon.resolvedBindings[2].available and card.attributes.type2 == "macro")
        assert(card.attributes.macrotext2 == "/cast [@party1,help,nodead] 次级治疗波")
        assert(not addon.resolvedBindings[3].available and card.attributes["shift-type1"] == "none")
        assert(#addon.TrainingLessons(addon.resolvedBindings) == 2)

        Enum.SpellBookItemType = nil
        items = { { name = "治疗波", spellID = 331, isPassive = false, isOffSpec = false } }
        fire("SPELLS_CHANGED")
        assert(addon.resolvedBindings[1].available and card.attributes.type1 == "macro")
        assert(not addon.resolvedBindings[2].available and card.attributes.type2 == "none")
    end)
    C_SpellBook, Enum = savedSpellBook, savedEnum
    assert(ok, err)
end)

test("lessons use base spell IDs across ranks and binding order", function()
    local _, addon = login({})
    local known = {}
    for _, spell in ipairs(spells) do known[spell[1]] = spell[2] end
    known["治疗链"] = 10622
    local function bindings()
        return addon.ResolveBindings("SHAMAN", known, noop)
    end
    local resolved = bindings()
    local lessons = addon.TrainingLessons(resolved)
    assert(#lessons == 5, "expected five learned skills to produce five lessons")
    local tasks = {}
    for _, lesson in ipairs(lessons) do
        assert(not tasks[lesson.action.id], "duplicate lesson")
        tasks[lesson.action.id] = lesson.task
    end
    assert(tasks[1064]:find("治疗链", 1, true), "missing Chain Heal scenario")
    resolved[3], resolved[4] = resolved[4], resolved[3]
    local reordered = addon.TrainingLessons(resolved)
    assert(#reordered == 5)
    for _, lesson in ipairs(reordered) do
        assert(lesson.task == tasks[lesson.action.id], "binding reorder changed the skill for a lesson")
    end
    known["治疗链"] = nil
    lessons = addon.TrainingLessons(bindings())
    assert(#lessons == 4, "expected four lessons without Chain Heal")
    for _, lesson in ipairs(lessons) do assert(lesson.action.id ~= 1064, "unlearned skill in trainer") end
end)

local function findButton(parent, label)
    for _, child in ipairs(parent.children) do
        if child.text == label then return child end
    end
    error("missing button " .. label)
end

test("help lists commands and opens the trainer with a playable Chain Heal lesson", function()
    login({})
    assert(SLASH_NAIMAASSIST1 == "/naima" and SLASH_NAIMAASSIST2 == "/nm")
    SlashCmdList.NAIMAASSIST(" help ")
    local help = table.concat(messages, "\n")
    assert(help:find("/naima test", 1, true) and help:find("/naima status", 1, true), "help omitted commands")
    assert(NaiMaAssistHelp:IsShown(), "help panel did not open")
    findButton(NaiMaAssistHelp, "按键练习"):OnClick()
    assert(NaiMaAssistTrainer:IsShown() and not NaiMaAssistHelp:IsShown(), "help did not open the trainer")
    local nextLesson = findButton(NaiMaAssistTrainer, "下一步")
    for _, mouse in ipairs({ "LeftButton", "RightButton" }) do
        NaiMaAssistPracticeButton:OnClick(mouse)
        assert(nextLesson.enabled)
        nextLesson:OnClick()
    end
    NaiMaAssistPracticeButton:OnClick("LeftButton")
    assert(not nextLesson.enabled, "plain click passed the Chain Heal lesson")
    shiftDown = true
    NaiMaAssistPracticeButton:OnClick("LeftButton")
    assert(nextLesson.enabled, "Shift + left click did not pass Chain Heal")
    SlashCmdList.NAIMAASSIST("test")
    assert(not NaiMaAssistTrainer:IsShown())
    SlashCmdList.NAIMAASSIST("test")
    assert(NaiMaAssistTrainer:IsShown())
    combat = true
    fire("PLAYER_REGEN_DISABLED")
    messages = {}
    SlashCmdList.NAIMAASSIST("help")
    assert(table.concat(messages, "\n"):find("/naima test", 1, true), "combat hid the command list")
    assert(not NaiMaAssistTrainer:IsShown() and not NaiMaAssistHelp:IsShown())
    combat, raidSize = false, 40
    fire("PLAYER_REGEN_ENABLED")
    messages = {}
    SlashCmdList.NAIMAASSIST("help")
    assert(table.concat(messages, "\n"):find("/naima test", 1, true) and not NaiMaAssistHelp:IsShown())
    SlashCmdList.NAIMAASSIST("test")
    assert(NaiMaAssistTrainer:IsShown(), "direct trainer command should work out of combat in a raid")
end)

local function countCalls(names, run, target, filter)
    target = target or _G
    local counts, originals = {}, {}
    for _, name in ipairs(names) do
        local original = assert(target[name])
        originals[name], counts[name] = original, 0
        target[name] = function(...)
            if not filter or filter(...) then counts[name] = counts[name] + 1 end
            return original(...)
        end
    end
    local ok, err = pcall(run)
    for name, original in pairs(originals) do target[name] = original end
    assert(ok, err)
    return counts
end

local function interruptWrite(frame, method, event, key)
    local inherited, original = rawget(frame, method), frame[method]
    local message = "interrupted " .. method .. " " .. tostring(key)
    frame[method] = function(self, first, ...)
        if not key or first == key then error(message) end
        return original(self, first, ...)
    end
    listeners[event]:OnEvent(event)
    frame[method] = inherited
    assert(#NaiMaAssistDB.errors == 1 and NaiMaAssistDB.errors[1]:find(message, 1, true))
    NaiMaAssistDB.errors = {}
end

test("a partial binding update retries all affected shortcuts against the current spellbook", function()
    for _, revert in ipairs({ true, false }) do
        login({ raidSize = 40, instanceType = "raid" })
        spellbook = { spells[3], spells[4], spells[5] }
        interruptWrite(cards.raid18, "SetAttribute", "SPELLS_CHANGED", "macrotext2")
        assert(cards.raid1.attributes.type1 == "none" and cards.raid1.attributes.type2 == "none")
        assert(cards.raid40.attributes.type2 == "macro")
        if revert then
            spellbook = spells
            fire("SPELLS_CHANGED")
        else
            combat = true
            fire("PLAYER_REGEN_DISABLED")
            assert(countCalls({ "SetAttribute" }, rangeTick, Frame).SetAttribute == 0)
            combat = false
            rangeTick()
        end
        for unit, card in pairs(cards) do
            for button = 1, 2 do
                assert(card.attributes["type" .. button] == (revert and "macro" or "none"), unit)
                local macro = revert and ("/cast [@" .. unit .. ",help,nodead] " .. spells[button][1]) or nil
                assert(card.attributes["macrotext" .. button] == macro, unit)
            end
        end
        assert(countCalls({ "SetAttribute" }, function() fire("SPELLS_CHANGED") end, Frame).SetAttribute == 0)
    end
end)

test("a recurring binding error retries only the unfinished write and backs off between attempts", function()
    for _, recovery in ipairs({ "timer", "SPELLS_CHANGED", "PLAYER_REGEN_ENABLED" }) do
        login({ raidSize = 40, instanceType = "raid" })
        local last, rejected = cards.raid40, 0
        spellbook = { spells[1], spells[2], spells[3], spells[4] }
        last.SetAttribute = function(self, key, value)
            if key == "ctrl-macrotext2" then
                rejected = rejected + 1
                error("recurring macro write failure")
            end
            Frame.SetAttribute(self, key, value)
        end
        listeners.SPELLS_CHANGED:OnEvent("SPELLS_CHANGED")
        assert(rejected == 1 and #NaiMaAssistDB.errors == 1)
        NaiMaAssistDB.errors = {}
        local writes = countCalls({ "SetAttribute" }, function()
            rangeTick()
            assert(rejected == 2, "the first retry missed the next tick")
            for i = 2, 25 do rangeTick() end
        end, Frame)
        assert(rejected > 2 and rejected <= 6, "persistent failure retried " .. rejected .. " times in ten seconds")
        assert(writes.SetAttribute == 0, "successful binding writes were repeated")
        last.SetAttribute = nil
        if recovery == "timer" then
            for i = 1, 25 do rangeTick() end
        elseif recovery == "SPELLS_CHANGED" then
            spellbook = spells
            fire("SPELLS_CHANGED")
        else
            combat = true
            fire("PLAYER_REGEN_DISABLED")
            assert(countCalls({ "SetAttribute" }, rangeTick, Frame).SetAttribute == 0)
            combat = false
            fire("PLAYER_REGEN_ENABLED")
        end
        for unit, card in pairs(cards) do
            local restored = recovery == "SPELLS_CHANGED"
            local macro = restored and ("/cast [@" .. unit .. ",help,nodead] " .. spells[5][1]) or nil
            assert(card:GetAttribute("ctrl-type2") == (restored and "macro" or "none"))
            assert(card:GetAttribute("ctrl-macrotext2") == macro, unit)
        end
        assert(countCalls({ "GetNumSpellTabs" }, rangeTick).GetNumSpellTabs == 0)
    end
end)

test("a partially moved raid card regains its anchor and secure bounds after a roster reversal", function()
    for _, method in ipairs({ "SetPoint", "SetAttribute" }) do
        local groups = {}
        for i = 1, 40 do groups[i] = math.ceil(i / 5) end
        login({ raidSize = 40, instanceType = "raid", subgroups = groups })
        local card = cards.raid6
        local point = card.point
        local left = card:GetAttribute("raid-left")
        groups[5], groups[6] = 2, 1
        interruptWrite(card, method, "GROUP_ROSTER_UPDATE", method == "SetAttribute" and "raid-right" or nil)
        groups[5], groups[6] = 1, 2
        rangeTick()
        assert(card.point and card.point[2] == point[2] and card.point[4] == point[4] and card.point[5] == point[5])
        assert(card:GetAttribute("raid-left") == left and card.raidGroup == 2)
        onScreen(card)
    end
end)

test("a raid move interrupted just before combat hides the old and new subgroup labels", function()
    for _, method in ipairs({ "SetAttribute", "SetPoint" }) do
        local groups = { 1, 1, 1, 2, 3 }
        login({ raidSize = 5, instanceType = "raid", subgroups = groups })
        local mine = "第 1 小队 · 我的小队"
        local highlight = assert(visibleHighlight(visibleRaidTitle(mine)))
        groups[2] = 2
        interruptWrite(cards.raid2, method, "GROUP_ROSTER_UPDATE", method == "SetAttribute" and "raid-left" or nil)
        combat = true
        fire("PLAYER_REGEN_DISABLED")
        rangeTick()
        assert(not visibleRaidTitle(mine) and not highlight:IsVisible(), "the old group still claims the moved member")
        assert(not visibleRaidTitle("第 2 小队") and visibleRaidTitle("第 3 小队"))
        if method == "SetPoint" then
            groups[2] = 1
            fire("GROUP_ROSTER_UPDATE")
            assert(not visibleRaidTitle(mine) and not highlight:IsVisible(), "the missing anchor was treated as placed")
        end
        combat = false
        fire("PLAYER_REGEN_ENABLED")
        assert(cards.raid2.raidGroup == groups[2] and cards.raid2.point)
        onScreen(cards.raid2)
        onScreen(assert(visibleHighlight(visibleRaidTitle(mine))))
        assert(visibleRaidTitle("第 2 小队"))
    end
end)

test("an interrupted raid grid move returns to its original subgroup without another event", function()
    local groups = { 8 }
    login({ raidSize = 1, instanceType = "raid", subgroups = groups })
    local card = cards.raid1
    local grid, root = card:GetParent(), card.groupRoot
    local point, left, top = grid.point, root:GetAttribute("grid-left"), root:GetAttribute("grid-top")
    groups[1] = 1
    interruptWrite(grid, "SetPoint", "GROUP_ROSTER_UPDATE")
    assert(not grid.point)
    groups[1] = 8
    rangeTick()
    assert(grid.point and grid.point[2] == point[2] and grid.point[4] == point[4] and grid.point[5] == point[5])
    assert(root:GetAttribute("grid-left") == left and root:GetAttribute("grid-top") == top)
    onScreen(card)
    onScreen(assert(visibleHighlight(visibleRaidTitle("第 8 小队 · 我的小队"))))
end)

test("a panel scale write is retried even when the window and roster stay the same", function()
    login({ raidSize = 40, instanceType = "raid", screenWidth = 1920, screenHeight = 1080 })
    local root = cards.raid40.groupRoot
    UIParent:SetSize(410, 310)
    interruptWrite(root, "SetScale", "DISPLAY_SIZE_CHANGED")
    assert(root:GetScale() == 1)
    rangeTick()
    local expected = math.min(1, UIParent:GetWidth() / root:GetWidth(), UIParent:GetHeight() / (root:GetHeight() + root.clampTop))
    assert(math.abs(root:GetScale() - expected) < .000001)
    for i = 1, 40 do onScreen(cards["raid" .. i]) end
    assert(countCalls({ "SetScale" }, function() fire("DISPLAY_SIZE_CHANGED") end, Frame).SetScale == 0)
end)

test("unchanged parties and raids keep their geometry while a slot changes occupants", function()
    local methods = { "SetPoint", "ClearAllPoints", "SetSize", "SetScale", "SetAttribute" }
    for _, size in ipairs({ 0, 40 }) do
        login({ raidSize = size, instanceType = size == 40 and "raid" or "party" })
        local unit = size == 40 and "raid40" or "party1"
        unitData[unit] = { name = "Replacement", health = 17, power = 11 }
        local counts = countCalls(methods, function()
            fire("GROUP_ROSTER_UPDATE")
            combat = true
            fire("PLAYER_REGEN_DISABLED")
            combat = false
            fire("PLAYER_REGEN_ENABLED")
        end, Frame)
        for name, count in pairs(counts) do assert(count == 0, name .. " rewrote unchanged geometry") end
        local card = cards[unit]
        assert(card.nameText.text == "Replacement" and card.health.value == 17 and card.power.value == 11)
        assert(card.attributes.macrotext1 == "/cast [@" .. unit .. ",help,nodead] 治疗波")
    end
end)

test("a subgroup swap only repositions cards that moved", function()
    local groups = {}
    for i = 1, 40 do groups[i] = math.ceil(i / 5) end
    login({ raidSize = 40, instanceType = "raid", subgroups = groups, playerIndex = 5 })
    local a, b = cards.raid5, cards.raid6
    local pointA, pointB = a.point, b.point
    groups[5], groups[6] = 2, 1
    local counts = countCalls({ "SetPoint", "SetAttribute" }, function()
        fire("GROUP_ROSTER_UPDATE")
    end, Frame, function(frame) return frame.unit ~= nil end)
    assert(counts.SetPoint == 2 and counts.SetAttribute == 8)
    assert(a.point[4] == pointB[4] and a.point[5] == pointB[5])
    assert(b.point[4] == pointA[4] and b.point[5] == pointA[5])
    onScreen(assert(visibleHighlight(visibleRaidTitle("第 2 小队 · 我的小队"))))
end)

test("stable public range is sampled every tick and only a changed card writes opacity", function()
    login({ raidSize = 40, instanceType = "raid" })
    local far, queries = nil, 0
    UnitInRange = function(unit)
        queries = queries + 1
        return unit ~= far, true
    end
    local steady = countCalls({ "SetAlpha" }, function()
        for i = 1, 25 do rangeTick() end
    end, Frame)
    assert(queries == 1000 and steady.SetAlpha == 0)
    local moving = countCalls({ "SetAlpha" }, function()
        far = "raid17"
        rangeTick()
        assert(cards.raid17.rangeShade.alpha == 1)
        rangeTick()
        far = nil
        rangeTick()
        assert(cards.raid17.rangeShade.alpha == 0)
    end, Frame)
    assert(moving.SetAlpha == 2 and queries == 1120)
end)

test("only changed click bindings are applied, including skills lost during combat", function()
    login({ spells = { spells[1], spells[2] } })
    local legend
    for _, region in ipairs(NaiMaAssistHelp.regions) do
        if region.text and region.text:find("治疗链（未学）", 1, true) then legend = region end
    end
    assert(legend)
    local function bindingWrite(frame, key) return frame.unit and (key:match("type%d$") or key:match("macrotext%d$")) end
    local function writes(run) return countCalls({ "SetAttribute" }, run, Frame, bindingWrite).SetAttribute end
    assert(writes(function() fire("SPELLS_CHANGED") end) == 0)
    spellbook[3] = spells[3]
    assert(writes(function() fire("SPELLS_CHANGED") end) == 90)
    assert(legend.text:find("治疗链", 1, true) and not legend.text:find("治疗链（未学）", 1, true))
    for unit, card in pairs(cards) do
        assert(card.attributes["shift-macrotext1"] == "/cast [@" .. unit .. ",help,nodead] 治疗链")
    end
    spellbook[3] = { "治疗链", 10622 }
    assert(writes(function() fire("PLAYER_LEVEL_UP") end) == 0)
    combat = true
    fire("PLAYER_REGEN_DISABLED")
    spellbook[3] = nil
    assert(writes(function() fire("SPELLS_CHANGED") end) == 0)
    assert(cards.raid40.attributes["shift-type1"] == "macro")
    combat = false
    assert(writes(function() fire("PLAYER_REGEN_ENABLED") end) == 90)
    assert(legend.text:find("治疗链（未学）", 1, true))
    for _, card in pairs(cards) do
        assert(card.attributes["shift-type1"] == "none" and card.attributes["shift-macrotext1"] == nil)
    end
end)

test("combat labels recover on the timer and stop polling once the roster settles", function()
    local groups = { 1, 2 }
    login({ raidSize = 2, instanceType = "raid", subgroups = groups })
    local mine = "第 1 小队 · 我的小队"
    local highlight = assert(visibleHighlight(visibleRaidTitle(mine)))
    local point = cards.raid1.point
    combat = true
    fire("PLAYER_REGEN_DISABLED")
    groups[2] = nil
    fire("GROUP_ROSTER_UPDATE")
    assert(not visibleRaidTitle(mine) and not highlight:IsVisible())
    rangeTick()
    groups[2] = 2
    rangeTick()  -- No event and still in combat.
    assert(visibleRaidTitle(mine) and visibleRaidTitle("第 2 小队") and highlight:IsVisible())
    playerRaidIndex = nil
    fire("GROUP_ROSTER_UPDATE")
    assert(visibleRaidTitle("第 1 小队") and not highlight:IsVisible())
    playerRaidIndex = 1
    rangeTick()
    assert(visibleRaidTitle(mine) and highlight:IsVisible())
    local counts = countCalls({ "GetRaidRosterInfo" }, function()
        for i = 1, 25 do rangeTick() end
    end)
    assert(counts.GetRaidRosterInfo == 0 and cards.raid1.point == point)
    assert(cards.raid1.attributes.macrotext1 == "/cast [@raid1,help,nodead] 治疗波" and #NaiMaAssistDB.errors == 0)
    groups[2] = nil
    fire("GROUP_ROSTER_UPDATE")
    groups[2] = 1  -- A real transfer while the roster was incomplete.
    rangeTick()
    assert(not visibleRaidTitle(mine) and not highlight:IsVisible() and cards.raid1.point == point)
    combat = false
    fire("PLAYER_REGEN_ENABLED")
    assert(visibleRaidTitle(mine) and highlight:IsVisible() and cards.raid1.point[4] == cards.raid2.point[4])
end)

test("raid card visibility changes refresh combat titles without a second roster event", function()
    local groups = { 1, 1, 1, 1, 1 }
    login({ raidSize = 5, subgroups = groups, instanceType = "raid" })
    local arrival = cards.raid6
    arrival:Hide()
    arrival.manualUnitWatch = true
    combat = true
    fire("PLAYER_REGEN_DISABLED")
    fire("GROUP_ROSTER_UPDATE")
    arrival:Show()
    rangeTick()
    raidSize, groups[6] = 6, 2
    rangeTick()
    assert(visibleRaidTitle("第 2 小队"), "the new subgroup has no title")
    fire("GROUP_ROSTER_UPDATE")
    arrival:Hide()
    rangeTick()
    raidSize = 5
    rangeTick()
    assert(not visibleRaidTitle("第 2 小队"), "the departed subgroup still has a title")
    assert(visibleHighlight(visibleRaidTitle("第 1 小队 · 我的小队")))
    local counts = countCalls({ "GetRaidRosterInfo" }, rangeTick)
    assert(counts.GetRaidRosterInfo == 0)
end)

test("40 raid power changes update 40 power bars without unrelated queries", function()
    login({ raidSize = 40, calculator = calculator, curve = true })
    local names = { "UnitPower", "UnitName", "UnitHealth", "UnitHealthMax", "UnitGroupRolesAssigned", "UnitGetDetailedHealPrediction" }
    local counts = countCalls(names, function()
        for i = 1, 40 do
            local unit = "raid" .. i
            unitData[unit] = { power = i }
            fire("UNIT_POWER_UPDATE", unit)
            assert(cards[unit].power.value == i, unit .. " power bar missed its event")
        end
    end)
    assert(counts.UnitPower == 40, "expected one power read per changed unit")
    for _, name in ipairs(names) do
        if name ~= "UnitPower" then assert(counts[name] == 0, name .. " called " .. counts[name] .. " times") end
    end
    unitData.raid1.maxPower = 170
    fire("UNIT_MAXPOWER", "raid1")
    assert(cards.raid1.power.maximum == 170)
end)

local function loginWithHealing(raidSize, unitGUID)
    local function makeCalculator()
        local result = calculator()
        result.GetIncomingHeals = function(self) return self.incoming end
        result.EvaluateCurrentHealthPercent = function(self, curve)
            local fraction = self.health / self.maximum
            if CurveConstants and curve == CurveConstants.ScaleTo100 then return fraction * 100 end
            return CreateColor(fraction, 0, 0)
        end
        return result
    end
    local function readPrediction(unit, caster, result)
        assert(caster == "player")
        assert(result.clampMode == Enum.UnitIncomingHealClampMode.MissingHealth and result.overflow == 1)
        result.health, result.maximum = UnitHealth(unit), UnitHealthMax(unit)
        local incoming = unitData[unit] and unitData[unit].incoming or 0
        result.incoming = math.min(incoming, result.maximum - result.health)
    end
    return login({ raidSize = raidSize, instanceType = raidSize > 0 and "raid" or "party",
        calculator = makeCalculator, curve = true, readPrediction = readPrediction, unitGUID = unitGUID })
end

local function expectMemberHealth(card, member)
    assert(card.nameText.text == member.name, "health shown with another member's name")
    assert(card.health.value == member.health and card.health.maximum == member.maxHealth, "wrong member health")
    assert(card.healthText.text == member.health .. " / " .. member.maxHealth)
    assert(card.incoming.maximum == member.maxHealth)
    assert(card.incoming.value == math.min(member.incoming, member.maxHealth - member.health), "wrong incoming heal")
    local endpoint = card.health.value / card.health.maximum + card.incoming.value / card.incoming.maximum
    assert(endpoint <= 1.0000001, "incoming heal extends beyond the card")
    expectColor(card.health, { member.health / member.maxHealth, 0, 0 }, "member gradient")
end

test("three unchanged raid roster events in one frame refresh the 40 cards only once", function()
    loginWithHealing(40)
    combat = true
    fire("PLAYER_REGEN_DISABLED")
    local counts = countCalls({ "UnitGetDetailedHealPrediction", "UnitClass", "UnitPower" }, function()
        for i = 1, 3 do fire("GROUP_ROSTER_UPDATE") end
        drawFrame()
    end)
    for name, count in pairs(counts) do assert(count == 40, name .. " called " .. count .. " times") end
    assert(not listeners.UNIT_HEALTH.OnUpdate)
    fire("GROUP_ROSTER_UPDATE")
    unitData.raid12 = { health = 40, power = 35 }
    drawFrame()
    assert(cards.raid12.health.value == 40 and cards.raid12.power.value == 35)
end)

test("a replacement mid-burst gets its own health, power and clamped forecast immediately", function()
    local unit, restricted = "raid17", {}
    for _, getGUID in ipairs({ defaultGUID, function() return restricted end, noop }) do
        loginWithHealing(40, getGUID)
        issecretvalue = function(value) return rawequal(value, restricted) end
        local card = cards[unit]
        local first = { name = "Same", guid = "A", health = 90, maxHealth = 100, power = 8, incoming = 80 }
        unitData[unit] = first
        fire("UNIT_CONNECTION", unit)
        combat = true
        fire("PLAYER_REGEN_DISABLED")
        fire("GROUP_ROSTER_UPDATE")
        fire("UNIT_HEAL_PREDICTION", unit)
        local nextMember = { name = "Same", guid = "B", health = 30, maxHealth = 60, power = 44, incoming = 200 }
        unitData[unit] = nextMember
        fire("GROUP_ROSTER_UPDATE")
        expectMemberHealth(card, nextMember)
        assert(card.power.value == 44 and card.attributes.macrotext1 == "/cast [@raid17,help,nodead] 治疗波")
        fire("GROUP_ROSTER_UPDATE")
        nextMember.health, nextMember.incoming = 22, 12
        drawFrame()
        expectMemberHealth(card, nextMember)
        assert(not listeners.UNIT_HEALTH.OnUpdate)
    end
end)

test("the gray palette follows live health and clamped heals across raid-slot replacements in combat", function()
    loginWithHealing(40)
    local near = false
    UnitInRange = function() return near, true end
    combat = true
    fire("PLAYER_REGEN_DISABLED")
    rangeTick()
    for i = 1, 40 do
        local unit = "raid" .. i
        local card = cards[unit]
        local shade = card.rangeShade
        assert(shade.alpha == 1 and shade.allPoints == card.health and not shade.mouseEnabled)
        assert(shade:GetFrameLevel() > card.incoming:GetFrameLevel() and shade:GetFrameLevel() < card.auras:GetFrameLevel())
        assert(shade:GetFrameLevel() < card.nameText.parent:GetFrameLevel() and card.health.clipsChildren)
        local track, fill, incoming = unpack(shade.regions)
        assert(track.allPoints == card.health and fill.allPoints == card.health:GetStatusBarTexture())
        assert(incoming.allPoints == card.incoming:GetStatusBarTexture())
        for _, part in ipairs({ track, fill, incoming }) do
            local color = part.color
            assert(color[1] == color[2] and color[2] == color[3] and color[4] == 1)
        end
        assert(track.color[1] < fill.color[1] and fill.color[1] < incoming.color[1])
        local member = { name = "Replacement " .. i, guid = "B" .. i, health = i, maxHealth = 100, incoming = 130 }
        unitData[unit] = member
        fire("UNIT_HEALTH", unit)
        fire("UNIT_HEAL_PREDICTION", unit)
    end
    drawFrame()
    for i = 1, 40 do
        local unit = "raid" .. i
        local card = cards[unit]
        assert(card.rangeShade.alpha == 1)
        expectMemberHealth(card, unitData[unit])
        assert(clickTarget(card, .5, .77) == card and clickTarget(card, .5, .23) == card)
    end
    near = true
    rangeTick()
    for i = 1, 40 do
        local unit = "raid" .. i
        assert(cards[unit].rangeShade.alpha == 0)
        expectMemberHealth(cards[unit], unitData[unit])
    end
end)

test("a failed prediction on a replacement immediately shows its own health and recovers without an event", function()
    local unit = "raid17"
    for _, method in ipairs({ "UnitGetDetailedHealPrediction", "GetCurrentHealth", "GetMaximumHealth",
        "GetIncomingHeals", "EvaluateCurrentHealthPercent" }) do
        for _, event in ipairs({ "GROUP_ROSTER_UPDATE", "UNIT_HEAL_PREDICTION" }) do
            loginWithHealing(40)
            local card = cards[unit]
            unitData[unit] = { name = "A", guid = "A", health = 90, maxHealth = 100, incoming = 8 }
            fire("UNIT_CONNECTION", unit)
            combat = true
            fire("PLAYER_REGEN_DISABLED")
            unitData[unit] = { name = "B", guid = "B", health = 10, maxHealth = 100, incoming = 80 }
            local target = method == "UnitGetDetailedHealPrediction" and _G or card.calculator
            local original = target[method]
            local failed = false
            target[method] = function(first, ...)
                if not failed and (target ~= _G or first == unit) then
                    failed = true
                    error("temporary failure in " .. method)
                end
                return original(first, ...)
            end
            listeners[event]:OnEvent(event, unit)
            if event == "UNIT_HEAL_PREDICTION" then listeners[event]:OnUpdate(1 / 60) end
            target[method] = original
            assert(failed and #NaiMaAssistDB.errors == 1)
            NaiMaAssistDB.errors = {}
            assert(card.nameText.text == "B" and card.health.value == 10 and card.health.maximum == 100, method)
            assert(card.healthText.text == "10 / 100" and card.incoming.value == 0, method)
            expectColor(card.health, baseGreen, "fallback after " .. method)
            rangeTick()
            drawFrame()
            expectMemberHealth(card, unitData[unit])
        end
    end
end)

test("a name notification preserves the frame-end heal for every visible raid slot", function()
    local restricted = {}
    for _, guid in ipairs({ defaultGUID, function() return restricted end, noop }) do
        loginWithHealing(40, guid)
        issecretvalue = function(value) return rawequal(value, restricted) end
        combat = true
        fire("PLAYER_REGEN_DISABLED")
        for i = 1, 40 do
            local unit = "raid" .. i
            local member = { name = "A", guid = "A-" .. i, health = 25, maxHealth = 100, incoming = 10 }
            unitData[unit] = member
            fire("UNIT_CONNECTION", unit)
            fire("UNIT_HEAL_PREDICTION", unit)
            if i % 2 == 0 then
                member = { name = "B", guid = "B-" .. i, health = 20, maxHealth = 200, incoming = 15 }
                unitData[unit] = member
            end
            fire("UNIT_NAME_UPDATE", unit)
            assert(cards[unit].nameText.text == member.name and cards[unit].health.value == member.health)
            if i % 3 == 0 then member.incoming = 0
            elseif i % 3 == 1 then member.incoming = 60
            else member.incoming = 300 end
        end
        local count = countCalls({ "UnitGetDetailedHealPrediction" }, drawFrame)
        assert(count.UnitGetDetailedHealPrediction == 40, "a name update cancelled the queued heal")
        for i = 1, 40 do expectMemberHealth(cards["raid" .. i], unitData["raid" .. i]) end
        assert(not listeners.UNIT_HEAL_PREDICTION.OnUpdate)
    end
end)

test("a queued heal reaches the next occupant after a visible raid slot briefly empties", function()
    for _, event in ipairs({ "UNIT_NAME_UPDATE", "UNIT_CONNECTION", "GROUP_ROSTER_UPDATE" }) do
        loginWithHealing(40)
        combat = true
        fire("PLAYER_REGEN_DISABLED")
        local unit, card = "raid40", cards.raid40
        card.manualUnitWatch = true
        unitData[unit] = { name = "A", guid = "A", health = 90, maxHealth = 100, incoming = 8 }
        fire("UNIT_CONNECTION", unit)
        fire("UNIT_HEAL_PREDICTION", unit)
        fire("UNIT_HEALTH", unit)
        raidSize = 39
        fire(event, unit)
        assert(card.nameText.text == "" and card.health.value == 0 and card.incoming.value == 0)
        raidSize = 40
        unitData[unit] = { name = "B", guid = "B", health = 20, maxHealth = 200, incoming = 300 }
        drawFrame()
        expectMemberHealth(card, unitData[unit])
    end
end)

test("repeated prediction errors keep live health current and release the retry when the slot changes or hides", function()
    loginWithHealing(40)
    combat = true
    fire("PLAYER_REGEN_DISABLED")
    local unit, card = "raid17", cards.raid17
    unitData[unit] = { name = "A", guid = "A", health = 45, maxHealth = 100, incoming = 20 }
    fire("UNIT_CONNECTION", unit)
    local original, broken, attempts = UnitGetDetailedHealPrediction, true, 0
    UnitGetDetailedHealPrediction = function(token, ...)
        if token == unit then
            attempts = attempts + 1
            if broken then error("recurring prediction failure") end
        end
        return original(token, ...)
    end
    listeners.UNIT_CONNECTION:OnEvent("UNIT_CONNECTION", unit)
    assert(#NaiMaAssistDB.errors == 1)
    NaiMaAssistDB.errors = {}
    for i = 1, 25 do
        unitData[unit].health = i
        fire("UNIT_HEALTH", unit)
        fire("UNIT_HEAL_PREDICTION", unit)
        drawFrame()
        rangeTick()
        assert(card.health.value == i and card.incoming.value == 0)
    end
    assert(attempts > 1 and attempts <= 6, "repeated attempts on every health event")
    broken = false
    unitData[unit] = { name = "B", guid = "B", health = 10, maxHealth = 100, incoming = 80 }
    fire("UNIT_NAME_UPDATE", unit)
    expectMemberHealth(card, unitData[unit])
    broken = true
    fire("UNIT_HEAL_PREDICTION", unit)
    drawFrame()
    card:Hide()
    local beforeHide = attempts
    for i = 1, 25 do rangeTick() end
    assert(attempts == beforeHide)
    broken = false
    card:Show()
    expectMemberHealth(card, unitData[unit])
end)

test("raid slot replacements render one member before a delayed roster notification", function()
    local restricted = {}
    local function hiddenGUID() return restricted end
    for _, guid in ipairs({ defaultGUID, hiddenGUID, noop }) do
        loginWithHealing(40, guid)
        issecretvalue = function(value) return rawequal(value, restricted) end
        combat = true
        fire("PLAYER_REGEN_DISABLED")
        for _, event in ipairs({ "UNIT_HEALTH", "UNIT_MAXHEALTH", "UNIT_HEAL_PREDICTION" }) do
            for i = 1, 40 do
                local unit = "raid" .. i
                local card = cards[unit]
                local a = { name = "A" .. i, guid = "A-" .. i, health = 90, maxHealth = 100, incoming = 80 }
                local b = { name = "B" .. i, guid = "B-" .. i, health = 10, maxHealth = 100, incoming = 80 }
                unitData[unit] = a
                fire("UNIT_CONNECTION", unit)
                expectMemberHealth(card, a)
                fire(event, unit)
                unitData[unit] = b
                drawFrame()
                expectMemberHealth(card, b)
                assert(card.attributes.macrotext1 == "/cast [@" .. unit .. ",help,nodead] 治疗波")
            end
            fire("GROUP_ROSTER_UPDATE")
            for i = 1, 40 do expectMemberHealth(cards["raid" .. i], unitData["raid" .. i]) end
        end
    end
end)

test("a late health event, overheal and name-first slot change keep the forecast within the bar", function()
    loginWithHealing(40)
    local unit, card = "raid12", cards.raid12
    local a = { name = "A", guid = "A", health = 10, maxHealth = 100, incoming = 150 }
    unitData[unit] = a
    fire("GROUP_ROSTER_UPDATE")
    combat = true
    fire("PLAYER_REGEN_DISABLED")
    expectMemberHealth(card, a)
    a.health = 95
    fire("UNIT_HEALTH", unit)
    assert(card.health.value == 95 and card.incoming.value / card.incoming.maximum <= .05)
    a.health, a.maxHealth = 30, 150
    drawFrame()
    expectMemberHealth(card, a)
    local b = { name = "B", guid = "B", health = 120, maxHealth = 120, incoming = 500 }
    fire("UNIT_HEAL_PREDICTION", unit)
    unitData[unit] = b
    fire("UNIT_NAME_UPDATE", unit)
    expectMemberHealth(card, b)
    drawFrame()
    expectMemberHealth(card, b)
    local point, edge, relative = card.incoming:GetPoint()
    assert(point == "TOPLEFT" and edge == card.health:GetStatusBarTexture() and relative == "TOPRIGHT")
    assert(card.incoming:GetWidth() == card:GetWidth() - 4 and card.incoming:GetParent() == card.health and card.health.clipsChildren)
end)

test("an empty visible raid slot clears its bars until a prediction for the next occupant", function()
    loginWithHealing(40)
    local unit, card = "raid40", cards.raid40
    unitData[unit] = { name = "同名", guid = "A", health = 88, maxHealth = 100, incoming = 80, power = 27 }
    card.manualUnitWatch = true
    combat = true
    fire("PLAYER_REGEN_DISABLED")
    fire("UNIT_CONNECTION", unit)
    expectMemberHealth(card, unitData[unit])
    fire("UNIT_HEAL_PREDICTION", unit)
    raidSize = 39
    local absent = countCalls({ "UnitGetDetailedHealPrediction" }, drawFrame)
    assert(card:IsVisible() and absent.UnitGetDetailedHealPrediction == 0)
    assert(card.nameText.text == "" and card.healthText.text == "" and card.role.text == "" and not card.classIcon:IsShown())
    assert(card.health.value == 0 and card.incoming.value == 0 and card.power.value == 0)
    raidSize = 40
    unitData[unit] = { name = "同名", guid = "B", health = 25, maxHealth = 200, incoming = 300, power = 70, role = "TANK" }
    fire("UNIT_HEAL_PREDICTION", unit)
    drawFrame()
    expectMemberHealth(card, unitData[unit])
    assert(card.power.value == 70 and card.role.text == "坦" and card.classIcon:IsShown())
    assert(card:GetAttribute("unit") == unit)
end)

test("same-name replacements use the new member's native percentage, gradient and forecast together", function()
    loginWithHealing(40)
    CurveConstants = { ScaleTo100 = {} }
    local unit, card = "raid9", cards.raid9
    UnitHealthPercent = function(token) return UnitHealth(token) * 100 / UnitHealthMax(token) end
    unitData[unit] = { name = "同名", guid = "A", health = 90, maxHealth = 100, incoming = 80 }
    fire("UNIT_NAME_UPDATE", unit)
    combat = true
    fire("PLAYER_REGEN_DISABLED")
    fire("UNIT_HEALTH", unit)
    assert(card.healthText.text == "90%")
    unitData[unit] = { name = "同名", guid = "B", health = 22, maxHealth = 200, incoming = 300, power = 62, role = "TANK" }
    local calls = countCalls({ "UnitHealthPercent", "UnitGetDetailedHealPrediction" }, drawFrame)
    assert(calls.UnitHealthPercent == 0 and calls.UnitGetDetailedHealPrediction == 1)
    assert(card.nameText.text == "同名" and card.role.text == "坦" and card.power.value == 62)
    assert(card.healthText.text == "11%" and card.health.value == 22 and card.health.maximum == 200)
    assert(card.incoming.value == 178 and card.incoming.maximum == 200)
    expectColor(card.health, { .11, 0, 0 }, "new member gradient")
end)

test("40 health and prediction event pairs render the latest heal and gradient once per card", function()
    loginWithHealing(40)
    combat = true
    fire("PLAYER_REGEN_DISABLED")
    local counts = countCalls({ "UnitGetDetailedHealPrediction" }, function()
        for i = 1, 40 do
            local unit = "raid" .. i
            local data = { health = 20, incoming = i * 3 }
            unitData[unit] = data
            if i % 2 == 0 then
                fire("UNIT_HEAL_PREDICTION", unit)
                data.health = i + 35
                fire("UNIT_HEALTH", unit)
            else
                data.health, data.incoming = i + 35, 0
                fire("UNIT_HEALTH", unit)
                data.incoming = i * 3
                fire("UNIT_HEAL_PREDICTION", unit)
            end
            assert(cards[unit].health.value == data.health and cards[unit].healthText.text == data.health .. " / 100")
        end
        drawFrame()
    end)
    assert(counts.UnitGetDetailedHealPrediction == 40 and listeners.UNIT_HEALTH.OnUpdate == nil)
    for i = 1, 40 do
        local card = cards["raid" .. i]
        assert(card.incoming.value == math.min(i * 3, 100 - card.health.value))
        expectColor(card.health, { card.health.value / 100, 0, 0 }, "current health gradient")
    end
    local card, data = cards.raid40, unitData.raid40
    data.maxHealth = 120
    fire("UNIT_MAXHEALTH", "raid40")
    assert(card.health.maximum == 120)
    drawFrame()
    assert(card.incoming.maximum == 120 and card.incoming.value == 45)
    expectColor(card.health, { 75 / 120, 0, 0 }, "new health maximum")
    data.incoming = 0
    fire("UNIT_HEAL_PREDICTION", "raid40")
    drawFrame()
    assert(card.incoming.value == 0, "a cancelled heal remained visible")
end)

test("a pending heal follows visibility, slot replacement and death before drawing", function()
    local card = loginWithHealing(0)
    fire("UNIT_HEAL_PREDICTION", "party1")
    card:Hide()
    local hidden = countCalls({ "UnitGetDetailedHealPrediction" }, drawFrame)
    assert(hidden.UnitGetDetailedHealPrediction == 0)
    unitData.party1 = { health = 50, incoming = 15 }
    card:Show()
    assert(card.incoming.value == 15)
    fire("UNIT_HEALTH", "party1")
    unitData.party1 = { name = "Replacement", health = 93, incoming = 30 }
    local shown = countCalls({ "UnitGetDetailedHealPrediction" }, function()
        fire("GROUP_ROSTER_UPDATE")
        drawFrame()
    end, _G, function(unit) return unit == "party1" end)
    assert(shown.UnitGetDetailedHealPrediction == 1 and card.incoming.value == 7 and card.nameText.text == "Replacement")
    fire("UNIT_HEALTH", "party1")
    dead = true
    fire("UNIT_FLAGS", "party1")
    drawFrame()
    expectColor(card.health, offlineGray, "death after damage in the same frame")
    assert(card.healthText.text == "死亡")
    dead = false
    fire("UNIT_FLAGS", "party1")
    expectColor(card.health, { 0.93, 0, 0 }, "revival")
end)

test("restricted health and heal amounts reach native widgets across a prediction batch", function()
    local card = login({ calculator = calculator, curve = true })
    local function restrictedOperation() error("Lua inspected a restricted health value") end
    local opaque = { __eq = restrictedOperation, __lt = restrictedOperation, __tostring = restrictedOperation }
    local health, maximum, incoming = setmetatable({}, opaque), setmetatable({}, opaque), setmetatable({}, opaque)
    issecretvalue = function(value) return getmetatable(value) == opaque end
    unitData.party1 = { health = health, maxHealth = maximum }
    card.calculator.GetMaximumHealth = function() return maximum end
    card.calculator.GetIncomingHeals = function() return incoming end
    card.healthText.SetFormattedText = function(self, _, current, total)
        assert(rawequal(current, health) and rawequal(total, maximum))
    end
    fire("UNIT_HEALTH", "party1")
    fire("UNIT_HEAL_PREDICTION", "party1")
    assert(rawequal(card.health.value, health) and rawequal(card.health.maximum, maximum))
    drawFrame()
    assert(rawequal(card.incoming.value, incoming) and rawequal(card.incoming.maximum, maximum))
    local percent, formatted = setmetatable({}, opaque), false
    CurveConstants = { ScaleTo100 = {} }
    local evaluate = card.calculator.EvaluateCurrentHealthPercent
    card.calculator.EvaluateCurrentHealthPercent = function(self, curve)
        if curve == CurveConstants.ScaleTo100 then return percent end
        return evaluate(self, curve)
    end
    card.healthText.SetFormattedText = function(_, format, value)
        assert(format == "%.0f%%" and rawequal(value, percent))
        formatted = true
    end
    fire("UNIT_HEAL_PREDICTION", "party1")
    drawFrame()
    assert(formatted)

    local nativeColor = CreateColor(.2, .35, .5)
    UnitHealthPercent = function(unit, usePredicted, curve)
        assert(unit == "party1" and usePredicted)
        if curve == CurveConstants.ScaleTo100 then return percent end
        assert(curve == card.healthCurve)
        return nativeColor
    end
    health = setmetatable({}, opaque)
    unitData.party1 = { name = "B", guid = "B", health = health, maxHealth = maximum }
    local read = UnitGetDetailedHealPrediction
    UnitGetDetailedHealPrediction = function() error("failed prediction with restricted health") end
    formatted = false
    listeners.UNIT_NAME_UPDATE:OnEvent("UNIT_NAME_UPDATE", "party1")
    UnitGetDetailedHealPrediction = read
    assert(#NaiMaAssistDB.errors == 1)
    NaiMaAssistDB.errors = {}
    assert(formatted and card.nameText.text == "B" and card.incoming.value == 0)
    assert(rawequal(card.health.value, health) and rawequal(card.health.maximum, maximum))
    expectColor(card.health, { .2, .35, .5 }, "native live health gradient after a failed prediction")
    rangeTick()
    assert(rawequal(card.incoming.value, incoming))
end)

test("prediction, health and identity events refresh the corresponding widgets", function()
    local incoming = 10
    local function makeCalculator()
        local result = calculator()
        result.GetIncomingHeals = function() return incoming, false end
        return result
    end
    local card = login({ calculator = makeCalculator, curve = true })
    unitData.party1 = { name = "Renamed", health = 37, maxPower = 140, power = 64 }
    incoming = 24
    local counts = countCalls({ "UnitHealth", "UnitName", "UnitPower", "UnitGetDetailedHealPrediction" }, function()
        fire("UNIT_HEAL_PREDICTION", "party1")
        drawFrame()
    end)
    assert(counts.UnitGetDetailedHealPrediction == 1 and card.incoming.value == 24)
    assert(card.incoming.interpolation == nil, "extra prediction return forwarded to the status bar")
    assert(counts.UnitHealth == 0 and counts.UnitName == 0 and counts.UnitPower == 0)
    fire("UNIT_HEALTH", "party1")
    assert(card.health.value == 37 and card.healthText.text == "37 / 100")
    assert(card.nameText.text == "party1" and card.power.value == 80)
    fire("UNIT_NAME_UPDATE", "party1")
    assert(card.nameText.text == "Renamed")
    unitData.party1.role = "TANK"
    fire("PLAYER_ROLES_ASSIGNED")
    assert(card.role.text == "坦")
    fire("UNIT_DISPLAYPOWER", "party1")
    assert(card.power.maximum == 140 and card.power.value == 64)
    connected = false
    fire("UNIT_CONNECTION", "party1")
    unitData.party1 = { name = "Reconnected", health = 43, power = 12 }
    connected = true
    fire("UNIT_CONNECTION", "party1")
    assert(card.nameText.text == "Reconnected" and card.health.value == 43 and card.power.value == 12)
end)

test("range ticks track visible cards and resync after visibility or roster changes", function()
    local card = login({})
    local oldVisible, hiddenVisits = cards.raid40.IsVisible, 0
    cards.raid40.IsVisible = function(self)
        hiddenVisits = hiddenVisits + 1
        return oldVisible(self)
    end
    local ranged = {}
    UnitInRange = function(unit) ranged[unit] = true; return true, true end
    rangeTick()
    assert(hiddenVisits == 0, "range ticker still visits hidden raid slots")
    assert(ranged.player and ranged.party1)
    card:Hide()
    ranged = {}
    rangeTick()
    assert(ranged.player and not ranged.party1, "hidden party card still polled")
    unitData.party1 = { name = "New party member", health = 23, power = 13 }
    card:Show()
    assert(card.nameText.text == unitData.party1.name and card.health.value == 23 and card.power.value == 13)
    ranged = {}
    rangeTick()
    assert(ranged.party1, "shown party card missing from range tick")
    raidSize = 40
    unitData.raid40 = { name = "New raid member", health = 32, power = 17 }
    fire("GROUP_ROSTER_UPDATE")
    assert(cards.raid40.nameText.text == unitData.raid40.name and cards.raid40.health.value == 32)
    ranged = {}
    rangeTick()
    assert(ranged.raid40 and not ranged.player and not ranged.party1, "wrong group after joining a raid")
    unitData.raid40 = { name = "Replacement", health = 72, power = 41 }
    fire("GROUP_ROSTER_UPDATE")
    assert(cards.raid40.nameText.text == "Replacement" and cards.raid40.power.value == 41)
end)

test("unit events with a secret unit token never index visibleCardsByUnit or raise errors", function()
    local card, addon = login({ calculator = calculator, curve = true })
    local visibleCards
    for i = 1, 10 do
        local name, value = debug.getupvalue(addon.VisibleCard, i)
        if not name then break end
        if name == "visibleCardsByUnit" then
            visibleCards = value
            break
        end
    end
    assert(type(visibleCards) == "table", "missing visibleCardsByUnit upvalue")
    local function restrictedOperation() error("Lua inspected a restricted unit value") end
    local opaque = { __eq = restrictedOperation, __lt = restrictedOperation, __tostring = restrictedOperation }
    local secretUnit = setmetatable({}, opaque)
    local savedIsSecret = issecretvalue
    local ok, err = pcall(function()
        setmetatable(visibleCards, {
            __index = function(_, key)
                assert(not (issecretvalue and issecretvalue(key)), "indexed visibleCardsByUnit with a secret unit")
            end,
        })
        issecretvalue = function(value) return rawequal(value, secretUnit) end
        assert(addon.VisibleCard(secretUnit) == nil, "secret unit should not resolve to a card")
        assert(addon.VisibleCard(nil) == nil and addon.VisibleCard(false) == nil)
        assert(addon.VisibleCard("party1") == card)
        assert(addon.VisibleCard("target") == nil)
        local events = {
            "UNIT_HEALTH", "UNIT_MAXHEALTH", "UNIT_POWER_UPDATE", "UNIT_MAXPOWER",
            "UNIT_DISPLAYPOWER", "UNIT_HEAL_PREDICTION", "UNIT_FLAGS",
            "UNIT_NAME_UPDATE", "UNIT_CONNECTION",
        }
        combat = true
        fire("PLAYER_REGEN_DISABLED")
        local counts = countCalls({ "UnitHealth", "UnitPower", "UnitName", "UnitGetDetailedHealPrediction" }, function()
            for _, event in ipairs(events) do
                fire(event, secretUnit)
            end
        end)
        for name, count in pairs(counts) do
            assert(count == 0, name .. " called for a secret unit event")
        end
        assert(listeners.UNIT_HEALTH.OnUpdate == nil, "secret unit queued a deferred health update")
        assert(#NaiMaAssistDB.errors == 0)

        -- A secret value must also be ignored even when its underlying string matches a visible unit.
        issecretvalue = function(value) return value == "party1" end
        assert(addon.VisibleCard("party1") == nil, "secret matching unit key should not resolve to a card")
        local secretStringCalls = countCalls({ "UnitHealth", "UnitPower", "UnitName", "UnitGetDetailedHealPrediction" }, function()
            for _, event in ipairs(events) do
                fire(event, "party1")
            end
        end)
        for name, count in pairs(secretStringCalls) do
            assert(count == 0, name .. " called for a secret matching unit key")
        end
        assert(#NaiMaAssistDB.errors == 0)
    end)
    setmetatable(visibleCards, nil)
    issecretvalue = savedIsSecret
    assert(ok, err)
    assert(addon.VisibleCard("party1") == card)
end)

local function loadFreshAddon(options)
    options = options or {}
    listeners, cards = {}, {}
    now, timers = 100, {}
    combat, connected, dead = options.combat or false, true, false
    UIParent:SetSize(options.screenWidth or 1920, options.screenHeight or 1080)
    UIParent:SetScale(options.uiScale or 1)
    raidSize, unitData, messages, shiftDown = options.raidSize or 0, {}, {}, false
    instanceType, raidSubgroups, playerRaidIndex = options.instanceType or "none", options.subgroups, options.playerIndex or 1
    spellbook, C_Spell, issecretvalue = options.spells or spells, options.spellAPI, nil
    CurveConstants, UnitHealthPercent = nil, nil
    C_AddOns = { GetAddOnMetadata = function(name, key)
        if name == "NaiMaAssist" and key == "Version" then return "test-version" end
    end }
    NaiMaAssistAnchor, NaiMaAssistHelp, NaiMaAssistTrainer = nil, nil, nil
    NaiMaAssistDB, NaiMaAssistCharDB = options.db, options.saved
    CreateUnitHealPredictionCalculator, UnitGetDetailedHealPrediction, C_CurveUtil = nil, nil, nil
    UnitInRange, UnitIsVisible, UnitGUID = nil, nil, defaultGUID
    local addon = {}
    for line in io.lines(addonDirectory .. "/NaiMaAssist.toc") do
        local file = line:match("^%s*([%w_]+%.lua)%s*$")
        if file then assert(loadfile(addonDirectory .. "/" .. file))("NaiMaAssist", addon) end
    end
    return addon
end

test("scale slash command rejects NaN, infinities and out-of-range values without altering saved scale", function()
    login({ saved = { scale = 1.25 } })
    assert(NaiMaAssistCharDB.scale == 1.25 and NaiMaAssistAnchor:GetScale() == 1.25)
    for _, bad in ipairs({ "nan", "NaN", "-nan", "inf", "INF", "-inf", "0.69", "1.61", "abc", "" }) do
        messages = {}
        SlashCmdList.NAIMAASSIST("scale " .. bad)
        assert(NaiMaAssistCharDB.scale == 1.25, "saved scale changed for " .. bad)
        assert(NaiMaAssistAnchor:GetScale() == 1.25, "anchor scale changed for " .. bad)
        assert(#NaiMaAssistDB.errors == 0, "unexpected error for " .. bad)
        assert(table.concat(messages, "\n"):find("用法：/naima scale", 1, true), "missing usage message for " .. bad)
    end
    SlashCmdList.NAIMAASSIST("scale 0.7")
    assert(NaiMaAssistCharDB.scale == 0.7 and NaiMaAssistAnchor:GetScale() == 0.7)
    SlashCmdList.NAIMAASSIST("scale 1.6")
    assert(NaiMaAssistCharDB.scale == 1.6 and NaiMaAssistAnchor:GetScale() == 1.6)
    assert(#NaiMaAssistDB.errors == 0)
end)

test("test, scale and reset slash commands are safe before UI initialization and wrap errors via Safe", function()
    local addon = loadFreshAddon({ combat = true, db = {}, saved = { scale = 1.1 } })
    fire("ADDON_LOADED", "NaiMaAssist")
    fire("PLAYER_LOGIN")
    assert(not addon.initialized and NaiMaAssistAnchor == nil)
    SlashCmdList.NAIMAASSIST("test")
    SlashCmdList.NAIMAASSIST("scale 1.2")
    SlashCmdList.NAIMAASSIST("reset")
    assert(NaiMaAssistCharDB.scale == 1.1 and #NaiMaAssistDB.errors == 0)
    combat = false
    SlashCmdList.NAIMAASSIST("test")
    assert(not addon.initialized and NaiMaAssistTrainer == nil and #NaiMaAssistDB.errors == 0)
    SlashCmdList.NAIMAASSIST("scale 1.2")
    assert(NaiMaAssistCharDB.scale == 1.2 and #NaiMaAssistDB.errors == 0)
    fire("PLAYER_REGEN_ENABLED")
    assert(addon.initialized and NaiMaAssistAnchor:GetScale() == 1.2 and #NaiMaAssistDB.errors == 0)

    local savedPos = { point = "TOPLEFT", relativePoint = "TOPLEFT", x = 50, y = -50, screenUnits = true }
    addon = loadFreshAddon({ db = {}, saved = { scale = 1.4, position = savedPos } })
    fire("ADDON_LOADED", "NaiMaAssist")
    local origBuildFrames = addon.BuildFrames
    addon.BuildFrames = function() error("simulated init failure") end
    listeners.PLAYER_LOGIN:OnEvent("PLAYER_LOGIN")
    addon.BuildFrames = origBuildFrames
    assert(not addon.initialized and #NaiMaAssistDB.errors == 1)
    NaiMaAssistDB.errors = {}
    SlashCmdList.NAIMAASSIST("test")
    SlashCmdList.NAIMAASSIST("reset")
    assert(NaiMaAssistCharDB.position == nil and NaiMaAssistCharDB.scale == 1 and #NaiMaAssistDB.errors == 0)
    fire("PLAYER_REGEN_ENABLED")
    assert(addon.initialized and NaiMaAssistAnchor:GetScale() == 1 and NaiMaAssistCharDB.position == nil)

    local origPlace = addon.Place
    local boomMessage
    addon.Place = function() error(boomMessage) end
    boomMessage = "scale place boom"
    SlashCmdList.NAIMAASSIST("scale 1.3")
    boomMessage = "reset place boom"
    SlashCmdList.NAIMAASSIST("reset")
    addon.Place = origPlace
    assert(#NaiMaAssistDB.errors == 2)
    assert(NaiMaAssistDB.errors[1]:find("scale place boom", 1, true))
    assert(NaiMaAssistDB.errors[2]:find("reset place boom", 1, true))
end)

test("Safe initializes NaiMaAssistDB.errors when invoked before ADDON_LOADED", function()
    local addon = loadFreshAddon({ db = nil, saved = nil })
    assert(NaiMaAssistDB == nil and NaiMaAssistCharDB == nil)
    local ok = addon.Safe(function() error("pre-load error") end)
    assert(ok == false)
    assert(type(NaiMaAssistDB) == "table" and type(NaiMaAssistDB.errors) == "table")
    assert(#NaiMaAssistDB.errors == 1 and NaiMaAssistDB.errors[1]:find("pre-load error", 1, true))
    NaiMaAssistDB = nil
    SlashCmdList.NAIMAASSIST("scale 1.2")
    assert(type(NaiMaAssistDB) == "table" and #NaiMaAssistDB.errors == 1)
    fire("ADDON_LOADED", "NaiMaAssist")
    assert(type(NaiMaAssistDB.previousErrors) == "table" and #NaiMaAssistDB.previousErrors == 1)
    assert(#NaiMaAssistDB.errors == 0)
end)

test("a parked raid button joining in combat expands and scales safely when drag-bar-space is nil", function()
    local groups = { 1, 2 }
    login({ raidSize = 2, instanceType = "raid", subgroups = groups,
        screenWidth = 800, screenHeight = 200, saved = { scale = 1.6 } })
    local card, root = cards.raid3, cards.raid3.groupRoot
    card:Hide()
    root:SetAttribute("drag-bar-space", nil)
    local oldHeight = root:GetHeight()
    local sw, sh = root:GetAttribute("screen-width"), root:GetAttribute("screen-height")
    assert(sw and sh and root:GetAttribute("drag-bar-space") == nil)
    combat = true
    fire("PLAYER_REGEN_DISABLED")
    raidSize, groups[3] = 3, 1
    card:Show()
    assert(root:GetHeight() > oldHeight, "raidRoot did not expand")
    local scale = root:GetScale()
    local expectedScale = math.min(1, sw / root:GetWidth(), sh / root:GetHeight())
    assert(type(scale) == "number" and scale > 0 and scale <= 1, "invalid raidRoot scale: " .. tostring(scale))
    assert(math.abs(scale - expectedScale) < .00001, "unexpected raidRoot scale")
    for i = 1, 3 do onScreen(cards["raid" .. i]) end
    assert(#NaiMaAssistDB.errors == 0)
    fire("GROUP_ROSTER_UPDATE")
    combat = false
    fire("PLAYER_REGEN_ENABLED")
    assert(root:GetScale() > 0 and root:GetScale() <= 1)
    for i = 1, 3 do onScreen(cards["raid" .. i]) end
end)

if failures > 0 then os.exit(1) end
