local addonName, NS = ...

local EMOTE_DIR = "Interface\\AddOns\\" .. (addonName or "BigFootWorldJoin") .. "\\Textures\\Emote\\"
local TARGET_DIR = "Interface\\TargetingFrame\\UI-RaidTargetingIcon_"

local RAID_ICONS = {
    { file = TARGET_DIR .. "1", label = "星形", aliases = { "rt1", "star", "星形", "星星" } },
    { file = TARGET_DIR .. "2", label = "圆形", aliases = { "rt2", "circle", "圆形", "大饼" } },
    { file = TARGET_DIR .. "3", label = "菱形", aliases = { "rt3", "diamond", "菱形", "紫菱" } },
    { file = TARGET_DIR .. "4", label = "三角", aliases = { "rt4", "triangle", "三角", "绿三角" } },
    { file = TARGET_DIR .. "5", label = "月亮", aliases = { "rt5", "moon", "月亮" } },
    { file = TARGET_DIR .. "6", label = "方块", aliases = { "rt6", "square", "方块", "蓝方块" } },
    { file = TARGET_DIR .. "7", label = "十字", aliases = { "rt7", "cross", "十字", "红叉" } },
    { file = TARGET_DIR .. "8", label = "骷髅", aliases = { "rt8", "skull", "骷髅" } },
}

