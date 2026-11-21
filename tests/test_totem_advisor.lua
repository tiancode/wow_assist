-- Run with lua tests/test_totem_advisor.lua [addon directory].
local directory = arg[1] or "TotemAdvisorForever"
local tests = 0
local hidden = {} -- stand-in for an opaque value, including opaque booleans
function issecretvalue(v) return rawequal(v, hidden) end
function wipe(t) for k in pairs(t) do t[k] = nil end end
local unpack = table.unpack or unpack
local names = {
    [8143] = "战栗图腾", [8166] = "清毒图腾", [8170] = "祛病图腾", [8184] = "抗火图腾",
    [8181] = "抗寒图腾", [10595] = "自然抗性图腾", [16190] = "法力之潮图腾",
    [5675] = "法力之泉图腾", [17359] = "法力之潮图腾", [10538] = "抗火图腾", [3599] = "灼热图腾", [8177] = "根基图腾",
}
local ids = { 8143, 8166, 8170, 10538, 8181, 10595, 17359, 5675, 3599, 8177 }
local slots = { 2, 3, 3, 3, 1, 4, 3, 3, 1, 4 }
local s, driver, frames, bar, ns
local function check(ok, message)
    if not ok then error(message, 2) end
end
local function eq(a, b)
    check(a == b, "expected " .. tostring(b) .. ", got " .. tostring(a))
end
local function event(name, ...)
    if driver.events[name] then driver.onEvent(driver, name, ...) end
end
local function advance(time)
    s.now = s.now + (time or .25)
    local deferred = s.deferred
    s.deferred = {}
    for _, callback in ipairs(deferred) do callback() end
    for _, ticker in ipairs(s.timers) do if not ticker.cancelled then ticker.callback() end end
end
local function lights(expected)
    local found
    for _, frame in ipairs(frames) do
        if frame.parent and frame.parent.totem and frame:IsVisible() then
            check(found == nil, "two markers visible")
            eq(frame.mouse, false)
            eq(frame.motion, false)
            eq(frame.textures, 8)
            found = frame.parent.totem.name
        end
    end
    eq(found, expected and names[expected])
end
local function creature(token, id, spawn)
    s.units[token] = id and { guid = "Creature-0-10-43-12-" .. id .. "-" .. (spawn or "000001"), attack = true } or nil
end
local function target(id, spawn)
    creature("target", id, spawn)
    event("PLAYER_TARGET_CHANGED")
end
local function zone(kind, id)
    s.kind, s.map = kind, id
    event("PLAYER_ENTERING_WORLD")
end
local function placed(slot, id)
    s.native[slot] = id and { true, names[id], s.now, 300, 0, 1, id } or { false }
    event("PLAYER_TOTEM_UPDATE", slot)
end
local function cast(id) event("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-1", id) end
local function preset(page, slot, id)
    s.actions[12 * (10 - 1) + 4 * (page - 1) + slot] = id
end
local function boss(map, npc, encounter)
    zone("party", map)
    target(npc)
    event("ENCOUNTER_START", encounter)
end

