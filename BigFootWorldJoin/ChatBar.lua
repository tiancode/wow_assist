local addonName, NS = ...

local TEXTURE_DIR = "Interface\\AddOns\\" .. (addonName or "BigFootWorldJoin") .. "\\Textures\\"
local FONT_PATH = STANDARD_TEXT_FONT or "Fonts\\ARKai_T.ttf"

local function chatUtilFunc(utilName, globalFunc)
    local util = NS.publicValue and NS.publicValue(ChatFrameUtil) or ChatFrameUtil
    if type(util) == "table" and type(util[utilName]) == "function" then
        return util[utilName]
    end
    local fn = NS.publicValue and NS.publicValue(globalFunc) or globalFunc
    if type(fn) == "function" then
        return fn
    end
    return nil
end

local function getEditBox()
    local getActive = chatUtilFunc("GetActiveWindow", ChatEdit_GetActiveWindow)
    if getActive then
        local ok, active = pcall(getActive)
        active = ok and (NS.publicValue and NS.publicValue(active) or active) or nil
        if active then
            return active
        end
    end
    local choose = chatUtilFunc("ChooseBoxForSend", ChatEdit_ChooseBoxForSend)
    if choose then
        local ok, box = pcall(choose)
        box = ok and (NS.publicValue and NS.publicValue(box) or box) or nil
        if box then
            return box
        end
    end
    local defaultFrame = NS.publicValue and NS.publicValue(DEFAULT_CHAT_FRAME) or DEFAULT_CHAT_FRAME
    if type(defaultFrame) == "table" or type(defaultFrame) == "userdata" then
        local eb = defaultFrame.editBox
        if eb then return eb end
    end
    return NS.publicValue and NS.publicValue(ChatFrame1EditBox) or ChatFrame1EditBox
end

local function hasFocus(editBox)
    if not editBox or type(editBox.HasFocus) ~= "function" then
        return false
    end
    local ok, focused = pcall(editBox.HasFocus, editBox)
    return ok and (NS.publicValue and NS.publicValue(focused) or focused) == true
end

local function isSameTarget(editBox, chatType, channelTarget)
    if not editBox or type(editBox.GetAttribute) ~= "function" then
        return false
    end
    local ok1, currentType = pcall(editBox.GetAttribute, editBox, "chatType")
    currentType = ok1 and (NS.publicValue and NS.publicValue(currentType) or currentType) or nil
    if currentType ~= chatType then
        return false
    end
    if chatType == "CHANNEL" then
        local ok2, currentTarget = pcall(editBox.GetAttribute, editBox, "channelTarget")
        currentTarget = ok2 and (NS.publicValue and NS.publicValue(currentTarget) or currentTarget) or nil
        return tonumber(currentTarget) == tonumber(channelTarget)
    end
    return true
end

local function stripSlashPrefix(text)
    if type(text) ~= "string" then
        return ""
    end
    return (text:gsub("^/%S+%s+", "", 1))
end

function NS.OpenChatChannel(prefix, chatType, channelTarget)
    if type(prefix) ~= "string" or prefix == "" then
        return false
    end
    local editBox = getEditBox()
    local deactivate = chatUtilFunc("DeactivateChat", ChatEdit_DeactivateChat)
    if editBox and hasFocus(editBox) and isSameTarget(editBox, chatType, channelTarget) then
        if deactivate then
            pcall(deactivate, editBox)
        elseif type(editBox.ClearFocus) == "function" then
            pcall(editBox.ClearFocus, editBox)
        end
        return true
    end

    local wasFocused = editBox and hasFocus(editBox)
    local body = ""
    if wasFocused and type(editBox.GetText) == "function" then
        local ok, current = pcall(editBox.GetText, editBox)
        current = ok and (NS.publicValue and NS.publicValue(current) or current) or ""
        if type(current) == "string" then
            body = stripSlashPrefix(current)
        end
    end

    local fullText = prefix .. body
    local parseText = chatUtilFunc("ParseText", ChatEdit_ParseText)
    if wasFocused and parseText and type(editBox.SetText) == "function" then
        local ok1 = pcall(editBox.SetText, editBox, fullText)
        local ok2 = ok1 and pcall(parseText, editBox, 0)
        if ok2 then
            return true
        end
    end

    local openChat = chatUtilFunc("OpenChat", ChatFrame_OpenChat)
    if openChat then
        local ok = pcall(openChat, fullText)
        if ok then
            return true
        end
    end

    local activate = chatUtilFunc("ActivateChat", ChatEdit_ActivateChat)
    if editBox then
        if activate then
            pcall(activate, editBox)
        end
        if type(editBox.SetText) == "function" then
            pcall(editBox.SetText, editBox, fullText)
        end
        if parseText then
            pcall(parseText, editBox, 0)
        end
        return true
    end
    return false
