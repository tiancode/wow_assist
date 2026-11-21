local addonName, A = ...
local Secret = A.Secret
local legend, previewRoot, helpPanel
local refreshPending, bindingRetry, lastError = false, nil, nil
local events = CreateFrame("Frame")
A.events = events
A.resolvedBindings = {}
A.initialized = false
A.tickCount = 0

local LEGACY_CHAR_KEYS = { "healingEstimate", "economy", "healingRanks", "bonusHealing", "recentCasts", "spells" }
local SETUP_CVARS = {
    { "enableMouseoverCast", "1" }, { "mouseoverCastKey", "NONE" },
    { "raidFramesDisplayClassColor", "1" }, { "raidFramesDisplayPowerBars", "1" },
    { "raidFramesDisplayIncomingHeals", "1" }, { "raidFramesDisplayAggroHighlight", "1" },
    { "raidFramesHealthText", "perc" },
}

local function Say(text)
    print("|cff56e0c3奶妈助手|r " .. text)
end
A.Say = Say

local function Safe(callback, ...)
    local ok, message = pcall(callback, ...)
    if not ok then
        message = tostring(message)
        NaiMaAssistDB = NaiMaAssistDB or {}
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
A.Safe = Safe

function A.NextRetry(previous)
    -- The existing 0.4-second ticker retries after 1, 2, 4, 8, then 16 ticks.
    local delay = previous and math.min(previous.delay * 2, 16) or 1
    return { delay = delay, due = A.tickCount + delay }
end

function A.CreateText(parent, size, color)
    local text = parent:CreateFontString(nil, "OVERLAY")
    text:SetFont(A.FONT, size, "OUTLINE")
    text:SetJustifyH("LEFT")
    if color then text:SetTextColor(unpack(color)) end
    return text
end

function A.CreateBackdrop(frame, alpha)
    local texture = frame:CreateTexture(nil, "BACKGROUND")
    texture:SetAllPoints()
    texture:SetColorTexture(0.035, 0.06, 0.08, alpha or 0.72)
    return texture
end

function A.CreateButton(parent, width, label, x, y, action, safe)
    local button = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    button:SetSize(width, 24)
    button:SetPoint("BOTTOMLEFT", x, y)
    button:SetText(label)
    button:SetScript("OnClick", function() (safe or Safe)(action) end)
    return button
end

local function SpellName(id)
    if C_Spell and C_Spell.GetSpellName then return C_Spell.GetSpellName(id) end
    if GetSpellInfo then return GetSpellInfo(id) end
end

local function ReadSpellbook()
    local book = {}
    if C_SpellBook and C_SpellBook.GetNumSpellBookSkillLines then
        local bank = Enum.SpellBookSpellBank.Player
        local spellType = Enum and Enum.SpellBookItemType and Enum.SpellBookItemType.Spell
        for tab = 1, C_SpellBook.GetNumSpellBookSkillLines() do
            local info = C_SpellBook.GetSpellBookSkillLineInfo(tab)
            if info then
                for index = info.itemIndexOffset + 1, info.itemIndexOffset + info.numSpellBookItems do
                    local item = C_SpellBook.GetSpellBookItemInfo(index, bank)
                    if item and (not spellType or item.itemType == spellType) and not item.isPassive and not item.isOffSpec then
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

