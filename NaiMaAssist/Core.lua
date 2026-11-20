local addonName, A = ...
local cards, resolvedBindings, visibleCardsByUnit = {}, {}, {}
local pendingUpdates, predictionRetries = {}, {}
local anchor, screenAnchor, partyRoot, raidRoot, raidGrid, legend
local previewRoot, helpPanel
local partyCards, raidCards = {}, {}
local raidGroupTitles = {}
local raidGroupHighlight
local layoutPending = true
local raidLabelsPending = false
local initialized, refreshPending = false, false
local tickCount, bindingRetry = 0, nil
local movingFrame, movingBar
local appliedLock
local healthCurve
local lastError
local WHITE = "Interface\\Buttons\\WHITE8X8"
local FONT = STANDARD_TEXT_FONT or "Fonts\\ARKai_T.ttf"
local BASE_HEALTH_COLOR = { 0.12, 0.63, 0.43 }
local CARD_WIDTH, CARD_HEIGHT, CARD_GAP, RAID_ROWS = 132, 52, 4, 10
local DRAG_BAR_HEIGHT, DRAG_BAR_GAP = 22, 2
local RAID_COLUMNS, RAID_GROUPS, GROUP_SIZE = 4, 8, 5
local GROUP_TITLE_HEIGHT, GROUP_ROW_GAP = 16, 2
local GROUP_ROW_STEP = CARD_HEIGHT + GROUP_ROW_GAP
local GROUP_HEIGHT = GROUP_TITLE_HEIGHT + GROUP_SIZE * GROUP_ROW_STEP
local RAID_PADDING = 2  -- Include the border around the player's subgroup.
local CLASS_TEXTURE = "Interface\\GLUES\\CHARACTERCREATE\\UI-CHARACTERCREATE-CLASSES"
local CLASS_COORDS = CLASS_ICON_TCOORDS or {
    WARRIOR = {0, .25, 0, .25}, MAGE = {.25, .49609375, 0, .25},
    ROGUE = {.49609375, .7421875, 0, .25}, DRUID = {.7421875, .98828125, 0, .25},
    HUNTER = {0, .25, .25, .5}, SHAMAN = {.25, .49609375, .25, .5},
    PRIEST = {.49609375, .7421875, .25, .5}, WARLOCK = {.7421875, .98828125, .25, .5},
    PALADIN = {0, .25, .5, .75},
}
local ROLE_PRIORITY = { TANK = 1, HEALER = 2, DAMAGER = 3, NONE = 3 }
local events = CreateFrame("Frame")

local function Say(text)
    print("|cff56e0c3奶妈助手|r " .. text)
end

local function Secret(value)
    return issecretvalue and issecretvalue(value)
end

local function Safe(callback, ...)
    local ok, message = pcall(callback, ...)
    if not ok then
        message = tostring(message)
        NaiMaAssistDB.errors = NaiMaAssistDB.errors or {}
        if message ~= lastError then
            table.insert(NaiMaAssistDB.errors, message)
            if #NaiMaAssistDB.errors > 8 then table.remove(NaiMaAssistDB.errors, 1) end
            Say("遇到界面错误，可用 /naima status 查看。")
            lastError = message
        end
    end
    return ok
end

local function TryLayout(callback, ...)
    if not Safe(callback, ...) then layoutPending = true end
end

local function NextRetry(previous)
    -- The existing 0.4-second ticker retries after 1, 2, 4, 8, then 16 ticks.
    local delay = previous and math.min(previous.delay * 2, 16) or 1
    return { delay = delay, due = tickCount + delay }
end

local function CreateText(parent, size, color)
    local text = parent:CreateFontString(nil, "OVERLAY")
    text:SetFont(FONT, size, "OUTLINE")
    text:SetJustifyH("LEFT")
    if color then text:SetTextColor(unpack(color)) end
    return text
end

local function CreateBackdrop(frame, alpha)
    local texture = frame:CreateTexture(nil, "BACKGROUND")
    texture:SetAllPoints()
    texture:SetColorTexture(0.035, 0.06, 0.08, alpha or 0.72)
    return texture
end

local function SpellName(id)
    if C_Spell and C_Spell.GetSpellName then return C_Spell.GetSpellName(id) end
    if GetSpellInfo then return GetSpellInfo(id) end
end

local function ReadSpellbook()
    local book = {}
    if C_SpellBook and C_SpellBook.GetNumSpellBookSkillLines then
        local bank = Enum.SpellBookSpellBank.Player
        for tab = 1, C_SpellBook.GetNumSpellBookSkillLines() do
            local info = C_SpellBook.GetSpellBookSkillLineInfo(tab)
            if info then
                for index = info.itemIndexOffset + 1, info.itemIndexOffset + info.numSpellBookItems do
                    local item = C_SpellBook.GetSpellBookItemInfo(index, bank)
                    if item and not item.isPassive and not item.isOffSpec then
                        local name = C_SpellBook.GetSpellBookItemName(index, bank)
                        if name then book[name] = item.spellID or item.actionID end
                    end
                end
            end
        end
    elseif GetNumSpellTabs then
        for tab = 1, GetNumSpellTabs() do
            local _, _, offset, count = GetSpellTabInfo(tab)
            for index = offset + 1, offset + count do
                local name = GetSpellBookItemName(index, BOOKTYPE_SPELL)
                local kind, id = GetSpellBookItemInfo(index, BOOKTYPE_SPELL)
                if kind == "SPELL" and name then book[name] = id end
            end
        end
    end
    return book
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
    incoming:SetStatusBarTexture(WHITE)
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

local function AlphaForFlag(flag, whenTrue, whenFalse, unknown)
    if Secret(flag) then
        if C_CurveUtil and C_CurveUtil.EvaluateColorValueFromBoolean then
            return C_CurveUtil.EvaluateColorValueFromBoolean(flag, whenTrue, whenFalse)
        end
    elseif flag ~= nil then
        if flag then return whenTrue end
        return whenFalse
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

local function UpdateRange(card)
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

