local _, A = ...
local Secret = A.Secret
local cards, visibleCardsByUnit, pendingUpdates, predictionRetries = {}, {}, {}, {}
local healthCurve
local CLASS_TEXTURE = "Interface\\GLUES\\CHARACTERCREATE\\UI-CHARACTERCREATE-CLASSES"
local CLASS_COORDS = CLASS_ICON_TCOORDS or {
    WARRIOR = {0, .25, 0, .25}, MAGE = {.25, .49609375, 0, .25},
    ROGUE = {.49609375, .7421875, 0, .25}, DRUID = {.7421875, .98828125, 0, .25},
    HUNTER = {0, .25, .25, .5}, SHAMAN = {.25, .49609375, .25, .5},
    PRIEST = {.49609375, .7421875, .25, .5}, WARLOCK = {.7421875, .98828125, .25, .5},
    PALADIN = {0, .25, .5, .75},
}
A.cards = cards
A.ALERT_COLORS = {
    aggro = { 1.0, 0.16, 0.16, 0.95 },
    poison = { 0.20, 1.0, 0.25, 0.90 },
    disease = { 1.0, 0.75, 0.15, 0.90 },
    threat = { 1.0, 0.62, 0.12, 0.90 },
}

function A.BuildHealthCurve()
    if C_CurveUtil and C_CurveUtil.CreateColorCurve then
        healthCurve = C_CurveUtil.CreateColorCurve()
        healthCurve:SetType(Enum.LuaCurveType.Linear)
        healthCurve:AddPoint(0, CreateColor(0.85, 0.16, 0.20))
        healthCurve:AddPoint(0.35, CreateColor(0.85, 0.16, 0.20))
        healthCurve:AddPoint(0.65, CreateColor(0.85, 0.60, 0.16))
        healthCurve:AddPoint(1, CreateColor(unpack(A.BASE_HEALTH_COLOR)))
    end
end

local function AddAuras(card)
    local iconSize = 16
    local container = CreateFrame("AuraContainer", nil, card, "CustomAuraContainerTemplate")
    container:SetPoint("BOTTOMLEFT", card, "BOTTOMLEFT", 5, 9)
    container:SetFrameLevel(card:GetFrameLevel() + 5)
    container:SetMouseClickEnabled(false)
    container:SetMouseMotionEnabled(false)
    if container.SetFlowLayoutAxis and AnchorUtil and AnchorUtil.FlowLayoutAxis then
        container:SetFlowLayoutAxis(AnchorUtil.FlowLayoutAxis.Horizontal)
    end
    if container.SetFlowLayoutAnchorPoint then container:SetFlowLayoutAnchorPoint("BOTTOMLEFT") end
    if container.SetFlowLayoutGrowthDirection and AnchorUtil and AnchorUtil.FlowDirection then
        container:SetFlowLayoutGrowthDirection(AnchorUtil.FlowDirection.Right, AnchorUtil.FlowDirection.Up)
    end
    container:SetUnit(card.unit)
    container:AddAuraGroup("removable", "HARMFUL|RAID", {
        maxFrameCount = 3,
        layout = { elementWidth = iconSize, elementHeight = iconSize, elementSpacing = 3, lineSpacing = 0, groupSpacing = 0 },
        initializeFrame = function(button)
            button:SetSize(iconSize, iconSize)
            button:SetMouseClickEnabled(false)
            button:SetMouseMotionEnabled(false)
            local icon = button:CreateTexture(nil, "ARTWORK")
            icon:SetAllPoints()
            icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
            button:SetIcon(icon)
            if button.AddDispelTypeTexture then
                local border = button:CreateTexture(nil, "OVERLAY")
                border:SetTexture("Interface\\Buttons\\UI-Debuff-Overlays")
                border:SetTexCoord(0.296875, 0.5703125, 0, 0.515625)
                border:SetAllPoints()
                button:AddDispelTypeTexture(border, {
                    style = Enum.CustomAuraButtonDispelTypeTextureStyle.PreserveAsset,
                    customDispelColorMap = { Poison = CreateColor(0.2, 1, 0.25), Disease = CreateColor(1, 0.75, 0.15) },
                })
            end
            local cooldown = CreateFrame("Cooldown", nil, button, "CooldownFrameTemplate")
            cooldown:SetAllPoints()
            cooldown:EnableMouse(false)
            cooldown:SetDrawEdge(false)
            cooldown:SetReverse(true)
            button:SetDurationCooldown(cooldown)
        end,
    })
    container:SetEnabled(true)
    card.auras = container
