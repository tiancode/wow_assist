local _, addon = ...

local BATCH = 16
local INTERVAL = 0.2
local MAX_PENDING = 48
local ITEM_TIMEOUT = 12

-- A lookup by ID describes the base item. Only the auction API knows a lot's variant.
function addon.BaseItemInfo(id)
    local api = C_Item
    if not (api and api.IsItemDataCachedByID and api.GetItemInfo) then return end
    local ok, cached = pcall(api.IsItemDataCachedByID, id)
    if not ok or (issecretvalue and issecretvalue(cached)) or not cached then return end
    local available, name, link = pcall(api.GetItemInfo, id)
    if not available or (issecretvalue and (issecretvalue(name) or issecretvalue(link))) then return end
    if type(name) ~= "string" or name == "" or type(link) ~= "string" then return end
    local payload = link:match("|H([^|]+)|h%[[^]]+%]|h")
    local linkedID = payload and (payload:match("^item:(%d+):") or payload:match("^item:(%d+)$"))
    if tonumber(linkedID) == id then return name, link end
end

-- Each ID is queued once. Market requests stay with the scanner.
function addon.LoadBaseItems(ids, onReady, onFinished)
    local api = C_Item
    if #ids == 0 or not (api and api.RequestLoadItemDataByID and api.IsItemDataCachedByID and api.GetItemInfo) then
        return
    end
    local job = {total = #ids, processed = 0}
    local cursor, inFlight, pending = 1, 0, {}
    local deadline = GetTime() + 2 * ITEM_TIMEOUT + math.ceil(#ids / BATCH) * INTERVAL * 2
    local timer, stopped

    function job:Cancel()
        stopped = true
        if timer then timer:Cancel() end
    end

    local function step()
        if stopped then return end
        timer = nil
        local now = GetTime()
        for id, expires in pairs(pending) do
            local name, link = addon.BaseItemInfo(id)
            if stopped then return end
            if link or now >= expires then
                pending[id] = nil
                inFlight = inFlight - 1
                job.processed = job.processed + 1
                if link then onReady(id, name, link) end
            end
        end
        if now < deadline then
            local limit = math.min(#ids, cursor + BATCH - 1)
            while cursor <= limit and inFlight < MAX_PENDING and not stopped do
                local id = ids[cursor]
                cursor = cursor + 1
                local name, link = addon.BaseItemInfo(id)
                if stopped then return end
                if link then
                    job.processed = job.processed + 1
                    onReady(id, name, link)
                elseif pcall(api.RequestLoadItemDataByID, id) then
                    pending[id] = now + ITEM_TIMEOUT
                    inFlight = inFlight + 1
                else
                    job.processed = job.processed + 1
                end
            end
        end
        if stopped then return end
        if (cursor > #ids and inFlight == 0) or now >= deadline then
            stopped = true
            onFinished()
        else
            timer = C_Timer.NewTimer(INTERVAL, step)
        end
    end
    timer = C_Timer.NewTimer(0, step)
    return job
end
