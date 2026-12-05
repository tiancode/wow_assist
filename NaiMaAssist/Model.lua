local addonName, A = ...
local getMetadata = C_AddOns and C_AddOns.GetAddOnMetadata or GetAddOnMetadata
A.version = getMetadata and getMetadata(addonName, "Version") or "?"

A.FONT = STANDARD_TEXT_FONT or "Fonts\\ARKai_T.ttf"
A.WHITE = "Interface\\Buttons\\WHITE8X8"
A.BASE_HEALTH_COLOR = { 0.12, 0.63, 0.43 }
A.CARD_WIDTH, A.CARD_HEIGHT, A.CARD_GAP, A.RAID_PADDING = 132, 52, 4, 2

function A.Secret(value)
    return issecretvalue and issecretvalue(value)
end

local function ShallowCopy(source)
    local copy = {}
    for key, value in pairs(source) do copy[key] = value end
    return copy
end

A.RESURRECT_SPELL = { id = 2008, name = "先祖之魂" }
A.DEFAULT_DOWNRANKS = { wave = 4, chain = 1 }
A.DOWNRANK_SPELL_IDS = {
    [331] = { 331, 332, 547, 913, 939, 959, 8005, 10395, 10396, 25357 },
    [1064] = { 1064, 10622, 10623 },
}

local MAX_SPELL_RANK = 99

function A.IsValidSpellRank(rank)
    return type(rank) == "number"
        and rank >= 1
        and rank <= MAX_SPELL_RANK
        and rank < math.huge
        and rank == math.floor(rank)
end

A.bindings = {
    { key = "左键", modifier = "", button = 1, id = 331, name = "治疗波" },
    { key = "右键", modifier = "", button = 2, id = 8004, name = "次级治疗波" },
    { key = "Shift + 左键", modifier = "shift-", button = 1, id = 1064, name = "治疗链" },
    { key = "Ctrl + 左键", modifier = "ctrl-", button = 1, id = 526, name = "消毒术" },
    { key = "Ctrl + 右键", modifier = "ctrl-", button = 2, id = 2870, name = "祛病术" },
}

-- Avoid Alt modifiers: WoW's default Self Cast Key (ALT) hijacks Alt+click casts onto player.
A.downrankBindings = {
    { key = "Shift + 右键", modifier = "shift-", button = 2, id = 331, name = "治疗波", downrankKey = "wave", defaultRank = 4 },
    { key = "Shift + 中键", modifier = "shift-", button = 3, id = 1064, name = "治疗链", downrankKey = "chain", defaultRank = 1 },
}

function A.ParseSpellRank(subName)
    if A.Secret(subName) or type(subName) ~= "string" then return nil end
    local rank = tonumber(subName:match("(%d+)"))
    if A.IsValidSpellRank(rank) then
        return rank
    end
    return nil
end

function A.SelectSpellRank(spellRanks, targetRank)
    if targetRank == "max" then return nil, "max" end
    if not A.IsValidSpellRank(targetRank) or type(spellRanks) ~= "table" then return nil, targetRank end
    if spellRanks[targetRank] then return spellRanks[targetRank], targetRank end
    local bestBelow, bestAbove
    for rank in pairs(spellRanks) do
        if A.IsValidSpellRank(rank) then
            if rank <= targetRank then
                if not bestBelow or rank > bestBelow then bestBelow = rank end
            else
                if not bestAbove or rank < bestAbove then bestAbove = rank end
            end
        end
    end
    local chosen = bestBelow or bestAbove
    if chosen then return spellRanks[chosen], chosen end
    return nil, targetRank
end

function A.BindingLabel(binding)
    if not binding.available then return binding.spell .. "（未学）" end
    if binding.downrankKey then
        if binding.rankSubName then return binding.spell .. "(" .. binding.rankSubName .. ")" end
        if binding.targetRank == "max" then return binding.spell .. "（最高级）" end
        return binding.spell
    end
    if binding.resurrectSpell then return binding.spell .. " / " .. binding.resurrectSpell end
    return binding.spell
end

local function LookupSpell(known, spellName, id, fallback)
    local name = spellName and spellName(id) or nil
    if A.Secret(name) or not name or name == "" then name = fallback end
    if known[name] == nil and known[fallback] ~= nil then name = fallback end
    return name, known[name]
end

local function NormalizeTargetRank(configured, defaultRank)
    if configured == "max" then return "max", true end
    if A.IsValidSpellRank(configured) then
        return configured, true
    end
    return defaultRank, false