end

local function MakePrediction(card)
    if not CreateUnitHealPredictionCalculator or not UnitGetDetailedHealPrediction then return end
    local calculator = CreateUnitHealPredictionCalculator()
    calculator:SetIncomingHealClampMode(Enum.UnitIncomingHealClampMode.MissingHealth)
    calculator:SetIncomingHealOverflowPercent(1)
    card.health:SetClipsChildren(true)
    local incoming = CreateFrame("StatusBar", nil, card.health)
    incoming:EnableMouse(false)
    incoming:SetSize(card:GetWidth() - 4, 43)
    incoming:SetPoint("TOPLEFT", card.health:GetStatusBarTexture(), "TOPRIGHT")
    incoming:SetStatusBarTexture(A.WHITE)
    incoming:SetStatusBarColor(0.55, 1, 0.82, 0.45)
    incoming:SetMinMaxValues(0, 1)
    incoming:SetValue(0)
    incoming:SetFrameLevel(card.health:GetFrameLevel())
    card.calculator, card.incoming = calculator, incoming
    card.healthCurve = calculator.EvaluateCurrentHealthPercent and healthCurve
end

local function MakeRangeShade(card)
    local shade = CreateFrame("Frame", nil, card.health)
    shade:SetAllPoints(card.health)
    shade:EnableMouse(false)
    -- Follow the native fills so health and incoming heals keep updating underneath the gray palette.
    local function grayTexture(layer, bounds, brightness)
        local texture = shade:CreateTexture(nil, layer)
        texture:SetAllPoints(bounds)
        texture:SetColorTexture(brightness, brightness, brightness, 1)
    end
    grayTexture("BACKGROUND", card.health, 0.16)
    grayTexture("ARTWORK", card.health:GetStatusBarTexture(), 0.50)
    if card.incoming then grayTexture("OVERLAY", card.incoming:GetStatusBarTexture(), 0.72) end
    shade:SetAlpha(0)
    card.rangeShade, card.shadeAlpha = shade, 0
end

local function MakeAlertBorder(card)
    local border = CreateFrame("Frame", nil, card)
    border:SetAllPoints(card)
    border:SetFrameLevel(card:GetFrameLevel() + 9)
    border:EnableMouse(false)
    local thickness = 2
    local top = border:CreateTexture(nil, "OVERLAY")
    top:SetPoint("TOPLEFT", border, "TOPLEFT", 0, 0)
    top:SetPoint("TOPRIGHT", border, "TOPRIGHT", 0, 0)
    top:SetHeight(thickness)
    local bottom = border:CreateTexture(nil, "OVERLAY")
    bottom:SetPoint("BOTTOMLEFT", border, "BOTTOMLEFT", 0, 0)
    bottom:SetPoint("BOTTOMRIGHT", border, "BOTTOMRIGHT", 0, 0)
    bottom:SetHeight(thickness)
    local left = border:CreateTexture(nil, "OVERLAY")
    left:SetPoint("TOPLEFT", border, "TOPLEFT", 0, -thickness)
    left:SetPoint("BOTTOMLEFT", border, "BOTTOMLEFT", 0, thickness)
    left:SetWidth(thickness)
    local right = border:CreateTexture(nil, "OVERLAY")
    right:SetPoint("TOPRIGHT", border, "TOPRIGHT", 0, -thickness)
    right:SetPoint("BOTTOMRIGHT", border, "BOTTOMRIGHT", 0, thickness)
    right:SetWidth(thickness)
    border.edges = { top, bottom, left, right }
    border:Hide()
    card.alertBorder = border
    card.alertState = nil
end

local function ApplyAlertBorder(card, state)
    if card.alertState == state then return end
    card.alertState = state
    local border = card.alertBorder
    if not border then return end
    local color = state and A.ALERT_COLORS[state]
    if color then
        local r, g, b, a = color[1], color[2], color[3], color[4]
        for _, edge in ipairs(border.edges) do
            edge:SetColorTexture(r, g, b, a)
        end
        border.color = { r, g, b, a }
        border:Show()
    else
        border.color = nil
        border:Hide()
    end
end

local function ReadField(tbl, key)
    return tbl[key]
end

local function ReadThreat(unit)
    if not UnitThreatSituation then return nil end
    local ok, status = pcall(UnitThreatSituation, unit)
    if not ok or Secret(status) then return nil end
    if status == 3 or status == 2 then return status end
    return nil
