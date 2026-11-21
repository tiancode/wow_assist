local _, A = ...
local Secret = A.Secret
local CARD_WIDTH, CARD_HEIGHT, CARD_GAP, RAID_PADDING = A.CARD_WIDTH, A.CARD_HEIGHT, A.CARD_GAP, A.RAID_PADDING
local CARD_STEP_X, CARD_STEP_Y = CARD_WIDTH + CARD_GAP, CARD_HEIGHT + CARD_GAP
local RAID_ROWS, DRAG_BAR_HEIGHT, DRAG_BAR_GAP = 10, 22, 2
local RAID_COLUMNS, RAID_GROUPS, GROUP_SIZE = 4, 8, 5
local GROUP_TITLE_HEIGHT, GROUP_ROW_GAP = 16, 2
local GROUP_ROW_STEP = CARD_HEIGHT + GROUP_ROW_GAP
local GROUP_HEIGHT = GROUP_TITLE_HEIGHT + GROUP_SIZE * GROUP_ROW_STEP
local ROLE_PRIORITY = { TANK = 1, HEALER = 2, DAMAGER = 3, NONE = 3 }

local anchor, screenAnchor, partyRoot, raidRoot, raidGrid
local partyCards, raidCards, raidGroupTitles = {}, {}, {}
local raidGroupHighlight
local layoutPending, raidLabelsPending = true, false
local movingFrame, movingBar, appliedLock

local function TryLayout(callback, ...)
    if not A.Safe(callback, ...) then layoutPending = true end
end

local function GridPosition(index, rows)
    return math.floor((index - 1) / rows) * CARD_STEP_X, -((index - 1) % rows) * CARD_STEP_Y
end

local function RaidGroupOrigin(subgroup)
    local column = (subgroup - 1) % RAID_COLUMNS
    local band = math.floor((subgroup - 1) / RAID_COLUMNS)
    return column * CARD_STEP_X, -band * GROUP_HEIGHT
end

function A.PlaceCard(card, x, y, subgroup)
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

local function VisibleRaidBounds()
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
        return 0, 0, CARD_WIDTH + 2 * RAID_PADDING, CARD_HEIGHT + 2 * RAID_PADDING
    end
    return left, top, right, bottom
end

local function FitVisibleRaid(legacyPosition)
    ApplyPositionLock()
    local left, top, right, bottom = VisibleRaidBounds()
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
    if raidRoot:GetAttribute("screen-width") ~= screenWidth or raidRoot:GetAttribute("screen-height") ~= screenHeight then
        raidRoot:SetAttribute("screen-width", screenWidth)
        raidRoot:SetAttribute("screen-height", screenHeight)
    end
    if raidRoot:GetWidth() ~= width or raidRoot:GetHeight() ~= height then raidRoot:SetSize(width, height) end
    local space = legacyPosition and 0 or raidRoot:GetAttribute("drag-bar-space") or 0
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
            control:SetScale(math.min(1, sw / width, sh / (height + (control:GetAttribute("drag-bar-space") or 0))))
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
        local x, y = GridPosition(index, rows)
        A.PlaceCard(entry.card, x, y)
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
            A.PlaceCard(card, x, y - GROUP_TITLE_HEIGHT - row * GROUP_ROW_STEP, subgroup)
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
    if not A.initialized then return end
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

function A.FinishDrag()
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

function A.SetLocked(locked)
    if InCombatLockdown() then A.Say("请脱战后再调整位置锁定。"); return end
    if NaiMaAssistCharDB.locked ~= locked then A.FinishDrag() end
    NaiMaAssistCharDB.locked = locked
    if A.initialized and appliedLock ~= locked then
        TryLayout(FitVisibleRaid)
        if appliedLock ~= locked then return end
    end
    A.Say(locked and "位置已锁定。输入 /nm unlock 可再次移动。" or "已解锁，拖动血条上方的小条可移动面板。")
end

local function CreateDragBar(parent, movable)
    local bar = CreateFrame("Frame", nil, parent, "SecureHandlerStateTemplate")
    bar:SetSize(CARD_WIDTH, DRAG_BAR_HEIGHT)
    bar:SetPoint("BOTTOMLEFT", parent, "TOPLEFT", 0, DRAG_BAR_GAP)
    A.CreateBackdrop(bar, 0.92)
    local label = A.CreateText(bar, 12, { 0.55, 0.94, 0.84 })
    label:SetPoint("LEFT", 8, 0)
    label:SetText("拖动面板")
    bar:EnableMouse(true)
    bar:RegisterForDrag("LeftButton")
    bar:SetScript("OnDragStart", function(self) A.Safe(StartDrag, self, movable) end)
    local function finish()
        if movingFrame == movable then A.Safe(A.FinishDrag) end
    end
    bar:SetScript("OnDragStop", finish)
    bar:SetScript("OnHide", finish)
    local lock = CreateFrame("Button", nil, bar, "UIPanelButtonTemplate")
    lock:SetSize(46, 18)
    lock:SetPoint("RIGHT", bar, "RIGHT", -2, 0)
    lock:SetText("锁定")
    lock:SetScript("OnClick", function() A.Safe(A.SetLocked, true) end)
    return bar
end

function A.OnCardVisibilityChanged(card)
    -- UnitWatch can change the visible bounds or subgroup labels after the roster event.
    layoutPending = true
    if card.groupRoot == raidRoot then raidLabelsPending = true end
    A.SyncVisibleCard(card)
end

function A.Place()
    anchor:SetScale(NaiMaAssistCharDB.scale or 1)
    AnchorPanels()
    TryLayout(FitVisibleRaid)
end

function A.RequestLayout()
    TryLayout(RefreshLayout)
end

function A.OnDisplayChanged()
    if InCombatLockdown() or movingFrame then layoutPending = true
    else TryLayout(FitVisibleRaid) end
end

function A.TickLayout()
    if layoutPending and not movingFrame and not InCombatLockdown() then TryLayout(RefreshLayout)
    elseif raidLabelsPending then TryLayout(RefreshLayout, true) end
end

function A.BuildFrames()
    screenAnchor = CreateFrame("Frame", nil, UIParent)
    screenAnchor:SetSize(CARD_WIDTH, CARD_HEIGHT)
    anchor = CreateFrame("Frame", "NaiMaAssistAnchor", UIParent)
    anchor:SetSize(CARD_WIDTH, CARD_HEIGHT)
    anchor:SetFrameStrata("MEDIUM")
    anchor:SetClampedToScreen(true)
    A.anchor = anchor

    partyRoot = CreateFrame("Frame", nil, anchor, "SecureHandlerStateTemplate")
    partyRoot:SetSize(CARD_WIDTH, 5 * CARD_STEP_Y)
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
        local title = A.CreateText(raidRoot, 12)
        title:SetPoint("TOPLEFT", raidGrid, "TOPLEFT", x + RAID_PADDING + 4, y - RAID_PADDING - 2)
        title:Hide()
        raidGroupTitles[subgroup] = title
    end

    partyCards[1] = A.CreateUnitCard(partyRoot, partyRoot, "player", 0, 0)
    for i = 1, 4 do
        partyCards[i + 1] = A.CreateUnitCard(partyRoot, partyRoot, "party" .. i, 0, -i * CARD_STEP_Y)
    end
    for i = 1, 40 do
        local x, y = GridPosition(i, RAID_ROWS)
        raidCards[i] = A.CreateUnitCard(raidRoot, raidGrid, "raid" .. i, x, y, EXPAND_RAID_ON_SHOW)
    end
end