local function UpdateRole(card)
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
    UpdateRole(card)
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
        if calculator.GetCurrentHealth then
            health = calculator:GetCurrentHealth()
        else
            health = UnitHealth(unit)
        end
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
        if inactive then
            card.health:SetStatusBarColor(0.30, 0.32, 0.36)
            card.power:SetStatusBarColor(0.30, 0.32, 0.36)
        else
            if not card.healthCurve then card.health:SetStatusBarColor(unpack(BASE_HEALTH_COLOR)) end
            card.power:SetStatusBarColor(0.2, 0.48, 1)
        end
        card.healthInactive = inactive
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
    if needsPrediction and (not retry or retry.delay == 1 or retry.due <= tickCount) then
        if Safe(RenderHealth, card, card.calculator, offline, inactive) then
            predictionRetries[card] = nil
            return
        end
        predictionRetries[card] = NextRetry(retry)
    end
    RenderHealth(card, nil, offline, inactive)
    if needsPrediction and card.healthCurve and not inactive then
        if UnitHealthPercent then
            local color = UnitHealthPercent(unit, true, card.healthCurve)
            card.health:SetStatusBarColor(color:GetRGB())
        else
            card.health:SetStatusBarColor(unpack(BASE_HEALTH_COLOR))
        end
    end
    return card.calculator and not needsPrediction
end

local function ClearAbsentCard(card)
    -- A visible slot can acquire a new occupant before its queued draw.
    predictionRetries[card] = nil
    card.occupantGUID, card.occupantName, card.healthInactive = nil, nil, nil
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
        UpdateRange(card)
        card.occupantGUID = guid
        return
    end
    return DrawHealth(card, reason == "prediction")
end

local function FlushUpdates(frame)
    for card, reason in pairs(pendingUpdates) do
        pendingUpdates[card] = nil
        Safe(RefreshHealth, card, reason == "full" and "full" or "prediction")
    end
    if not next(pendingUpdates) then frame:SetScript("OnUpdate", nil) end
end

local function QueueUpdate(card, reason)
    -- A full frame-end draw also samples the latest explicitly notified heal.
    local pending = pendingUpdates[card]
    if pending == reason or pending == "full" or (pending == "prediction" and reason == "health") then return end
    if not pending and not next(pendingUpdates) then events:SetScript("OnUpdate", FlushUpdates) end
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

local function SyncVisibleCard(card, rosterChanged)
    if card:IsVisible() then
        local alreadyVisible = visibleCardsByUnit[card.unit]
        visibleCardsByUnit[card.unit] = card
        Safe(UpdateCard, card, rosterChanged and alreadyVisible and "roster" or "full")
    else
        visibleCardsByUnit[card.unit] = nil
        pendingUpdates[card], predictionRetries[card] = nil, nil
    end
end

local function RefreshCards(rosterChanged)
    for _, card in ipairs(cards) do SyncVisibleCard(card, rosterChanged) end
end

local function OnCardVisibilityChanged(card)
    -- UnitWatch can change the visible bounds or subgroup labels after the roster event.
    layoutPending = true
    if card.groupRoot == raidRoot then raidLabelsPending = true end
    SyncVisibleCard(card)
end

local function UpdateVisibleCards(update)
    for _, card in pairs(visibleCardsByUnit) do Safe(update, card) end
end

local function RaidGroupOrigin(subgroup)
    local column = (subgroup - 1) % RAID_COLUMNS
    local band = math.floor((subgroup - 1) / RAID_COLUMNS)
    return column * (CARD_WIDTH + CARD_GAP), -band * GROUP_HEIGHT
end

local function PlaceCard(card, x, y, subgroup)
    if card.layoutX == x and card.layoutY == y and card.raidGroup == subgroup then return end
    -- Combat labels need the last placed subgroup even while the coordinates are uncertain.
    card.layoutX, card.layoutY = nil, nil
    local anchorX, anchorY = x, y
    if card.groupRoot == raidRoot then
        local headerY = subgroup and select(2, RaidGroupOrigin(subgroup)) or y
        card:SetAttribute("raid-left", x)
        card:SetAttribute("raid-top", -headerY)
        anchorX, anchorY = x + RAID_PADDING, y - RAID_PADDING
        card:SetAttribute("raid-right", anchorX + CARD_WIDTH + RAID_PADDING)
        card:SetAttribute("raid-bottom", -anchorY + CARD_HEIGHT + RAID_PADDING)
    end
    card:ClearAllPoints()
    card:SetPoint("TOPLEFT", card:GetParent(), "TOPLEFT", anchorX, anchorY)
    card.layoutX, card.layoutY, card.raidGroup = x, y, subgroup
end

local function ApplyPositionLock()
    local locked = NaiMaAssistCharDB.locked
    if appliedLock == locked then return end
    appliedLock = nil
    local visibility = locked and "hide" or "[combat] hide; show"
    -- Keep the unlocked strip on screen without shifting click targets as combat starts.
    local space = locked and 0 or DRAG_BAR_HEIGHT + DRAG_BAR_GAP
    anchor:SetClampRectInsets(0, 0, space, 0)
    raidRoot:SetAttribute("drag-bar-space", space)
    RegisterStateDriver(partyRoot.dragBar, "visibility", visibility)
    RegisterStateDriver(raidRoot.dragBar, "visibility", visibility)
    appliedLock = locked
end

