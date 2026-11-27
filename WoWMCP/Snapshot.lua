local _, M = ...
local listType = {}
function M.list() return setmetatable({}, listType) end

local function exposed(value)
    return not (issecretvalue and issecretvalue(value))
       and not (type(value) == "table" and canaccesstable and not canaccesstable(value))
end
local function public(value) if exposed(value) then return value end end
M.public, M.exposed = public, exposed

-- Some Forever APIs or individual return values can be unavailable during combat.
local function read(fn, ...)
    if not fn then return nil end
    local ok, a, b = pcall(fn, ...)
    if ok then return public(a), public(b) end
end

local function field(t, key)
    return t[key]
end
M.read = read
function M.field(t, key)
    if t then return read(field, t, key) end
end
function M.now()
    return read(time) or read(GetServerTime)
end

local function questAt(watch)
    local api = C_QuestLog or {}
    local id = read(api.GetQuestIDForQuestWatchIndex, watch)
    local index = id and read(api.GetLogIndexForQuestID, id) or read(GetQuestIndexForWatch, watch)
    local title = id and read(api.GetTitleForQuestID, id)
    if index and not title then
        local info = read(api.GetInfo, index)
        if info then
            title = read(field, info, "title")
            id = id or read(field, info, "questID")
        elseif GetQuestLogTitle then
            local ok, name, _, _, _, _, _, _, questID = pcall(GetQuestLogTitle, index)
            if ok then title, id = public(name), id or public(questID) end
        end
    end
    if not (title or id) then return nil end
    local quest = { id = id, title = title }
    local objectives = id and read(api.GetQuestObjectives, id)
    if objectives then
        for i = 1, 12 do
            local obj = read(field, objectives, i)
            if not obj then break end
            if read(field, obj, "finished") == false then
                quest.objective = read(field, obj, "text")
                break
            end
        end
    elseif index and GetQuestLogLeaderBoard then
        for i = 1, read(GetNumQuestLeaderBoards, index) or 0 do
            local ok, text, _, done = pcall(GetQuestLogLeaderBoard, i, index)
            if ok and (not issecretvalue or not issecretvalue(done)) and not done then
                quest.objective = public(text)
                break
            end
        end
    end
    return quest
end

local function unit(token)
    return { name = read(UnitName, token), class = read(UnitClass, token), level = read(UnitLevel, token),
             health = read(UnitHealth, token), max_health = read(UnitHealthMax, token) }
end
M.unit = unit