end

function A.ResolveBindings(class, known, spellName, ranks, downranks)
    known = known or {}
    local resurrectName, resurrectID = LookupSpell(known, spellName, A.RESURRECT_SPELL.id, A.RESURRECT_SPELL.name)
    local hasResurrect = class == "SHAMAN" and resurrectID ~= nil
    local result = {}
    for _, definition in ipairs(A.bindings) do
        local entry = ShallowCopy(definition)
        local name, learnedID = LookupSpell(known, spellName, definition.id, definition.name)
        entry.spell = name
        entry.learnedID = learnedID
        entry.available = class == "SHAMAN" and learnedID ~= nil
        if definition.id == 331 and hasResurrect then
            entry.resurrectSpell = resurrectName
        end
        result[#result + 1] = entry
    end
    for _, definition in ipairs(A.downrankBindings) do
        local entry = ShallowCopy(definition)
        local name, learnedID = LookupSpell(known, spellName, definition.id, definition.name)
        local configured = downranks and downranks[definition.downrankKey]
        local targetRank, hasConfigured = NormalizeTargetRank(configured, definition.defaultRank)
        local spellRanks = ranks and ranks[name]
        local hasRanks = type(spellRanks) == "table" and next(spellRanks) ~= nil
        entry.spell = name
        entry.learnedID = learnedID
        entry.targetRank = targetRank
        entry.available = class == "SHAMAN" and learnedID ~= nil and (hasRanks or hasConfigured)
        if entry.available then
            entry.rankSubName, entry.resolvedRank = A.SelectSpellRank(spellRanks, targetRank)
        end
        result[#result + 1] = entry
    end
    return result
end

local function SanitizeSpell(name)
    return name:gsub("[\r\n]", "")
end

function A.MakeMacro(unit, binding)
    assert(unit == "player" or unit:match("^party[1-4]$") or unit:match("^raid%d+$"))
    if not binding.available then return nil end
    local spell = SanitizeSpell(binding.spell)
    if binding.rankSubName then
        spell = spell .. "(" .. SanitizeSpell(binding.rankSubName) .. ")"
    end
    if binding.resurrectSpell and unit ~= "player" then
        local resurrect = SanitizeSpell(binding.resurrectSpell)
        return "/cast [@" .. unit .. ",help,dead,nocombat] " .. resurrect .. "; [@" .. unit .. ",help,nodead] " .. spell
    end
    return "/cast [@" .. unit .. ",help,nodead] " .. spell
end

function A.SaveAndSetCVar(backup, name, value, get, set)
    local old = get(name)
    if old == nil then return false end
    if backup[name] == nil then backup[name] = old end
    set(name, tostring(value))
    return true
end

local lessonsBySpellID = {
    [331] = { name = "练习坦克", health = 0.72, task = "常规抬血：对这条演示血条使用治疗波。", tag = "提前准备读条" },
    [8004] = { name = "练习队友", health = 0.19, task = "紧急抬血：使用读条较快的次级治疗波。", tag = "紧急治疗" },
    [1064] = { name = "受伤队友", health = 0.48, task = "两名相邻的队友同时掉血，对其中一人使用治疗链。", tag = "群体治疗" },
    [526] = { name = "中毒队友", health = 0.8, task = "这次练习解毒，请按住修饰键再点击。", tag = "毒 · 绿色提示", tagColor = { .4, 1, .4 } },
    [2870] = { name = "患病队友", health = 0.8, task = "疾病和毒不同，这次练习祛病术。", tag = "疾病 · 金色提示" },
}

function A.TrainingLessons(resolved)
    local result = {}
    for _, binding in ipairs(resolved) do
        local source = not binding.downrankKey and lessonsBySpellID[binding.id]
        if binding.available and source then
            local lesson = ShallowCopy(source)
            lesson.action = binding
            result[#result + 1] = lesson
        end
    end
    return result
end

function A.CheckTrainingAction(lesson, button, shift, ctrl, alt)
    if (shift and ctrl) or (shift and alt) or (ctrl and alt) then return false end
    local modifier = shift and "shift-" or ctrl and "ctrl-" or alt and "alt-" or ""
    local expected = lesson.action
    local mouse = button == "LeftButton" and 1 or button == "RightButton" and 2 or 0
    return mouse == expected.button and modifier == expected.modifier
end