-- Standard 52 BigFoot Baozi emotes (exact filenames match Textures/Emote/*.tga).
local BAOZI_EMOTES = {
    { key = "Angel",      file = "angel",      label = "天使" },
    { key = "Angry",      file = "angry",      label = "生气" },
    { key = "Biglaugh",   file = "biglaugh",   label = "大笑" },
    { key = "Clap",       file = "clap",       label = "鼓掌" },
    { key = "Cool",       file = "cool",       label = "酷" },
    { key = "Cry",        file = "cry",        label = "哭" },
    { key = "Cute",       file = "cutie",      label = "可爱" },
    { key = "Despise",    file = "despise",    label = "鄙视" },
    { key = "Dreamsmile", file = "dreamsmile", label = "美梦" },
    { key = "Embarras",   file = "embarrass",  label = "尴尬" },
    { key = "Evil",       file = "evil",       label = "邪恶" },
    { key = "Excited",    file = "excited",    label = "兴奋" },
    { key = "Faint",      file = "faint",      label = "晕" },
    { key = "Fight",      file = "fight",      label = "打架" },
    { key = "Flu",        file = "flu",        label = "流感" },
    { key = "Freeze",     file = "freeze",     label = "呆" },
    { key = "Frown",      file = "frown",      label = "皱眉" },
    { key = "Greet",      file = "greet",      label = "致敬" },
    { key = "Grimace",    file = "grimace",    label = "鬼脸" },
    { key = "Growl",      file = "growl",      label = "龇牙" },
    { key = "Happy",      file = "happy",      label = "开心" },
    { key = "Heart",      file = "heart",      label = "心" },
    { key = "Horror",     file = "horror",     label = "恐惧" },
    { key = "Ill",        file = "ill",        label = "生病" },
    { key = "Innocent",   file = "Innocent",   label = "无辜" },
    { key = "Kongfu",     file = "kongfu",     label = "功夫" },
    { key = "Love",       file = "love",       label = "花痴" },
    { key = "Mail",       file = "mail",       label = "邮件" },
    { key = "Makeup",     file = "makeup",     label = "化妆" },
    { key = "Mario",      file = "mario",      label = "马里奥" },
    { key = "Meditate",   file = "meditate",   label = "沉思" },
    { key = "Miserable",  file = "miserable",  label = "可怜" },
    { key = "Okay",       file = "okay",       label = "好" },
    { key = "Pretty",     file = "pretty",     label = "漂亮" },
    { key = "Puke",       file = "puke",       label = "吐" },
    { key = "Shake",      file = "shake",      label = "握手" },
    { key = "Shout",      file = "shout",      label = "喊" },
    { key = "Silent",     file = "shuuuu",     label = "闭嘴" },
    { key = "Shy",        file = "shy",        label = "害羞" },
    { key = "Sleep",      file = "sleep",      label = "睡觉" },
    { key = "Smile",      file = "smile",      label = "微笑" },
    { key = "Suprise",    file = "suprise",    label = "吃惊" },
    { key = "Surrender",  file = "surrender",  label = "失败" },
    { key = "Sweat",      file = "sweat",      label = "流汗" },
    { key = "Tear",       file = "tear",       label = "流泪" },
    { key = "Tears",      file = "tears",      label = "悲剧" },
    { key = "Think",      file = "think",      label = "想" },
    { key = "Titter",     file = "Titter",     label = "偷笑" },
    { key = "Ugly",       file = "ugly",       label = "猥琐" },
    { key = "Victory",    file = "victory",    label = "胜利" },
    { key = "Volunteer",  file = "volunteer",  label = "雷锋" },
    { key = "Wronged",    file = "wronged",    label = "委屈" },
}

local EMOTE_ITEMS = {}
local KEY_TO_TEXTURE = {}

local function registerKey(key, textureMarkup)
    if type(key) ~= "string" or key == "" then
        return
    end
    KEY_TO_TEXTURE[key] = textureMarkup
    local lower = key:lower()
    if lower ~= key and not KEY_TO_TEXTURE[lower] then
        KEY_TO_TEXTURE[lower] = textureMarkup
    end
end

for _, info in ipairs(RAID_ICONS) do
    local markup = "|T" .. info.file .. ":0|t"
    EMOTE_ITEMS[#EMOTE_ITEMS + 1] = {
        texture = info.file,
        label = info.label,
        token = "{" .. info.label .. "}",
    }
    registerKey(info.label, markup)
    for _, alias in ipairs(info.aliases) do
        registerKey(alias, markup)
    end
end

for _, info in ipairs(BAOZI_EMOTES) do
    local path = EMOTE_DIR .. info.file
    local markup = "|T" .. path .. ":0|t"
    EMOTE_ITEMS[#EMOTE_ITEMS + 1] = {
        texture = path,
        label = info.label,
        token = "{" .. info.label .. "}",
    }
    registerKey(info.label, markup)
    registerKey(info.key, markup)
    registerKey(info.file, markup)
end

NS.EMOTE_ITEMS = EMOTE_ITEMS
NS.KEY_TO_TEXTURE = KEY_TO_TEXTURE

local function replaceToken(inner)
    return KEY_TO_TEXTURE[inner] or KEY_TO_TEXTURE[inner:lower()]
end

function NS.ReplaceEmotes(msg)
    if (NS.isSecret and NS.isSecret(msg)) or type(msg) ~= "string" then
        return msg
    end
    if not msg:find("{", 1, true) then
        return msg
    end
    local ok, replaced = pcall(string.gsub, msg, "{([^{}]+)}", replaceToken)
    if ok and type(replaced) == "string" then
        return replaced
    end
    return msg
end

-- Display-only incoming chat emote renderer (never blocks or filters messages,
-- never hooks SendChatMessage, strictly secret-value safe for Forever 16001).
local function emoteMessageFilter(_, _, msg, ...)
    if (NS.isSecret and NS.isSecret(msg)) or type(msg) ~= "string" then
        return false, msg, ...
    end
    if not msg:find("{", 1, true) then
        return false, msg, ...
    end
    local ok, replaced = pcall(string.gsub, msg, "{([^{}]+)}", replaceToken)
    if ok and type(replaced) == "string" then
        return false, replaced, ...
    end
    return false, msg, ...
end

local EMOTE_EVENTS = {
    "CHAT_MSG_CHANNEL",
    "CHAT_MSG_COMMUNITIES_CHANNEL",
    "CHAT_MSG_SAY",
    "CHAT_MSG_YELL",
    "CHAT_MSG_PARTY",
    "CHAT_MSG_PARTY_LEADER",
    "CHAT_MSG_RAID",
    "CHAT_MSG_RAID_LEADER",
    "CHAT_MSG_RAID_WARNING",
    "CHAT_MSG_INSTANCE_CHAT",
    "CHAT_MSG_INSTANCE_CHAT_LEADER",
    "CHAT_MSG_GUILD",
    "CHAT_MSG_OFFICER",
    "CHAT_MSG_WHISPER",
    "CHAT_MSG_WHISPER_INFORM",
    "CHAT_MSG_BN_WHISPER",
    "CHAT_MSG_BN_WHISPER_INFORM",
    "CHAT_MSG_EMOTE",
}

local function installEmoteFilters()
    local util = NS.publicValue and NS.publicValue(ChatFrameUtil) or ChatFrameUtil
    local addFilter = (type(util) == "table" and type(util.AddMessageEventFilter) == "function" and util.AddMessageEventFilter)
        or (type(ChatFrame_AddMessageEventFilter) == "function" and ChatFrame_AddMessageEventFilter)
    if type(addFilter) ~= "function" then
        return false
    end
    for _, eventName in ipairs(EMOTE_EVENTS) do
        pcall(addFilter, eventName, emoteMessageFilter)
    end
    return true
end

installEmoteFilters()
NS.EmoteMessageFilter = emoteMessageFilter

local pickerFrame = nil

local function buildEmotePicker()
    if pickerFrame or type(CreateFrame) ~= "function" then
        return pickerFrame
    end
    local parent = (NS.publicValue and NS.publicValue(UIParent)) or UIParent
    local cols = 10
    local rows = math.ceil(#EMOTE_ITEMS / cols)
    local iconSize = 24
    local gap = 4
    local pad = 8
    local width = pad * 2 + cols * iconSize + (cols - 1) * gap
    local height = pad * 2 + rows * iconSize + (rows - 1) * gap

    local panel = CreateFrame("Frame", "BigFootWorldJoinEmotePicker", parent)
    panel:SetSize(width, height)
    if panel.SetFrameStrata then panel:SetFrameStrata("DIALOG") end
    if panel.SetClampedToScreen then panel:SetClampedToScreen(true) end
    if panel.EnableMouse then panel:EnableMouse(true) end
    panel:Hide()

    if panel.CreateTexture then
        local bg = panel:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints()
        if bg.SetColorTexture then
            bg:SetColorTexture(0.05, 0.06, 0.09, 0.92)
        end
        local function addEdge(p1, p2, w, h)
            local edge = panel:CreateTexture(nil, "BORDER")
            edge:SetPoint(p1, panel, p1, 0, 0)
            edge:SetPoint(p2, panel, p2, 0, 0)
            if w then edge:SetWidth(w) end
            if h then edge:SetHeight(h) end
            if edge.SetColorTexture then
                edge:SetColorTexture(0.35, 0.42, 0.52, 0.85)
            end
        end
        addEdge("TOPLEFT", "TOPRIGHT", nil, 1)
        addEdge("BOTTOMLEFT", "BOTTOMRIGHT", nil, 1)
        addEdge("TOPLEFT", "BOTTOMLEFT", 1, nil)
        addEdge("TOPRIGHT", "BOTTOMRIGHT", 1, nil)
    end

    if type(UISpecialFrames) == "table" then
        local exists = false
        for i = 1, #UISpecialFrames do
            if UISpecialFrames[i] == "BigFootWorldJoinEmotePicker" then
                exists = true
                break
            end
        end
        if not exists then
            UISpecialFrames[#UISpecialFrames + 1] = "BigFootWorldJoinEmotePicker"
        end
    end

    for index, item in ipairs(EMOTE_ITEMS) do
        local col = (index - 1) % cols
        local row = math.floor((index - 1) / cols)
        local btn = CreateFrame("Button", nil, panel)
        btn:SetSize(iconSize, iconSize)
        btn:SetPoint("TOPLEFT", panel, "TOPLEFT", pad + col * (iconSize + gap), -(pad + row * (iconSize + gap)))
        if btn.CreateTexture then
            local tex = btn:CreateTexture(nil, "ARTWORK")
            tex:SetAllPoints()
            if tex.SetTexture then tex:SetTexture(item.texture) end
            local hl = btn:CreateTexture(nil, "HIGHLIGHT")
            hl:SetAllPoints()
            if hl.SetColorTexture then
                hl:SetColorTexture(1, 0.88, 0.35, 0.30)
            end
        end
        btn:SetScript("OnClick", function()
            if type(NS.InsertChatText) == "function" then
                NS.InsertChatText(item.token)
            end
            local keepOpen = type(IsShiftKeyDown) == "function" and IsShiftKeyDown()
            if not keepOpen then
                panel:Hide()
            end
        end)
        btn:SetScript("OnEnter", function(self)
            local tip = NS.publicValue and NS.publicValue(GameTooltip) or GameTooltip
            if tip and tip.SetOwner and tip.SetText then
                pcall(tip.SetOwner, tip, self, "ANCHOR_TOP")
                pcall(tip.SetText, tip, item.label .. "  " .. item.token, 1, 0.92, 0.55)
                if tip.Show then pcall(tip.Show, tip) end
            end
        end)
        btn:SetScript("OnLeave", function()
            local tip = NS.publicValue and NS.publicValue(GameTooltip) or GameTooltip
            if tip and tip.Hide then pcall(tip.Hide, tip) end
        end)
    end

    pickerFrame = panel
    return panel
end

function NS.ToggleEmotePicker(anchor)
    local panel = buildEmotePicker()
    if not panel then
        return
    end
    if panel:IsShown() then
        panel:Hide()
        return
    end
    if panel.ClearAllPoints then
        panel:ClearAllPoints()
    end
    if anchor then
        panel:SetPoint("BOTTOMLEFT", anchor, "TOPLEFT", 0, 6)
    else
        local parent = (NS.publicValue and NS.publicValue(UIParent)) or UIParent
        panel:SetPoint("CENTER", parent, "CENTER", 0, 0)
    end
    panel:Show()
end

function NS.HideEmotePicker()
    if pickerFrame and pickerFrame:IsShown() then
        pickerFrame:Hide()
    end
end
