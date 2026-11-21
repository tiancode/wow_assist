-- Run with lua tests/test_totem_cooldowns.lua /path/to/AddOns/SimpleTotemsForever
local directory = assert(arg[1], "pass the SimpleTotemsForever addon directory")
local host, now, onEvent, pending = {}, 100
local gcd, spell = 61304, 8143
local idle = { isEnabled = true, isActive = false, startTime = 0, duration = 0 }
local hidden = {}
local cooldowns, durations, objectReads = {}, {}, {}
local function noop() end
function issecretvalue(value) return rawequal(value, hidden) end
function GetTime() return now end
C_Spell = {
    GetSpellCooldown = function(id) return cooldowns[id] or idle end,
    GetSpellCooldownDuration = function(id)
        objectReads[id] = (objectReads[id] or 0) + 1
        return durations[id]
    end,
}
C_Timer = { After = function(_, callback) pending = callback end }
function CreateFrame()
    return { Hide = noop, RegisterEvent = noop, SetScript = function(_, name, callback)
        if name == "OnEvent" then onEvent = callback end
    end }
end
SlashCmdList, SimpleTotemsForeverDB = {}, {}
for _, file in ipairs({ "Data.lua", "Bar.lua" }) do
    assert(loadfile(directory .. "/" .. file))("SimpleTotemsForever", host)
end
host.ReminderOnCast, host.UpdateTimers = noop, noop

-- Seed the host's private button table without constructing a WoW secure frame.
local buttons
for i = 1, 20 do
    local name, value = debug.getupvalue(host.UpdateCooldowns, i)
    if name == "buttons" then buttons = value; break end
end
assert(buttons, "could not find the Simple Totems buttons")
local function button(id)
    local cd = {}
    function cd:SetCooldown(start, length, rate)
        self.start, self.length, self.rate, self.object = start, length, rate or 1, nil
    end
    function cd:SetCooldownFromDurationObject(object) self.start, self.length, self.rate, self.object = nil, nil, nil, object end
    buttons[id] = { IsShown = function() return true end, cooldown = cd, totem = { id = id } }
    return cd
end
local first, second = button(spell), button(8166)
local function cast()
    pending = nil
    onEvent(nil, "UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-1", 6603)
    assert(pending, "the host did not queue a cooldown update")
    pending()
    now = now + .4
end
local function cleared(cd)
    assert(cd.start == 0 and cd.length == 0 and cd.object == nil, "an idle button started a cooldown")
end

cooldowns[gcd] = { isEnabled = true, isActive = false, startTime = hidden, duration = hidden }
for i = 1, 100 do cast(); cleared(first); cleared(second) end
assert(not objectReads[gcd], "queried an inactive cooldown's duration")

cooldowns[gcd] = { isEnabled = true, isActive = true, startTime = now, duration = 1.5, modRate = .75 }
cooldowns[spell] = { isEnabled = true, isActive = true, startTime = now - 3, duration = 30, modRate = 2 }
for i = 1, 3 do
    cast()
    assert(first.start == cooldowns[spell].startTime and first.length == 30, "lost the totem's own cooldown")
    assert(second.start == cooldowns[gcd].startTime and second.length == 1.5, "shifted the real global cooldown")
    assert(first.rate == 2 and second.rate == .75, "the widgets did not receive the spell and GCD rates")
end
cooldowns[spell].modRate, durations[spell] = hidden, {}
cast()
assert(first.object == durations[spell], "a protected rate should use the client's duration object")
cooldowns[spell].modRate = nil
cast()
assert(first.rate == 1 and first.start == cooldowns[spell].startTime, "missing rate did not use the widget default")

cooldowns[spell], cooldowns[gcd].startTime, cooldowns[gcd].duration = idle, hidden, hidden
durations[gcd] = {}
cast()
assert(first.object == durations[gcd] and second.object == first.object and objectReads[gcd] == 1)
cooldowns[spell] = { isEnabled = true, isActive = true, startTime = hidden, duration = hidden, modRate = 1.25 }
durations[spell] = {}
cast()
assert(first.object == durations[spell] and second.object == durations[gcd])
first.SetCooldownFromDurationObject = nil
cast()
assert(first.start == hidden and first.length == hidden and first.rate == 1.25, "lost the numeric cooldown fallback or its rate")

cooldowns[gcd] = { isActive = false, isEnabled = true, startTime = now, duration = 1.5 }
cooldowns[spell] = { isActive = false, isEnabled = false, startTime = now, duration = 30 }
cast(); cleared(first); cleared(second)
cooldowns[gcd] = hidden
cast()
assert(second.object == durations[gcd], "the client can still draw the real GCD without a readable table")
durations[gcd] = nil
cooldowns[gcd] = { startTime = hidden, duration = hidden }
cast(); cleared(first); cleared(second)
print("Simple Totems cooldown regression passed")