local function FitVisibleRaid(legacyPosition)
    ApplyPositionLock()
    local left, top, right, bottom
    for _, card in ipairs(raidCards) do
        if card:IsVisible() then
            local x, y = card:GetAttribute("raid-left"), card:GetAttribute("raid-top")
            left, top = math.min(left or x, x), math.min(top or y, y)
            right = math.max(right or 0, card:GetAttribute("raid-right"))
            bottom = math.max(bottom or 0, card:GetAttribute("raid-bottom"))
        end
    end
    if not left then
        left, top, right, bottom = 0, 0, CARD_WIDTH + 2 * RAID_PADDING, CARD_HEIGHT + 2 * RAID_PADDING
    end
    local width, height = right - left, bottom - top
    -- Measure at the preferred scale so a larger window can restore it.
    local screenWidth = UIParent:GetWidth() / anchor:GetScale()
    local screenHeight = UIParent:GetHeight() / anchor:GetScale()
    if screenWidth <= 0 or screenHeight <= 0 then layoutPending = true; return end
    -- UnitWatch can change the grid origin and panel size during combat.
    if raidGrid.anchorPending or raidRoot:GetAttribute("grid-left") ~= left or raidRoot:GetAttribute("grid-top") ~= top then
        raidGrid.anchorPending = true
        raidGrid:ClearAllPoints()
        raidGrid:SetPoint("TOPLEFT", raidRoot, "TOPLEFT", -left, top)
        raidRoot:SetAttribute("grid-left", left)
        raidRoot:SetAttribute("grid-top", top)
        raidGrid.anchorPending = nil
    end
    local resized = raidRoot:GetWidth() ~= width or raidRoot:GetHeight() ~= height
    local screenChanged = raidRoot:GetAttribute("screen-width") ~= screenWidth
        or raidRoot:GetAttribute("screen-height") ~= screenHeight
    if screenChanged then
        raidRoot:SetAttribute("screen-width", screenWidth)
        raidRoot:SetAttribute("screen-height", screenHeight)
    end
    if resized then raidRoot:SetSize(width, height) end
    local space = legacyPosition and 0 or raidRoot:GetAttribute("drag-bar-space")
    if select(3, raidRoot:GetClampRectInsets()) ~= space then raidRoot:SetClampRectInsets(0, 0, space, 0) end
    local scale = math.min(1, screenWidth / width, screenHeight / (height + space))
    if math.abs(raidRoot:GetScale() - scale) > .000001 then raidRoot:SetScale(scale) end
end

-- UnitWatch can reveal a slot on any side of the visible groups during combat.
local EXPAND_RAID_ON_SHOW = [[
    local left, top = control:GetAttribute("grid-left") or 0, control:GetAttribute("grid-top") or 0
    local right, bottom = left + control:GetWidth(), top + control:GetHeight()
    local newLeft, newTop = math.min(left, self:GetAttribute("raid-left")), math.min(top, self:GetAttribute("raid-top"))
    local newRight, newBottom = math.max(right, self:GetAttribute("raid-right")), math.max(bottom, self:GetAttribute("raid-bottom"))
    if newLeft ~= left or newTop ~= top or newRight ~= right or newBottom ~= bottom then
        if newLeft ~= left or newTop ~= top then
            local grid = self:GetParent()
            grid:ClearAllPoints()
            grid:SetPoint("TOPLEFT", control, "TOPLEFT", -newLeft, newTop)
            control:SetAttribute("grid-left", newLeft)
            control:SetAttribute("grid-top", newTop)
        end
        local width, height = newRight - newLeft, newBottom - newTop
        control:SetWidth(width)
        control:SetHeight(height)
        local sw, sh = control:GetAttribute("screen-width"), control:GetAttribute("screen-height")
        if sw and sh then
            control:SetScale(math.min(1, sw / width, sh / (height + control:GetAttribute("drag-bar-space"))))
        end
    end
]]

local function LayoutByRole(group, rows)
    local ordered = {}
    for index, card in ipairs(group) do
        local exists = UnitExists(card.unit)
        local priority = 4
        if not Secret(exists) and exists then
            local self = card.unit == "player" or UnitIsUnit(card.unit, "player")
            local role = UnitGroupRolesAssigned(card.unit)
            if not Secret(self) and self then priority = 0
            elseif not Secret(role) then priority = ROLE_PRIORITY[role] or 3
            else priority = 3 end
        end
        ordered[index] = { card = card, priority = priority, index = index }
    end
    table.sort(ordered, function(a, b)
        if a.priority ~= b.priority then return a.priority < b.priority end
        return a.index < b.index
    end)
    for index, entry in ipairs(ordered) do
        local column, row = math.floor((index - 1) / rows), (index - 1) % rows
        PlaceCard(entry.card, column * (CARD_WIDTH + CARD_GAP), -row * (CARD_HEIGHT + CARD_GAP))
    end
end

local function ShowRaidGroups(sizes, playerGroup)
    for subgroup, title in ipairs(raidGroupTitles) do
        local size = sizes and sizes[subgroup]
        local mine = size and subgroup == playerGroup
        if title.isPlayerGroup ~= mine then
            if size then title:SetText("第 " .. subgroup .. " 小队" .. (mine and " · 我的小队" or "")) end
            title:SetShown(size ~= nil)
            title.isPlayerGroup = mine
        end
    end
    local size = playerGroup and sizes[playerGroup]
    if size and raidGroupHighlight.subgroup ~= playerGroup then
        raidGroupHighlight:ClearAllPoints()
        raidGroupHighlight:SetPoint("TOPLEFT", raidGroupTitles[playerGroup], "TOPLEFT", -6, 3)
        raidGroupHighlight.subgroup = playerGroup
    end
    if raidGroupHighlight.rows ~= size then
        if size then
            local height = GROUP_TITLE_HEIGHT + size * GROUP_ROW_STEP - GROUP_ROW_GAP
            raidGroupHighlight:SetSize(CARD_WIDTH + 4, height + 2)
        end
        raidGroupHighlight:SetShown(size ~= nil)
        raidGroupHighlight.rows = size
    end
end

local function RaidSlotsMatch(count)
    if Secret(count) or not raidCards[count] then return false end
    -- An incoming and a departing slot can swap visibility without changing the total.
    for index, card in ipairs(raidCards) do
        local visible = card:IsVisible() and true or false
        if visible ~= (index <= count) then return false end
    end
    return true
end

