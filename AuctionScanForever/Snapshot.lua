local _, addon = ...

local function publicLabel(value)
    if issecretvalue and issecretvalue(value) then return end
    if type(value) == "number" and value > 0 and value % 1 == 0 then return value end
    if type(value) == "string" and value:find("%S") then return value end
end

local function readLabel(getter, ...)
    if not getter then return end
    local ok, first, second = pcall(getter, ...)
    if ok then return publicLabel(first), publicLabel(second) end
end

function addon.FillLocation(snapshot)
    snapshot.region = snapshot.region or readLabel(GetCurrentRegion)
    snapshot.realm = snapshot.realm or readLabel(GetRealmName)
    snapshot.playerFaction = snapshot.playerFaction or readLabel(UnitFactionGroup, "player")
    snapshot.mapID = snapshot.mapID or readLabel(C_Map and C_Map.GetBestMapForUnit, "player")
    snapshot.zone = snapshot.zone or readLabel(GetRealZoneText) or readLabel(GetZoneText)
    if not snapshot.realm and not snapshot.gameModeID then
        snapshot.gameModeID = readLabel(C_GameRules and C_GameRules.GetCurrentGameModeRecordID)
        if not snapshot.gameModeID and not snapshot.character then
            -- On Forever the second part of UnitFullName is the character's surname.
            local first, surname = readLabel(UnitFullName, "player")
            if first and surname then snapshot.character = first .. "-" .. surname end
        end
    end
end

function addon.SnapshotKey(snapshot)
    local prefix, identity = "", snapshot.realm
    if not identity then
        if snapshot.gameModeID then
            prefix, identity = "mode/", snapshot.gameModeID
        else
            prefix, identity = "character/", snapshot.character
        end
    end
    local place = snapshot.mapID or snapshot.zone
    local key = prefix .. table.concat({snapshot.region or "", identity or "", snapshot.playerFaction or "", place or ""}, "/")
    if snapshot.region and identity and snapshot.playerFaction and place then return key end
    return "unassigned/" .. key, true
end

function addon.ReadListing(snapshot, index, lastPass, baseItems)
    -- The replicate API uses zero-based indices. Its prices are whole-lot copper amounts.
    local name, _, quantity, _, _, _, _, minBid, _, buyout, bid, _, _, _, _, _, itemID, hasAllInfo =
        C_AuctionHouse.GetReplicateItemInfo(index)
    if not (itemID and itemID > 0 and quantity and quantity > 0
        and minBid and minBid >= 0 and buyout and buyout >= 0 and bid and bid >= 0) then
        return false
    end

    local link = C_AuctionHouse.GetReplicateItemLink(index)
    if (issecretvalue and issecretvalue(link)) or type(link) ~= "string" then link = nil end
    local itemString = link and (link:match("|H([^|]+)|h") or link:match("^([%w:%-]+)$"))
    if itemString then
        local linkedID = itemString:match("^item:(%d+):") or itemString:match("^item:(%d+)$")
        if tonumber(linkedID) ~= itemID and not itemString:match("^battlepet:%d+:") then
            itemString, link = nil, nil
        end
    end
    if (issecretvalue and issecretvalue(name)) or type(name) ~= "string" or name == "" then
        name = link and link:match("|h%[([^]]+)%]|h")
    end
    -- Forever can leave hasAllInfo false after a named, linked buyout lot is fully priced.
    if not lastPass and (not itemString or not name or (hasAllInfo == false and buyout == 0)) then
        return false, (not itemString or not name) and itemID or nil
    end
    if hasAllInfo == false and minBid == 0 and bid == 0 and buyout == 0 then
        return false
    end

    -- Unknown variants use a numeric key, distinct from every resolved item string.
    local key = itemString or itemID
    local item = snapshot.items[key]
    if not item then
        item = {itemID = itemID, listings = 0, quantity = 0, offers = {}}
        if not itemString then
            local base = baseItems and baseItems[itemID]
            if base then
                item.baseName, item.baseLink = base.name, base.link
            else
                item.baseName, item.baseLink = addon.BaseItemInfo(itemID)
            end
        end
        snapshot.items[key] = item
    end
    item.name = item.name or name
    item.listings = item.listings + 1
    item.quantity = item.quantity + quantity
    if buyout > 0 then
        local unitPrice = buyout / quantity
        item.minUnitBuyoutCopper = math.min(item.minUnitBuyoutCopper or unitPrice, unitPrice)
    end
    -- Store identical lots once. Fixed-point formatting preserves copper above 32-bit range.
    local offer = ("%.0f,%.0f,%.0f,%.0f"):format(quantity, minBid, bid, buyout)
    item.offers[offer] = (item.offers[offer] or 0) + 1
    snapshot.listings = snapshot.listings + 1
    snapshot.quantity = snapshot.quantity + quantity
    if not itemString then
        snapshot.unlinkedListings = snapshot.unlinkedListings + 1
        if item.baseLink then snapshot.baseLinkedListings = (snapshot.baseLinkedListings or 0) + 1 end
    end
    return true
end