end

function NS.InsertChatText(token)
    if type(token) ~= "string" or token == "" then
        return false
    end
    local editBox = getEditBox()
    if not editBox then
        local openChat = chatUtilFunc("OpenChat", ChatFrame_OpenChat)
        if openChat then
            return pcall(openChat, token)
        end
        return false
    end
    if not hasFocus(editBox) then
        local activate = chatUtilFunc("ActivateChat", ChatEdit_ActivateChat)
        if activate then
            pcall(activate, editBox)
        else
            local openChat = chatUtilFunc("OpenChat", ChatFrame_OpenChat)
            if openChat then
                pcall(openChat, "")
            end
        end
    end
    if type(editBox.Insert) == "function" then
        return pcall(editBox.Insert, editBox, token)
    end
    if type(editBox.GetText) == "function" and type(editBox.SetText) == "function" then
        local ok, existing = pcall(editBox.GetText, editBox)
        existing = ok and type(existing) == "string" and existing or ""
        return pcall(editBox.SetText, editBox, existing .. token)
    end
    return false
end

local function findNamedChannelId(candidates)
    if type(GetChannelName) ~= "function" then
        return nil
    end
    for _, name in ipairs(candidates) do
        if type(name) == "string" and name ~= "" then
            local ok, id = pcall(GetChannelName, name)
            id = ok and (NS.publicValue and NS.publicValue(id) or id) or nil
            if type(id) == "number" and id > 0 then
                return id
            end
        end
    end
    if type(GetChannelList) == "function" then
        local list = { pcall(GetChannelList) }
        if list[1] then
            for i = 2, #list, 3 do
                local id = NS.publicValue and NS.publicValue(list[i]) or list[i]
                local chName = NS.publicValue and NS.publicValue(list[i + 1]) or list[i + 1]
                if type(id) == "number" and id > 0 and type(chName) == "string" then
                    for _, needle in ipairs(candidates) do
                        if type(needle) == "string" and needle ~= "" and chName:find(needle, 1, true) then
                            return id
                        end
                    end
                end
            end
        end
    end
    return nil
end

local function isInInstanceGroup()
    local cat = NS.publicValue and NS.publicValue(LE_PARTY_CATEGORY_INSTANCE) or LE_PARTY_CATEGORY_INSTANCE
    if type(IsInGroup) == "function" and cat ~= nil then
        local ok, inside = pcall(IsInGroup, cat)
        return ok and (NS.publicValue and NS.publicValue(inside) or inside) == true
    end
    return false
end

local CHANNEL_BUTTONS = {
    {
        id = "say",
        label = "说",
        tip = "说 (/s)",
        color = { 1.00, 1.00, 1.00 },
        onClick = function() NS.OpenChatChannel("/s ", "SAY") end,
    },
    {
        id = "yell",
        label = "喊",
        tip = "大喊 (/y)",
        color = { 1.00, 0.30, 0.30 },
        onClick = function() NS.OpenChatChannel("/y ", "YELL") end,
    },
    {
        id = "party",
        label = "队",
        tip = "小队 (/p)",
        color = { 0.67, 0.67, 1.00 },
        onClick = function() NS.OpenChatChannel("/p ", "PARTY") end,
    },
    {
        id = "raid",
        label = "团",
        tip = "团队 (/ra，战场/随机本自动切 /i)",
        color = { 1.00, 0.50, 0.00 },
        onClick = function()
            if isInInstanceGroup() then
                NS.OpenChatChannel("/i ", "INSTANCE_CHAT")
            else
                NS.OpenChatChannel("/ra ", "RAID")
            end
        end,
    },
    {
        id = "guild",
        label = "会",
        tip = "公会 (/g)",
        color = { 0.25, 1.00, 0.25 },
        onClick = function() NS.OpenChatChannel("/g ", "GUILD") end,
    },
    {
        id = "general",
        label = "综",
        tip = "综合频道",
        color = { 1.00, 0.75, 0.75 },
        onClick = function()
            local id = findNamedChannelId({ GENERAL or "综合", "综合", "General" })
            if id then
                NS.OpenChatChannel("/" .. id .. " ", "CHANNEL", id)
            elseif NS.say then
                NS.say("当前区域未加入综合频道。")
            end
        end,
    },
    {
        id = "trade",
        label = "交",
        tip = "交易频道",
        color = { 1.00, 0.72, 0.44 },
        onClick = function()
            local id = findNamedChannelId({ TRADE or "交易", "交易", "Trade" })
            if id then
                NS.OpenChatChannel("/" .. id .. " ", "CHANNEL", id)
            elseif NS.say then
                NS.say("当前区域未加入交易频道（需在主城）。")
            end
        end,
    },
    {
        id = "world",
        label = "世",
        tip = "大脚世界频道（左键发言，右键加入/检查）",
        color = { 1.00, 0.82, 0.15 },
        onClick = function(mouseButton)
            if mouseButton == "RightButton" then
                if NS.ensureJoined then NS.ensureJoined(true) end
                return
            end
            local id = NS.getChannelId and NS.getChannelId() or nil
            if id and id > 0 then
                NS.OpenChatChannel("/" .. id .. " ", "CHANNEL", id)
            elseif NS.ensureJoined then
                NS.ensureJoined(true)
            end
        end,
    },
}