end

function A.AreAurasSecret()
    if not (C_Secrets and C_Secrets.ShouldAurasBeSecret) then return false end
    local ok, secret = pcall(C_Secrets.ShouldAurasBeSecret)
    if not ok or Secret(secret) then return true end
    return secret and true or false
end

local function ReadDispel(unit, aurasSecret)
    local found
    if C_UnitAuras and C_UnitAuras.GetAuraDataByIndex then
        if aurasSecret == nil then aurasSecret = A.AreAurasSecret() end
        if aurasSecret then return nil end
        for index = 1, 40 do
            if C_Secrets and C_Secrets.ShouldUnitAuraIndexBeSecret then
                local ok, secret = pcall(C_Secrets.ShouldUnitAuraIndexBeSecret, unit, index, "HARMFUL|RAID")
                if not ok or Secret(secret) or secret then return found end
            end
            local ok, aura = pcall(C_UnitAuras.GetAuraDataByIndex, unit, index, "HARMFUL|RAID")
            if not ok or Secret(aura) or not aura or type(aura) ~= "table" then break end
            local fieldOk, dispel = pcall(ReadField, aura, "dispelName")
            if fieldOk and not Secret(dispel) then
                if dispel == "Poison" then return "poison"
                elseif dispel == "Disease" then found = "disease" end
            end
        end
    elseif UnitDebuff then
        if aurasSecret == nil then aurasSecret = A.AreAurasSecret() end
        if aurasSecret then return nil end
        for index = 1, 40 do
            local ok, name, _, _, dispel = pcall(UnitDebuff, unit, index, "RAID")
            if not ok or Secret(name) or not name then break end
            if not Secret(dispel) then
                if dispel == "Poison" then return "poison"
                elseif dispel == "Disease" then found = "disease" end
            end
        end
    end
    return found
end

local function RefreshAlertBorder(card)
    if card.healthInactive then
        ApplyAlertBorder(card, nil)
        return
    end
    local state
    if card.threatLevel == 3 then
        state = "aggro"
    elseif card.dispelType == "poison" or card.dispelType == "disease" then
        state = card.dispelType
    elseif card.threatLevel == 2 then
        state = "threat"
    end
    ApplyAlertBorder(card, state)
end

function A.UpdateThreat(card)
    card.threatLevel = ReadThreat(card.unit)
    RefreshAlertBorder(card)
end

function A.UpdateDispel(card, aurasSecret)
    card.dispelType = ReadDispel(card.unit, aurasSecret)
    RefreshAlertBorder(card)
end

function A.UpdateAlert(card, aurasSecret)
    card.threatLevel = ReadThreat(card.unit)
    card.dispelType = ReadDispel(card.unit, aurasSecret)
    RefreshAlertBorder(card)
end

local function AlphaForFlag(flag, whenTrue, whenFalse, unknown)
    if Secret(flag) then
        if C_CurveUtil and C_CurveUtil.EvaluateColorValueFromBoolean then
            return C_CurveUtil.EvaluateColorValueFromBoolean(flag, whenTrue, whenFalse)
        end
    elseif flag ~= nil then
        return flag and whenTrue or whenFalse
    end
    return unknown
end

local function RangeShadeAlpha(unit, offline)
    if offline then return 0 end
    -- UnitIsVisible reports whether the client has loaded the unit.
    local visible = UnitIsVisible and UnitIsVisible(unit)
    if not Secret(visible) and visible == false then return 1 end
    local alpha = 0
    if UnitInRange then
        local near, checked = UnitInRange(unit)
        if Secret(checked) or checked then
            local distanceAlpha = AlphaForFlag(near, 0, 1, 0)
            alpha = AlphaForFlag(checked, distanceAlpha, 0, 0)
        end
    end
    return AlphaForFlag(visible, alpha, 1, alpha)
end

function A.UpdateRange(card)
    local connected = UnitIsConnected(card.unit)
    local offline = not Secret(connected) and not connected
    if card.rangeOffline ~= offline then
        card:SetAlpha(offline and 0.5 or 1)
        card.rangeOffline = offline
    end
    local alpha = RangeShadeAlpha(card.unit, offline)
    if Secret(alpha) then
        card.rangeShade:SetAlpha(alpha)
        card.shadeAlpha = nil
    elseif card.shadeAlpha ~= alpha then
        card.rangeShade:SetAlpha(alpha)
        card.shadeAlpha = alpha
    end
end

