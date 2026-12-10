-- GoldAdvisor_Forever/WorldCapture.lua
-- Records what trainers teach and what vendors sell, as the player visits them.
-- Module: GAM.WorldCapture
--
-- The client data has no trainer or vendor lists, and trainer recipes report a
-- learn skill of 1. Every trainer and merchant window the player opens fills
-- that in, account-wide in GoldAdvisorForeverDB.worldData:
--   trainers[npcID]        name, faction, map position, profession
--   trainerRecipes[spell]  real skill and level requirement, training cost
--   merchants[npcID]       name, faction, map position
--   vendorItems[itemID]    unit price, stock limit, which vendors
-- Only crafting-relevant goods are kept: recipe items and recipe materials.

local ADDON_NAME, GAM = ...
local Capture = {}
GAM.WorldCapture = Capture

local SERVICE_TYPES = { "available", "unavailable", "used" }
local capturing = false
local relevantItems, recipeByName

local function DB()
    if not GAM.db then return nil end
    local data = GAM.db.worldData
    if type(data) ~= "table" then data = {}; GAM.db.worldData = data end
    data.trainers = data.trainers or {}
    data.trainerRecipes = data.trainerRecipes or {}
    data.merchants = data.merchants or {}
    data.vendorItems = data.vendorItems or {}
    return data
end

-- Recipe items and recipe materials from the leveling data.
local function RelevantItems()
    if relevantItems then return relevantItems end
    relevantItems = {}
    for _, rows in pairs(GAM.LevelingData and GAM.LevelingData.recipes or {}) do
        for _, row in ipairs(rows) do
            if row[5] and row[5] > 0 then relevantItems[row[5]] = "recipe" end
            local mats = row[9]
            for i = 1, #mats, 2 do relevantItems[mats[i]] = relevantItems[mats[i]] or "material" end
        end
    end
    return relevantItems
end

-- Lower-case recipe name -> spell ID, per profession (trainer fallback).
local function RecipeByName(profession)
    recipeByName = recipeByName or {}
    if recipeByName[profession] then return recipeByName[profession] end
    local map = {}
    local data = GAM.LevelingData
    for _, row in ipairs(data and data.recipes[profession] or {}) do
        local name = data.recipeNames[row[1]]
        if name then map[name:lower()] = row[1] end
    end
    recipeByName[profession] = map
    return map
end

local function NpcInfo()
    local guid = UnitGUID and UnitGUID("npc")
    local npcID = guid and tonumber((select(6, strsplit("-", guid))))
    local mapID = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
    local x, y
    if mapID and C_Map.GetPlayerMapPosition then
        -- A failed read keeps the NPC without coordinates.
        local ok, pos = pcall(C_Map.GetPlayerMapPosition, mapID, "player")
        if ok and pos and pos.GetXY then x, y = pos:GetXY() end
    end
    return npcID, {
        name = UnitName and UnitName("npc"),
        faction = UnitFactionGroup and UnitFactionGroup("player"),
        map = mapID, x = x and math.floor(x * 1000 + 0.5) / 10, y = y and math.floor(y * 1000 + 0.5) / 10,
        zone = GetZoneText and GetZoneText(), subZone = GetSubZoneText and GetSubZoneText(),
        seen = time and time() or nil,
    }
end

local function ProfessionByName(name)
    for _, profession in ipairs(GAM.C.SUPPORTED_PROFESSIONS or {}) do
        if profession == name then return profession end
    end
end

local function ServiceSpellID(index, profession)
    if C_TooltipInfo and C_TooltipInfo.GetTrainerService then
        -- Falls back to the service name when the tooltip API errors or has no spell ID.
        local ok, data = pcall(C_TooltipInfo.GetTrainerService, index)
        if ok and type(data) == "table" and tonumber(data.id) then return tonumber(data.id) end
    end
    local name = GetTrainerServiceInfo(index)
    return name and profession and RecipeByName(profession)[name:lower()] or nil
end

function Capture.CaptureTrainer()
    local data = DB()
    if not data or capturing or type(GetNumTrainerServices) ~= "function" then return 0 end
    if IsTradeskillTrainer and not IsTradeskillTrainer() then return 0 end
    capturing = true
    -- Show every service (learned and not yet learnable too), then restore
    -- the player's filter choices.
    local saved = {}
    if GetTrainerServiceTypeFilter and SetTrainerServiceTypeFilter then
        for _, kind in ipairs(SERVICE_TYPES) do
            saved[kind] = GetTrainerServiceTypeFilter(kind)
            if not saved[kind] then SetTrainerServiceTypeFilter(kind, true) end
        end
    end
    local npcID, info = NpcInfo()
    local captured = 0
    -- Protected so the trainer filters switched on above are restored even if a read fails.
    local ok, err = pcall(function()
        for index = 1, GetNumTrainerServices() or 0 do
            local name, serviceType, _, reqLevel = GetTrainerServiceInfo(index)
            if name and serviceType ~= "header" then
                -- Called directly: "f and f()" would keep only the first return value.
                local skillName, skillRank
                if GetTrainerServiceSkillReq then skillName, skillRank = GetTrainerServiceSkillReq(index) end
                local lineName = GetTrainerServiceSkillLine and GetTrainerServiceSkillLine(index)
                local profession = ProfessionByName(lineName) or ProfessionByName(skillName)
                info.profession = info.profession or profession
                local spellID = ServiceSpellID(index, profession or info.profession)
                if spellID then
                    data.trainerRecipes[spellID] = {
                        skill = tonumber(skillRank), level = tonumber(reqLevel),
                        cost = GetTrainerServiceCost and tonumber((GetTrainerServiceCost(index))) or nil,
                        profession = profession or info.profession, name = name,
                    }
                    captured = captured + 1
                end
            end
        end
    end)
    for kind, wasOn in pairs(saved) do
        if not wasOn then SetTrainerServiceTypeFilter(kind, false) end
    end
    capturing = false
    if not ok then GAM.Log.Warn("Trainer capture failed: %s", tostring(err)); return 0 end
    if npcID then
        info.services = captured
        data.trainers[npcID] = info
    end
    if captured > 0 and GAM.State and GAM.State.BumpPriceRevision then GAM.State.BumpPriceRevision() end
    GAM.Log.Debug("Trainer capture: %s (%s), %d recipes", tostring(info.name), tostring(info.profession), captured)
    return captured