local barFrame = nil

local function ensureDB()
    if type(BigFootWorldJoinDB) ~= "table" then
        BigFootWorldJoinDB = {}
    end
    return BigFootWorldJoinDB
end

local function applyBarPosition(bar)
    if not bar then return end
    if bar.ClearAllPoints then bar:ClearAllPoints() end
    local db = ensureDB()
    local pos = db.barPos
    local parent = (NS.publicValue and NS.publicValue(UIParent)) or UIParent
    if type(pos) == "table" and type(pos.x) == "number" and type(pos.y) == "number" then
        bar:SetPoint(pos.point or "BOTTOMLEFT", parent, pos.relPoint or "BOTTOMLEFT", pos.x, pos.y)
        return
    end
    local anchor = (NS.publicValue and NS.publicValue(DEFAULT_CHAT_FRAME)) or DEFAULT_CHAT_FRAME
    if anchor then
        bar:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -34)
    elseif parent then
        bar:SetPoint("BOTTOMLEFT", parent, "BOTTOMLEFT", 24, 120)
    end
end

local function saveBarPosition(bar)
    if not bar or type(bar.GetPoint) ~= "function" then return end
    local ok, point, _, relPoint, x, y = pcall(bar.GetPoint, bar, 1)
    point = ok and (NS.publicValue and NS.publicValue(point) or point) or nil
    relPoint = ok and (NS.publicValue and NS.publicValue(relPoint) or relPoint) or nil
    x = ok and (NS.publicValue and NS.publicValue(x) or x) or nil
    y = ok and (NS.publicValue and NS.publicValue(y) or y) or nil
    if type(x) == "number" and type(y) == "number"
        and x == x and y == y and math.abs(x) < math.huge and math.abs(y) < math.huge then
        local db = ensureDB()
        db.barPos = {
            point = type(point) == "string" and point or "BOTTOMLEFT",
            relPoint = type(relPoint) == "string" and relPoint or "BOTTOMLEFT",
            x = math.floor(x + 0.5),
            y = math.floor(y + 0.5),
        }
    end
end

local function addToolButton(bar, x, size, iconPath, fallbackText, textColor, tipText, onClick)
    local btn = CreateFrame("Button", nil, bar)
    btn:SetSize(size, size)
    btn:SetPoint("LEFT", bar, "LEFT", x, 0)
    if btn.RegisterForClicks then btn:RegisterForClicks("LeftButtonUp", "RightButtonUp") end
    if btn.RegisterForDrag then btn:RegisterForDrag("LeftButton") end

    if btn.CreateTexture then
        local bg = btn:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints()
        if bg.SetColorTexture then bg:SetColorTexture(0.08, 0.10, 0.14, 0.85) end
        local hl = btn:CreateTexture(nil, "HIGHLIGHT")
        hl:SetAllPoints()
        if hl.SetColorTexture then hl:SetColorTexture(1, 1, 1, 0.22) end
        if iconPath then
            local icon = btn:CreateTexture(nil, "ARTWORK")
            icon:SetPoint("TOPLEFT", btn, "TOPLEFT", 2, -2)
            icon:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", -2, 2)
            if icon.SetTexture then icon:SetTexture(iconPath) end
        end
    end

    if not iconPath and btn.CreateFontString then
        local fs = btn:CreateFontString(nil, "OVERLAY")
        if fs.SetFont then pcall(fs.SetFont, fs, FONT_PATH, 12, "OUTLINE") end
        fs:SetPoint("CENTER", btn, "CENTER", 0, 0)
        fs:SetText(fallbackText)
        if textColor and type(fs.SetTextColor) == "function" then
            fs:SetTextColor(textColor[1], textColor[2], textColor[3])
        end
        btn.label = fs
    end

    btn:SetScript("OnClick", function(self, mouseButton)
        onClick(self, mouseButton)
    end)
    btn:SetScript("OnDragStart", function()
        if type(IsShiftKeyDown) == "function" and IsShiftKeyDown() and bar.StartMoving then
            bar._dragging = true
            bar:StartMoving()
        end
    end)
    btn:SetScript("OnDragStop", function()
        if bar._dragging and bar.StopMovingOrSizing then
            bar._dragging = false
            bar:StopMovingOrSizing()
            saveBarPosition(bar)
        end
    end)
    btn:SetScript("OnEnter", function(self)
        local tip = NS.publicValue and NS.publicValue(GameTooltip) or GameTooltip
        if tip and tip.SetOwner and tip.SetText then
            pcall(tip.SetOwner, tip, self, "ANCHOR_TOP")
            pcall(tip.SetText, tip, tipText, 1, 1, 1)
            if tip.AddLine then
                pcall(tip.AddLine, tip, "按住 Shift + 左键可拖动频道条", 0.7, 0.7, 0.7)
            end
            if tip.Show then pcall(tip.Show, tip) end
        end
    end)
    btn:SetScript("OnLeave", function()
        local tip = NS.publicValue and NS.publicValue(GameTooltip) or GameTooltip
        if tip and tip.Hide then pcall(tip.Hide, tip) end
    end)
    return btn