function A.UpdateRole(card)
    local role = UnitGroupRolesAssigned(card.unit)
    if not Secret(role) then
        card.role:SetText(role == "TANK" and "坦" or role == "HEALER" and "奶" or "")
    else
        card.role:SetText("")
    end
end

local function UpdateIdentity(card)
    local unit = card.unit
    local name = UnitName(unit)
    card.nameText:SetText(name)
    card.occupantName = not Secret(name) and name or nil
    local _, class = UnitClass(unit)
    local coords = not Secret(class) and CLASS_COORDS[class]
    if coords then
        card.classIcon:SetTexCoord(unpack(coords))
        card.classIcon:Show()
    else
        card.classIcon:Hide()
    end
    A.UpdateRole(card)
end

local function UpdatePowerValue(card)
    card.power:SetValue(UnitPower(card.unit))
end

local function UpdatePower(card)
    card.power:SetMinMaxValues(0, UnitPowerMax(card.unit))
    UpdatePowerValue(card)
end

local function RenderHealth(card, calculator, offline, inactive)
    local unit = card.unit
    local health, maximum
    if calculator then
        -- Missing-health clamping, the main fill and its gradient share this sample.
        UnitGetDetailedHealPrediction(unit, "player", calculator)
        maximum = calculator:GetMaximumHealth()
        if calculator.GetCurrentHealth then health = calculator:GetCurrentHealth()
        else health = UnitHealth(unit) end
    else
        if card.incoming then card.incoming:SetValue(0) end
        health, maximum = UnitHealth(unit), UnitHealthMax(unit)
    end
    card.health:SetMinMaxValues(0, maximum)
    card.health:SetValue(health)
    local percentCurve = CurveConstants and CurveConstants.ScaleTo100
    if inactive then
        card.healthText:SetText(offline and "离线" or "死亡")
    elseif percentCurve and calculator and calculator.EvaluateCurrentHealthPercent then
        card.healthText:SetFormattedText("%.0f%%", calculator:EvaluateCurrentHealthPercent(percentCurve))
    elseif percentCurve and UnitHealthPercent then
        card.healthText:SetFormattedText("%.0f%%", UnitHealthPercent(unit, true, percentCurve))
    else
        card.healthText:SetFormattedText("%s / %s", health, maximum)
    end
    if card.healthInactive ~= inactive then
        local wasInactive = card.healthInactive
        if inactive then
            card.health:SetStatusBarColor(0.30, 0.32, 0.36)
            card.power:SetStatusBarColor(0.30, 0.32, 0.36)
        else
            if not card.healthCurve then card.health:SetStatusBarColor(unpack(A.BASE_HEALTH_COLOR)) end
            card.power:SetStatusBarColor(0.2, 0.48, 1)
        end
        card.healthInactive = inactive
        if wasInactive and not inactive then
            A.UpdateAlert(card)
        else
            RefreshAlertBorder(card)
        end
    end
    if calculator then
        local amount = calculator:GetIncomingHeals()
        card.incoming:SetMinMaxValues(0, maximum)
        card.incoming:SetValue(amount)
        if card.healthCurve and not inactive then
            local color = calculator:EvaluateCurrentHealthPercent(card.healthCurve)
            card.health:SetStatusBarColor(color:GetRGB())
        end
    end
end

local function DrawHealth(card, detailed, newMember)
    local unit = card.unit
    local connected, dead = UnitIsConnected(unit), UnitIsDeadOrGhost(unit)
    local offline = not Secret(connected) and not connected
    local inactive = offline or (not Secret(dead) and dead) or false
    local needsPrediction = card.calculator and (detailed or card.healthInactive ~= inactive)
    local retry = needsPrediction and not newMember and predictionRetries[card]
    -- A unit event may retry the first failure immediately. Repeated errors wait for their due tick.
    if needsPrediction and (not retry or retry.delay == 1 or retry.due <= A.tickCount) then
        if A.Safe(RenderHealth, card, card.calculator, offline, inactive) then
            predictionRetries[card] = nil
            return
        end
        predictionRetries[card] = A.NextRetry(retry)
    end
    RenderHealth(card, nil, offline, inactive)
    if needsPrediction and card.healthCurve and not inactive then
        if UnitHealthPercent then
            local color = UnitHealthPercent(unit, true, card.healthCurve)
            card.health:SetStatusBarColor(color:GetRGB())
        else
            card.health:SetStatusBarColor(unpack(A.BASE_HEALTH_COLOR))
        end
    end
    return card.calculator and not needsPrediction