end

function Capture.CaptureMerchant()
    local data = DB()
    if not data or type(GetMerchantNumItems) ~= "function" then return 0 end
    local relevant = RelevantItems()
    local npcID, info = NpcInfo()
    local captured = 0
    for index = 1, GetMerchantNumItems() or 0 do
        local itemID = GetMerchantItemID and tonumber(GetMerchantItemID(index))
        if itemID and relevant[itemID] then
            local price, stack, limited, extended
            if C_MerchantFrame and C_MerchantFrame.GetItemInfo then
                -- An error leaves the price unknown, so this vendor item is not recorded.
                local okInfo, item = pcall(C_MerchantFrame.GetItemInfo, index)
                if okInfo and type(item) == "table" then
                    price, stack, extended = tonumber(item.price), tonumber(item.stackCount), item.hasExtendedCost
                    limited = tonumber(item.numAvailable) and item.numAvailable >= 0 or false
                end
            elseif GetMerchantItemInfo then
                local _, _, p, q, available, _, _, ext = GetMerchantItemInfo(index)
                price, stack, extended = tonumber(p), tonumber(q), ext
                limited = tonumber(available) and available >= 0 or false
            end
            if price and price > 0 and not extended then
                local entry = data.vendorItems[itemID] or { vendors = {} }
                entry.kind = relevant[itemID]
                entry.price = price / math.max(1, stack or 1)
                -- Unlimited somewhere wins: the item can always be bought.
                entry.limited = (entry.limited ~= false) and limited and true or false
                if npcID then entry.vendors[npcID] = true end
                entry.seen = info.seen
                data.vendorItems[itemID] = entry
                captured = captured + 1
            end
        end
    end
    if npcID and captured > 0 then
        info.items = captured
        data.merchants[npcID] = info
    end
    if captured > 0 and GAM.State and GAM.State.BumpPriceRevision then GAM.State.BumpPriceRevision() end
    return captured
end

-- ===== Lookups for the planner =====

function Capture.TrainerSkill(spellID)
    local data = DB()
    local entry = data and data.trainerRecipes[spellID]
    return entry and entry.skill, entry
end

-- Unit price at a vendor that always has it in stock.
function Capture.VendorPrice(itemID)
    local data = DB()
    local entry = data and data.vendorItems[itemID]
    if entry and not entry.limited then return entry.price end
end

-- A recipe item for sale at a vendor (stock may be limited).
function Capture.VendorRecipe(itemID)
    local data = DB()
    local entry = data and data.vendorItems[itemID]
    if entry and entry.kind == "recipe" then return entry end
end

function Capture.Trainers(profession)
    local list = {}
    local data = DB()
    for npcID, trainer in pairs(data and data.trainers or {}) do
        if trainer.profession == profession then
            local copy = { npcID = npcID }
            for k, v in pairs(trainer) do copy[k] = v end
            list[#list + 1] = copy
        end
    end
    table.sort(list, function(a, b) return tostring(a.zone) < tostring(b.zone) end)
    return list
end

function Capture.Summary()
    local data = DB() or {}
    local function Count(t) local n = 0 for _ in pairs(t or {}) do n = n + 1 end return n end
    local recipes = 0
    for _, entry in pairs(data.vendorItems or {}) do if entry.kind == "recipe" then recipes = recipes + 1 end end
    return { trainers = Count(data.trainers), trainerRecipes = Count(data.trainerRecipes),
        merchants = Count(data.merchants), vendorItems = Count(data.vendorItems), vendorRecipes = recipes }
end

local events = CreateFrame("Frame")
for _, event in ipairs({ "TRAINER_SHOW", "TRAINER_UPDATE", "MERCHANT_SHOW", "MERCHANT_UPDATE" }) do
    events:RegisterEvent(event)
end
local pending = {}
events:SetScript("OnEvent", function(_, event)
    if not GAM.db or capturing then return end
    local kind = event:find("^TRAINER") and "trainer" or "merchant"
    if pending[kind] then return end
    pending[kind] = true
    -- Let the window finish loading its list first.
    C_Timer.After(0.3, function()
        pending[kind] = false
        if kind == "trainer" then
            GAM.Log.Try("World capture: trainer", Capture.CaptureTrainer)
        else
            GAM.Log.Try("World capture: merchant", Capture.CaptureMerchant)
        end
    end)
end)