end

function NS.InitChatBar()
    if barFrame or type(CreateFrame) ~= "function" then
        return barFrame
    end
    local parent = (NS.publicValue and NS.publicValue(UIParent)) or UIParent
    local btnW, btnH, gap, pad = 22, 22, 3, 4
    local divider = 6
    local totalWidth = pad * 2
        + #CHANNEL_BUTTONS * btnW + (#CHANNEL_BUTTONS - 1) * gap
        + divider
        + 2 * btnW + gap

    local bar = CreateFrame("Frame", "BigFootWorldJoinChatBar", parent)
    bar:SetSize(totalWidth, btnH + 4)
    if bar.SetFrameStrata then bar:SetFrameStrata("MEDIUM") end
    if bar.SetClampedToScreen then bar:SetClampedToScreen(true) end
    if bar.SetMovable then bar:SetMovable(true) end
    if bar.EnableMouse then bar:EnableMouse(true) end
    if bar.RegisterForDrag then bar:RegisterForDrag("LeftButton") end

    if bar.CreateTexture then
        local bg = bar:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints()
        if bg.SetColorTexture then bg:SetColorTexture(0.03, 0.04, 0.06, 0.72) end
    end

    bar:SetScript("OnDragStart", function(self)
        if type(IsShiftKeyDown) == "function" and IsShiftKeyDown() and self.StartMoving then
            self._dragging = true
            self:StartMoving()
        end
    end)
    bar:SetScript("OnDragStop", function(self)
        if self._dragging and self.StopMovingOrSizing then
            self._dragging = false
            self:StopMovingOrSizing()
            saveBarPosition(self)
        end
    end)

    local x = pad
    bar.buttons = {}
    for _, def in ipairs(CHANNEL_BUTTONS) do
        local btn = addToolButton(bar, x, btnW, nil, def.label, def.color, def.tip, function(_, mouseButton)
            if NS.HideEmotePicker then NS.HideEmotePicker() end
            def.onClick(mouseButton)
        end)
        bar.buttons[def.id] = btn
        x = x + btnW + gap
    end

    x = x - gap + divider
    bar.buttons.roll = addToolButton(bar, x, btnW, TEXTURE_DIR .. "roll_normal", "R", nil, "左键 Roll 点 (1-100)", function()
        if NS.HideEmotePicker then NS.HideEmotePicker() end
        if type(RandomRoll) == "function" then
            pcall(RandomRoll, 1, 100)
        end
    end)
    x = x + btnW + gap

    bar.buttons.emote = addToolButton(bar, x, btnW, TEXTURE_DIR .. "emote_normal", "表", nil, "包子表情面板（按住 Shift 可连续插入）", function(self)
        if NS.ToggleEmotePicker then
            NS.ToggleEmotePicker(self)
        end
    end)

    applyBarPosition(bar)
    local db = ensureDB()
    if db.barHidden then
        bar:Hide()
    else
        bar:Show()
    end

    barFrame = bar
    NS.chatBar = bar
    return bar
end

function NS.ToggleChatBar()
    local bar = NS.InitChatBar()
    if not bar then return end
    local db = ensureDB()
    if bar:IsShown() then
        bar:Hide()
        if NS.HideEmotePicker then NS.HideEmotePicker() end
        db.barHidden = true
        if NS.say then NS.say("已隐藏聊天快捷条，输入 /bfworld bar 可重新显示。") end
    else
        bar:Show()
        db.barHidden = false
        if NS.say then NS.say("已显示聊天快捷条。") end
    end
end

function NS.ResetChatBar()
    local db = ensureDB()
    db.barPos = nil
    db.barHidden = false
    local bar = NS.InitChatBar()
    if bar then
        applyBarPosition(bar)
        bar:Show()
    end
    if NS.say then NS.say("已重置聊天快捷条位置。") end
end