end

local function ClearAbsentCard(card)
    -- A visible slot can acquire a new occupant before its queued draw.
    predictionRetries[card] = nil
    card.occupantGUID, card.occupantName, card.healthInactive = nil, nil, nil
    card.threatLevel, card.dispelType = nil, nil
    ApplyAlertBorder(card, nil)
    card.nameText:SetText("")
    card.role:SetText("")
    card.classIcon:Hide()
    card.healthText:SetText("")
    card.health:SetValue(0)
    card.power:SetValue(0)
    if card.incoming then card.incoming:SetValue(0) end
end

local function RefreshHealth(card, reason)
    local guid = UnitGUID and UnitGUID(card.unit)
    if Secret(guid) then guid = nil end
    if not guid then
        local exists = UnitExists(card.unit)
        if not Secret(exists) and not exists then
            ClearAbsentCard(card)
            return
        end
        -- Without a comparable identity, present all fields together on the next draw.
        if card.calculator and reason == "health" then return true end
    end
    local sameMember = guid and guid == card.occupantGUID
    if reason == "roster" then
        if sameMember then
            local name = UnitName(card.unit)
            if not Secret(name) and name and name == card.occupantName then return true end
        end
        reason = "full"
    end
    if not sameMember or reason == "full" or reason == "name" then
        UpdateIdentity(card)
        if reason == "name" and sameMember and pendingUpdates[card] then return end
        DrawHealth(card, true, guid and not sameMember)
        -- A completed full refresh covers deferred health work. An explicit heal notification still needs its frame-end read.
        if reason == "full" and pendingUpdates[card] == "health" and not predictionRetries[card] then
            pendingUpdates[card] = nil
        end
        UpdatePower(card)
        A.UpdateRange(card)
        A.UpdateAlert(card)
        card.occupantGUID = guid
        return
    end
    return DrawHealth(card, reason == "prediction")
end

local function FlushUpdates(frame)
    for card, reason in pairs(pendingUpdates) do
        pendingUpdates[card] = nil
        A.Safe(RefreshHealth, card, reason == "full" and "full" or "prediction")
    end
    if not next(pendingUpdates) then frame:SetScript("OnUpdate", nil) end
end

local function QueueUpdate(card, reason)
    -- A full frame-end draw also samples the latest explicitly notified heal.
    local pending = pendingUpdates[card]
    if pending == reason or pending == "full" or (pending == "prediction" and reason == "health") then return end
    if not pending and not next(pendingUpdates) then A.events:SetScript("OnUpdate", FlushUpdates) end
    pendingUpdates[card] = reason
end

local function QueuePrediction(card)
    if card.calculator then QueueUpdate(card, "prediction") end
end

local function UpdateHealth(card)
    if RefreshHealth(card, "health") then QueueUpdate(card, "health") end
end

local function UpdateCard(card, reason)
    if RefreshHealth(card, reason or "full") then QueueUpdate(card, "full") end
end

function A.SyncVisibleCard(card, rosterChanged)
    if card:IsVisible() then
        local alreadyVisible = visibleCardsByUnit[card.unit]
        visibleCardsByUnit[card.unit] = card
        A.Safe(UpdateCard, card, rosterChanged and alreadyVisible and "roster" or "full")
    else
        visibleCardsByUnit[card.unit] = nil
        pendingUpdates[card], predictionRetries[card] = nil, nil
        card.threatLevel, card.dispelType = nil, nil
        ApplyAlertBorder(card, nil)
    end
end

function A.RefreshCards(rosterChanged)
    for _, card in ipairs(cards) do A.SyncVisibleCard(card, rosterChanged) end
end

function A.UpdateVisibleCards(update)
    for _, card in pairs(visibleCardsByUnit) do A.Safe(update, card) end
end

function A.VisibleCard(unit)
    if Secret(unit) or not unit then return nil end
    return visibleCardsByUnit[unit]
end

function A.RetryPredictions()
    for card, retry in pairs(predictionRetries) do
        if retry.due <= A.tickCount and not pendingUpdates[card] then
            A.Safe(RefreshHealth, card, "prediction")
        end
    end
end

