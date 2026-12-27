-- GoldAdvisor_Forever/ItemCost.lua
-- What getting one of an item costs right now, bought or crafted with a recipe
-- this character knows, for the crate, writ and camp pages.
-- Module: GAM.ItemCost

local ADDON_NAME, GAM = ...
local function L(key, ...)
    local value = GAM.L[key]
    if select("#", ...) > 0 then return string.format(value, ...) end
    return value
end

local ItemCost = {}
GAM.ItemCost = ItemCost

-- An item's name, and whether the game had it loaded; if not, it is asked for.
function ItemCost.Name(itemID)
    local name = C_Item.GetItemNameByID(itemID)
    if not name then GAM.ItemInfoCache.RequestLoad(itemID) end
    return name or ("item:" .. itemID), name ~= nil
end

-- What one costs when buying `qty`; nil without a price, or when the last scan
-- saw fewer than that. Second value: how many it saw then.
function ItemCost.Buy(itemID, qty)
    if not GAM.VendorPrices.GetPrice(itemID) then
        local listed, wholeMarket = GAM.Pricing.BuyableUnits(itemID)
        if listed and wholeMarket and listed < qty then return nil, listed end
    end
    return (GAM.Pricing.GetEffectivePrice(itemID, nil, qty))
end

local function Recipes(itemID)
    local loaded = GAM.Posting.OutputIndex()[itemID]
    if loaded then return loaded end
    return GAM.CommodityCatalog.IsGear(itemID) and GAM.Importer.GearRecipes(itemID) or {}
end

local function CanBuyMaterials(strat, result, output)
    for _, name in ipairs(result.missingPrices) do
        if not (output.missingPrice and name == output.name) then return false end
    end
    for _, reagent in ipairs(strat.reagents) do
        local id = reagent.itemIDs and reagent.itemIDs[1]
        if id and GAM.Pricing.NoneToBuy(id) and not GAM.VendorPrices.GetPrice(id) then return false end
    end
    return true
end

-- What one costs when crafting `qty` with a recipe this character knows, at the
-- Strats tab's material cost; nil when it can't. Crafts are whole: a recipe that
-- makes five costs all of it for one. Recipes with a cooldown are left out: one a
-- day doesn't fill a crate.
function ItemCost.Craft(itemID, qty)
    local best
    for _, strat in ipairs(Recipes(itemID)) do
        local knowledge = GAM.Leveling.GetRecipeKnowledge(strat)
        if knowledge and knowledge.state == "learned"
            and not GAM.Leveling.HasLongCooldown(strat.profession, strat.recipeID) then
            local result = GAM.PricingFacade.CalculateCurrent(strat, strat.patchTag)
            local output = result and #result.outputs == 1 and result.outputs[1]
            if output and (output.expectedQtyRaw or 0) > 0 and CanBuyMaterials(strat, result, output) then
                local madePerCraft = output.expectedQtyRaw / result.crafts
                local costPerCraft = result.expectedConsumedCostFull / result.crafts
                local unit = costPerCraft * math.ceil(qty / madePerCraft) / qty
                if not best or unit < best then best = unit end
            end
        end
    end
    return best
end

-- The cheaper of the two for `qty`: unit price (nil without one), "buy" or
-- "craft", and how many are listed when that is too few to buy.
function ItemCost.Cheapest(itemID, qty)
    local buy, listed = ItemCost.Buy(itemID, qty)
    local craft = ItemCost.Craft(itemID, qty)
    if craft and (not buy or craft < buy) then return craft, "craft", listed end
    return buy, buy and "buy" or nil, listed
end

-- Units you own are not free: they count at what selling them would leave; nil
-- when neither the Auction House nor a vendor has a price for them.
local function OwnValue(itemID, qty)
    if qty == 0 then return 0 end
    local sale, vendor = GAM.Market.NetSale(itemID), GAM.ForeverVendorSell[itemID]
    if not (sale or vendor) then return nil end
    return qty * math.max(sale or 0, vendor or 0)
end

-- Items to hand in, `held` of them already in your bags and bank:
-- { itemID, amount, own (used from what you hold), need (still to get), unit and
-- source ("buy" or "craft") for those, listed (too few to buy), spend, cost }.
-- spend is nil when what is missing has no price, cost also when your own units have none.
function ItemCost.Bundle(itemID, amount, held)
    local own = math.min(amount, held)
    local bundle = { itemID = itemID, amount = amount, own = own, need = amount - own, spend = 0 }
    if bundle.need > 0 then
        bundle.unit, bundle.source, bundle.listed = ItemCost.Cheapest(itemID, bundle.need)
        bundle.spend = bundle.unit and math.ceil(bundle.unit * bundle.need)
    end
    local ownValue = OwnValue(itemID, own)
    bundle.cost = bundle.spend and ownValue and bundle.spend + ownValue
    return bundle
end

-- "2 x Cured Medium Hide": the whole bundle, or `qty` of it.
function ItemCost.BundleName(bundle, qty)
    local name, loaded = ItemCost.Name(bundle.itemID)
    return L("CR_BUNDLE", qty or bundle.amount, name), loaded
end

-- What a bundle takes: "12s", "9s to craft, you have 1", "you have it", "no price".
function ItemCost.BundleCost(bundle)
    if bundle.need == 0 then return L("CR_HAVE_ALL") end
    local text
    local money = bundle.spend and GAM.Pricing.FormatPrice(math.floor(bundle.spend))
    if bundle.source == "craft" then text = L("CR_CRAFT", money)
    elseif bundle.source == "buy" then text = money
    elseif bundle.listed then text = L("CR_LISTED", bundle.listed)
    else text = L("CR_NO_PRICE") end
    return bundle.own > 0 and text .. L("CR_HAVE_SOME", bundle.own) or text
end

-- Prices these items, the materials of those this character can craft, and what
-- the given strategies make and use. Returns false away from the Auction House.
function ItemCost.Scan(itemIDs, reason, strategies)
    if not GAM.ahOpen then return false end
    local scan, strats = GAM.AHScan, {}
    for index, strat in ipairs(strategies or {}) do strats[index] = strat end
    if not scan.IsScanning() then scan.ResetQueue() end
    for _, itemID in ipairs(itemIDs) do
        scan.QueueItemScan(itemID, nil, reason)
        for _, strat in ipairs(Recipes(itemID)) do
            local knowledge = GAM.Leveling.GetRecipeKnowledge(strat)
            if knowledge and knowledge.state == "learned" then strats[#strats + 1] = strat end
        end
    end
    scan.QueueStratListItems(strats)
    scan.StartScan()
    return true
end
