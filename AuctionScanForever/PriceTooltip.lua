local _, addon = ...

local GOLD_COLOR = "|cffffd700"
local SILVER_COLOR = "|cffc7c7cf"
local COPPER_COLOR = "|cffeda55f"
local MUTED_COLOR = "|cff999999"

local LIVE_PREFIX = "拍卖行最新一口:"
local HISTORY_PATTERN = "^近%d+天参考价:"

local KNOWN_TOOLTIP_NAMES = {
    "GameTooltip",
    "ItemRefTooltip",
    "ShoppingTooltip1",
    "ShoppingTooltip2",
    "ItemRefShoppingTooltip1",
    "ItemRefShoppingTooltip2",
}

local ALLOWED_TOOLTIP_NAMES = {
    GameTooltip = true,
    ItemRefTooltip = true,
    ShoppingTooltip1 = true,
    ShoppingTooltip2 = true,
    ItemRefShoppingTooltip1 = true,
    ItemRefShoppingTooltip2 = true,
}

-- Classic / Forever neutral auction houses (Booty Bay, Gadgetzan, Everlook),
-- matching tools/import_auctions.py.
local NEUTRAL_MAP_IDS = {
    [210] = true,
    [1434] = true,
    [1446] = true,
    [1452] = true,
}

local NEUTRAL_ZONE_MARKERS = {
    "藏宝海湾",
    "荆棘谷",
    "加基森",
    "塔纳利斯",
    "永望镇",
    "冬泉谷",
    "booty bay",
    "gadgetzan",
    "everlook",
}

local markedTooltips = setmetatable({}, {__mode = "k"})
local clearHooked = setmetatable({}, {__mode = "k"})
local itemHooked = setmetatable({}, {__mode = "k"})
local processorHooked = setmetatable({}, {__mode = "k"})

local cacheSnapshot, cacheScannedAt, cacheListings, cacheKeysByID, cacheResolvedByID

local function isSecret(value)
    return issecretvalue ~= nil and issecretvalue(value)
end

local function publicNumber(value)
    if isSecret(value) or type(value) ~= "number" then return nil end
    if value ~= value or value == math.huge or value == -math.huge then return nil end
    return value
end

local function publicPositiveNumber(value)
    local num = publicNumber(value)
    if num and num > 0 then return num end
    return nil
end

local function publicPositiveInt(value)
    local num = publicPositiveNumber(value)
    if num and num == math.floor(num) then return num end
    return nil
end

local function publicNonNegInt(value)
    local num = publicNumber(value)
    if num and num >= 0 and num == math.floor(num) then return num end
    return nil
end

local function publicString(value)
    if isSecret(value) or type(value) ~= "string" or value == "" then return nil end
    return value
end

local function publicNonBlankString(value)
    local str = publicString(value)
    if str and str:find("%S") then return str end
    return nil
end

local function publicTable(value)
    if isSecret(value) or type(value) ~= "table" then return nil end
    return value
end

local function publicFunction(value)
    if isSecret(value) or type(value) ~= "function" then return nil end
    return value
end

local function readPublicInt(getter, ...)
    if not publicFunction(getter) then return nil end
    local ok, value = pcall(getter, ...)
    if not ok then return nil end
    return publicPositiveInt(value)
end

local function readPublicNonBlankString(getter, ...)
    if not publicFunction(getter) then return nil end
    local ok, value = pcall(getter, ...)
    if not ok then return nil end
    return publicNonBlankString(value)
end

local function getFrameName(frame)
    if not frame or not publicFunction(frame.GetName) then return nil end
    local ok, rawName = pcall(frame.GetName, frame)
    if not ok then return nil end
    return publicString(rawName)
end