local function UpdateLegend(bindings)
    local lines = {}
    for _, binding in ipairs(bindings) do
        local color = binding.available and "|cfff2f7f5" or "|cff8e9aa8"
        lines[#lines + 1] = "|cff56e0c3" .. binding.key .. "|r   " .. color .. A.BindingLabel(binding) .. "|r"
    end
    legend:SetText(table.concat(lines, "\n"))
end

local function SetBindingAttribute(card, key, value)
    local current = card:GetAttribute(key)
    if Secret(current) or current ~= value then card:SetAttribute(key, value) end
end

local function RefreshBindings()
    if not A.initialized then return end
    refreshPending = true
    if InCombatLockdown() then return end
    local _, class = UnitClass("player")
    local bindings = A.ResolveBindings(class, ReadSpellbook(), SpellName)
    local changed = false
    for index, binding in ipairs(bindings) do
        local previous = A.resolvedBindings[index]
        if not previous or previous.needsApply or previous.available ~= binding.available or previous.spell ~= binding.spell then
            -- Keep every touched shortcut dirty until the whole set is committed.
            if previous then previous.needsApply = true end
            local typeKey = binding.modifier .. "type" .. binding.button
            local macroKey = binding.modifier .. "macrotext" .. binding.button
            for _, card in ipairs(A.cards) do
                local macro = A.MakeMacro(card.unit, binding)
                SetBindingAttribute(card, typeKey, macro and "macro" or "none")
                SetBindingAttribute(card, macroKey, macro)
            end
            changed = true
        end
    end
    if changed then UpdateLegend(bindings) end
    A.resolvedBindings = bindings
    refreshPending = false
end

local function TryBindings(retry)
    if Safe(RefreshBindings) then bindingRetry = nil
    else bindingRetry = A.NextRetry(retry) end
end

local function Setup()
    if InCombatLockdown() then Say("请脱战后再进行一键设置。"); return end
    local saved = NaiMaAssistCharDB.cvars or {}
    NaiMaAssistCharDB.cvars = saved
    local get = C_CVar and C_CVar.GetCVar or GetCVar
    local set = C_CVar and C_CVar.SetCVar or SetCVar
    local count = 0
    for _, item in ipairs(SETUP_CVARS) do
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

local function ApplyHelpVisibility()
    if not helpPanel then return end
    local shown = NaiMaAssistCharDB.expanded and not InCombatLockdown() and not IsInRaid()
    helpPanel:SetShown(shown and true or false)
end

local function ToggleHelp()
    if not A.initialized or InCombatLockdown() or IsInRaid() then return end
    NaiMaAssistCharDB.expanded = not NaiMaAssistCharDB.expanded
    previewRoot:Hide()
    ApplyHelpVisibility()
end

local function TogglePreview()
    if InCombatLockdown() then Say("请脱战后再练习。"); return end
    if not A.initialized or not previewRoot then return end
    if previewRoot:IsShown() then
        previewRoot:Hide()
    else
        NaiMaAssistCharDB.expanded = false
        ApplyHelpVisibility()
        previewRoot:Begin(A.resolvedBindings)
    end
end

local function BuildHelpPanel()
    -- The help panel uses normal Show/Hide during combat, outside the secure frame hierarchy.
    helpPanel = CreateFrame("Frame", "NaiMaAssistHelp", UIParent)
    helpPanel:SetSize(264, 298)
    helpPanel:SetPoint("TOPLEFT", A.anchor, "TOPRIGHT", 10, 0)
    helpPanel:SetClampedToScreen(true)
    helpPanel:SetFrameStrata("DIALOG")
    A.CreateBackdrop(helpPanel)
    legend = A.CreateText(helpPanel, 12)
    legend:SetPoint("TOPLEFT", 10, -11)
    legend:SetSpacing(5)
    local coach = A.CreateText(helpPanel, 11, { 0.88, 0.85, 0.72 })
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
    A.CreateButton(helpPanel, 120, "一键设置", 8, 35, Setup)
    A.CreateButton(helpPanel, 120, "恢复设置", 136, 35, Undo)
    A.CreateButton(helpPanel, 120, "按键练习", 8, 7, TogglePreview)
    A.CreateButton(helpPanel, 120, "关闭说明", 136, 7, ToggleHelp)
end

local function BuildUI()
    if InCombatLockdown() then refreshPending = true; return end
    A.BuildHealthCurve()
    A.BuildFrames()
    BuildHelpPanel()
    previewRoot = A.CreateTrainer(A.anchor, Safe)
    ApplyHelpVisibility()
    A.Place()
    A.initialized = true
end

local function PrintBindings()
    local labels = {}
    for _, binding in ipairs(A.resolvedBindings) do
        labels[#labels + 1] = binding.key .. " " .. A.BindingLabel(binding)
    end
    if #labels > 0 then Say(table.concat(labels, "，")) end
end

local function Status(quiet)
    local className, class = UnitClass("player")
    local diagnostics = {
        version = A.version, class = class, level = UnitLevel("player"), cards = #A.cards,
        initialized = A.initialized, auraCards = 0, predictionCards = 0, errors = #(NaiMaAssistDB.errors or {}),
        compact = not NaiMaAssistCharDB.expanded, locked = NaiMaAssistCharDB.locked,
        framesOnly = true, trainingLessons = #A.TrainingLessons(A.resolvedBindings),
        healingHints = false,
    }
    for _, card in ipairs(A.cards) do
        if card.auras then diagnostics.auraCards = diagnostics.auraCards + 1 end
        if card.calculator then diagnostics.predictionCards = diagnostics.predictionCards + 1 end
    end
    NaiMaAssistCharDB.diagnostics = diagnostics
    if quiet then return end
    Say(A.version .. " · " .. (className or "") .. " " .. UnitLevel("player") .. "级；框架 " .. #A.cards .. "；错误 " .. #(NaiMaAssistDB.errors or {}))
    PrintBindings()
    for _, message in ipairs(NaiMaAssistDB.errors or {}) do Say(message) end
end

local function PrintCommandHelp()
    Say("/naima help 列出命令，单人或小队脱战时还会切换说明面板。脱战后用 /naima test 打开或关闭按键练习。/nm 可代替 /naima。")
    Say("/naima lock 锁定位置，/naima unlock 显示拖动条。/naima scale 1.2 调整缩放，/naima reset 恢复默认位置和缩放。")
    Say("/naima setup 一键设置，/naima undo 恢复设置，/naima status 查看按键和插件状态。")
end

local function AdjustLayout(reset, value)
    if InCombatLockdown() then Say("请脱战后再调整界面。"); return end
    A.FinishDrag()
    if reset then
        NaiMaAssistCharDB.position = nil
        NaiMaAssistCharDB.scale = 1
    else
        local scale = tonumber(value)
        if not (scale and scale >= 0.7 and scale <= 1.6) then Say("用法：/naima scale 1.2（范围 0.7～1.6）"); return end
        NaiMaAssistCharDB.scale = scale
    end
    if A.initialized then A.Place() end
end

local slashCommands = {
    setup = function() Safe(Setup) end,
    undo = function() Safe(Undo) end,
    test = function() Safe(TogglePreview) end,
    help = function() PrintCommandHelp(); Safe(ToggleHelp) end,
    lock = function() Safe(A.SetLocked, true) end,
    unlock = function() Safe(A.SetLocked, false) end,
    status = function() Safe(Status) end,
    reset = function() Safe(AdjustLayout, true) end,
    scale = function(value) Safe(AdjustLayout, false, value) end,
}

SLASH_NAIMAASSIST1 = "/naima"
SLASH_NAIMAASSIST2 = "/nm"
SlashCmdList.NAIMAASSIST = function(message)
    local cmd, value = message:match("^%s*(%S*)%s*(.-)%s*$")
    local action = slashCommands[cmd]
    if action then
        action(value)
    else
        Say("点血条任意位置施法。脱战后可拖动上方小条调整位置，点「锁定」收起小条。")
        PrintBindings()
        PrintCommandHelp()
    end
end

local function OnReady(isLogin)
    if A.initialized then Safe(A.FinishDrag) else Safe(BuildUI) end
    if not A.initialized then return end
    if isLogin or refreshPending then TryBindings() end
    A.RequestLayout()
    Safe(A.RefreshCards)
    ApplyHelpVisibility()
    if isLogin then
        Say(A.version .. " 已就绪。输入 /naima help 查看说明。")
        Safe(Status, true)
    end
end

local function OnSpellsChanged()
    if A.initialized then TryBindings() end
end

local function OnDisplayChanged()
    if A.initialized then A.OnDisplayChanged() end
end

local function OnGroupChanged(isRoster)
    if not A.initialized then return end
    A.RequestLayout()
    Safe(A.RefreshCards, isRoster)
    ApplyHelpVisibility()
end

local eventHandlers = {
    ADDON_LOADED = function(loaded)
        if loaded ~= addonName then return end
        NaiMaAssistDB = NaiMaAssistDB or {}
        NaiMaAssistCharDB = NaiMaAssistCharDB or {}
        if not NaiMaAssistCharDB.framesOnly then
            NaiMaAssistCharDB.expanded = false
            NaiMaAssistCharDB.framesOnly = true
        end
        if NaiMaAssistCharDB.locked == nil then NaiMaAssistCharDB.locked = false end
        if NaiMaAssistCharDB.expanded == nil then NaiMaAssistCharDB.expanded = false end
        for _, key in ipairs(LEGACY_CHAR_KEYS) do NaiMaAssistCharDB[key] = nil end
        NaiMaAssistDB.previousErrors = NaiMaAssistDB.errors
        NaiMaAssistDB.errors = {}
    end,
    PLAYER_LOGIN = function() OnReady(true) end,
    PLAYER_REGEN_ENABLED = function() OnReady(false) end,
    PLAYER_REGEN_DISABLED = function()
        Safe(A.FinishDrag)
        if previewRoot then previewRoot:Hide() end
        ApplyHelpVisibility()
        GameTooltip:Hide()
    end,
    SPELLS_CHANGED = OnSpellsChanged,
    PLAYER_LEVEL_UP = OnSpellsChanged,
    PLAYER_TALENT_UPDATE = OnSpellsChanged,
    PLAYER_LOGOUT = function()
        if A.initialized then Safe(Status, true) end
    end,
    PLAYER_ROLES_ASSIGNED = function()
        if not A.initialized then return end
        A.RequestLayout()
        A.UpdateVisibleCards(A.UpdateRole)
        ApplyHelpVisibility()
    end,
    DISPLAY_SIZE_CHANGED = OnDisplayChanged,
    UI_SCALE_CHANGED = OnDisplayChanged,
    GROUP_ROSTER_UPDATE = function() OnGroupChanged(true) end,
    PLAYER_ENTERING_WORLD = function() OnGroupChanged(false) end,
}

events:SetScript("OnEvent", function(_, event, unitOrAddon)
    local update = A.unitUpdates[event]
    if update then
        local card = A.initialized and A.VisibleCard(unitOrAddon)
        if card then Safe(update, card) end
        return
    end
    local handler = eventHandlers[event]
    if handler then handler(unitOrAddon) end
end)
for event in pairs(A.unitUpdates) do events:RegisterEvent(event) end
for event in pairs(eventHandlers) do events:RegisterEvent(event) end

local function OnTick()
    if not A.initialized then return end
    A.tickCount = A.tickCount + 1
    if refreshPending and not InCombatLockdown() and (not bindingRetry or bindingRetry.due <= A.tickCount) then
        TryBindings(bindingRetry)
    end
    A.RetryPredictions()
    A.TickLayout()
    A.UpdateVisibleCards(A.UpdateRange)
end

C_Timer.NewTicker(0.4, OnTick)