local function LayoutRaidBySubgroup(canMove)
    local count = GetNumGroupMembers()
    if Secret(count) or not raidCards[count] then return end
    local playerIndex = UnitInRaid("player")
    local playerGroup
    local sizes, slots, changedGroups = {}, {}, {}
    for index = 1, count do
        local _, _, subgroup = GetRaidRosterInfo(index)
        if Secret(subgroup) or not raidGroupTitles[subgroup] then return end
        local row = (sizes[subgroup] or 0) + 1
        if row > GROUP_SIZE then return end
        sizes[subgroup] = row
        local card = raidCards[index]
        if not Secret(playerIndex) and index == playerIndex then playerGroup = subgroup end
        if canMove then
            slots[(subgroup - 1) * GROUP_SIZE + row] = card
        elseif card.layoutX == nil or card.raidGroup ~= subgroup then
            changedGroups[subgroup] = true
            if card.raidGroup then changedGroups[card.raidGroup] = true end
        end
    end
    if canMove then
        -- Park unused raid buttons in distinct free slots for anyone joining during combat.
        local spare = count + 1
        for slot = 1, #raidCards do
            local card = slots[slot]
            if not card then
                card = raidCards[spare]
                spare = spare + 1
            end
            local subgroup = math.floor((slot - 1) / GROUP_SIZE) + 1
            local x, y = RaidGroupOrigin(subgroup)
            local row = (slot - 1) % GROUP_SIZE
            PlaceCard(card, x, y - GROUP_TITLE_HEIGHT - row * GROUP_ROW_STEP, subgroup)
        end
    else
        -- Buttons keep their assigned grid slots until relayout. Hide titles for mismatched columns.
        for subgroup in pairs(changedGroups) do sizes[subgroup] = nil end
    end
    ShowRaidGroups(sizes, playerGroup)
    return count, playerGroup ~= nil
end

local function AnchorPanels()
    local pos = NaiMaAssistCharDB.position
    screenAnchor:ClearAllPoints()
    anchor:ClearAllPoints()
    raidRoot:ClearAllPoints()
    if pos and pos.screenUnits then
        -- The drag anchor and the raid panel clamp independently around this screen point.
        screenAnchor:SetScale(1)
        screenAnchor:SetPoint(pos.point, UIParent, pos.relativePoint, pos.x, pos.y)
        anchor:SetPoint(pos.point, screenAnchor, pos.point, 0, 0)
        raidRoot:SetPoint(pos.point, screenAnchor, pos.point, 0, 0)
    else
        -- Unmarked offsets are relative to a single card at the preferred scale.
        screenAnchor:SetScale(anchor:GetScale())
        if pos then screenAnchor:SetPoint(pos.point or "TOPLEFT", UIParent, pos.relativePoint or "BOTTOMLEFT", pos.x, pos.y)
        else screenAnchor:SetPoint("TOPLEFT", UIParent, "CENTER", -580, 200) end
        anchor:SetPoint("TOPLEFT", screenAnchor, "TOPLEFT", 0, 0)
        raidRoot:SetPoint("TOPLEFT", screenAnchor, "TOPLEFT", -RAID_PADDING, RAID_PADDING)
    end
end

local function NearestScreenPoint(startOffset, endOffset, startEdge, endEdge, hint)
    local center = (startOffset + endOffset) / 2
    local nearest = math.min(math.abs(startOffset), math.abs(center), math.abs(endOffset))
    if hint:find(endEdge) and math.abs(endOffset) <= nearest + .0001 then return endEdge, endOffset end
    if math.abs(startOffset) <= nearest + .0001 then return startEdge, startOffset end
    if math.abs(endOffset) <= nearest + .0001 then return endEdge, endOffset end
    return "", center
end

local function SaveScreenPosition(frame)
    local left, bottom = frame:GetLeft(), frame:GetBottom()
    if not left or not bottom then return end
    local scale = frame:GetEffectiveScale() / UIParent:GetEffectiveScale()
    left, bottom = left * scale - UIParent:GetLeft(), bottom * scale - UIParent:GetBottom()
    local hint = frame:GetPoint(1) or ""
    local horizontal, x = NearestScreenPoint(left, left + frame:GetWidth() * scale - UIParent:GetWidth(), "LEFT", "RIGHT", hint)
    local vertical, y = NearestScreenPoint(bottom, bottom + frame:GetHeight() * scale - UIParent:GetHeight(), "BOTTOM", "TOP", hint)
    local point = vertical .. horizontal
    if point == "" then point = "CENTER" end
    NaiMaAssistCharDB.position = { point = point, relativePoint = point, x = x, y = y, screenUnits = true }
end

local function ConvertAbsoluteRaidPosition(rosterVisible)
    local pos = NaiMaAssistCharDB.position
    if not pos or pos.screenUnits or pos.point ~= "TOPLEFT" or pos.relativePoint ~= "BOTTOMLEFT" then return end
    if not rosterVisible then
        if not IsInRaid() then return end
        if not RaidSlotsMatch(GetNumGroupMembers()) then
            layoutPending = raidRoot:IsVisible()
            return
        end
    end
    -- Absolute offsets used the panel without a strip. Recover its original screen margins first.
    FitVisibleRaid(true)
    if layoutPending then return end
    SaveScreenPosition(raidRoot)
    AnchorPanels()
end

local function RefreshLayout(labelsOnly)
    if not initialized then return end
    local canMove = not labelsOnly and not InCombatLockdown() and not movingFrame
    if not labelsOnly then layoutPending = not canMove end
    local rosterVisible
    if IsInRaid() and select(2, IsInInstance()) == "raid" then
        raidLabelsPending = true
        local count, playerKnown = LayoutRaidBySubgroup(canMove)
        rosterVisible = count and RaidSlotsMatch(count)
        local waitingForBars = count and not rosterVisible and raidRoot:IsVisible()
        raidLabelsPending = not playerKnown or waitingForBars
        if not count then ShowRaidGroups() end
        if not count or waitingForBars then layoutPending = true end
    else
        raidLabelsPending = false
        ShowRaidGroups()
        if canMove then
            LayoutByRole(partyCards, #partyCards)
            LayoutByRole(raidCards, RAID_ROWS)
        end
    end
    if not canMove then return end
    if not layoutPending then ConvertAbsoluteRaidPosition(rosterVisible) end
    FitVisibleRaid()
end

local function FinishDrag()
    if not movingFrame or InCombatLockdown() then return end
    movingBar:SetScript("OnUpdate", nil)
    SaveScreenPosition(movingFrame)
    movingFrame, movingBar = nil, nil
    AnchorPanels()
end

local function StartDrag(bar, frame)
    if movingFrame or InCombatLockdown() or NaiMaAssistCharDB.locked then return end
    local scale = frame:GetEffectiveScale()
    local x, y = GetCursorPosition()
    local grabX, grabY = x / scale - frame:GetLeft(), y / scale - frame:GetTop()
    -- A protected panel must stop following the cursor even if combat starts before mouse-up.
    local function followCursor()
        if InCombatLockdown() then return end
        local cursorX, cursorY = GetCursorPosition()
        local frameScale = frame:GetEffectiveScale()
        local parentScale = UIParent:GetEffectiveScale() / frameScale
        frame:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT",
            cursorX / frameScale - grabX - UIParent:GetLeft() * parentScale,
            cursorY / frameScale - grabY - UIParent:GetBottom() * parentScale)
    end
    frame:ClearAllPoints()
    followCursor()
    movingFrame, movingBar = frame, bar
    bar:SetScript("OnUpdate", followCursor)
