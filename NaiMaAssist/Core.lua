local addonName, A = ...
local Secret = A.Secret
local legend, coach, previewRoot, helpPanel
local refreshPending, bindingRetry, lastError, lastAurasSecret = false, nil, nil, nil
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
    if C_Spell and C_Spell.GetSpellName then
        local ok, name = pcall(C_Spell.GetSpellName, id)
        if ok then return name end
    end
    if GetSpellInfo then
        local ok, name = pcall(GetSpellInfo, id)
        if ok then return name end
    end
end

local function SpellSubtext(id)
    if C_Spell and C_Spell.GetSpellSubtext then
        local ok, subName = pcall(C_Spell.GetSpellSubtext, id)
        if ok and not Secret(subName) and type(subName) == "string" and subName ~= "" then
            return subName
        end
    end
    if GetSpellSubtext then
        local ok, subName = pcall(GetSpellSubtext, id)
        if ok and not Secret(subName) and type(subName) == "string" and subName ~= "" then
            return subName
        end
    end
    return nil
end

local function IsKnownSpellID(id)
    if IsSpellKnown then
        local ok, known = pcall(IsSpellKnown, id)
        if ok and not Secret(known) then return known and true or false end
    end
    if IsPlayerSpell then
        local ok, known = pcall(IsPlayerSpell, id)
        if ok and not Secret(known) then return known and true or false end
    end
    if C_SpellBook and C_SpellBook.IsSpellKnown then
        local ok, known = pcall(C_SpellBook.IsSpellKnown, id)
        if ok and not Secret(known) then return known and true or false end
    end
    return false
end

local function RecordSpell(book, ranks, name, id, subName)
    if Secret(name) or not name or name == "" or Secret(id) or id == nil then return end
    book[name] = id
    if not Secret(subName) and subName and subName ~= "" then
        local rank = A.ParseSpellRank(subName)
        if rank then
            local list = ranks[name]
            if not list then
                list = {}
                ranks[name] = list
            end
            list[rank] = subName
        end
    end
end