function addon.FormatCopper(copper)
    local amount = publicNumber(copper)
    if not amount then return nil end
    local total = math.floor(amount + 0.5)
    if total < 0 then total = 0 end

    local gold = math.floor(total / 10000)
    local rem = total - gold * 10000
    local silver = math.floor(rem / 100)
    local bronze = rem - silver * 100

    local parts = {}
    if gold > 0 then
        parts[#parts + 1] = ("%s%.0f金|r"):format(GOLD_COLOR, gold)
    end
    if silver > 0 or (gold > 0 and bronze > 0) then
        parts[#parts + 1] = ("%s%d银|r"):format(SILVER_COLOR, silver)
    end
    if bronze > 0 or total == 0 then
        parts[#parts + 1] = ("%s%d铜|r"):format(COPPER_COLOR, bronze)
    end
    return table.concat(parts)
end

function addon.IsTooltipEnabled()
    local db = publicTable(AuctionScanForeverDB)
    if not db then return true end
    local flag = db.tooltipEnabled
    if isSecret(flag) then return true end
    return flag ~= false
end

local function extractItemString(link)
    link = publicString(link)
    if not link then return nil end
    return link:match("|H([^|]+)|h") or link:match("^([%w:%-]+)$")
end

local function parseItemIDFromString(itemString)
    if not itemString then return nil end
    local idStr = itemString:match("^item:(%d+):") or itemString:match("^item:(%d+)$")
    if idStr then
        return publicPositiveInt(tonumber(idStr))
    end
    return nil
end

local function normalizeItemString(itemString)
    itemString = publicString(itemString)
    if not itemString then return nil end
    if itemString:sub(1, 5) == "item:" then
        local parts = {}
        local pos = 1
        local len = #itemString
        while true do
            local colon = itemString:find(":", pos, true)
            if colon then
                parts[#parts + 1] = itemString:sub(pos, colon - 1)
                pos = colon + 1
            else
                parts[#parts + 1] = itemString:sub(pos, len)
                break
            end
        end
        -- Strip uniqueID (9), scanner linkLevel (10), and scanner specID (11)
        -- matching tools/import_auctions.py normalize_variant_key.
        if #parts >= 9 then parts[9] = "" end
        if #parts >= 10 then parts[10] = "" end
        if #parts >= 11 then parts[11] = "" end
        while #parts > 2 and parts[#parts] == "" do
            parts[#parts] = nil
        end
        return table.concat(parts, ":")
    end
    if itemString:sub(1, 10) == "battlepet:" then
        local parts = {}
        local pos = 1
        local len = #itemString
        while #parts < 7 do
            local colon = itemString:find(":", pos, true)
            if colon then
                parts[#parts + 1] = itemString:sub(pos, colon - 1)
                pos = colon + 1
            else
                parts[#parts + 1] = itemString:sub(pos, len)
                break
            end
        end
        return table.concat(parts, ":")
    end
    return itemString
end

local function isNeutralLocation(mapID, zone)
    local safeMap = publicPositiveInt(mapID)
    if safeMap and NEUTRAL_MAP_IDS[safeMap] then
        return true
    end
    local safeZone = publicString(zone)
    if safeZone then
        local lower = safeZone:lower()
        for i = 1, #NEUTRAL_ZONE_MARKERS do
            if lower:find(NEUTRAL_ZONE_MARKERS[i], 1, true) then
                return true
            end
        end
    end
    return false
end

local function currentPlayerLocation()
    local region = readPublicInt(GetCurrentRegion)
    local realm = readPublicNonBlankString(GetRealmName)
    local gameModeID = nil
    if not realm then
        local gameRules = publicTable(C_GameRules)
        if gameRules then
            gameModeID = readPublicInt(gameRules.GetCurrentGameModeRecordID)
        end
    end
    local faction = readPublicNonBlankString(UnitFactionGroup, "player")
    local mapAPI = publicTable(C_Map)
    local mapID = mapAPI and readPublicInt(mapAPI.GetBestMapForUnit, "player") or nil
    local zone = readPublicNonBlankString(GetRealZoneText) or readPublicNonBlankString(GetZoneText)
    return region, realm, gameModeID, faction, mapID, zone
end

local function selectLiveSnapshot()
    local db = publicTable(AuctionScanForeverDB)
    if not db then return nil end
    local snapshots = publicTable(db.snapshots)
    if not snapshots then return nil end
    local latestKey = publicString(db.latestKey)

    local curRegion, curRealm, curMode, curFaction, curMapID, curZone = currentPlayerLocation()
    local hasLocation = curRegion ~= nil and curFaction ~= nil and (curRealm ~= nil or curMode ~= nil)
    if not hasLocation then
        return latestKey and publicTable(snapshots[latestKey]) or nil
    end

    local inNeutral = isNeutralLocation(curMapID, curZone)
    local bestCapital, bestCapitalAt, bestCapitalKey = nil, -1, nil
    local bestNeutral, bestNeutralAt, bestNeutralKey = nil, -1, nil

    local function isBetter(snapAt, snapKey, curBest, curBestAt, curBestKey)
        if not curBest then return true end
        if snapAt ~= curBestAt then return snapAt > curBestAt end
        local isLatest = (latestKey ~= nil and snapKey == latestKey)
        local bestIsLatest = (latestKey ~= nil and curBestKey == latestKey)
        if isLatest ~= bestIsLatest then return isLatest end
        return tostring(snapKey) < tostring(curBestKey)
    end

    for snapKey, rawSnap in pairs(snapshots) do
        if not isSecret(snapKey) then
            local snap = publicTable(rawSnap)
            if snap and publicTable(snap.items) then
                local snapRegion = publicPositiveInt(snap.region)
                local snapFaction = publicNonBlankString(snap.playerFaction)
                local snapRealm = publicNonBlankString(snap.realm)
                local snapMode = publicPositiveInt(snap.gameModeID)

                local scopeMatches
                if curRealm then
                    scopeMatches = (snapRealm == curRealm)
                else
                    scopeMatches = (not snapRealm and snapMode == curMode)
                end

                if snapRegion == curRegion and snapFaction == curFaction and scopeMatches then
                    local snapAt = publicNumber(snap.scannedAt) or -1
                    if isNeutralLocation(snap.mapID, snap.zone) then
                        if isBetter(snapAt, snapKey, bestNeutral, bestNeutralAt, bestNeutralKey) then
                            bestNeutral, bestNeutralAt, bestNeutralKey = snap, snapAt, snapKey
                        end
                    else
                        if isBetter(snapAt, snapKey, bestCapital, bestCapitalAt, bestCapitalKey) then
                            bestCapital, bestCapitalAt, bestCapitalKey = snap, snapAt, snapKey
                        end
                    end
                end
            end
        end
    end

    if inNeutral then
        return bestNeutral or bestCapital
    end
    return bestCapital or bestNeutral
end

function addon.InvalidatePriceCache()
    cacheSnapshot = nil
    cacheScannedAt = nil
    cacheListings = nil
    cacheKeysByID = nil
    cacheResolvedByID = nil
end

local function mergeBucket(bucket, entry)
    local price = publicPositiveNumber(entry.minUnitBuyoutCopper)
    local listings = publicNonNegInt(entry.listings) or 0
    local quantity = publicNonNegInt(entry.quantity) or 0
    if not bucket then
        return {
            minUnitBuyoutCopper = price,
            listings = listings,
            quantity = quantity,
        }
    end
    if price and (not bucket.minUnitBuyoutCopper or price < bucket.minUnitBuyoutCopper) then
        bucket.minUnitBuyoutCopper = price
    end
    bucket.listings = bucket.listings + listings
    bucket.quantity = bucket.quantity + quantity
    return bucket
end

-- Build a lightweight itemID -> {rawKey, ...} index once per snapshot without
-- normalizing every item string up front; per-itemID normalization happens lazily on hover.
local function getSnapshotIndex(snapshot)
    local items = publicTable(snapshot.items)
    if not items then return nil, nil, nil end
    local scannedAt = publicNumber(snapshot.scannedAt)
    local listings = publicNumber(snapshot.listings)
    if cacheSnapshot == snapshot and cacheScannedAt == scannedAt and cacheListings == listings then
        return items, cacheKeysByID, cacheResolvedByID
    end

    local checkSecret = issecretvalue
    local typeFn = type
    local floorFn = math.floor
    local huge = math.huge
    local keysByID = {}
    for key, rawEntry in pairs(items) do
        if (not checkSecret or (not checkSecret(key) and not checkSecret(rawEntry)))
            and typeFn(rawEntry) == "table"
        then
            local rawID = rawEntry.itemID
            local entryID
            if (not checkSecret or not checkSecret(rawID))
                and typeFn(rawID) == "number" and rawID > 0 and rawID < huge and rawID == floorFn(rawID)
            then
                entryID = rawID
            elseif typeFn(key) == "number" and key > 0 and key < huge and key == floorFn(key) then
                entryID = key
            elseif typeFn(key) == "string" then
                entryID = parseItemIDFromString(key)
            end
            if entryID then
                local bucket = keysByID[entryID]
                if bucket then
                    bucket[#bucket + 1] = key
                else
                    keysByID[entryID] = { key }
                end
            end
        end
    end

    local resolvedByID = {}
    cacheSnapshot = snapshot
    cacheScannedAt = scannedAt
    cacheListings = listings
    cacheKeysByID = keysByID
    cacheResolvedByID = resolvedByID
    return items, keysByID, resolvedByID
end

local function resolveItemIDBuckets(items, keysByID, resolvedByID, id)
    local cached = resolvedByID[id]
    if cached ~= nil then
        return cached or nil
    end

    local keys = keysByID[id]
    if not keys then
        resolvedByID[id] = false
        return nil
    end

    local byNorm = {}
    local unlinkedBucket = nil
    local allBucket = nil

    for i = 1, #keys do
        local key = keys[i]
        local entry = publicTable(items[key])
        if entry then
            allBucket = mergeBucket(allBucket, entry)
            if type(key) == "string" then
                local norm = normalizeItemString(key)
                if norm then
                    byNorm[norm] = mergeBucket(byNorm[norm], entry)
                end
            elseif type(key) == "number" then
                unlinkedBucket = mergeBucket(unlinkedBucket, entry)
            end
        end
    end

    -- Plain items ("item:<id>") merge numeric unlinked entries so live buyout/counts
    -- agree with commodity-level item_id_snapshots.
    if unlinkedBucket then
        local plainKey = "item:" .. tostring(id)
        byNorm[plainKey] = mergeBucket(byNorm[plainKey], unlinkedBucket)
    end

    local resolved = {
        byNorm = byNorm,
        all = allBucket,
    }
    resolvedByID[id] = resolved
    return resolved
end

local function validLiveEntry(entry)
    entry = publicTable(entry)
    if not entry then return nil end
    local price = publicPositiveNumber(entry.minUnitBuyoutCopper)
    if not price then return nil end
    return {
        minUnitBuyoutCopper = price,
        listings = publicNonNegInt(entry.listings) or 0,
        quantity = publicNonNegInt(entry.quantity) or 0,
    }
end

function addon.LookupLivePrice(itemID, itemLink)
    local snapshot = selectLiveSnapshot()
    if not snapshot then return nil end

    local items, keysByID, resolvedByID = getSnapshotIndex(snapshot)
    if not items then return nil end

    local itemString = extractItemString(itemLink)
    local id = publicPositiveInt(itemID) or parseItemIDFromString(itemString)
    if not id then return nil end

    local resolved = resolveItemIDBuckets(items, keysByID, resolvedByID, id)
    if not resolved then return nil end

    if itemString then
        local norm = normalizeItemString(itemString)
        if norm then
            local variant = resolved.byNorm[norm]
            if variant then
                local valid = validLiveEntry(variant)
                if valid then return valid end
                if variant.listings > 0 then
                    -- This exact variant is listed as bid-only (no buyout):
                    -- never substitute another suffix/variant's buyout price.
                    return nil
                end
            end
        end
    end

    return validLiveEntry(resolved.all)
end

function addon.LookupHistoryPrice(itemID)
    local id = publicPositiveInt(itemID)
    if not id then return nil end
    local history = publicTable(addon.PriceHistory)
    if not history then return nil end
    local tuple = publicTable(history[id])
    if not tuple then return nil end

    local latestMin = publicPositiveNumber(tuple[1])
    local medianMin = publicPositiveNumber(tuple[2])
    if not latestMin or not medianMin then return nil end

    local meta = publicTable(addon.PriceHistoryMeta)
    local days = (meta and publicPositiveInt(meta.days)) or 7
    return {
        latestMin = latestMin,
        medianMin = medianMin,
        qty = publicNonNegInt(tuple[3]) or 0,
        samples = publicPositiveInt(tuple[4]) or 1,
        days = days,
    }
end

function addon.LookupItemPrice(itemID, itemLink)
    local itemString = extractItemString(itemLink)
    local id = publicPositiveInt(itemID) or parseItemIDFromString(itemString)
    local live = addon.LookupLivePrice(id, itemLink)
    local history = addon.LookupHistoryPrice(id)
    return live, history
end

local function isExcludedCountOwner(owner)
    local ownerName = getFrameName(owner)
    if ownerName then
        if ownerName == "MainMenuBarBackpackButton"
            or ownerName == "KeyRingButton"
            or ownerName:match("^CharacterBag%d+Slot$")
            or ownerName:match("^CharacterReagentBag%d+Slot$")
            or ownerName:match("^ActionButton%d+$")
            or ownerName:match("^MultiBar.*Button%d+$")
            or ownerName:match("^PetActionButton%d+$")
            or ownerName:match("^OverrideActionBarButton%d+$")
            or ownerName:match("^StanceButton%d+$")
            or ownerName:match("^BT4Button%d+$")
            or ownerName:match("^ElvUI_Bar%d+Button%d+$")
            or ownerName:match("^DominosActionButton%d+$")
        then
            return true
        end
    end
    if publicPositiveInt(owner.action) then
        return true
    end
    return false
end

local function isContainerSlotButton(owner, parent)
    if publicFunction(owner.GetBagID) or publicFunction(owner.GetSlotAndBagID) then
        return true
    end
    local ownerName = getFrameName(owner)
    if ownerName then
        if ownerName:match("^ContainerFrame%d+Item%d+$")
            or ownerName:match("^BankFrameItem%d+$")
            or ownerName:match("^ReagentBankFrameItem%d+$")
            or ownerName:match("^AccountBankPanel")
        then
            return true
        end
    end
    if parent then
        local parentName = getFrameName(parent)
        if parentName then
            if parentName == "ContainerFrameCombinedBags"
                or parentName:match("^ContainerFrame%d+$")
                or parentName == "BankFrame"
                or parentName == "BankSlotsFrame"
            then
                return true
            end
        end
        if publicFunction(parent.GetParent) then
            local okGrand, rawGrand = pcall(parent.GetParent, parent)
            local grand = okGrand and publicTable(rawGrand) or nil
            local grandName = getFrameName(grand)
            if grandName == "ContainerFrameCombinedBags" then
                return true
            end
        end
    end
    return false
end

-- Returns (count, mismatched): count includes 1 when infoID == expectedItemID so
-- authoritative container slots never fall through to owner.Count/owner.count heuristics.
local function readContainerStackCount(bag, slot, expectedItemID)
    if bag == nil or slot == nil then return nil, false end
    local containerAPI = publicTable(C_Container)
    if containerAPI and publicFunction(containerAPI.GetContainerItemInfo) then
        local ok, info = pcall(containerAPI.GetContainerItemInfo, bag, slot)
        if ok then
            info = publicTable(info)
            if info then
                local infoID = publicPositiveInt(info.itemID)
                if infoID == expectedItemID then
                    local count = publicPositiveInt(info.stackCount)
                    if count then return count, false end
                elseif infoID then
                    return nil, true
                end
            end
        end
    elseif publicFunction(GetContainerItemInfo) then
        local ok, _, stackCount, _, _, _, _, _, _, _, infoID = pcall(GetContainerItemInfo, bag, slot)
        if ok then
            local safeID = publicPositiveInt(infoID)
            if safeID == expectedItemID then
                local count = publicPositiveInt(stackCount)
                if count then return count, false end
            elseif safeID then
                return nil, true
            end
        end
    end
    return nil, false
end

local function readStackCount(tooltip, data, expectedItemID)
    if data then
        local fromData = publicPositiveInt(data.stackCount)
            or publicPositiveInt(data.count)
            or publicPositiveInt(data.quantity)
        if fromData then
            return fromData > 1 and fromData or nil
        end
    end

    if not tooltip or not publicFunction(tooltip.GetOwner) then return nil end
    local okOwner, rawOwner = pcall(tooltip.GetOwner, tooltip)
    local owner = okOwner and publicTable(rawOwner) or nil
    if not owner then return nil end

    if isExcludedCountOwner(owner) then
        return nil
    end

    -- Modern bag button mixin (GetBagID + GetID)
    if expectedItemID and publicFunction(owner.GetBagID) and publicFunction(owner.GetID) then
        local okBag, rawBag = pcall(owner.GetBagID, owner)
        local okSlot, rawSlot = pcall(owner.GetID, owner)
        local bag = okBag and publicNumber(rawBag) or nil
        local slot = okSlot and publicPositiveInt(rawSlot) or nil
        if bag and bag == math.floor(bag) and slot then
            local count, mismatched = readContainerStackCount(bag, slot, expectedItemID)
            if count then
                return count > 1 and count or nil
            end
            if mismatched then
                return nil
            end
        end
    end

    -- Modern bag button mixin (GetSlotAndBagID)
    if expectedItemID and publicFunction(owner.GetSlotAndBagID) then
        local okSB, rawSlot, rawBag = pcall(owner.GetSlotAndBagID, owner)
        local bag = okSB and publicNumber(rawBag) or nil
        local slot = okSB and publicPositiveInt(rawSlot) or nil
        if bag and bag == math.floor(bag) and slot then
            local count, mismatched = readContainerStackCount(bag, slot, expectedItemID)
            if count then
                return count > 1 and count or nil
            end
            if mismatched then
                return nil
            end
        end
    end

    -- Classic container/bank slot button (parent:GetID() + owner:GetID())
    if expectedItemID and publicFunction(owner.GetParent) and publicFunction(owner.GetID) then
        local okParent, rawParent = pcall(owner.GetParent, owner)
        local parent = okParent and publicTable(rawParent) or nil
        if parent and publicFunction(parent.GetID) and isContainerSlotButton(owner, parent) then
            local okBag, rawBag = pcall(parent.GetID, parent)
            local okSlot, rawSlot = pcall(owner.GetID, owner)
            local bag = okBag and publicNumber(rawBag) or nil
            local slot = okSlot and publicPositiveInt(rawSlot) or nil
            if bag and bag == math.floor(bag) and slot then
                local count, mismatched = readContainerStackCount(bag, slot, expectedItemID)
                if count then
                    return count > 1 and count or nil
                end
                if mismatched then
                    return nil
                end
            end
        end
    end

    -- Direct numeric count field (e.g., merchant/mail/loot buttons)
    local directCount = publicPositiveInt(owner.count)
    if directCount then
        return directCount > 1 and directCount or nil
    end

    -- Count FontString on the owning slot button
    local countText = publicTable(owner.Count)
    if countText and publicFunction(countText.GetText) then
        local okText, rawText = pcall(countText.GetText, countText)
        local text = okText and publicString(rawText) or nil
        if text and text:match("^%d+$") then
            local parsed = publicPositiveInt(tonumber(text))
            if parsed and parsed > 1 then return parsed end
        end
    end

    return nil
end

local function safeNumLines(tooltip)
    if not publicFunction(tooltip.NumLines) then return nil end
    local ok, n = pcall(tooltip.NumLines, tooltip)
    if ok then return publicNonNegInt(n) end
    return nil
end

-- Returns (foundPriceLine, inspectedAnyLine).
local function checkExistingPriceLine(tooltip, numLines)
    if not numLines or numLines <= 0 then return false, false end
    local tipName = getFrameName(tooltip)
    if not tipName then return false, false end

    local inspected = false
    for i = 1, numLines do
        local lineObj = publicTable(_G[tipName .. "TextLeft" .. i])
        if lineObj and publicFunction(lineObj.GetText) then
            local okText, rawText = pcall(lineObj.GetText, lineObj)
            local text = okText and publicString(rawText) or nil
            if text then
                inspected = true
                if text:sub(1, #LIVE_PREFIX) == LIVE_PREFIX or text:match(HISTORY_PATTERN) then
                    return true, true
                end
            end
        end
    end
    return false, inspected
end

function addon.ClearTooltipMark(tooltip)
    if isSecret(tooltip) or type(tooltip) ~= "table" then return end
    markedTooltips[tooltip] = nil
end

local function ensureClearHook(tooltip)
    if clearHooked[tooltip] or not publicFunction(tooltip.HookScript) then return end
    clearHooked[tooltip] = true
    local function tryHook(scriptName)
        if publicFunction(tooltip.HasScript) then
            local ok, has = pcall(tooltip.HasScript, tooltip, scriptName)
            if not ok or isSecret(has) or not has then return end
        end
        pcall(tooltip.HookScript, tooltip, scriptName, function(tip)
            addon.ClearTooltipMark(tip)
        end)
    end
    tryHook("OnTooltipCleared")
    tryHook("OnHide")
end

local function isAllowedTooltip(tooltip)
    tooltip = publicTable(tooltip)
    if not tooltip then return false end
    for i = 1, #KNOWN_TOOLTIP_NAMES do
        local known = publicTable(_G[KNOWN_TOOLTIP_NAMES[i]])
        if known and rawequal(tooltip, known) then
            return true
        end
    end
    local name = getFrameName(tooltip)
    if name and ALLOWED_TOOLTIP_NAMES[name] then
        local existing = publicTable(_G[name])
        if not existing or rawequal(existing, tooltip) then
            return true
        end
    end
    return false
end

local function addPriceLine(tooltip, left, right, lr, lg, lb)
    if publicFunction(tooltip.AddDoubleLine) then
        pcall(tooltip.AddDoubleLine, tooltip, left, right, lr, lg, lb, 1, 1, 1)
    elseif publicFunction(tooltip.AddLine) then
        pcall(tooltip.AddLine, tooltip, left .. " " .. right, lr, lg, lb)
    end
end

function addon.DecorateTooltip(tooltip, itemID, itemLink, stackCount, dataInstanceID)
    tooltip = publicTable(tooltip)
    if not tooltip then return false end
    if not addon.IsTooltipEnabled() then return false end
    if not publicFunction(tooltip.AddDoubleLine) and not publicFunction(tooltip.AddLine) then return false end

    if publicFunction(tooltip.IsForbidden) then
        local ok, forbidden = pcall(tooltip.IsForbidden, tooltip)
        if not ok or isSecret(forbidden) or forbidden then return false end
    end

    local safeLink = publicString(itemLink)
    local itemString = extractItemString(safeLink)
    local safeID = publicPositiveInt(itemID) or parseItemIDFromString(itemString)
    if not safeID then return false end

    local live, history = addon.LookupItemPrice(safeID, safeLink)
    if not live and not history then return false end

    local safeStack = publicPositiveInt(stackCount)
    if safeStack and safeStack <= 1 then safeStack = nil end
    local safeInstanceID = publicNonNegInt(dataInstanceID)

    local beforeLines = safeNumLines(tooltip)
    local hasLine, inspectedLines = checkExistingPriceLine(tooltip, beforeLines)
    if hasLine then
        return false
    end

    local dedupeKey = (itemString or tostring(safeID)) .. "#" .. tostring(safeStack or 1)
    if not inspectedLines then
        local mark = markedTooltips[tooltip]
        if mark then
            if safeInstanceID ~= nil and mark.dataInstanceID ~= nil then
                if mark.dataInstanceID == safeInstanceID then
                    return false
                end
            elseif mark.key == dedupeKey then
                if beforeLines == nil or mark.numLines == nil or beforeLines >= mark.numLines then
                    return false
                end
            end
        end
    end

    local added = false
    if live then
        local priceText = addon.FormatCopper(live.minUnitBuyoutCopper)
        if priceText then
            local right = ("%s %s(挂单 %d / 件数 %d)|r"):format(
                priceText, MUTED_COLOR, live.listings, live.quantity)
            addPriceLine(tooltip, LIVE_PREFIX, right, 1, 0.82, 0)
            added = true
        end
    end

    if history then
        local latestText = addon.FormatCopper(history.latestMin)
        local medianText = addon.FormatCopper(history.medianMin)
        if latestText and medianText then
            local left = ("近%d天参考价:"):format(history.days)
            local right = ("最新 %s / 中位 %s"):format(latestText, medianText)
            addPriceLine(tooltip, left, right, 0.78, 0.86, 1)
            added = true
        end
    end

    if added and safeStack and safeStack > 1 then
        local unitPrice = (live and live.minUnitBuyoutCopper) or (history and history.latestMin)
        local totalText = unitPrice and addon.FormatCopper(unitPrice * safeStack)
        if totalText then
            local left = ("整组 x%d:"):format(safeStack)
            addPriceLine(tooltip, left, totalText, 0.9, 0.85, 0.65)
        end
    end

    if added then
        markedTooltips[tooltip] = {
            key = dedupeKey,
            numLines = safeNumLines(tooltip),
            dataInstanceID = safeInstanceID,
        }
    end
    return added
end

local function extractTooltipItem(tooltip, data)
    local safeData = publicTable(data)
    local itemID = safeData and publicPositiveInt(safeData.id) or nil
    local itemLink = safeData and publicString(safeData.hyperlink) or nil

    if itemLink and itemID then
        local linkID = parseItemIDFromString(extractItemString(itemLink))
        if linkID and linkID ~= itemID then
            itemLink = nil
        end
    end

    if not itemLink and safeData then
        local guid = publicString(safeData.guid)
        local itemAPI = publicTable(C_Item)
        if guid and itemAPI and publicFunction(itemAPI.GetItemLinkByGUID) then
            local ok, rawGuidLink = pcall(itemAPI.GetItemLinkByGUID, guid)
            if ok then
                local guidLink = publicString(rawGuidLink)
                if guidLink then
                    local guidID = parseItemIDFromString(extractItemString(guidLink))
                    if not itemID or not guidID or guidID == itemID then
                        itemLink = guidLink
                    end
                end
            end
        end
    end

    if (not itemID or not itemLink) and publicFunction(tooltip.GetItem) then
        local ok, _, rawTipLink, rawTipID = pcall(tooltip.GetItem, tooltip)
        if ok then
            local tipLink = publicString(rawTipLink)
            local tipID = publicPositiveInt(rawTipID)
            if not itemLink and tipLink then
                local linkID = parseItemIDFromString(extractItemString(tipLink))
                if itemID then
                    if linkID == itemID or (not linkID and tipID == itemID) then
                        itemLink = tipLink
                    end
                else
                    itemLink = tipLink
                end
            end
            if not itemID then
                itemID = tipID
            end
        end
    end

    if not itemID and itemLink then
        itemID = parseItemIDFromString(extractItemString(itemLink))
        if not itemID then
            local itemAPI = publicTable(C_Item)
            local instant = (itemAPI and publicFunction(itemAPI.GetItemInfoInstant))
                or publicFunction(GetItemInfoInstant)
            if instant then
                local ok, resolvedID = pcall(instant, itemLink)
                if ok then itemID = publicPositiveInt(resolvedID) end
            end
        end
    end

    return itemID, itemLink, safeData
end

function addon.OnTooltipData(tooltip, data)
    tooltip = publicTable(tooltip)
    if not tooltip then return false end
    local itemID, itemLink, safeData = extractTooltipItem(tooltip, data)
    if not itemID then return false end
    local stackCount = readStackCount(tooltip, safeData, itemID)
    local dataInstanceID = safeData and publicNonNegInt(safeData.dataInstanceID) or nil
    return addon.DecorateTooltip(tooltip, itemID, itemLink, stackCount, dataInstanceID)
end

function addon.OnTooltipSetItem(tooltip)
    return addon.OnTooltipData(tooltip, nil)
end

local function installKnownClearHooks()
    for i = 1, #KNOWN_TOOLTIP_NAMES do
        local tip = publicTable(_G[KNOWN_TOOLTIP_NAMES[i]])
        if tip then
            ensureClearHook(tip)
        end
    end
end

function addon.InstallTooltipHooks()
    installKnownClearHooks()

    local enumAPI = publicTable(Enum)
    local tooltipDataType = enumAPI and publicTable(enumAPI.TooltipDataType) or nil
    local itemType = tooltipDataType and tooltipDataType.Item
    if isSecret(itemType) then itemType = nil end

    local processor = publicTable(TooltipDataProcessor)
    if processor and publicFunction(processor.AddTooltipPostCall) and itemType ~= nil then
        if processorHooked[processor] then
            return "processor"
        end
        local ok = pcall(processor.AddTooltipPostCall, itemType, function(tooltip, data)
            if not isAllowedTooltip(tooltip) then return end
            addon.OnTooltipData(tooltip, data)
        end)
        if ok then
            processorHooked[processor] = true
            return "processor"
        end
    end

    local hookedAny = false
    local function hookClassic(tooltip)
        tooltip = publicTable(tooltip)
        if not tooltip or not publicFunction(tooltip.HookScript) then return end
        if itemHooked[tooltip] then
            hookedAny = true
            return
        end
        local ok = pcall(tooltip.HookScript, tooltip, "OnTooltipSetItem", function(tip)
            addon.OnTooltipSetItem(tip)
        end)
        if ok then
            itemHooked[tooltip] = true
            ensureClearHook(tooltip)
            hookedAny = true
        end
    end

    for i = 1, #KNOWN_TOOLTIP_NAMES do
        hookClassic(_G[KNOWN_TOOLTIP_NAMES[i]])
    end
    return hookedAny and "classic" or "none"
end

addon.InstallTooltipHooks()