function CreateFrame(_, _, parent)
    local f = { events = {}, parent = parent, shown = true, textures = 0 }
    function f:RegisterEvent(e) self.events[e] = true end
    function f:RegisterUnitEvent(e) self.events[e] = true end
    function f:SetScript(e, callback) eq(e, "OnEvent"); self.onEvent = callback end
    function f:Hide() self.shown = false end
    function f:Show() self.shown = true end
    function f:IsVisible() return self.shown and (not self.parent or self.parent:IsVisible()) end
    function f:EnableMouse(on) self.mouse = on end
    function f:SetMouseMotionEnabled(on) self.motion = on end
    function f:SetPoint() end
    function f:CreateTexture()
        self.textures = self.textures + 1
        return { SetPoint = function() end, SetSize = function() end, SetColorTexture = function() end }
    end
    frames[#frames + 1] = f
    if not parent then driver = f end
    return f
end

function GetInstanceInfo() return "", s.kind, 0, "", 0, 0, false, s.map end
function UnitClass() return "", s.class end
function UnitExists(u) return s.units[u] ~= nil end
function UnitIsPlayer(u) return u == "player" or (s.units[u] and s.units[u].player) or false end
function UnitCanAttack(_, u) return s.units[u] and s.units[u].attack end
function UnitCanAssist(_, u) return s.units[u] and s.units[u].friendly end
function UnitIsUnit(a, b) return UnitGUID(a) ~= nil and UnitGUID(a) == UnitGUID(b) end
function UnitIsDeadOrGhost(u) return s.units[u] and s.units[u].dead or false end
function UnitGUID(u) return s.units[u] and s.units[u].guid end
function UnitPlayerControlled(u) return s.units[u] and s.units[u].controlled or false end
function UnitAffectingCombat() return s.combat or false end
function IsInRaid() return s.raid ~= nil end
function UnitInRaid() return s.raid and 1 end
function GetRaidRosterInfo(i) return "", 0, s.raid[i] end
function GetNumGroupMembers() return #s.raid end
local function combat(on)
    s.combat = on
    event(on and "PLAYER_REGEN_DISABLED" or "PLAYER_REGEN_ENABLED")
end
C_Secrets = {
    ShouldAurasBeSecret = function() return s.secretAuras or false end,
    ShouldUnitAuraIndexBeSecret = function(unit, i, filter)
        eq(filter, "HARMFUL")
        return s.secretIndex[unit] == i
    end,
}
C_UnitAuras = { GetAuraDataByIndex = function(unit, i, filter)
    eq(filter, "HARMFUL")
    s.auraReads[unit] = (s.auraReads[unit] or 0) + 1
    if s.secretAuras or s.secretIndex[unit] == i or s.deniedIndex[unit] == i then
        s.rejectedReads = s.rejectedReads + 1
        error("GetAuraDataByIndex(): Auras cannot be accessed when secret while tainted by 'TotemAdvisorForever'")
    end
    return (s.auras[unit] or {})[i]
end }
function UnitCastingInfo() return s.cast end
function UnitChannelInfo() return s.channel end
function IsMounted() return s.mounted end
function GetTime() return s.now end
function GetTotemInfo(slot)
    s.slotReads = s.slotReads + 1
    return unpack(s.native[slot])
end
C_ActionBar = { GetMultiCastBarIndex = function() return s.presetBar end, GetSpell = function(action) return s.actions[action] end }
function GetActionInfo(action) return unpack(s.legacyActions[action] or {}) end
C_SpellBook = { IsSpellInSpellBook = function(id) return not s.unlearned[id] end }
C_Spell = {
    GetSpellName = function(id) eq(type(id), "number"); return names[id] end,
    IsSpellUsable = function(id) return not s.unusable[id], s.short[id] end,
    GetSpellLossOfControlCooldownInfo = function(id) return { isActive = s.control == id } end,
    GetSpellCooldown = function(id) return { isEnabled = true, isActive = s.cooldown[id] or false } end,
}
C_Timer = { NewTicker = function(_, callback)
    local ticker = { callback = callback, Cancel = function(self) self.cancelled = true end }
    s.timers[#s.timers + 1] = ticker
    return ticker
end }
C_Timer.After = function(delay, callback)
    eq(delay, 0)
    s.deferred[#s.deferred + 1] = callback
end

local function newButton(id, slot)
    -- No mutation, input or secure-action methods are exposed to the companion.
    local b = { totem = { name = names[id], id = id, element = { slot = slot } } }
    function b:IsVisible() return bar:IsVisible() and not s.hidden[id] end
    function b:GetAttribute(k)
        if k == "type1" then return not s.arranging and "macro" or nil end
        if k == "macrotext1" then return s.redirect[id] or "/cast " .. self.totem.name end
    end
    return b
end

local function setup(class)
    s = { now = 50, kind = "none", map = 1, class = class or "SHAMAN", units = { player = {} },
        native = { { false }, { false }, { false }, { false } }, slotReads = 0,
        actions = {}, legacyActions = {}, presetBar = 10, timers = {}, deferred = {}, hidden = {},
        secretIndex = {}, deniedIndex = {}, rejectedReads = 0,
        cooldown = {}, short = {}, unusable = {}, unlearned = {}, redirect = {}, children = {}, auras = {}, auraReads = {} }
    frames, driver, ns = {}, nil, {}
    bar = { GetNumChildren = function() return #s.children end, GetChildren = function() return unpack(s.children) end,
        IsVisible = function() return not s.hideBar end }
    SimpleTotemsForeverBar = bar
    for i, id in ipairs(ids) do s.children[i] = newButton(id, slots[i]) end
    for _, file in ipairs({ "Rules", "Catalog", "Slots", "Group", "Core" }) do
        assert(loadfile(directory .. "/" .. file .. ".lua"))("TotemAdvisorForever", ns)
    end
    event("PLAYER_LOGIN")
    event("PLAYER_ENTERING_WORLD")
end
local function test(label, fn)
    setup()
    local ok, err = xpcall(fn, debug.traceback)
    if not ok then error(label .. ": " .. tostring(err), 0) end
    check(s.slotReads == 0, label .. ": advisor polled live totem slots")
    check(not driver.events.PLAYER_TOTEM_UPDATE, label .. ": advisor registered for totem updates")
    tests = tests + 1
end

test("world rules are per hostile creature", function()
    for _, id in ipairs({ 4696, 4697, 4699, 5424, 7803, 11735, 11736, 11737, 4378, 2652 }) do
        target(id); lights(8166)
    end
    for _, id in ipairs({ 4690, 2730, 5427 }) do target(id); lights(8170) end
    target(4414); lights(10595) -- Toxic Spit is Nature damage with no poison to cleanse.
    target(4378); s.units.target.attack = false; event("UNIT_FLAGS", "target"); lights(nil)
    target(2652); s.units.target.dead = true; advance(); lights(nil)
    target(nil); lights(nil)
    for _, timer in ipairs(s.timers) do check(timer.cancelled, "idle ticker left running") end
end)
test("zone, trash, boss and healing target", function()
    zone("party", 43); lights(nil)
    target(5048); lights(8166)
    target(3669); lights(8143)
    event("ENCOUNTER_START", 586); target(nil); lights(8143)
    target(5048); lights(8143)
    event("ENCOUNTER_END", 586, "", 1, 5, 0); lights(nil)
    event("ENCOUNTER_START", 999); target(5048); lights(nil)
end)
test("Onyxia's Lair stays quiet until there is a warder or a boss and ends after the kill", function()
    zone("raid", 249); lights(nil); target(999999); lights(nil); target(12129); lights(8184)
    target(10184); lights(8184)
    cast(10538); advance(1); lights(8143)
    event("ENCOUNTER_START", 1084); lights(8143)
    event("ENCOUNTER_END", 1084, "", 9, 40, 1); target(10184); lights(nil)
    zone("pvp", 249); target(4699); lights(nil)
end)
test("rank, boss unit recovery, and dungeon boundary", function()
    creature("boss1", 7358); zone("party",129); lights(8181)
    target(4378); lights(8181)
    creature("boss1", nil); event("INSTANCE_ENCOUNTER_ENGAGE_UNIT"); lights(nil)
    target(7356); lights(8170); zone("none", 1); lights(nil)
    zone("party", 2999); target(250483); lights(8166)
    zone("party", 2974); event("ENCOUNTER_START", 3334); lights(8143)
end)
test("only successful matching casts advance the queue", function()
    boss(43, 3669, 586); lights(8143)
    placed(2, 8143); event("UNIT_SPELLCAST_FAILED", "player", "Cast-1", 8143)
    advance(); lights(8143)
    cast(8143); lights(nil)
    s.cooldown[61304] = true; advance(1); lights(nil)
    s.cooldown[61304] = false; advance(); lights(8166)
    placed(3, 8166); lights(8166)
    cast(8166); advance(1); lights(nil)
    placed(2, nil); cast(5675); advance(1); lights(nil)
end)
for page = 1, 3 do
    test("multi-cast credits only spells from page " .. page, function()
        boss(43, 3669, 586)
        preset(page, 2, 8143); preset(page, 3, 5675)
        preset(page % 3 + 1, 3, 8166) -- a different preset must not be consulted
        s.native[2], s.native[3] = { hidden }, { hidden }
        cast(66841 + page)
        event("PLAYER_TOTEM_UPDATE", 2); event("PLAYER_TOTEM_UPDATE", 3)
        advance(1); lights(8166)
        cast(8166); advance(1); lights(nil)
    end)
end
test("both recommended totems can already be present when entering the fight", function()
    placed(2, 8143); placed(3, 8166)
    boss(43, 3669, 586); lights(8143)
    preset(2, 2, 8143); preset(2, 3, 8166)
    cast(66843); advance(1); lights(nil)
    zone("party", 43); lights(8143)
end)
test("legacy preset spell information credits a higher rank but skips non-spell actions", function()
    boss(409, 11982, 664); lights(8143)
    s.legacyActions[110] = { "macro", 8143 }
    s.legacyActions[111] = { "spell", 10538 }
    cast(66842); advance(1); lights(8143)
    cast(8143); advance(1); lights(nil)
end)
test("leveling dungeons with fire, disease or fear", function()
    for _, row in ipairs({ { 70, 7291, 552, 8184 }, { 189, 4543, 2779, 8184 },
        { 209, 7272, 596, 8170 }, { 349, 12201, 429, 8143 } }) do
        boss(row[1], row[2], row[3]); lights(row[4])
        event("ENCOUNTER_END", 999, "", 1, 5, 0); lights(row[4])
    end
end)
test("public boss units can identify an encounter after its ID is hidden", function()
    zone("party", 129); target(7356)
    event("ENCOUNTER_START", hidden); lights(nil)
    creature("boss1", 7358); event("INSTANCE_ENCOUNTER_ENGAGE_UNIT"); lights(8181)
    s.units.boss1.guid = hidden; target(nil); lights(8181)
    event("ENCOUNTER_END", 2785, "", 1, 5, 0); lights(nil)
end)
test("a known boss keeps its dispel exceptions while the encounter ID and boss frames are unavailable", function()
    for _, row in ipairs({
        { 531, 15509, 714, "Poison", 3358, 10595 },
        { 533, 15931, 1111, "Disease", 3427, 10595 },
        { 309, 14834, 793, "Poison", 3358, 8143 },
    }) do
        zone("raid", row[1]); target(row[2]); s.units.party1 = {}; combat(true)
        s.auras.party1 = { { spellId = row[5], dispelName = row[4] } }
        event("UNIT_AURA", "party1"); lights(row[6])
        if row[3] == 1111 then s.units.target.guid = hidden end
        event("ENCOUNTER_START", hidden); lights(row[6])
        target(nil); lights(row[6])
        creature("boss1", row[2]); event("INSTANCE_ENCOUNTER_ENGAGE_UNIT"); lights(row[6])
        cast(row[6]); advance(1); lights(nil)
        creature("boss1", nil); event("ENCOUNTER_END", row[3], "", 9, 40, 0)
        combat(false)
    end
end)
test("a confirmed boss frame takes precedence over the provisional dispel exception", function()
    zone("raid", 531); target(15509); s.units.party1 = {}; combat(true)
    s.auras.party1 = { { spellId = 3358, dispelName = "Poison" } }; event("UNIT_AURA", "party1")
    event("ENCOUNTER_START", hidden); lights(10595)
    creature("boss1", 15516); event("INSTANCE_ENCOUNTER_ENGAGE_UNIT"); lights(8166)
    creature("boss1", nil); target(15509); lights(8166)
end)
test("all water recommendations ignore an existing Mana Tide", function()
    placed(3, 17359); target(4697); lights(8166)
    zone("party", 129); target(7356); lights(8170)
    zone("raid", 249); target(12129); lights(8184)
    s.native[3] = { true, names[16190] .. " III", 50, 13 }
    event("PLAYER_TOTEM_UPDATE", 3); advance(14); lights(8184)
end)
test("casting Mana Tide or a preset with another water totem leaves cleansing pending", function()
    target(4697); cast(17359); advance(1); lights(8166)
    s.native[3] = { hidden }; preset(1, 3, 5675); cast(66842); advance(1); lights(8166)
    cast(8166); advance(1); lights(nil)
    cast(17359); advance(1); lights(nil)
end)
test("only the target and the button must be identifiable and usable", function()
    target(4699); s.native[3] = { hidden }; event("PLAYER_TOTEM_UPDATE", 3); lights(8166)
    s.native[3] = { true, "unidentified", 40, 300 }; advance(); lights(8166)
    s.units.target.guid = hidden; event("PLAYER_TARGET_CHANGED"); lights(nil)
    target(4699); s.cooldown[61304] = hidden; event("SPELL_UPDATE_COOLDOWN"); lights(nil)
    s.cooldown[61304] = false; s.unusable[8166] = true; event("SPELL_UPDATE_USABLE"); lights(nil)
end)
test("no mark for an unclickable or differently bound button", function()
    target(4699)
    s.arranging = true; advance(); lights(nil)
    s.arranging = false; s.redirect[8166] = "/cast " .. names[5675]; advance(); lights(nil)
    s.redirect[8166] = nil; s.unlearned[8166] = true; advance(); lights(nil)
    s.unlearned[8166] = nil; advance(); lights(8166)
    s.hidden[8166] = true; lights(nil) -- fly-out closed between ticks
    advance(); lights(nil)
    s.hidden[8166] = nil; advance(); lights(8166); s.hideBar = true; lights(nil)
end)
test("readiness follows actual rank, mana, cooldown, cast and life state", function()
    zone("raid", 249); target(12129); lights(8184)
    s.short[10538] = true; advance(); lights(nil)
    s.short[10538] = false; s.cooldown[10538] = true; advance(); lights(nil)
    s.cooldown[10538] = false; s.cast = "Heal"; event("UNIT_SPELLCAST_START", "player"); lights(nil)
    advance(); lights(nil); s.cast = nil; s.channel = "Channel"; advance(); lights(nil)
    s.channel = nil; s.units.player.dead = true; advance(); lights(nil)
    s.units.player.dead = false; s.mounted = true; advance(); lights(nil)
    s.mounted = false; s.control = 10538; advance(); lights(nil); s.control = nil
    s.mounted = false; advance(); lights(8184)
end)
test("unrelated successful spells do not blink a ready recommendation", function()
    target(4697); combat(true); lights(8166)
    for i = 1, 100 do
        cast(6603); lights(8166)
        advance(.2); lights(8166)
    end
    s.cooldown[61304] = true; cast(331); lights(nil)
    s.cooldown[61304] = false; event("SPELL_UPDATE_COOLDOWN"); lights(8166)
    s.cast = "Heal"; event("UNIT_SPELLCAST_START", "player"); advance(.2); lights(nil)
    s.cast = nil; cast(331); lights(8166)
    cast(8166); advance(1); lights(nil)
end)
test("pre-pull boss and tank-target recommendations follow the live unit between notifications", function()
    zone("party", 129); target(60); creature("boss2", 7358)
    event("INSTANCE_ENCOUNTER_ENGAGE_UNIT"); lights(8181)
    creature("boss2", 7356); advance(.2); lights(8170)
    s.units.boss2.dead = true; advance(.2); lights(nil)
    for _, timer in ipairs(s.timers) do check(timer.cancelled, "idle boss ticker") end
    s.units.target = { friendly = true }; creature("targettarget", 7358); combat(true); lights(8181)
    creature("targettarget", 7356); advance(.2); lights(8170)
    s.units.targettarget.guid = hidden; advance(.2); lights(nil)
end)
test("only an explicit recall restarts completed recommendations on this target", function()
    target(4378); s.native[3] = { hidden }; event("PLAYER_TOTEM_UPDATE", 3); lights(8166)
    cast(hidden); advance(1); lights(8166)
    cast(8166); advance(1); lights(nil)
    event("PLAYER_TOTEM_UPDATE", hidden); placed(3, nil); advance(360); lights(nil)
    cast(36936); advance(1); lights(8166)
end)
test("empty and unreadable preset entries cannot complete a recommendation", function()
    target(4699); placed(3, 17359)
    cast(66842); advance(1); lights(8166)
    preset(1, 3, hidden); s.legacyActions[111] = { "spell", 8166 }
    cast(66842); advance(1); lights(8166)
    preset(1, 3, 8166); s.presetBar = hidden
    cast(66842); advance(1); lights(8166)
    s.presetBar = 10; cast(66842); advance(1); lights(nil)
end)
test("two creatures of the same species get separate recommendations", function()
    placed(3, 8166); target(4697); lights(8166)
    cast(8166); advance(1); lights(nil)
    target(nil); target(4697); advance(); lights(nil)
    target(4697, "000002"); lights(8166)
end)
test("switching targets keeps each creature's casts and observations until combat ends", function()
    zone("party", 43); target(5048, "A"); cast(8166); advance(1); combat(true)
    target(5048, "B"); lights(8166)
    target(5048, "A"); lights(nil)
    target(999992); event("UNIT_SPELLCAST_START", "target", nil, 12737); lights(8181)
    target(60); lights(nil)
    target(999992); lights(8181)
    cast(8181); advance(1); lights(nil)
    target(5048, "A"); lights(nil)
    cast(36936); advance(1); lights(8166)
    target(999992); lights(8181)
    combat(false); lights(nil)
    combat(true); lights(nil)
end)
test("a healer without an enemy target gets a new dispel recommendation on each pull", function()
    zone("party", 43); s.units.target, s.units.party1 = { friendly = true }, {}
    for pull = 1, 2 do
        combat(true)
        s.auras.party1 = { { spellId = 3358, dispelName = "Poison" } }
        event("UNIT_AURA", "party1"); lights(8166)
        cast(8166); advance(1); lights(nil)
        s.auras.party1 = {}; event("UNIT_AURA", "party1")
        combat(false); lights(nil)
    end
end)
test("a boss keeps pre-pull progress through healing and starts fresh on a new pull", function()
    zone("party", 43); target(3669); cast(8143); advance(1); lights(8166)
    creature("boss1", 3669); event("INSTANCE_ENCOUNTER_ENGAGE_UNIT"); lights(8166)
    event("ENCOUNTER_START", 586); target(nil); lights(8166)
    cast(8166); advance(1); lights(nil)
    target(5048); lights(nil)
    creature("boss1", nil); event("ENCOUNTER_END", 586, "", 1, 5, 0); lights(nil)
    event("ENCOUNTER_START", 586); lights(8143)
end)
test("boss identification joins pre-pull and early encounter casts and survives a brief combat drop", function()
    zone("party", 43); target(3669); cast(8143); advance(1); lights(8166)
    s.units.party1 = {}; combat(true)
    s.auras.party1 = { { spellId = 3358, dispelName = "Poison" } }; event("UNIT_AURA", "party1")
    event("ENCOUNTER_START", hidden); lights(8166)
    cast(8166); advance(1); lights(nil)
    creature("boss1", 3669); event("INSTANCE_ENCOUNTER_ENGAGE_UNIT"); lights(nil)
    combat(false); target(nil); combat(true); lights(nil)
    creature("boss1", nil); event("ENCOUNTER_END", 586, "", 1, 5, 0)
    s.auras.party1 = {}; combat(false)
    event("ENCOUNTER_START", 586); lights(8143)
end)
test("different bosses with the same recommendation start independently", function()
    zone("party", 43); target(3671); cast(8143); advance(1); lights(nil)
    target(3670); lights(8143)
end)
test("host buttons can become available after login", function()
    SimpleTotemsForeverBar = nil; target(4699); lights(nil)
    SimpleTotemsForeverBar = bar; advance(); lights(8166)
    s.children[2] = newButton(8166, 3); event("SPELLS_CHANGED"); lights(8166)
    event("PLAYER_LEAVING_WORLD"); lights(nil)
end)
test("non-shamans remain idle", function()
    setup("PRIEST"); target(4699); lights(nil); eq(#s.timers, 0)
end)

test("nine Forever dungeons match both their boss and their encounter", function()
    for _, row in ipairs({
        { 2959, 245999, 3298, 8177 }, { 2970, 260042, 3476, 8181 }, { 2974, 247209, 3327, 10595 },
        { 2994, 257016, 3418, 8166 }, { 2998, 260325, 3481, 8143 }, { 2999, 250483, 3353, 8166 },
        { 3001, 261813, 3501, 8166 }, { 3039, 258964, 3449, 8143 }, { 3065, 261316, 3495, 8184 },
    }) do
        zone("party", row[1]); target(row[2]); lights(row[4])
        cast(row[4]); advance(1)
        event("ENCOUNTER_START", row[3]); target(nil)
        eq(ns.instances[row[1]].creatures[row[2]], row[3])
        lights(nil)
        event("ENCOUNTER_END", row[3], "", 1, 5, 1)
    end
end)
test("classic dungeons, world creatures and raid bosses remain scoped", function()
    target(30); lights(8166); target(60); lights(nil)
    zone("party", 289); target(10508); lights(8143)
    cast(8143); advance(1); event("ENCOUNTER_START", 2810); lights(8181)
    zone("raid", 409); target(11502); lights(8184)
    zone("party", 2998); target(260801); lights(8170)
    zone("party", 2974); target(260801); lights(nil)
    target(255394); lights(8143); target(247198); lights(nil)
end)
test("catalog has eligible encounters on all 35 maps and one choice per element", function()
    local maps = 0
    local element = { [8143] = 2, [8166] = 3, [8170] = 3, [8184] = 3, [8181] = 1, [10595] = 4, [8177] = 4 }
    local function valid(rule)
        local seen = {}
        for _, id in ipairs(rule) do
            local slot = element[id]
            check(slot and not seen[slot], "duplicate or unknown element")
            seen[slot] = true
        end
    end
    for _, area in pairs(ns.instances) do
        maps = maps + 1
        check(next(area.encounters), "map with no eligible encounter")
        for _, rule in pairs(area.encounters) do valid(rule) end
        for _, rule in pairs(area.creatures) do if type(rule) == "table" then valid(rule) end end
    end
    for _, rule in pairs(ns.world) do valid(rule) end
    for _, rule in pairs(ns.creatureRules) do valid(rule) end
    eq(maps, 35)
end)
test("physical trash and bosses stay quiet before and during combat", function()
    target(60); combat(true); lights(nil)
    event("UNIT_SPELLCAST_SUCCEEDED", "target", nil, 6016); lights(nil)
    eq(#s.timers, 0)
    zone("party", 3001); target(262127); lights(nil)
    event("ENCOUNTER_START", 3507); lights(nil)
    event("UNIT_SPELLCAST_START", "target", nil, 6016); lights(nil)
end)
test("a witnessed hostile cast on an unknown creature updates only this pull", function()
    target(999991); event("UNIT_SPELLCAST_START", "target", nil, 5782); lights(nil)
    combat(true); event("UNIT_SPELLCAST_START", "target", nil, hidden); lights(nil)
    event("UNIT_SPELLCAST_CHANNEL_START", "target", nil, 5782); lights(8143)
    cast(8143); advance(1); lights(nil)
    event("UNIT_SPELLCAST_SUCCEEDED", "target", nil, 5782); lights(nil)
    target(999992); lights(nil)
    event("UNIT_SPELLCAST_SUCCEEDED", "target", nil, 12737); lights(8181)
    combat(false); lights(nil)
end)
test("ordinary trash targeted during a boss cannot add a stray recommendation", function()
    zone("party", 3001); target(262127); combat(true); event("ENCOUNTER_START", 3507)
    target(999991); event("UNIT_SPELLCAST_START", "target", nil, 5782); lights(nil)
    creature("boss1", 262127); event("INSTANCE_ENCOUNTER_ENGAGE_UNIT")
    event("UNIT_SPELLCAST_START", "boss1", nil, 12737); lights(8181)
    event("ENCOUNTER_END", 3507, "", 1, 5, 0); lights(nil)
end)
test("a healer can follow the tank's changing target outdoors", function()
    s.units.target = { friendly = true }; creature("targettarget", 30); combat(true); lights(8166)
    creature("targettarget", 60); event("UNIT_TARGET", "target"); lights(nil)
    creature("targettarget", 999994); event("UNIT_TARGET", "target")
    event("UNIT_SPELLCAST_START", "targettarget", nil, 12737); lights(8181)
    s.units.targettarget.dead = true; advance(); lights(nil)
end)
test("the first fear on the tank's new target is credited before UNIT_TARGET arrives", function()
    s.units.target = { friendly = true }
    creature("targettarget", 60); combat(true); lights(nil)
    creature("targettarget", 999994)
    event("UNIT_SPELLCAST_START", "targettarget", nil, 5782); lights(8143)
    event("UNIT_TARGET", "target"); lights(8143)
    cast(8143); advance(1); lights(nil)
    creature("targettarget", 60); event("UNIT_TARGET", "target"); lights(nil)
    creature("targettarget", 999994); event("UNIT_TARGET", "target"); lights(nil)
end)
test("an early target cast cannot add a trash recommendation to a boss fight", function()
    zone("party", 3001); s.units.target = { friendly = true }
    creature("targettarget", 262127); combat(true); event("ENCOUNTER_START", 3507)
    creature("targettarget", 999994)
    event("UNIT_SPELLCAST_START", "targettarget", nil, 5782); lights(nil)
    event("UNIT_TARGET", "target"); lights(nil)
    creature("boss1", 262127)
    event("UNIT_SPELLCAST_START", "boss1", nil, 12737); lights(8181)
end)
test("poison on the party takes priority and does not immediately replace a successful cleanse", function()
    boss(3065, 261316, 3495); s.units.party1 = {}; combat(true); lights(8184)
    s.auras.party1 = { { spellId = 3358, dispelName = "Poison" } }
    event("UNIT_AURA", "party1"); lights(8166)
    cast(8166); advance(1); s.auras.party1 = {}; event("UNIT_AURA", "party1"); lights(nil)
    cast(36936); advance(1); lights(8184)
end)
test("raid auras use the shaman's current subgroup and skip helpful-only updates", function()
    zone("raid", 533); s.raid = { 1, 1, 2 }; s.units.raid2, s.units.raid3 = {}, {}
    s.auras.raid3 = { { spellId = 3427, dispelName = "Disease" } }
    event("GROUP_ROSTER_UPDATE"); eq(s.auraReads.raid3, nil); combat(true); lights(nil)
    event("UNIT_AURA", "raid3"); eq(s.auraReads.raid3, nil)
    local reads = s.auraReads.raid2
    event("UNIT_AURA", "raid2", { addedAuras = { { isHelpful = true } } }); eq(s.auraReads.raid2, reads)
    s.raid = { 2, 1, 2 }; event("GROUP_ROSTER_UPDATE"); lights(8170)
    s.auras.raid3 = {}; event("UNIT_AURA", "raid3", { removedAuraInstanceIDs = { 42 } }); lights(nil)
end)
test("helpful additions with empty change lists skip scans, ambiguous updates still rescan", function()
    zone("party", 43); s.units.party1 = {}; combat(true)
    local helpful = { addedAuras = { { isHelpful = true } }, removedAuraInstanceIDs = {}, updatedAuraInstanceIDs = {} }
    local reads = s.auraReads.party1
    for i = 1, 50 do event("UNIT_AURA", "party1", helpful) end
    eq(s.auraReads.party1, reads)
    local opaque = {}
    canaccesstable = function(value) return value ~= opaque end
    for _, update in ipairs({
        { isFullUpdate = true, addedAuras = {} },
        { addedAuras = { { isHelpful = false } } },
        { addedAuras = { { isHelpful = hidden } } },
        { addedAuras = {}, removedAuraInstanceIDs = { 17 } },
        { addedAuras = {}, updatedAuraInstanceIDs = { 18 } },
        { addedAuras = {}, updatedAuraInstanceIDs = hidden },
        { addedAuras = {}, removedAuraInstanceIDs = opaque },
    }) do
        event("UNIT_AURA", "party1", update)
        reads = reads + 1; eq(s.auraReads.party1, reads)
    end
    canaccesstable = nil
end)
test("Huhuran and Grobbulus suppress unsafe dispels even with other harmful effects", function()
    s.units.party1 = {}
    s.auras.party1 = { { spellId = 3358, dispelName = "Poison" } }
    boss(531, 15509, 714); combat(true); lights(10595)
    event("UNIT_SPELLCAST_START", "target", nil, 5782); lights(10595)
    s.auras.party1 = { { spellId = 3427, dispelName = "Disease" } }
    boss(533, 15931, 1111); lights(10595)
    event("UNIT_SPELLCAST_START", "target", nil, 3427); lights(10595)
end)
test("1,026 restricted aura updates and a group scan never call the protected getter", function()
    zone("party", 43); target(60); s.units.party1 = {}; combat(true)
    s.auras.party1 = { { spellId = 3358, dispelName = "Poison" } }
    event("UNIT_AURA", "party1"); lights(8166)
    local playerReads, partyReads = s.auraReads.player, s.auraReads.party1
    s.secretAuras = true
    for i = 1, 1026 do event("UNIT_AURA", i % 2 == 0 and "party1" or "player") end
    lights(nil)
    event("GROUP_ROSTER_UPDATE")
    event("PLAYER_ENTERING_WORLD")
    eq(s.auraReads.player, playerReads); eq(s.auraReads.party1, partyReads); eq(s.rejectedReads, 0)
    target(3669); lights(8143)
    boss(531, 15509, 714); lights(10595); eq(s.rejectedReads, 0)
end)
test("restriction changes drop stale marks and rescan the subgroup after access returns", function()
    zone("party", 43); target(60); s.units.party1 = {}
    s.auras.party1 = { { spellId = 3358, dispelName = "Poison" } }; combat(true); lights(8166)
    local reads = s.auraReads.party1
    -- The client announces activation before it enforces the restriction.
    event("ADDON_RESTRICTION_STATE_CHANGED"); event("ADDON_RESTRICTION_STATE_CHANGED")
    s.secretAuras = true; advance(); lights(nil); eq(s.auraReads.party1, reads)
    s.auras.party1 = { { spellId = 3427, dispelName = "Disease" } }
    s.secretAuras = false
    event("ADDON_RESTRICTION_STATE_CHANGED"); event("ADDON_RESTRICTION_STATE_CHANGED")
    advance(); lights(8170); eq(s.auraReads.party1, reads + 2); eq(s.rejectedReads, 0)
end)
test("a secret or denied index discards partial readings and a denied getter is not retried on every aura", function()
    zone("party", 43); target(60); s.units.party1 = {}
    s.auras.party1 = { { spellId = 3358, dispelName = "Poison" } }; combat(true); lights(8166)
    s.secretIndex.party1 = 2
    event("UNIT_AURA", "party1"); lights(nil); eq(s.rejectedReads, 0)
    s.secretIndex.party1, s.deniedIndex.party1 = nil, 2
    for i = 1, 100 do event("UNIT_AURA", "party1") end
    lights(nil); eq(s.rejectedReads, 1)
    s.deniedIndex.party1 = nil
    event("ADDON_RESTRICTION_STATE_CHANGED"); advance(); lights(8166)
end)
test("an incomplete aura read preserves a known dispel exception until a complete scan", function()
    zone("party", 43); target(60); s.units.party1, s.units.party2 = {}, {}
    s.auras.party1 = { { spellId = 3358, dispelName = "Poison" } }
    s.auras.party2 = { { spellId = 26180, dispelName = "Poison" } }
    combat(true); lights(nil)
    s.secretIndex.party2 = 1
    s.auras.party2 = {}; event("UNIT_AURA", "party2"); lights(nil)
    s.secretIndex.party2 = nil
    event("UNIT_AURA", "party2"); lights(8166); eq(s.rejectedReads, 0)
end)
test("roster notifications keep the same member's dispel exception and forget departed members", function()
    zone("raid", 533); target(60)
    s.raid = { 1, 1, 1 }
    s.units.raid2, s.units.raid3 = { guid = "Player-A" }, { guid = "Player-B" }
    s.auras.raid2 = { { spellId = 3358, dispelName = "Poison" } }
    s.auras.raid3 = { { spellId = 26180, dispelName = "Poison" } }
    combat(true); lights(nil)
    s.secretIndex.raid3 = 1
    event("GROUP_ROSTER_UPDATE"); lights(nil)
    s.units.raid2, s.units.raid3 = s.units.raid3, s.units.raid2
    s.auras.raid2, s.auras.raid3 = s.auras.raid3, s.auras.raid2
    s.secretIndex.raid2, s.secretIndex.raid3 = 1, nil
    event("GROUP_ROSTER_UPDATE"); lights(nil)
    s.units.raid2 = { guid = "Player-C" }; s.auras.raid2 = {}
    event("GROUP_ROSTER_UPDATE"); lights(8166)
    s.deniedIndex.raid3 = 1
    event("UNIT_AURA", "raid3"); lights(nil)
    for i = 1, 30 do event("GROUP_ROSTER_UPDATE") end
    eq(s.rejectedReads, 1)
    s.deniedIndex.raid3 = nil; event("ADDON_RESTRICTION_STATE_CHANGED"); advance(); lights(8166)
end)
test("an incomplete raid roster preserves the Hakkar veto and recovers without another roster event", function()
    zone("raid", 309); s.units.target = { friendly = true }; s.raid = { 1, 1, 2 }
    s.units.raid2, s.units.raid3 = { guid = "Player-A" }, { guid = "Player-B" }
    s.auras.player = { { spellId = 3358, dispelName = "Poison" } }
    s.auras.raid2 = { { spellId = 24321, dispelName = "Poison" } }
    combat(true); lights(nil)
    for _, row in ipairs({ 1, 2 }) do
        s.raid[row] = hidden; event("GROUP_ROSTER_UPDATE"); lights(nil)
        for i = 1, 3 do advance(.25); lights(nil) end
        s.raid[row] = 1
        s.secretIndex.raid2 = 1
        event("UNIT_AURA", "raid2", { isFullUpdate = true }); advance(1); lights(nil)
        s.secretIndex.raid2 = nil; event("UNIT_AURA", "raid2"); lights(nil)
    end
    s.raid[1] = nil; event("GROUP_ROSTER_UPDATE"); lights(nil)
    s.raid[1] = 2
    advance(1); lights(8166)
    eq(s.rejectedReads, 0)
    s.auras.player = {}; event("UNIT_AURA", "player"); lights(nil)
    for _, timer in ipairs(s.timers) do check(timer.cancelled, "an idle roster retry is still running") end
end)
test("a new occupant's first harmful aura belongs to that member before a roster notification", function()
    zone("raid", 309); s.raid = { 1, 1 }; s.units.raid2 = { guid = "Player-A" }
    s.auras.player = { { spellId = 3358, dispelName = "Poison" } }
    combat(true); lights(8166)
    s.units.raid2 = { guid = "Player-B" }
    s.auras.raid2 = { { spellId = 24321, dispelName = "Poison" } }
    event("UNIT_AURA", "raid2"); lights(nil)
    s.secretIndex.raid2 = 1; event("GROUP_ROSTER_UPDATE"); lights(nil)
    s.units.raid2.guid = hidden; event("GROUP_ROSTER_UPDATE"); lights(nil)
    s.units.raid2.guid = "Player-B"; event("GROUP_ROSTER_UPDATE"); lights(nil)
    s.units.raid2 = { guid = "Player-C" }; s.auras.raid2 = {}
    event("GROUP_ROSTER_UPDATE"); lights(8166); eq(s.rejectedReads, 0)
end)
test("a danger seen before a new occupant is named persists until a public scan confirms removal", function()
    zone("raid", 309); s.raid = { 1, 1 }; s.units.raid2 = { guid = "Player-A" }
    s.auras.player = { { spellId = 3358, dispelName = "Poison" } }; combat(true); lights(8166)
    s.units.raid2.guid = hidden
    s.auras.raid2 = { { spellId = 24321, dispelName = "Poison" } }
    event("UNIT_AURA", "raid2"); lights(nil)
    s.units.raid2.guid = "Player-B"; s.secretIndex.raid2 = 1
    event("GROUP_ROSTER_UPDATE"); lights(nil)
    s.secretIndex.raid2 = nil; s.auras.raid2 = {}; event("UNIT_AURA", "raid2"); lights(8166)
end)
test("a public exception arriving during a partial roster follows its occupant to another raid slot", function()
    zone("raid", 309); s.raid = { 1, 1, 1 }
    s.units.raid2, s.units.raid3 = { guid = "Player-A" }, { guid = "Player-C" }
    s.auras.player = { { spellId = 3358, dispelName = "Poison" } }
    combat(true); lights(8166)
    s.units.raid2 = { guid = "Player-B" }; s.raid[1] = hidden
    s.auras.raid2 = { { spellId = 24321, dispelName = "Poison" } }
    event("UNIT_AURA", "raid2"); lights(nil)
    s.units.raid2, s.units.raid3 = s.units.raid3, s.units.raid2
    s.auras.raid2, s.auras.raid3 = {}, s.auras.raid2
    s.secretIndex.raid3 = 1; s.raid[1] = 1
    advance(1); lights(nil); check(not ns.PartyNeedsRetry(), "roster did not settle")
    s.raid[3] = 2; event("GROUP_ROSTER_UPDATE"); lights(8166)
    eq(s.rejectedReads, 0)
end)
test("provisional members keep vetoes and retry state across slot overwrites and moves while roster is pending", function()
    -- Failure mode 1: displaced provisional slot is overwritten before roster settles while occupant moves to a secret slot.
    zone("raid", 309); s.raid = { 1, 1, 1 }
    s.units.raid2, s.units.raid3 = { guid = "Player-A" }, { guid = "Player-C" }
    s.auras.player = { { spellId = 3358, dispelName = "Poison" } }
    combat(true); lights(8166)
    s.raid[1] = hidden
    s.units.raid2 = { guid = "Player-B" }
    s.auras.raid2 = { { spellId = 24321, dispelName = "Poison" } }
    event("UNIT_AURA", "raid2"); lights(nil)
    s.units.raid2, s.auras.raid2 = { guid = "Player-D" }, {}
    s.units.raid3, s.auras.raid3 = { guid = "Player-B" }, { { spellId = 24321, dispelName = "Poison" } }
    s.secretIndex.raid3 = 1
    event("UNIT_AURA", "raid2"); lights(nil)
    s.raid[1] = 1
    advance(1); lights(nil); check(not ns.PartyNeedsRetry(), "roster did not settle")
    s.raid[3] = 2; event("GROUP_ROSTER_UPDATE"); lights(8166); eq(s.rejectedReads, 0)

    -- Failure mode 2: destination UNIT_AURA arrives for the same GUID while roster is still pending (both directions).
    for _, move in ipairs({ { "raid2", "raid3", 3 }, { "raid3", "raid2", 2 } }) do
        local from, to, toIndex = move[1], move[2], move[3]
        setup()
        zone("raid", 309); s.raid = { 1, 1, 1 }
        s.units.raid2, s.units.raid3 = { guid = "Player-A" }, { guid = "Player-C" }
        s.auras.player = { { spellId = 3358, dispelName = "Poison" } }
        combat(true); lights(8166)
        s.raid[1] = hidden
        s.units[from] = { guid = "Player-B" }
        s.auras[from] = { { spellId = 26180, dispelName = "Poison" } }
        event("UNIT_AURA", from); lights(nil)
        s.units[to], s.auras[to], s.secretIndex[to] = { guid = "Player-B" }, s.auras[from], 1
        s.units[from], s.auras[from] = { guid = "Player-D" }, {}
        event("UNIT_AURA", to); lights(nil)
        s.raid[1] = 1
        advance(1); lights(nil); check(not ns.PartyNeedsRetry(), "roster did not settle")
        s.raid[toIndex] = 2; event("GROUP_ROSTER_UPDATE"); lights(8166); eq(s.rejectedReads, 0)
    end

    -- Anonymous provisional slot veto transfers when named and survives displacement to another secret slot.
    setup()
    zone("raid", 309); s.raid = { 1, 1, 1 }
    s.units.raid2, s.units.raid3 = { guid = "Player-A" }, { guid = "Player-C" }
    s.auras.player = { { spellId = 3358, dispelName = "Poison" } }
    combat(true); lights(8166)
    s.raid[1] = hidden
    s.units.raid2 = { guid = hidden }
    s.auras.raid2 = { { spellId = 24321, dispelName = "Poison" } }
    event("UNIT_AURA", "raid2"); lights(nil)
    s.units.raid2.guid = "Player-B"; s.secretIndex.raid2 = 1
    event("UNIT_AURA", "raid2"); lights(nil)
    s.units.raid2, s.auras.raid2, s.secretIndex.raid2 = { guid = "Player-D" }, {}, nil
    s.units.raid3, s.auras.raid3, s.secretIndex.raid3 = { guid = "Player-B" }, { { spellId = 24321, dispelName = "Poison" } }, 1
    event("UNIT_AURA", "raid2"); event("UNIT_AURA", "raid3")
    s.raid[1] = 1
    advance(1); lights(nil); check(not ns.PartyNeedsRetry(), "roster did not settle")
    s.raid[3] = 2; event("GROUP_ROSTER_UPDATE"); lights(8166); eq(s.rejectedReads, 0)

    -- Retry state on a provisional member survives slot overwrite and move before roster settles.
    setup()
    zone("raid", 309); s.raid = { 1, 1, 1 }
    s.units.raid2, s.units.raid3 = { guid = "Player-A" }, { guid = "Player-C" }
    combat(true)
    s.raid[1] = hidden
    s.units.raid2 = { guid = "Player-B" }; s.deniedIndex.raid2 = 1
    event("UNIT_AURA", "raid2"); eq(s.rejectedReads, 1)
    s.units.raid2, s.deniedIndex.raid2 = { guid = "Player-D" }, nil
    s.units.raid3, s.deniedIndex.raid3 = { guid = "Player-B" }, 1
    event("UNIT_AURA", "raid2")
    event("UNIT_AURA", "raid3"); eq(s.rejectedReads, 1)
    s.raid[1] = 1
    advance(1); eq(s.rejectedReads, 1); check(not ns.PartyNeedsRetry(), "roster did not settle")
    s.deniedIndex.raid3 = nil; s.auras.raid3 = { { spellId = 3427, dispelName = "Disease" } }
    event("UNIT_AURA", "raid3", { isFullUpdate = true }); lights(8170); eq(s.rejectedReads, 1)
end)
test("an unrelated unreadable raid row leaves a confirmed five-player subgroup operational", function()
    zone("raid", 309); s.raid = { 1, hidden, 1, 1, 1, 1 }
    s.units.raid2 = { guid = "Outside" }
    s.auras.raid2 = { { spellId = 24321, dispelName = "Poison" } }
    s.auras.player = { { spellId = 3358, dispelName = "Poison" } }
    combat(true); lights(8166); eq(s.auraReads.raid2, nil)
    check(not ns.PartyNeedsRetry(), "resolving other subgroups is unnecessary")
end)
test("an incomplete raid roster keeps resistance advice and releases Tremor when membership is known", function()
    zone("raid", 409); s.raid = { 1, hidden }; target(11982)
    combat(true); lights(8184)
    s.raid[2] = 2; advance(1); lights(8143)
end)
test("a denied unit recovers on a public full update without retrying every aura notification", function()
    zone("party", 43); s.units.party1 = { guid = "Player-A" }; combat(true)
    s.deniedIndex.party1 = 1; event("UNIT_AURA", "party1"); lights(nil); eq(s.rejectedReads, 1)
    for i = 1, 100 do event("UNIT_AURA", "party1") end
    eq(s.rejectedReads, 1)
    s.deniedIndex.party1 = nil
    s.auras.party1 = { { spellId = 3427, dispelName = "Disease" } }
    event("UNIT_AURA", "party1", { isFullUpdate = true }); lights(8170)
end)
test("bursts of denied full updates have a bounded retry and recover from the last pending update", function()
    zone("party", 43); s.units.party1 = { guid = "Player-A" }; combat(true)
    s.deniedIndex.party1 = 1; event("UNIT_AURA", "party1")
    local full = { isFullUpdate = true }
    for i = 1, 1026 do event("UNIT_AURA", "party1", full) end
    check(s.rejectedReads <= 2, "repeated a rejected read during the burst")
    s.deniedIndex.party1 = nil
    s.auras.party1 = { { spellId = 3427, dispelName = "Disease" } }
    advance(3); lights(8170)
    s.auras.party1 = {}; event("UNIT_AURA", "party1"); lights(nil)
    for _, timer in ipairs(s.timers) do check(timer.cancelled, "an aura retry is still running") end
end)
test("a queued full retry sleeps when new restrictions prohibit reads", function()
    zone("party", 43); s.units.party1 = { guid = "Player-A" }; combat(true)
    s.deniedIndex.party1 = 1
    for i = 1, 10 do event("UNIT_AURA", "party1", { isFullUpdate = true }) end
    check(ns.PartyNeedsRetry())
    local before = s.auraReads.party1
    s.secretAuras = true
    event("ADDON_RESTRICTION_STATE_CHANGED"); advance(); advance(3)
    eq(s.auraReads.party1, before); lights(nil)
    for _, timer in ipairs(s.timers) do check(timer.cancelled, "obsolete aura retry is still running") end
end)
test("a restored raid roster honors the full aura or restriction update that unblocks a member", function()
    for _, signal in ipairs({ "aura", "restriction" }) do
        setup(); zone("raid", 309); s.raid = { 1, 1 }; s.units.raid2 = { guid = "Player-B" }; combat(true)
        s.deniedIndex.raid2 = 1; event("UNIT_AURA", "raid2"); eq(s.rejectedReads, 1)
        s.raid[1] = hidden; event("GROUP_ROSTER_UPDATE")
        s.deniedIndex.raid2 = nil; s.auras.raid2 = { { spellId = 3427, dispelName = "Disease" } }
        if signal == "restriction" then event("ADDON_RESTRICTION_STATE_CHANGED"); advance(.1) end
        s.raid[1] = 1
        if signal == "aura" then
            s.now = s.now + 1  -- the full update arrives before the retry tick
            event("UNIT_AURA", "raid2", { isFullUpdate = true })
        else
            advance(1)
        end
        lights(8170); eq(s.rejectedReads, 1)
    end
end)
test("full updates due together reconcile a poison and a dispel exception before showing the next mark", function()
    zone("party", 43); s.units.party1, s.units.party2 = { guid = "Player-A" }, { guid = "Player-B" }
    combat(true)
    for _, unit in ipairs({ "party1", "party2" }) do
        s.deniedIndex[unit] = 1
        for i = 1, 3 do event("UNIT_AURA", unit, { isFullUpdate = true }) end
    end
    s.deniedIndex.party1, s.deniedIndex.party2 = nil, nil
    s.auras.party1 = { { spellId = 3358, dispelName = "Poison" } }
    s.auras.party2 = { { spellId = 24321, dispelName = "Poison" } }
    advance(3); lights(nil); check(not ns.PartyNeedsRetry())
    s.auras.party2 = {}; event("UNIT_AURA", "party2"); lights(8166)
end)
test("ending a boss encounter keeps public dispel evidence while the party is still fighting", function()
    zone("party", 43); s.units.party1 = { guid = "Player-A" }; s.units.target = { friendly = true }
    s.auras.party1 = { { spellId = 3358, dispelName = "Poison" } }
    combat(true); event("ENCOUNTER_START", 586); lights(8166)
    event("ENCOUNTER_END", 586, "", 1, 5, 1); lights(8166)
    s.auras.party1 = {}; event("UNIT_AURA", "party1"); lights(nil)
end)
test("an opaque aura ID retains its veto and a replacement clears it before a roster notice", function()
    zone("party", 43); target(60)
    s.units.party1, s.units.party2 = { guid = "Player-A" }, { guid = "Player-B" }
    s.auras.party1 = { { spellId = 3358, dispelName = "Poison" } }
    s.auras.party2 = { { spellId = 26180, dispelName = "Poison" } }
    combat(true); lights(nil)
    s.auras.party2[1].spellId = hidden
    event("UNIT_AURA", "party2"); lights(nil)
    s.units.party2.guid = hidden; event("GROUP_ROSTER_UPDATE"); lights(nil)
    s.units.party2.guid = "Player-C"
    event("UNIT_AURA", "party2"); lights(8166)
end)
test("unavailable or opaque permission checks never expose an old aura recommendation", function()
    zone("party", 43); target(60); s.units.party1 = {}
    s.auras.party1 = { { spellId = 3358, dispelName = "Poison" } }; combat(true); lights(8166)
    local reads, predicates = s.auraReads.party1, C_Secrets
    s.secretAuras = hidden
    event("UNIT_AURA", hidden, hidden); lights(nil)
    C_Secrets = nil
    event("GROUP_ROSTER_UPDATE"); lights(nil); eq(s.auraReads.party1, reads)
    s.secretAuras = false
    C_Secrets = { ShouldAurasBeSecret = predicates.ShouldAurasBeSecret }
    event("UNIT_AURA", "party1"); lights(nil); eq(s.auraReads.party1, reads)
    C_Secrets = predicates
    event("UNIT_AURA", "party1", { isFullUpdate = true }); lights(8166); eq(s.rejectedReads, 0)
end)
test("unsafe dispel auras protect the entire subgroup when the fight ID is unavailable", function()
    zone("party", 1); target(999993); s.units.party1, s.units.party2 = {}, {}; combat(true)
    s.auras.party1 = { { spellId = 3358, dispelName = "Poison" } }
    event("UNIT_AURA", "party1"); lights(8166)
    s.auras.party2 = { { spellId = 26180, dispelName = "Poison" } }
    event("UNIT_AURA", "party2"); lights(nil)
    event("UNIT_SPELLCAST_START", "target", nil, 5782); lights(nil)
    s.auras.party2 = {}; event("UNIT_AURA", "party2"); lights(8166)
    s.auras.party1 = { { spellId = 3427, dispelName = "Disease" }, { spellId = 28169, dispelName = "Disease" } }
    event("UNIT_AURA", "party1"); lights(8143)
end)
test("outdoor aura without a hostile target needs an identified NPC source", function()
    s.units.party1, s.units.duel = {}, { controlled = true, guid = "Player-1-42" }
    combat(true); s.auras.party1 = { { spellId = 3358, dispelName = "Poison", sourceUnit = "duel" } }
    event("UNIT_AURA", "party1"); lights(nil)
    creature("party1target", 999995); s.auras.party1[1].sourceUnit = "party1target"
    event("UNIT_AURA", "party1"); lights(8166)
    combat(false); lights(nil)
end)
test("outdoor poison and disease each need their own NPC source", function()
    s.units.party1, s.units.party2 = {}, {}; creature("party2target", 999995); combat(true)
    local poison = { spellId = 3358, dispelName = "Poison" }
    local disease = { spellId = 3427, dispelName = "Disease", sourceUnit = "party2target" }
    s.auras.party1 = { poison }; event("UNIT_AURA", "party1"); lights(nil)
    s.auras.party2 = { disease }; event("UNIT_AURA", "party2"); lights(8170)
    s.auras.party2 = {}; event("UNIT_AURA", "party2"); lights(nil)
    s.auras.party1 = { disease, poison }; event("UNIT_AURA", "party1"); lights(8170)
    poison.sourceUnit, disease.sourceUnit = "party2target", nil
    event("UNIT_AURA", "party1"); lights(8166)
    poison.sourceUnit = nil; event("UNIT_AURA", "party1"); lights(nil)
    target(60); lights(8166)
end)
test("Hakkar's protective poison blocks cleansing without suppressing a useful Tremor", function()
    zone("raid", 309); target(999991); s.units.party1 = {}; combat(true)
    s.auras.party1 = { { spellId = 3358, dispelName = "Poison" }, { spellId = 24321, dispelName = hidden } }
    event("UNIT_AURA", "party1"); lights(nil)
    event("UNIT_SPELLCAST_START", "target", nil, 5782); lights(8143)
    eq(ns.castRules[24320], nil); eq(ns.castRules[24321], nil)
end)
test("a dead trash caster cannot leave a combat-wide mark behind", function()
    zone("party", 3001); target(999991); combat(true)
    event("UNIT_SPELLCAST_START", "target", nil, 12737); lights(8181)
    s.units.target.dead = true; advance(); lights(nil)
    for _, timer in ipairs(s.timers) do check(timer.cancelled, "ticker after trash died") end
end)
test("Nanaya changes the pending resistance when a new crystal attack is seen", function()
    boss(3001, 261809, 3502); combat(true); lights(nil)
    event("UNIT_SPELLCAST_START", "target", nil, 12737); lights(8181)
    event("UNIT_SPELLCAST_START", "target", nil, 9532); lights(10595)
    cast(10595); advance(1); lights(nil)
    event("UNIT_SPELLCAST_START", "target", nil, 12737); lights(8181)
end)
test("identifying Nanaya after a new crystal attack keeps the latest school", function()
    zone("party", 3001); target(261809); combat(true)
    event("UNIT_SPELLCAST_START", "target", nil, 12737); lights(8181)
    event("ENCOUNTER_START", hidden); lights(nil)
    creature("boss1", 261809)
    event("UNIT_SPELLCAST_START", "boss1", nil, 9532); lights(10595)
    event("INSTANCE_ENCOUNTER_ENGAGE_UNIT"); lights(10595)
end)
test("PvP, player pets and protected aura fields never create a recommendation", function()
    zone("arena", 1); target(30); combat(true); event("UNIT_SPELLCAST_START", "target", nil, 5782); lights(nil)
    s.units.party1 = {}; s.auras.party1 = { { spellId = 3358, dispelName = "Poison" } }
    event("UNIT_AURA", "party1"); eq(s.auraReads.party1, nil); lights(nil)
    s.auras.party1 = {}; zone("none", 1); target(999996); s.units.target.controlled = true
    event("PLAYER_TARGET_CHANGED"); event("UNIT_SPELLCAST_START", "target", nil, 5782); lights(nil)
    zone("party", 1); target(999997)
    s.auras.party1 = { { spellId = hidden, dispelName = "Poison" }, { spellId = 3427, dispelName = hidden } }
    event("UNIT_AURA", "party1"); event("UNIT_SPELLCAST_SUCCEEDED", hidden, nil, 5782); lights(nil)
end)
test("scripted frost damage, periodic fire, roots and ungroundable volleys stay distinct", function()
    eq(ns.castRules[1282860][1], 8181); eq(ns.castRules[1293228][1], 8184)
    eq(ns.castRules[1280259][1], 8143); eq(ns.castRules[15230][1], 8177)
    eq(ns.castRules[1280356], nil); eq(ns.castRules[26180], nil); eq(ns.castRules[28169], nil)
    eq(ns.castRules[6533], nil)
end)
test("inaccessible cooldown and loss-of-control tables hide the mark without indexing", function()
    local opaque = setmetatable({}, {
        __index = function() error("indexed inaccessible table") end,
    })
    local getCooldown = C_Spell.GetSpellCooldown
    local getControl = C_Spell.GetSpellLossOfControlCooldownInfo
    local prevAccess = canaccesstable
    local ok, err = pcall(function()
        canaccesstable = function(value) return value ~= opaque end
        target(4699); lights(8166)

        C_Spell.GetSpellCooldown = function(id)
            if id == 61304 then return opaque end
            return getCooldown(id)
        end
        event("SPELL_UPDATE_COOLDOWN"); lights(nil)
        advance(); lights(nil)
        C_Spell.GetSpellCooldown = getCooldown
        advance(); lights(8166)

        C_Spell.GetSpellCooldown = function(id)
            if id == 8166 then return opaque end
            return getCooldown(id)
        end
        event("SPELL_UPDATE_COOLDOWN"); lights(nil)
        advance(); lights(nil)
        C_Spell.GetSpellCooldown = getCooldown
        advance(); lights(8166)

        C_Spell.GetSpellLossOfControlCooldownInfo = function(id)
            if id == 8166 then return opaque end
            return getControl(id)
        end
        event("SPELL_UPDATE_COOLDOWN"); lights(nil)
        advance(); lights(nil)
        C_Spell.GetSpellLossOfControlCooldownInfo = getControl
        advance(); lights(8166)
    end)
    canaccesstable = prevAccess
    C_Spell.GetSpellCooldown = getCooldown
    C_Spell.GetSpellLossOfControlCooldownInfo = getControl
    if not ok then error(err, 0) end
end)
test("Onyxia's Lair clears on a secret ENCOUNTER_END kill using the tracked encounter key", function()
    zone("raid", 249); target(10184); lights(8184)
    event("ENCOUNTER_START", 1084); lights(8184)
    event("ENCOUNTER_END", hidden, "", 9, 40, 0)
    target(10184); lights(8184)
    event("ENCOUNTER_START", 1084); lights(8184)
    event("ENCOUNTER_END", hidden, "", 9, 40, 1); lights(nil)
    target(10184); lights(nil)

    setup()
    zone("raid", 249); target(10184); lights(8184)
    event("ENCOUNTER_START", hidden); lights(nil)
    creature("boss1", 10184); event("INSTANCE_ENCOUNTER_ENGAGE_UNIT"); lights(8184)
    creature("boss1", nil); event("ENCOUNTER_END", hidden, "", 9, 40, 0)
    target(10184); lights(8184)

    target(nil); event("ENCOUNTER_START", hidden); lights(nil)
    creature("boss1", 10184); event("INSTANCE_ENCOUNTER_ENGAGE_UNIT"); lights(8184)
    creature("boss1", nil); event("ENCOUNTER_END", 999, "", 9, 40, 1)
    target(10184); lights(8184)

    target(nil); event("ENCOUNTER_START", hidden); lights(nil)
    creature("boss1", 10184); event("INSTANCE_ENCOUNTER_ENGAGE_UNIT"); lights(8184)
    creature("boss1", nil); event("ENCOUNTER_END", hidden, "", 9, 40, 1); lights(nil)
    target(10184); lights(nil)
end)
print(("%d totem advisor tests passed"):format(tests))