function A.CreateUnitCard(groupRoot, parent, unit, x, y, onShowSnippet)
    local width = A.CARD_WIDTH
    local card = CreateFrame("Button", "NaiMaAssist_" .. unit, parent, "SecureUnitButtonTemplate")
    card:SetSize(width, A.CARD_HEIGHT)
    card.unit = unit
    card.groupRoot = groupRoot
    A.PlaceCard(card, x, y)
    card:SetAttribute("unit", unit)
    -- Let ActionButtonUseKeyDown select the click edge.
    card:RegisterForClicks("AnyDown", "AnyUp")
    card:SetAttribute("type3", "target")
    card:SetAttribute("alt-type1", "none")
    card:SetAttribute("alt-type2", "none")
    card:SetAttribute("shift-type2", "none")
    card:SetAttribute("shift-type3", "none")
    A.CreateBackdrop(card)

    local background = card:CreateTexture(nil, "BORDER")
    background:SetPoint("TOPLEFT", 2, -2)
    background:SetPoint("BOTTOMRIGHT", -2, 7)
    background:SetColorTexture(0.30, 0.065, 0.075, 0.9)

    card.health = CreateFrame("StatusBar", nil, card)
    card.health:EnableMouse(false)
    card.health:SetPoint("TOPLEFT", 2, -2)
    card.health:SetPoint("BOTTOMRIGHT", -2, 7)
    card.health:SetStatusBarTexture(A.WHITE)
    card.health:SetStatusBarColor(unpack(A.BASE_HEALTH_COLOR))

    card.power = CreateFrame("StatusBar", nil, card)
    card.power:EnableMouse(false)
    card.power:SetPoint("BOTTOMLEFT", 2, 2)
    card.power:SetPoint("BOTTOMRIGHT", -2, 2)
    card.power:SetHeight(4)
    card.power:SetStatusBarTexture(A.WHITE)
    card.power:SetStatusBarColor(0.2, 0.48, 1)

    local labels = CreateFrame("Frame", nil, card)
    labels:SetAllPoints()
    labels:SetFrameLevel(card:GetFrameLevel() + 8)
    labels:EnableMouse(false)
    card.classIcon = labels:CreateTexture(nil, "ARTWORK")
    card.classIcon:SetSize(14, 14)
    card.classIcon:SetPoint("TOPLEFT", 6, -6)
    card.classIcon:SetTexture(CLASS_TEXTURE)
    card.classIcon:Hide()
    card.nameText = A.CreateText(labels, 12)
    card.nameText:SetPoint("TOPLEFT", 36, -7)
    card.nameText:SetWidth(width - 74)
    card.nameText:SetWordWrap(false)
    card.healthText = A.CreateText(labels, 11)
    card.healthText:SetPoint("TOPRIGHT", -7, -7)
    card.role = A.CreateText(labels, 11, { 1, 0.86, 0.42 })
    card.role:SetPoint("TOPLEFT", 22, -7)

    card:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    card:SetScript("OnEnter", function(self)
        if InCombatLockdown() or not (IsAltKeyDown() and IsShiftKeyDown()) then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("点击这条血条，为这个队友施法")
        for _, binding in ipairs(A.resolvedBindings) do
            if not binding.downrankKey or binding.available then
                GameTooltip:AddDoubleLine(binding.key, A.BindingLabel(binding), 1, 1, 1, 0.4, 0.95, 0.8)
            end
        end
        GameTooltip:AddLine("中键选中。确认超距或队友未加载时，血条变灰。", 0.8, 0.8, 0.8)
        GameTooltip:Show()
    end)
    card:SetScript("OnLeave", function() GameTooltip:Hide() end)

    A.Safe(MakePrediction, card)
    MakeRangeShade(card)
    MakeAlertBorder(card)
    A.Safe(AddAuras, card)
    card:SetScript("OnShow", A.OnCardVisibilityChanged)
    card:SetScript("OnHide", A.OnCardVisibilityChanged)
    if onShowSnippet then SecureHandlerWrapScript(card, "OnShow", groupRoot, onShowSnippet) end
    RegisterUnitWatch(card)
    cards[#cards + 1] = card
    return card
end

A.unitUpdates = {
    UNIT_POWER_UPDATE = UpdatePowerValue,
    UNIT_MAXPOWER = UpdatePower,
    UNIT_DISPLAYPOWER = UpdatePower,
    UNIT_HEALTH = UpdateHealth,
    UNIT_MAXHEALTH = UpdateHealth,
    UNIT_HEAL_PREDICTION = QueuePrediction,
    UNIT_FLAGS = UpdateHealth,
    UNIT_NAME_UPDATE = function(card) RefreshHealth(card, "name") end,
    UNIT_CONNECTION = UpdateCard,
    UNIT_AURA = A.UpdateDispel,
}
