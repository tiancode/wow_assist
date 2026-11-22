local _, M = ...
local read, field, public, list = M.read, M.field, M.public, M.list
local books = {}
function M.clearProfessionBooks() books = {} end

local function learnedProfessions()
    local result = list()
    if not GetProfessions or not GetProfessionInfo then return result, false end
    local indices = {pcall(GetProfessions)}
    if not indices[1] then return result, false end
    -- Empty primary or secondary slots create holes in this API's return values.
    for i=2,8 do
        local index = public(indices[i])
        if index then
            local ok, name, _, rank, maximum, _, _, id = pcall(GetProfessionInfo,index)
            if ok and public(name) then
                result[#result+1] = {id=public(id), name=public(name), rank=public(rank), max_rank=public(maximum)}
            end
        end
    end
    return result, true
end

local function recipe(api, id, info, profession, step)
    local row = {kind="recipe", id=id, name=field(info,"name"), profession=profession.name,
                 profession_id=profession.id, craftable_at_scan=read(api.GetCraftableCount,id)}
    local schematic = read(api.GetRecipeSchematic,id,false)
    if not schematic then return row, false end
    row.output_item_id, row.yield_min, row.yield_max = field(schematic,"outputItemID"),
        field(schematic,"quantityMin"), field(schematic,"quantityMax")
    local slots = field(schematic,"reagentSlotSchematics")
    if not slots then return row, false end
    row.reagents = list()
    local complete = true
    for i=1,#slots do
        local slot = field(slots,i)
        local choices = field(slot,"reagents")
        local group = {slot=field(slot,"dataSlotIndex") or i, required=field(slot,"required"),
                       quantity=field(slot,"quantityRequired"), options=list()}
        if choices then
            for j=1,#choices do
                local reagent = field(choices,j)
                local item, currency = field(reagent,"itemID"), field(reagent,"currencyID")
                if item or currency then
                    group.options[#group.options+1] = {id=item, currency_id=currency,
                        name=item and read(C_Item and C_Item.GetItemNameByID,item),
                        carried_at_scan=item and read(C_Item and C_Item.GetItemCount or GetItemCount,item,false)}
                else complete = false end
            end
        else complete = false end
        row.reagents[#row.reagents+1] = group
        step()
    end
    return row, complete
end

local function clearFlag(fn)
    if not fn then return true end
    local ok, value = pcall(fn)
    return ok and M.exposed(value) and not value
end

local function ownBook(api)
    return M.tradeOpen and clearFlag(api.IsTradeSkillLinked) and clearFlag(api.IsTradeSkillGuild)
        and clearFlag(api.IsTradeSkillGuildMember) and clearFlag(api.IsNPCCrafting)
end

function M.collectors.professions(step)
    local owned, known = learnedProfessions()
    if not known then return M.document("unavailable") end
    local api = C_TradeSkillUI or {}
    local open = ownBook(api) and read(api.GetBaseProfessionInfo)
    local openID, openName = field(open,"professionID"), field(open,"professionName")
    local doc = M.document()
    doc.info.professions = owned
    doc.info.unvisited = list()
    for _, profession in ipairs(owned) do
        local key = profession.id or profession.name
        local selected = open and (openID==key or openName==profession.name)
        if selected or (not M.tradeOpen and not books[key] and profession.id) then
            local ids = selected and read(api.GetAllRecipeIDs) or nil
            local full = ids ~= nil
            if not ids and selected then ids = read(api.GetFilteredRecipeIDs) end
            ids = ids or (profession.id and read(api.GetProfessionSpells,profession.id))
            if ids then
                local records = list()
                for i=1,#ids do
                    local id = field(ids,i)
                    local info = id and read(api.GetRecipeInfo,id)
                    local learned = field(info,"learned")
                    local source = not selected and id and read(api.GetProfessionInfoByRecipeID,id)
                    local belongs = selected or (source and (field(source,"professionID")==key or field(source,"parentProfessionID")==key))
                    if learned == true and belongs then
                        local row, complete = recipe(api,id,info,profession,step)
                        records[#records+1] = row
                        if not complete then full = false end
                    elseif learned == nil then full = false end
                    step()
                end
                -- Replace this profession only; other learned books retain their own sample times.
                local current = ownBook(api) and read(api.GetBaseProfessionInfo)
                local ownSelected = current and (field(current,"professionID")==key or field(current,"professionName")==profession.name)
                if ownSelected or (not M.tradeOpen and #records>0) then
                    books[key] = {entries=records, full=full, visited=ownSelected and true or false, at=read(GetServerTime) or time()}
                end
            end
        end
        local book = books[key]
        profession.window_open = selected and true or false
        if book then
            profession.recipes_observed_at = book.at
            profession.recipes = #book.entries
            if not book.full then doc.status = "partial" end
            if not book.visited then doc.info.unvisited[#doc.info.unvisited+1] = profession.name end
            for _, row in ipairs(book.entries) do doc.entries[#doc.entries+1] = row end
        else
            doc.info.unvisited[#doc.info.unvisited+1] = profession.name
            doc.status = "partial"
        end
    end
    return doc
end
