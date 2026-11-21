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

A.bindings = {
    { key = "左键", modifier = "", button = 1, id = 331, name = "治疗波" },
    { key = "右键", modifier = "", button = 2, id = 8004, name = "次级治疗波" },
    { key = "Shift + 左键", modifier = "shift-", button = 1, id = 1064, name = "治疗链" },
    { key = "Ctrl + 左键", modifier = "ctrl-", button = 1, id = 526, name = "消毒术" },
    { key = "Ctrl + 右键", modifier = "ctrl-", button = 2, id = 2870, name = "祛病术" },
}

function A.BindingLabel(binding)
    return binding.available and binding.spell or binding.spell .. "（未学）"
end

function A.ResolveBindings(class, known, spellName)
    local result = {}
    for i, definition in ipairs(A.bindings) do
        local entry = ShallowCopy(definition)
        local name = spellName(definition.id) or definition.name
        if known[name] == nil and known[definition.name] ~= nil then name = definition.name end
        entry.spell = name
        entry.learnedID = known[name]
        entry.available = class == "SHAMAN" and entry.learnedID ~= nil
        result[i] = entry
    end
    return result
end

function A.MakeMacro(unit, binding)
    assert(unit == "player" or unit:match("^party[1-4]$") or unit:match("^raid%d+$"))
    if not binding.available then return nil end
    -- Leave rank selection to the client.
    local spell = binding.spell:gsub("[\r\n]", "")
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
        local source = lessonsBySpellID[binding.id]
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