local function SupplementDownranks(book, ranks)
    local rankTables = A.DOWNRANK_SPELL_IDS
    if not rankTables then return end
    for _, definition in ipairs(A.downrankBindings) do
        local rankIDs = rankTables[definition.id]
        if rankIDs then
            local name = SpellName(definition.id)
            if Secret(name) or not name or name == "" then name = definition.name end
            if book[name] == nil and book[definition.name] ~= nil then name = definition.name end
            if book[name] ~= nil then
                local list = ranks[name]
                local template
                if list then
                    for _, existing in pairs(list) do
                        if type(existing) == "string" and existing:find("%d+") then
                            template = existing
                            break
                        end
                    end
                end
                local missing
                for rankIndex, spellID in ipairs(rankIDs) do
                    if not (list and list[rankIndex]) and IsKnownSpellID(spellID) then
                        local subName = SpellSubtext(spellID)
                        local parsedRank = subName and A.ParseSpellRank(subName)
                        if parsedRank then
                            template = template or subName
                            if not list then
                                list = {}
                                ranks[name] = list
                            end
                            list[parsedRank] = subName
                        elseif template then
                            if not list then
                                list = {}
                                ranks[name] = list
                            end
                            list[rankIndex] = (template:gsub("%d+", tostring(rankIndex), 1))
                        else
                            missing = missing or {}
                            missing[#missing + 1] = rankIndex
                        end
                    end
                end
                if missing and template then
                    if not list then
                        list = {}
                        ranks[name] = list
                    end
                    for _, rankIndex in ipairs(missing) do
                        if not list[rankIndex] then
                            list[rankIndex] = (template:gsub("%d+", tostring(rankIndex), 1))
                        end
                    end
                end
            end
        end
    end
end

local function ReadSpellbook()
    local book, ranks = {}, {}
    if C_SpellBook and C_SpellBook.GetNumSpellBookSkillLines then
        local bank = Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player or 0
        local spellType = Enum and Enum.SpellBookItemType and Enum.SpellBookItemType.Spell
        for tab = 1, C_SpellBook.GetNumSpellBookSkillLines() do
            local info = C_SpellBook.GetSpellBookSkillLineInfo(tab)
            if not Secret(info) and info then
                for index = info.itemIndexOffset + 1, info.itemIndexOffset + info.numSpellBookItems do
                    local item = C_SpellBook.GetSpellBookItemInfo(index, bank)
                    if not Secret(item) and item and (not spellType or item.itemType == spellType) and not item.isPassive and not item.isOffSpec then
                        local name, subName
                        if C_SpellBook.GetSpellBookItemName then
                            local ok, itemName, itemSubName = pcall(C_SpellBook.GetSpellBookItemName, index, bank)
                            if ok then name, subName = itemName, itemSubName end
                        end
                        if Secret(name) or name == nil or name == "" then
                            name = item.name
                        end
                        if Secret(subName) or subName == nil or subName == "" then
                            subName = item.subName
                        end
                        RecordSpell(book, ranks, name, item.spellID or item.actionID, subName)
                    end
                end
            end
        end
    elseif GetNumSpellTabs then
        for tab = 1, GetNumSpellTabs() do
            local _, _, offset, count = GetSpellTabInfo(tab)
            for index = offset + 1, offset + count do
                local name, subName = GetSpellBookItemName(index, BOOKTYPE_SPELL)
                local kind, id = GetSpellBookItemInfo(index, BOOKTYPE_SPELL)
                if not Secret(kind) and kind == "SPELL" then
                    RecordSpell(book, ranks, name, id, subName)
                end
            end
        end
    end
    SupplementDownranks(book, ranks)
    return book, ranks
end

local function UpdateHelpPanelHeight()
    if not helpPanel or not legend or not coach then return end
    local height = 368
    if legend.GetStringHeight and coach.GetStringHeight then
        local okL, lh = pcall(legend.GetStringHeight, legend)
        local okC, ch = pcall(coach.GetStringHeight, coach)
        if okL and okC and type(lh) == "number" and type(ch) == "number"
            and not Secret(lh) and not Secret(ch)
            and lh > 0 and lh < 2000 and ch > 0 and ch < 2000 then
            height = math.max(360, math.ceil(11 + lh + 10 + ch + 72))
        end
    end
    helpPanel:SetHeight(height)
end

local function UpdateLegend(bindings)
    local lines = {}
    for _, binding in ipairs(bindings) do
        if not binding.downrankKey or binding.available then
            local color = binding.available and "|cfff2f7f5" or "|cff8e9aa8"
            lines[#lines + 1] = "|cff56e0c3" .. binding.key .. "|r   " .. color .. A.BindingLabel(binding) .. "|r"
        end
    end
    legend:SetText(table.concat(lines, "\n"))
    UpdateHelpPanelHeight()
end

local function SetBindingAttribute(card, key, value)
    local current = card:GetAttribute(key)
    if Secret(current) or current ~= value then card:SetAttribute(key, value) end
end

local function BindingChanged(previous, binding)
    if not previous or previous.needsApply then return true end
    if previous.available ~= binding.available then return true end
    if previous.spell ~= binding.spell then return true end
    if not binding.available then return false end
    return previous.resurrectSpell ~= binding.resurrectSpell
        or previous.rankSubName ~= binding.rankSubName
        or previous.targetRank ~= binding.targetRank
end

local function RefreshBindings()
    refreshPending = true
    if not A.initialized or InCombatLockdown() then return end
    local _, class = UnitClass("player")
    local known, ranks = ReadSpellbook()
    local downranks = NaiMaAssistCharDB and NaiMaAssistCharDB.downranks
    local bindings = A.ResolveBindings(class, known, SpellName, ranks, downranks)
    local changed = false
    for index, binding in ipairs(bindings) do
        local previous = A.resolvedBindings[index]
        if BindingChanged(previous, binding) then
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
    helpPanel:SetSize(264, 368)
    helpPanel:SetPoint("TOPLEFT", A.anchor, "TOPRIGHT", 10, 0)
    helpPanel:SetClampedToScreen(true)
    helpPanel:SetFrameStrata("DIALOG")
    A.CreateBackdrop(helpPanel)
    legend = A.CreateText(helpPanel, 12)
    legend:SetPoint("TOPLEFT", 10, -11)
    legend:SetWidth(244)
    legend:SetSpacing(5)
    coach = A.CreateText(helpPanel, 11, { 0.88, 0.85, 0.72 })
    coach:SetPoint("TOPLEFT", legend, "BOTTOMLEFT", 0, -10)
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
        if not binding.downrankKey or binding.available then
            labels[#labels + 1] = binding.key .. " " .. A.BindingLabel(binding)
        end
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
    Say("/naima rank [wave|chain] [数字|max|reset] 设置 Shift+右/中键 省蓝降级治疗等级。")
    Say("/naima setup 一键设置，/naima undo 恢复设置，/naima status 查看按键和插件状态。")
end

local DOWNRANK_LABELS = {
    wave = "治疗波（Shift + 右键）",
    chain = "治疗链（Shift + 中键）",
}

local function DownrankStatus(key)
    local saved = NaiMaAssistCharDB and NaiMaAssistCharDB.downranks and NaiMaAssistCharDB.downranks[key]
    local text
    if saved == "max" then
        text = "最高级"
    elseif A.IsValidSpellRank(saved) then
        text = saved .. " 级"
    else
        text = A.DEFAULT_DOWNRANKS[key] .. " 级（默认）"
    end
    for _, binding in ipairs(A.resolvedBindings) do
        if binding.downrankKey == key and binding.available and binding.rankSubName then
            text = text .. " → 当前 " .. binding.rankSubName
            break
        end
    end
    return DOWNRANK_LABELS[key] .. "：" .. text
end

local function ApplyDownrankChange(message)
    refreshPending = true
    if A.initialized and not InCombatLockdown() then
        TryBindings()
        Say(message .. "。")
    elseif InCombatLockdown() then
        Say(message .. "（脱战后生效）。")
    else
        Say(message .. "（界面就绪后生效）。")
    end
end

local function ConfigureDownrank(value)
    NaiMaAssistCharDB = NaiMaAssistCharDB or {}
    local target, setting, extra = (value or ""):match("^%s*(%S*)%s*(%S*)%s*(.-)%s*$")
    target = target and target:lower() or ""
    setting = setting and setting:lower() or ""
    if target == "" then
        Say(DownrankStatus("wave") .. "；" .. DownrankStatus("chain"))
        Say("用法：/naima rank [wave|chain] [数字|max|reset]")
        return
    end
    if target == "reset" and setting == "" and extra == "" then
        NaiMaAssistCharDB.downranks = nil
        ApplyDownrankChange("已恢复降级治疗默认设置（治疗波 4 级，治疗链 1 级）")
        return
    end
    if (target == "wave" or target == "chain") and extra == "" then
        if setting == "" then
            Say(DownrankStatus(target))
            Say("用法：/naima rank " .. target .. " [数字|max|reset]")
            return
        end
        if setting == "reset" then
            if NaiMaAssistCharDB.downranks then
                NaiMaAssistCharDB.downranks[target] = nil
                if next(NaiMaAssistCharDB.downranks) == nil then
                    NaiMaAssistCharDB.downranks = nil
                end
            end
            ApplyDownrankChange("已恢复 " .. DOWNRANK_LABELS[target] .. " 为默认 " .. A.DEFAULT_DOWNRANKS[target] .. " 级")
            return
        end
        if setting == "max" then
            NaiMaAssistCharDB.downranks = NaiMaAssistCharDB.downranks or {}
            NaiMaAssistCharDB.downranks[target] = "max"
            ApplyDownrankChange("已将 " .. DOWNRANK_LABELS[target] .. " 设为最高级")
            return
        end
        local num = setting:match("^(%d+)$") and tonumber(setting)
        if A.IsValidSpellRank(num) then
            NaiMaAssistCharDB.downranks = NaiMaAssistCharDB.downranks or {}
            NaiMaAssistCharDB.downranks[target] = num
            ApplyDownrankChange("已将 " .. DOWNRANK_LABELS[target] .. " 设为 " .. num .. " 级")
            return
        end
    end
    Say("用法：/naima rank [wave|chain] [数字|max|reset]")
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
    rank = function(value) Safe(ConfigureDownrank, value) end,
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
    lastAurasSecret = A.AreAurasSecret()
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
    if not isRoster then lastAurasSecret = A.AreAurasSecret() end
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
    UNIT_THREAT_SITUATION_UPDATE = function(unit)
        if not A.initialized or Secret(unit) then return end
        if unit == nil then
            A.UpdateVisibleCards(A.UpdateThreat)
        else
            local card = A.VisibleCard(unit)
            if card then Safe(A.UpdateThreat, card) end
        end
    end,
}

local OPTIONAL_EVENTS = {
    UNIT_THREAT_SITUATION_UPDATE = true,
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
for event in pairs(A.unitUpdates) do
    if OPTIONAL_EVENTS[event] then pcall(events.RegisterEvent, events, event)
    else events:RegisterEvent(event) end
end
for event in pairs(eventHandlers) do
    if OPTIONAL_EVENTS[event] then pcall(events.RegisterEvent, events, event)
    else events:RegisterEvent(event) end
end

local function OnTick()
    if not A.initialized then return end
    A.tickCount = A.tickCount + 1
    if refreshPending and not InCombatLockdown() and (not bindingRetry or bindingRetry.due <= A.tickCount) then
        TryBindings(bindingRetry)
    end
    A.RetryPredictions()
    A.TickLayout()
    A.UpdateVisibleCards(A.UpdateRange)
    A.UpdateVisibleCards(A.UpdateThreat)
    local aurasSecret = A.AreAurasSecret()
    if aurasSecret ~= lastAurasSecret then
        lastAurasSecret = aurasSecret
        A.UpdateVisibleCards(function(card) A.UpdateDispel(card, aurasSecret) end)
    end
end

C_Timer.NewTicker(0.4, OnTick)
