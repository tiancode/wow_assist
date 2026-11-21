local _, ns = ...

local callPages = { [66842] = 1, [66843] = 2, [66844] = 3 }
local names = {}

function ns.Public(value, kind)
    if issecretvalue and issecretvalue(value) then return false end
    return not kind or type(value) == kind
end
local public = ns.Public

function ns.Readable(value)
    return public(value, "table") and (not canaccesstable or canaccesstable(value))
end

local function SpellName(id)
    local name = C_Spell.GetSpellName(id)
    if public(name, "string") and name ~= "" then return name end
end

function ns.RuleName(id)
    if not names[id] then names[id] = SpellName(id) end
    return names[id]
end

local function RecordSpell(id, rules, completed)
    if not public(id, "number") or id <= 0 then return end
    local name = SpellName(id)
    for _, expected in ipairs(rules) do
        -- A higher rank uses the same localized name as the base spell.
        if id == expected or (name and name == ns.RuleName(expected)) then
            completed[expected] = true
            return true
        end
    end
end

local function ActionSpell(action)
    local spell = C_ActionBar.GetSpell and C_ActionBar.GetSpell(action)
    if public(spell) and (spell == nil or spell == 0) and GetActionInfo then
        local kind, fallback = GetActionInfo(action)
        if public(kind) and kind == "spell" then return fallback end
    end
    return spell
end

function ns.RecordCast(id, rules, completed)
    if not rules or not public(id, "number") then return end
    local page = callPages[id]
    if not page then return RecordSpell(id, rules, completed) end

    -- Each Call has four configured action buttons on the multi-cast bar.
    local bar = C_ActionBar and C_ActionBar.GetMultiCastBarIndex and C_ActionBar.GetMultiCastBarIndex()
    if not public(bar, "number") or bar < 1 then return end
    local first = (bar - 1) * (NUM_ACTIONBAR_BUTTONS or 12) + (page - 1) * 4
    local credited = false
    for action = first + 1, first + 4 do
        if RecordSpell(ActionSpell(action), rules, completed) then credited = true end
    end
    return credited
end