end

local function BindingLabel(binding)
    return binding.available and binding.spell or binding.spell .. "（未学）"
end

local function CreateUnitCard(parent, unit, width, x, y)
    local cardParent = parent == raidRoot and raidGrid or parent
    local card = CreateFrame("Button", "NaiMaAssist_" .. unit, cardParent, "SecureUnitButtonTemplate")
    card:SetSize(width, CARD_HEIGHT)
    card.unit = unit
    card.groupRoot = parent
    PlaceCard(card, x, y)
    card:SetAttribute("unit", unit)
    -- Let ActionButtonUseKeyDown select the click edge.
    card:RegisterForClicks("AnyDown", "AnyUp")
    card:SetAttribute("type3", "target")
    card:SetAttribute("alt-type1", "none")
    card:SetAttribute("alt-type2", "none")
    card:SetAttribute("shift-type2", "none")
    CreateBackdrop(card)
    local background = card:CreateTexture(nil, "BORDER")
    background:SetPoint("TOPLEFT", 2, -2)
    background:SetPoint("BOTTOMRIGHT", -2, 7)
    background:SetColorTexture(0.30, 0.065, 0.075, 0.9)
    card.health = CreateFrame("StatusBar", nil, card)
    card.health:EnableMouse(false)
    card.health:SetPoint("TOPLEFT", 2, -2)
    card.health:SetPoint("BOTTOMRIGHT", -2, 7)
    card.health:SetStatusBarTexture(WHITE)
    card.health:SetStatusBarColor(unpack(BASE_HEALTH_COLOR))
    card.power = CreateFrame("StatusBar", nil, card)
    card.power:EnableMouse(false)
    card.power:SetPoint("BOTTOMLEFT", 2, 2)
    card.power:SetPoint("BOTTOMRIGHT", -2, 2)
    card.power:SetHeight(4)
    card.power:SetStatusBarTexture(WHITE)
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
    card.nameText = CreateText(labels, 12)
    card.nameText:SetPoint("TOPLEFT", 36, -7)
    card.nameText:SetWidth(width - 74)
    card.nameText:SetWordWrap(false)
    card.healthText = CreateText(labels, 11)
    card.healthText:SetPoint("TOPRIGHT", -7, -7)
    card.role = CreateText(labels, 11, { 1, 0.86, 0.42 })
    card.role:SetPoint("TOPLEFT", 22, -7)
    card:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    card:SetScript("OnEnter", function(self)
        if InCombatLockdown() or not (IsAltKeyDown() and IsShiftKeyDown()) then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("点击这条血条，为这个队友施法")
        for _, binding in ipairs(resolvedBindings) do
            GameTooltip:AddDoubleLine(binding.key, BindingLabel(binding), 1, 1, 1, 0.4, 0.95, 0.8)
        end
        GameTooltip:AddLine("中键选中。确认超距或队友未加载时，血条变灰。", 0.8, 0.8, 0.8)
        GameTooltip:Show()
    end)
    card:SetScript("OnLeave", function() GameTooltip:Hide() end)
    Safe(MakePrediction, card)
    MakeRangeShade(card)
    Safe(AddAuras, card)
    card:SetScript("OnShow", OnCardVisibilityChanged)
    card:SetScript("OnHide", OnCardVisibilityChanged)
    if parent == raidRoot then SecureHandlerWrapScript(card, "OnShow", raidRoot, EXPAND_RAID_ON_SHOW) end
    RegisterUnitWatch(card)
    cards[#cards + 1] = card
    return card
end

local function UpdateLegend(bindings)
    local lines = {}
    for _, binding in ipairs(bindings) do
        local color = binding.available and "|cfff2f7f5" or "|cff8e9aa8"
        lines[#lines + 1] = "|cff56e0c3" .. binding.key .. "|r   " .. color .. BindingLabel(binding) .. "|r"
    end
    legend:SetText(table.concat(lines, "\n"))
end

local function SetBindingAttribute(card, key, value)
    local current = card:GetAttribute(key)
    if Secret(current) or current ~= value then card:SetAttribute(key, value) end
end

local function RefreshBindings()
    if not initialized then return end
    refreshPending = true
    if InCombatLockdown() then return end
    local known = ReadSpellbook()
    local _, class = UnitClass("player")
    local bindings = A.ResolveBindings(class, known, SpellName)
    local changed = false
    for index, binding in ipairs(bindings) do
        local previous = resolvedBindings[index]
        if not previous or previous.needsApply or previous.available ~= binding.available or previous.spell ~= binding.spell then
            -- Keep every touched shortcut dirty until the whole set is committed.
            if previous then previous.needsApply = true end
            local typeKey = binding.modifier .. "type" .. binding.button
            local macroKey = binding.modifier .. "macrotext" .. binding.button
            for _, card in ipairs(cards) do
                local macro = A.MakeMacro(card.unit, binding)
                SetBindingAttribute(card, typeKey, macro and "macro" or "none")
                SetBindingAttribute(card, macroKey, macro)
            end
            changed = true
        end
    end
    if changed then UpdateLegend(bindings) end
    resolvedBindings = bindings
    refreshPending = false
end

local function TryBindings(retry)
    if Safe(RefreshBindings) then
        bindingRetry = nil
    else
        bindingRetry = NextRetry(retry)
    end
end

local function Setup()
    if InCombatLockdown() then Say("请脱战后再进行一键设置。"); return end
    local saved = NaiMaAssistCharDB.cvars or {}
    NaiMaAssistCharDB.cvars = saved
    local get = C_CVar and C_CVar.GetCVar or GetCVar
    local set = C_CVar and C_CVar.SetCVar or SetCVar
    local count = 0
    for _, item in ipairs({
        { "enableMouseoverCast", "1" }, { "mouseoverCastKey", "NONE" },
        { "raidFramesDisplayClassColor", "1" }, { "raidFramesDisplayPowerBars", "1" },
        { "raidFramesDisplayIncomingHeals", "1" }, { "raidFramesDisplayAggroHighlight", "1" },
        { "raidFramesHealthText", "perc" },
    }) do
        if A.SaveAndSetCVar(saved, item[1], item[2], get, set) then count = count + 1 end
    end
    Say("已应用 " .. count .. " 项鼠标指向/团队框架设置；/naima undo 可恢复。")
end

local function Undo()
    if InCombatLockdown() then Say("请脱战后再恢复设置。"); return end
    local set = C_CVar and C_CVar.SetCVar or SetCVar
    for name, value in pairs(NaiMaAssistCharDB.cvars or {}) do set(name, value) end
    NaiMaAssistCharDB.cvars = nil
    Say("已恢复一键设置之前的选项。")
end

local function Place()
    anchor:SetScale(NaiMaAssistCharDB.scale or 1)
    AnchorPanels()
    TryLayout(FitVisibleRaid)
end

local function CreateButton(parent, label, x, y, action)
    local button = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    button:SetSize(120, 24)
    button:SetPoint("BOTTOMLEFT", x, y)
    button:SetText(label)
    button:SetScript("OnClick", function() Safe(action) end)
    return button
end

local function ApplyHelpVisibility()
    if not helpPanel then return end
    local shown = NaiMaAssistCharDB.expanded and not InCombatLockdown() and not IsInRaid()
    helpPanel:SetShown(shown and true or false)
end

local function ToggleHelp()
    if not initialized or InCombatLockdown() or IsInRaid() then return end
    NaiMaAssistCharDB.expanded = not NaiMaAssistCharDB.expanded
    previewRoot:Hide()
    ApplyHelpVisibility()
end

local function SetLocked(locked)
    if InCombatLockdown() then Say("请脱战后再调整位置锁定。"); return end
    if NaiMaAssistCharDB.locked ~= locked then FinishDrag() end
    NaiMaAssistCharDB.locked = locked
    if initialized and appliedLock ~= locked then
        TryLayout(FitVisibleRaid)
        if appliedLock ~= locked then return end
    end
    Say(locked and "位置已锁定。输入 /nm unlock 可再次移动。" or "已解锁，拖动血条上方的小条可移动面板。")
end

local function CreateDragBar(parent, movable)
    local bar = CreateFrame("Frame", nil, parent, "SecureHandlerStateTemplate")
    bar:SetSize(CARD_WIDTH, DRAG_BAR_HEIGHT)
    bar:SetPoint("BOTTOMLEFT", parent, "TOPLEFT", 0, DRAG_BAR_GAP)
    CreateBackdrop(bar, 0.92)
    local label = CreateText(bar, 12, { 0.55, 0.94, 0.84 })
    label:SetPoint("LEFT", 8, 0)
    label:SetText("拖动面板")
    bar:EnableMouse(true)
    bar:RegisterForDrag("LeftButton")
    bar:SetScript("OnDragStart", function(self) Safe(StartDrag, self, movable) end)
    local function finish()
        if movingFrame == movable then Safe(FinishDrag) end
    end
    bar:SetScript("OnDragStop", finish)
    bar:SetScript("OnHide", finish)
    local lock = CreateFrame("Button", nil, bar, "UIPanelButtonTemplate")
    lock:SetSize(46, 18)
    lock:SetPoint("RIGHT", bar, "RIGHT", -2, 0)
    lock:SetText("锁定")
    lock:SetScript("OnClick", function() Safe(SetLocked, true) end)
    return bar
end

local function TogglePreview()
    if InCombatLockdown() then Say("请脱战后再练习。"); return end
    if previewRoot:IsShown() then previewRoot:Hide()
    else
        NaiMaAssistCharDB.expanded = false
        ApplyHelpVisibility()
        previewRoot:Begin(resolvedBindings)
    end
end

local function BuildHealthCurve()
    if C_CurveUtil and C_CurveUtil.CreateColorCurve then
        healthCurve = C_CurveUtil.CreateColorCurve()
        healthCurve:SetType(Enum.LuaCurveType.Linear)
        healthCurve:AddPoint(0, CreateColor(0.85, 0.16, 0.20))
        healthCurve:AddPoint(0.35, CreateColor(0.85, 0.16, 0.20))
        healthCurve:AddPoint(0.65, CreateColor(0.85, 0.60, 0.16))
        healthCurve:AddPoint(1, CreateColor(unpack(BASE_HEALTH_COLOR)))
    end
end

local function BuildAnchor()
    screenAnchor = CreateFrame("Frame", nil, UIParent)
    screenAnchor:SetSize(CARD_WIDTH, CARD_HEIGHT)
    anchor = CreateFrame("Frame", "NaiMaAssistAnchor", UIParent)
    anchor:SetSize(CARD_WIDTH, CARD_HEIGHT)
    anchor:SetFrameStrata("MEDIUM")
    anchor:SetClampedToScreen(true)
end

local function BuildGroupFrames()
    partyRoot = CreateFrame("Frame", nil, anchor, "SecureHandlerStateTemplate")
    partyRoot:SetSize(CARD_WIDTH, 5 * (CARD_HEIGHT + CARD_GAP))
    partyRoot:SetPoint("TOPLEFT", anchor, "TOPLEFT", 0, 0)
    raidRoot = CreateFrame("Frame", nil, anchor, "SecureHandlerStateTemplate")
    raidRoot:SetSize(CARD_WIDTH + 2 * RAID_PADDING, CARD_HEIGHT + 2 * RAID_PADDING)
    raidRoot:SetPoint("TOPLEFT", anchor, "TOPLEFT", -RAID_PADDING, RAID_PADDING)
    raidRoot:SetClampedToScreen(true)
    raidGrid = CreateFrame("Frame", nil, raidRoot, "SecureHandlerStateTemplate")
    raidGrid:SetSize(1, 1)
    raidGrid:SetPoint("TOPLEFT", raidRoot, "TOPLEFT", 0, 0)
    RegisterStateDriver(partyRoot, "visibility", "[group:raid] hide; show")
    RegisterStateDriver(raidRoot, "visibility", "[group:raid] show; hide")
    partyRoot.dragBar = CreateDragBar(partyRoot, anchor)
    raidRoot.dragBar = CreateDragBar(raidRoot, raidRoot)
    raidGroupHighlight = raidRoot:CreateTexture(nil, "BACKGROUND")
    raidGroupHighlight:SetColorTexture(.14, .46, .68, .8)
    raidGroupHighlight:Hide()
    for subgroup = 1, RAID_GROUPS do
        local x, y = RaidGroupOrigin(subgroup)
        local title = CreateText(raidRoot, 12)
        title:SetPoint("TOPLEFT", raidGrid, "TOPLEFT", x + RAID_PADDING + 4, y - RAID_PADDING - 2)
        title:Hide()
        raidGroupTitles[subgroup] = title
    end
    partyCards[1] = CreateUnitCard(partyRoot, "player", CARD_WIDTH, 0, 0)
    for i = 1, 4 do partyCards[i + 1] = CreateUnitCard(partyRoot, "party" .. i, CARD_WIDTH, 0, -i * (CARD_HEIGHT + CARD_GAP)) end
    for i = 1, 40 do
        raidCards[i] = CreateUnitCard(raidRoot, "raid" .. i, CARD_WIDTH,
            math.floor((i - 1) / RAID_ROWS) * (CARD_WIDTH + CARD_GAP), -((i - 1) % RAID_ROWS) * (CARD_HEIGHT + CARD_GAP))
    end
end

local function BuildHelpPanel()
    -- The help panel uses normal Show/Hide during combat, outside the secure frame hierarchy.
    helpPanel = CreateFrame("Frame", "NaiMaAssistHelp", UIParent)
    helpPanel:SetSize(264, 298)
    helpPanel:SetPoint("TOPLEFT", anchor, "TOPRIGHT", 10, 0)
    helpPanel:SetClampedToScreen(true)
    helpPanel:SetFrameStrata("DIALOG")
    CreateBackdrop(helpPanel)
    legend = CreateText(helpPanel, 12)
    legend:SetPoint("TOPLEFT", 10, -11)
    legend:SetSpacing(5)
    local coach = CreateText(helpPanel, 11, { 0.88, 0.85, 0.72 })
    coach:SetPoint("TOPLEFT", 10, -108)
    coach:SetWidth(244)
    coach:SetSpacing(4)
    coach:SetText([[先保自己稳坦克，
脚下危险莫硬扛。
左键常疗早读条，
右键急救稳血量。
绿框解毒金祛病，
队友安危记心上。
蓝少留心存余力，
脱战饮水再启航。]])
    CreateButton(helpPanel, "一键设置", 8, 35, Setup)
    CreateButton(helpPanel, "恢复设置", 136, 35, Undo)
    CreateButton(helpPanel, "按键练习", 8, 7, TogglePreview)
    CreateButton(helpPanel, "关闭说明", 136, 7, ToggleHelp)
end

local function BuildUI()
    if InCombatLockdown() then refreshPending = true; return end
    BuildHealthCurve()
    BuildAnchor()
    BuildGroupFrames()
    BuildHelpPanel()
    previewRoot = A.CreateTrainer(anchor, Safe)
    ApplyHelpVisibility()
    Place()
    initialized = true
end

local function PrintBindings()
    local labels = {}
    for _, binding in ipairs(resolvedBindings) do
        labels[#labels + 1] = binding.key .. " " .. BindingLabel(binding)
    end
    if #labels > 0 then Say(table.concat(labels, "，")) end
end

local function Status(quiet)
    local className, class = UnitClass("player")
    NaiMaAssistCharDB.diagnostics = {
        version = A.version, class = class, level = UnitLevel("player"), cards = #cards,
        initialized = initialized, auraCards = 0, predictionCards = 0, errors = #(NaiMaAssistDB.errors or {}),
        compact = not NaiMaAssistCharDB.expanded, locked = NaiMaAssistCharDB.locked,
        framesOnly = true, trainingLessons = #A.TrainingLessons(resolvedBindings),
        healingHints = false,
    }
    for _, card in ipairs(cards) do
        if card.auras then NaiMaAssistCharDB.diagnostics.auraCards = NaiMaAssistCharDB.diagnostics.auraCards + 1 end
        if card.calculator then NaiMaAssistCharDB.diagnostics.predictionCards = NaiMaAssistCharDB.diagnostics.predictionCards + 1 end
    end
    if quiet then return end
    Say(A.version .. " · " .. (className or "") .. " " .. UnitLevel("player") .. "级；框架 " .. #cards .. "；错误 " .. #(NaiMaAssistDB.errors or {}))
    PrintBindings()
    for _, message in ipairs(NaiMaAssistDB.errors or {}) do Say(message) end
end

local function PrintCommandHelp()
    Say("/naima help 列出命令，单人或小队脱战时还会切换说明面板。脱战后用 /naima test 打开或关闭按键练习。/nm 可代替 /naima。")
    Say("/naima lock 锁定位置，/naima unlock 显示拖动条。/naima scale 1.2 调整缩放，/naima reset 恢复默认位置和缩放。")
    Say("/naima setup 一键设置，/naima undo 恢复设置，/naima status 查看按键和插件状态。")
end

SLASH_NAIMAASSIST1 = "/naima"
SLASH_NAIMAASSIST2 = "/nm"
SlashCmdList.NAIMAASSIST = function(message)
    local cmd, value = message:match("^%s*(%S*)%s*(.-)%s*$")
    if cmd == "setup" then Safe(Setup)
    elseif cmd == "undo" then Safe(Undo)
    elseif cmd == "test" then Safe(TogglePreview)
    elseif cmd == "help" then
        PrintCommandHelp()
        Safe(ToggleHelp)
    elseif cmd == "lock" or cmd == "unlock" then Safe(SetLocked, cmd == "lock")
    elseif cmd == "status" then Safe(Status)
    elseif cmd == "reset" or cmd == "scale" then
        if InCombatLockdown() then Say("请脱战后再调整界面。"); return end
        FinishDrag()
        if cmd == "reset" then NaiMaAssistCharDB.position = nil; NaiMaAssistCharDB.scale = 1
        else
            local scale = tonumber(value)
            if not scale or scale < 0.7 or scale > 1.6 then Say("用法：/naima scale 1.2（范围 0.7～1.6）"); return end
            NaiMaAssistCharDB.scale = scale
        end
        Place()
    else
        Say("点血条任意位置施法。脱战后可拖动上方小条调整位置，点「锁定」收起小条。")
        PrintBindings()
        PrintCommandHelp()
    end
end

local unitUpdates = {
    UNIT_POWER_UPDATE = UpdatePowerValue,
    UNIT_MAXPOWER = UpdatePower,
    UNIT_DISPLAYPOWER = UpdatePower,
    UNIT_HEALTH = UpdateHealth,
    UNIT_MAXHEALTH = UpdateHealth,
    UNIT_HEAL_PREDICTION = QueuePrediction,
    UNIT_FLAGS = UpdateHealth,
    UNIT_NAME_UPDATE = function(card) RefreshHealth(card, "name") end,
    UNIT_CONNECTION = UpdateCard,
}

local function OnEvent(_, event, unitOrAddon)
    local update = unitUpdates[event]
    if update then
        local card = initialized and visibleCardsByUnit[unitOrAddon]
        if card then Safe(update, card) end
        return
    end
    if event == "ADDON_LOADED" then
        if unitOrAddon ~= addonName then return end
        NaiMaAssistDB = NaiMaAssistDB or {}
        NaiMaAssistCharDB = NaiMaAssistCharDB or {}
        if not NaiMaAssistCharDB.framesOnly then
            NaiMaAssistCharDB.expanded = false
            NaiMaAssistCharDB.framesOnly = true
        end
        if NaiMaAssistCharDB.locked == nil then NaiMaAssistCharDB.locked = false end
        if NaiMaAssistCharDB.expanded == nil then NaiMaAssistCharDB.expanded = false end
        for _, key in ipairs({ "healingEstimate", "economy", "healingRanks", "bonusHealing", "recentCasts", "spells" }) do
            NaiMaAssistCharDB[key] = nil
        end
        NaiMaAssistDB.previousErrors = NaiMaAssistDB.errors
        NaiMaAssistDB.errors = {}
        return
    end
    if event == "PLAYER_LOGIN" or event == "PLAYER_REGEN_ENABLED" then
        if initialized then Safe(FinishDrag) end
        if not initialized then Safe(BuildUI) end
        if initialized then
            if event == "PLAYER_LOGIN" or refreshPending then TryBindings() end
            TryLayout(RefreshLayout)
            Safe(RefreshCards)
            ApplyHelpVisibility()
        end
        if event == "PLAYER_LOGIN" and initialized then
            Say(A.version .. " 已就绪。输入 /naima help 查看说明。")
            Safe(Status, true)
        end
    elseif event == "SPELLS_CHANGED" or event == "PLAYER_LEVEL_UP" or event == "PLAYER_TALENT_UPDATE" then
        if initialized then TryBindings() end
    elseif event == "PLAYER_REGEN_DISABLED" then
        if movingFrame then Safe(FinishDrag) end
        if previewRoot then previewRoot:Hide() end
        ApplyHelpVisibility()
        GameTooltip:Hide()
    elseif event == "PLAYER_LOGOUT" then
        if initialized then Safe(Status, true) end
    elseif event == "PLAYER_ROLES_ASSIGNED" then
        if initialized then
            TryLayout(RefreshLayout)
            UpdateVisibleCards(UpdateRole)
            ApplyHelpVisibility()
        end
    elseif event == "DISPLAY_SIZE_CHANGED" or event == "UI_SCALE_CHANGED" then
        if initialized then
            if InCombatLockdown() or movingFrame then layoutPending = true else TryLayout(FitVisibleRaid) end
        end
    elseif event == "GROUP_ROSTER_UPDATE" or event == "PLAYER_ENTERING_WORLD" then
        if initialized then
            TryLayout(RefreshLayout)
            Safe(RefreshCards, event == "GROUP_ROSTER_UPDATE")
            ApplyHelpVisibility()
        end
    end
end

events:SetScript("OnEvent", OnEvent)
for event in pairs(unitUpdates) do events:RegisterEvent(event) end
for _, event in ipairs({ "ADDON_LOADED", "PLAYER_LOGIN", "PLAYER_ENTERING_WORLD", "PLAYER_REGEN_ENABLED",
    "PLAYER_REGEN_DISABLED", "SPELLS_CHANGED", "PLAYER_LEVEL_UP", "GROUP_ROSTER_UPDATE",
    "PLAYER_ROLES_ASSIGNED", "PLAYER_LOGOUT",
    "PLAYER_TALENT_UPDATE", "DISPLAY_SIZE_CHANGED", "UI_SCALE_CHANGED" }) do events:RegisterEvent(event) end
local function OnTick()
    if not initialized then return end
    tickCount = tickCount + 1
    if refreshPending and not InCombatLockdown() and (not bindingRetry or bindingRetry.due <= tickCount) then
        TryBindings(bindingRetry)
    end
    for card, retry in pairs(predictionRetries) do
        if retry.due <= tickCount and not pendingUpdates[card] then Safe(RefreshHealth, card, "prediction") end
    end
    if layoutPending and not movingFrame and not InCombatLockdown() then TryLayout(RefreshLayout)
    elseif raidLabelsPending then TryLayout(RefreshLayout, true) end
    UpdateVisibleCards(UpdateRange)
end

C_Timer.NewTicker(0.4, OnTick)
