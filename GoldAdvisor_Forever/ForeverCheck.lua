-- GoldAdvisor_Forever/ForeverCheck.lua
-- /gaf check: one-command launch check for the facts the port assumed.
-- Module: GAM.ForeverCheck
--
-- Run it at a faction AH with a profession window open, again at a neutral AH
-- (Booty Bay, Gadgetzan, Everlook), then /reload. Each run is saved to
-- GoldAdvisorForeverDB.foreverChecks (last 10) for offline review.
-- It only reads client data; it never buys, posts or crafts.

local ADDON_NAME, GAM = ...
local Check = {}
GAM.ForeverCheck = Check

local MAX_SAVED_RUNS = 10
local MAX_LISTED = 40
local LEGACY_TREE_ID, MASTER_CHEF_NODE_ID = 1187, 110289
-- BoE gear from the catalog: expected to be per-item auctions, not commodities.
local BOE_SAMPLES = { 2851, 2852, 2857, 3470 }

-- The check probes client APIs Forever may lack or reject; a call that errors is
-- recorded as an "error" result in the report instead of stopping the check.
local function Call(fn, ...)
    if type(fn) ~= "function" then return false, "missing" end
    return pcall(fn, ...)
end

local function Limit(list)
    local out = {}
    for i = 1, math.min(#list, MAX_LISTED) do out[i] = list[i] end
    if #list > MAX_LISTED then out[#out + 1] = string.format("... %d more", #list - MAX_LISTED) end
    return out
end

local function ScopeItemIDs()
    local ids = {}
    for itemID in pairs(GAM.CommodityManifest and GAM.CommodityManifest.itemIDs or {}) do ids[#ids + 1] = itemID end
    table.sort(ids)
    return ids
end

local function Client(run)
    local version, build, _, interface = GetBuildInfo and GetBuildInfo()
    local okID, realmID = Call(GetRealmID)
    run.client = {
        version = version, build = build, interface = interface,
        addonVersion = GAM.C.ADDON_VERSION,
        realm = GetRealmName and GetRealmName(),
        normalizedRealm = GetNormalizedRealmName and GetNormalizedRealmName(),
        realmID = okID and realmID or nil,
        serverID = GAM.GetServerID and (GAM:GetServerID()),
        region = GetCurrentRegion and GetCurrentRegion(),
        faction = UnitFactionGroup and UnitFactionGroup("player"),
        character = UnitName and UnitName("player"),
    }
end

local function Market(run)
    local chain = {}
    local okBest, mapID = Call(C_Map and C_Map.GetBestMapForUnit, "player")
    mapID = okBest and mapID or nil
    while mapID and mapID > 0 and #chain < 8 do
        local okInfo, info = Call(C_Map.GetMapInfo, mapID)
        info = okInfo and info or nil
        chain[#chain + 1] = { mapID = mapID, name = info and info.name }
        mapID = info and info.parentMapID
    end
    local npcGUID = UnitGUID and UnitGUID("npc")
    run.market = {
        ahOpen = GAM.ahOpen and true or false,
        detected = GAM.Market and GAM.Market.DetectAtAuctionHouse(),
        active = GAM.Market and GAM.Market.GetActive(),
        ahCut = GAM.db and GAM.db.options and GAM.db.options.ahCut,
        realmKey = GAM.GetRealmKey and GAM:GetRealmKey(),
        zone = GetZoneText and GetZoneText(),
        subZone = GetSubZoneText and GetSubZoneText(),
        maps = chain,
        npcName = UnitName and UnitName("npc"),
        npcGUID = npcGUID,
        npcID = npcGUID and tonumber((select(6, strsplit("-", npcGUID)))),
    }
end

local STATUS = { [0] = "unknown", [1] = "item", [2] = "commodity" }
-- GetItemCommodityStatus takes an ItemLocation (a bag slot), not an item ID,
-- so this checks the scope items and BoE samples the player is carrying.
local function Commodities(run)
    local ah, bags = C_AuctionHouse, C_Container
    local result = { counts = {}, notCommodity = {}, boe = {}, checked = 0 }
    run.commodities = result
    if not (ah and ah.GetItemCommodityStatus) then result.error = "GetItemCommodityStatus missing"; return end
    if not (bags and bags.GetContainerNumSlots and bags.GetContainerItemID and ItemLocation) then
        result.error = "bag API missing"; return
    end
    local scope, boe, seen = GAM.CommodityManifest and GAM.CommodityManifest.itemIDs or {}, {}, {}
    for _, itemID in ipairs(BOE_SAMPLES) do boe[itemID] = true end
    for bag = 0, NUM_BAG_SLOTS or 4 do
        for slot = 1, bags.GetContainerNumSlots(bag) or 0 do
            local itemID = bags.GetContainerItemID(bag, slot)
            if itemID and not seen[itemID] and (scope[itemID] or boe[itemID]) then
                seen[itemID] = true
                local ok, status = Call(ah.GetItemCommodityStatus, ItemLocation:CreateFromBagAndSlot(bag, slot))
                local name = ok and (STATUS[status] or tostring(status)) or "error"
                if boe[itemID] then
                    result.boe[#result.boe + 1] = itemID .. ":" .. name
                else
                    result.checked = result.checked + 1
                    result.counts[name] = (result.counts[name] or 0) + 1
                    if name ~= "commodity" then result.notCommodity[#result.notCommodity + 1] = itemID .. ":" .. name end
                end
            end
        end
    end
    result.notCommodity = Limit(result.notCommodity)
end

local function Apis(run)
    local t = C_TradeSkillUI or {}
    local traits = C_Traits or {}
    run.apis = {}
    for name, fn in pairs({
        ["C_TradeSkillUI.GetAllRecipeIDs"] = t.GetAllRecipeIDs,
        ["C_TradeSkillUI.GetTradeSkillLineForRecipe"] = t.GetTradeSkillLineForRecipe,
        ["C_TradeSkillUI.StopRecipeRepeat"] = t.StopRecipeRepeat,
        ["C_TradeSkillUI.GetRecipeRequirements"] = t.GetRecipeRequirements,
        ["C_TradeSkillUI.GetRecipeCooldown"] = t.GetRecipeCooldown,
        ["C_Traits.GetConfigIDByTreeID"] = traits.GetConfigIDByTreeID,
        ["C_Traits.GetNodeInfo"] = traits.GetNodeInfo,
        ["C_AuctionHouse.GetItemCommodityStatus"] = C_AuctionHouse and C_AuctionHouse.GetItemCommodityStatus,
    }) do
        run.apis[name] = type(fn) == "function"
    end
end

local function Legacy(run)
    if GAM.Legacy and GAM.Legacy.Refresh then GAM.Log.Try("Forever check: Legacy refresh", GAM.Legacy.Refresh) end
    local okConfig, configID = Call(C_Traits and C_Traits.GetConfigIDByTreeID, LEGACY_TREE_ID)
    local info
    if okConfig and configID then
        local okInfo, nodeInfo = Call(C_Traits.GetNodeInfo, configID, MASTER_CHEF_NODE_ID)
        info = okInfo and nodeInfo or nil
    end
    run.legacy = {
        configID = okConfig and configID or nil,
        activeRank = info and info.activeRank,
        currentRank = info and info.currentRank,
        ranksPurchased = info and info.ranksPurchased,
        maxRanks = info and info.maxRanks,
        addonRank = GAM.Legacy and GAM.Legacy.GetMasterChefRank(),
    }
end

local function Tsm(run)
    local version = C_AddOns and C_AddOns.GetAddOnMetadata and C_AddOns.GetAddOnMetadata("TradeSkillMaster", "Version")
    run.tsm = { loaded = type(TSM_API) == "table", version = version, prices = {} }
    if not run.tsm.loaded then return end
    local sample = ScopeItemIDs()[1]
    for _, source in ipairs({ "DBMarket", "DBMinBuyout", "DBRecent", "DBRegionMarketAvg", "DBRegionSaleRate" }) do
        local ok, value = Call(TSM_API.GetCustomPriceValue, source, "i:" .. tostring(sample))
        run.tsm.prices[source] = ok and value or ("error: " .. tostring(value))
    end
    run.tsm.sampleItem = sample
end

-- Compare the strategies of the open profession with what the client reports.
local function Recipes(run)
    local t = C_TradeSkillUI
    local result = { checked = 0, missing = {}, unlearned = 0, yield = {}, reagents = {}, stations = {} }
    run.recipes = result
    local okBase, base = Call(t and t.GetBaseProfessionInfo)
    base = okBase and base or nil
    local skillLine = base and (base.parentProfessionID or base.professionID)
    if not skillLine or skillLine == 0 then result.skipped = "open a profession window"; return end
    local profession
    for name, line in pairs(GAM.C.PROFESSION_SKILL_LINES or {}) do
        if line == skillLine then profession = name end
    end
    result.profession = profession or tostring(base.professionName)
    result.skillLevel, result.maxSkill = base.skillLevel, base.maxSkillLevel
    local okAll, allIDs = Call(t.GetAllRecipeIDs)
    local known = {}
    for _, id in ipairs(okAll and allIDs or {}) do known[id] = true end
    result.clientRecipeCount = okAll and #(allIDs or {}) or nil
    local inScope = {}
    for _, strat in ipairs(GAM.Importer.GetAllStrats()) do
        if strat.profession == profession and strat.recipeID then
            inScope[strat.recipeID] = true
            result.checked = result.checked + 1
            local okInfo, info = Call(t.GetRecipeInfo, strat.recipeID)
            info = okInfo and info or nil
            if not info and not known[strat.recipeID] then
                result.missing[#result.missing + 1] = strat.recipeID .. " " .. strat.stratName
            else
                if info and not info.learned then result.unlearned = result.unlearned + 1 end
                local okSchem, schematic = Call(t.GetRecipeSchematic, strat.recipeID, false)
                schematic = okSchem and schematic or nil
                local expected = strat.outputs[1] and strat.outputs[1].baseYieldPerCraft
                if schematic and expected and (schematic.quantityMin ~= expected or schematic.quantityMax ~= expected) then
                    result.yield[#result.yield + 1] = string.format("%s: catalog %s, client %s-%s",
                        strat.stratName, tostring(expected), tostring(schematic.quantityMin), tostring(schematic.quantityMax))
                end
                if schematic then
                    local client = {}
                    for _, slot in ipairs(schematic.reagentSlotSchematics or {}) do
                        local reagent = slot.reagents and slot.reagents[1]
                        if reagent and reagent.itemID then client[reagent.itemID] = slot.quantityRequired end
                    end
                    for _, reagent in ipairs(strat.reagents or {}) do
                        local id = reagent.itemIDs and reagent.itemIDs[1]
                        if client[id] ~= reagent.qtyPerCraft and client[id] ~= reagent.quantityPerCraft then
                            result.reagents[#result.reagents + 1] = string.format("%s: %s x%s, client x%s",
                                strat.stratName, tostring(reagent.itemRef), tostring(reagent.qtyPerCraft or reagent.quantityPerCraft),
                                tostring(client[id]))
                        end
                    end
                end
                local okReq, requirements = Call(t.GetRecipeRequirements, strat.recipeID)
                local names = {}
                for _, requirement in ipairs(okReq and requirements or {}) do
                    names[#names + 1] = tostring(requirement.name) .. (requirement.met and "+" or "-")
                end
                if strat.station or #names > 0 then
                    result.stations[#result.stations + 1] = string.format("%s: catalog %s, client %s",
                        strat.stratName, tostring(strat.station or "-"), #names > 0 and table.concat(names, ",") or "-")
                end
            end
        end
    end
    local extra = {}
    for id in pairs(known) do if not inScope[id] then extra[#extra + 1] = id end end
    table.sort(extra)
    result.clientNotInScope = #extra
    result.clientNotInScopeIDs = Limit(extra)
    result.missing, result.yield, result.reagents, result.stations =
        Limit(result.missing), Limit(result.yield), Limit(result.reagents), Limit(result.stations)
end

local function Summarize(run)
    local lines, warnings = {}, 0
    local function Line(warn, fmt, ...)
        if warn then warnings = warnings + 1 end
        lines[#lines + 1] = (warn and "|cffffaa33! |r" or "|cff88dd99+ |r") .. string.format(fmt, ...)
    end
    local c = run.commodities or {}
    local counts = c.counts or {}
    if c.error then
        Line(true, "Commodities: %s", c.error)
    elseif (c.checked or 0) == 0 then
        Line(false, "Commodities: no scope items in your bags to check")
    else
        Line((counts.commodity or 0) < c.checked, "Commodities: %d of %d scope items in your bags are commodities",
            counts.commodity or 0, c.checked)
    end
    local client = run.client or {}
    Line(client.serverID == "Forever", "Server: %s (realm name %q, realm ID %s)", tostring(client.serverID),
        tostring(client.realm), tostring(client.realmID))
    local m = run.market
    Line(not m.ahOpen, "Market: %s (%s%% cut), realm key %s%s", tostring(m.active),
        tostring(m.ahCut and math.floor(m.ahCut * 100 + 0.5)), tostring(m.realmKey),
        m.ahOpen and (", auctioneer " .. tostring(m.npcName) .. " #" .. tostring(m.npcID)) or ", AH not open")
    local missingApis = {}
    for name, present in pairs(run.apis) do if not present then missingApis[#missingApis + 1] = name end end
    table.sort(missingApis)
    Line(#missingApis > 0, "APIs: %s", #missingApis == 0 and "all present" or ("missing " .. table.concat(missingApis, ", ")))
    local l = run.legacy
    Line(l.activeRank == nil, "Legacy: Master Chef rank %s (addon uses %s)", tostring(l.activeRank), tostring(l.addonRank))
    Line(not run.tsm.loaded, "TSM: %s", run.tsm.loaded and ("v" .. tostring(run.tsm.version):gsub("^[vV]", "")) or "not loaded")
    local w = run.world
    if w then
        Line(w.trainers == 0, "Seen so far: %d trainers (%d recipes), %d vendors (%d goods, %d recipe items)",
            w.trainers, w.trainerRecipes, w.merchants, w.vendorItems, w.vendorRecipes)
    end
    local r = run.recipes
    if r.skipped then
        Line(true, "Recipes: %s", r.skipped)
    else
        Line(#r.missing + #r.yield + #r.reagents > 0, "Recipes (%s): %d checked, %d missing, %d yield and %d reagent differences",
            tostring(r.profession), r.checked, #r.missing, #r.yield, #r.reagents)
    end
    run.summary, run.warnings = lines, warnings
end

function Check.Collect()
    local run = { at = time and time() or 0 }
    Client(run)
    Market(run)
    Commodities(run)
    Apis(run)
    Legacy(run)
    Tsm(run)
    Recipes(run)
    -- Trainer and vendor observations live in worldData; the run keeps counts.
    run.world = GAM.WorldCapture and GAM.WorldCapture.Summary() or nil
    Summarize(run)
    GAM.db.foreverChecks = GAM.db.foreverChecks or {}
    table.insert(GAM.db.foreverChecks, run)
    while #GAM.db.foreverChecks > MAX_SAVED_RUNS do table.remove(GAM.db.foreverChecks, 1) end
    return run
end

-- Item data loads asynchronously; ask for it, then collect a moment later.
function Check.Run()
    if Check.running then return end
    Check.running = true
    print("|cffff8800[GAF]|r Checking WoW: Forever assumptions...")
    if C_Item and C_Item.RequestLoadItemDataByID then
        for _, itemID in ipairs(ScopeItemIDs()) do Call(C_Item.RequestLoadItemDataByID, itemID) end
    end
    C_Timer.After(3, function()
        Check.running = false
        local ok, run = pcall(Check.Collect)
        if not ok then
            print("|cffff8800[GAF]|r Check failed: " .. tostring(run))
            return
        end
        for _, line in ipairs(run.summary) do print("|cffff8800[GAF]|r " .. line) end
        print(string.format("|cffff8800[GAF]|r Saved check %d (%d to review). /reload to write it to SavedVariables.",
            #GAM.db.foreverChecks, run.warnings))
    end)
end