function M.snapshot()
    local state = { v = 1, at = M.now(), player = unit("player"),
                    zone = read(GetZoneText), subzone = read(GetSubZoneText), quests = M.list() }
    local combat = read(UnitAffectingCombat, "player")
    if combat ~= nil then state.in_combat = combat and true or false end
    local exists = read(UnitExists, "target")
    if exists then state.target = unit("target") end
    local map = C_Map and read(C_Map.GetBestMapForUnit, "player")
    if map then
        state.map_id = map
        local pos = read(C_Map.GetPlayerMapPosition, map, "player")
        if pos then
            local getXY = M.field(pos, "GetXY")
            if getXY then
                local x, y = read(getXY, pos)
                if type(x) == "number" and type(y) == "number"
                   and x == x and y == y and math.abs(x) < math.huge and math.abs(y) < math.huge then
                    state.x, state.y = math.floor(x * 1000 + .5) / 10, math.floor(y * 1000 + .5) / 10
                end
            end
        end
    end
    state.tracked_count = read(C_QuestLog and C_QuestLog.GetNumQuestWatches or GetNumQuestWatches)
    for i = 1, math.min(state.tracked_count or 0, 3) do
        local quest = questAt(i)
        if quest then state.quests[#state.quests + 1] = quest end
    end
    return state
end

local function quote(value)
    return '"' .. value:gsub('[%c\\"]', function(c)
        if c == '"' or c == "\\" then return "\\" .. c end
        return string.format("\\u%04x", c:byte())
    end) .. '"'
end

-- Unescaped control bytes cannot occur inside a JSON string. Use them for
-- frequent key prefixes; unknown keys still carry their complete names.
local keyCode = {}
for i, key in ipairs({"v", "at", "player", "target", "zone", "subzone", "map_id", "x", "y",
                      "in_combat", "tracked_count", "quests", "name", "class", "level",
                      "health", "max_health", "id", "title", "objective"}) do
    keyCode[key] = string.char(i)
end

local function json(value, step)
    local kind = type(value)
    if kind == "string" then return quote(value) end
    if kind == "number" then
        if value ~= value or value == math.huge or value == -math.huge then return "null" end
        return tostring(value)
    end
    if kind == "boolean" then return tostring(value) end
    local parts = {}
    if getmetatable(value) == listType or value[1] ~= nil then
        for i, item in ipairs(value) do
            parts[i] = json(item, step)
            if step and i%8 == 0 then step() end
        end
        return "[" .. table.concat(parts, ",") .. "]"
    end
    for key, item in pairs(value) do
        parts[#parts + 1] = (keyCode[key] or quote(key) .. ":") .. json(item, step)
    end
    table.sort(parts)
    return "{" .. table.concat(parts, ",") .. "}"
end

local function uint32(n)
    n = math.floor(n)
    return string.char(math.floor(n / 16777216) % 256, math.floor(n / 65536) % 256,
                       math.floor(n / 256) % 256, n % 256)
end
M.uint32 = uint32

-- Every physical QR is 176 bytes in byte mode: version 9, ECC M, 53 modules.
-- The four-module quiet zone gives a constant 61-module square.
M.frameBytes, M.frameChunk = 176, 135
function M.fixedFrame(kind, session, rev, stamp, data, codec, length, checksum, index)
    local chunk = data:sub((index-1)*M.frameChunk+1, index*M.frameChunk)
    assert(#session==8 and #chunk>0)
    return "WoWMCP3"..kind..codec..session..uint32(rev)..uint32(stamp)..uint32(length)..
           uint32(checksum)..uint32(#data)..uint32(index)..chunk..string.rep("\0",M.frameChunk-#chunk)
end

function M.livePackets(state, session, step)
    local data,codec,length,sum = M.packDocument(state,step)
    local packets = {}
    for i=1,math.ceil(#data/M.frameChunk) do
        packets[i] = M.fixedFrame("L",session,state.at,state.at,data,codec,length,sum,i)
    end
    return packets
end

local sbyte = string.byte
function M.packDocument(document, step)
    local body = json(document, step)
    local a, b, len = 1, 0, #body
    for start = 1, len, 256 do
        local stop = start + 255
        if stop > len then stop = len end
        for i = start, stop do
            a = a + sbyte(body, i)
            b = b + a
        end
        a = a % 65521
        b = b % 65521
        if step and stop % 1024 == 0 then step() end
    end
    local data, codec = body, "K"
    local method = Enum and Enum.CompressionMethod and Enum.CompressionMethod.Deflate
    if method and C_EncodingUtil and C_EncodingUtil.CompressString then
        local ok, compressed = pcall(C_EncodingUtil.CompressString, body, method)
        if ok and type(compressed) == "string" and #compressed > 0 and #compressed < #body then
            data, codec = compressed, "D"
        end
    end
    return data, codec, #body, b * 65536 + a
end

function M.messages(state, step)
    local data, codec, length, checksum = M.packDocument(state, step)
    -- A 2,000-byte part plus its envelope fits a standard QR symbol at ECC M.
    -- Every part names the same snapshot and carries the full uncompressed checksum.
    local chunk = 2000
    local count = math.ceil(#data / chunk)
    assert(count <= 255 and length <= 1024 * 1024, "WoWMCP snapshot exceeds the protocol limit")
    local header = "WoWMCP2" .. codec .. uint32(state.at) .. uint32(length) .. uint32(checksum) .. string.char(count)
    local parts = {}
    for i = 1, count do
        parts[i] = header .. string.char(i) .. data:sub((i - 1) * chunk + 1, i * chunk)
    end
    return parts
end
