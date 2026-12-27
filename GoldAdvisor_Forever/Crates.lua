-- GoldAdvisor_Forever/Crates.lua
-- Waylaid Crates: what fills each one for the least, and what a point of
-- Merchant's Favor costs that way. It only reads; the player fills, buys and
-- hands in.
-- Module: GAM.Crates

local ADDON_NAME, GAM = ...
local function L(key, ...)
    local value = GAM.L[key]
    if select("#", ...) > 0 then return string.format(value, ...) end
    return value
end

local Crates = {}
GAM.Crates = Crates

local function Money(copper) return GAM.Pricing.FormatPrice(math.floor(copper)) end

-- "Journeyman Fabrics" from "Waylaid Crate: Journeyman Fabrics".
function Crates.ShortName(crateID)
    local name, loaded = GAM.ItemCost.Name(crateID)
    return loaded and name:match(":%s*(.+)$") or name, loaded
end

function Crates.IsCrate(itemID) return GAM.CrateData[itemID] ~= nil end

-- ===== Crates =====

-- { itemID, favor, level, usable (at this character's level), held, bundles (ItemCost.Bundle),
-- best (the cheapest bundle, nil without prices; when your own units have no price,
-- the one that takes the least gold), price (buying an empty one),
-- resale (what selling an empty one leaves), perFavor (filling plus the crate) }
function Crates.Get(crateID)
    local data = GAM.CrateData[crateID]
    local crate = { itemID = crateID, favor = data.favor, level = data.level, bundles = {},
        usable = (UnitLevel("player") or 0) >= data.level,
        held = GAM.Stock.Owned(crateID).held, price = GAM.ItemCost.Buy(crateID, 1), resale = GAM.Market.NetSale(crateID) }
    for index, entry in ipairs(data.bundles) do
        local bundle = GAM.ItemCost.Bundle(entry[1], entry[2], GAM.Stock.Owned(entry[1]).held)
        crate.bundles[index] = bundle
        if bundle.cost and (not crate.best or bundle.cost < crate.best.cost) then crate.best = bundle end
    end
    if not crate.best then
        for _, bundle in ipairs(crate.bundles) do
            if bundle.spend and (not crate.best or bundle.spend < crate.best.spend) then crate.best = bundle end
        end
    end
    -- One you have costs what you could sell it for; without a price that is not known.
    local crateCost = crate.price
    if crate.held > 0 then crateCost = crate.resale end
    if crate.best and crate.best.cost and crateCost then crate.perFavor = (crate.best.cost + crateCost) / crate.favor end
    return crate
end

local function Cheaper(a, b)
    if a.usable ~= b.usable then return a.usable end
    if (a.perFavor ~= nil) ~= (b.perFavor ~= nil) then return a.perFavor ~= nil end
    if a.perFavor and a.perFavor ~= b.perFavor then return a.perFavor < b.perFavor end
    if (a.best ~= nil) ~= (b.best ~= nil) then return a.best ~= nil end
    return a.itemID < b.itemID
end

-- Every crate, the cheapest Favor first; those above your level come last.
function Crates.List()
    local list = {}
    for crateID in pairs(GAM.CrateData) do list[#list + 1] = Crates.Get(crateID) end
    table.sort(list, Cheaper)
    return list
end

-- The crates in your bags and bank that you can fill at your level.
function Crates.Held()
    local list = {}
    for crateID in pairs(GAM.CrateData) do
        if GAM.Stock.Owned(crateID).held > 0 then
            local crate = Crates.Get(crateID)
            if crate.usable then list[#list + 1] = crate end
        end
    end
    table.sort(list, Cheaper)
    return list
end

-- ===== Wording =====

-- Lines for a tooltip: { left, right, best (the cheapest bundle) }.
function Crates.TooltipLines(crate)
    local lines = {}
    for _, bundle in ipairs(crate.bundles) do
        lines[#lines + 1] = { GAM.ItemCost.BundleName(bundle), GAM.ItemCost.BundleCost(bundle), bundle == crate.best }
    end
    lines[#lines + 1] = { L("CR_EMPTY"), crate.price and Money(crate.price) or L("CR_NO_PRICE") }
    lines[#lines + 1] = { L("CR_FAVOR"), tostring(crate.favor) }
    if crate.perFavor then lines[#lines + 1] = { L("CR_PER_FAVOR"), Money(crate.perFavor) } end
    return lines
end

-- ===== Scan =====

-- Prices the crates, what fills them, and the materials of the fills this
-- character can craft. Returns false away from the Auction House.
function Crates.Scan()
    local itemIDs = {}
    for crateID, data in pairs(GAM.CrateData) do
        itemIDs[#itemIDs + 1] = crateID
        for _, entry in ipairs(data.bundles) do itemIDs[#itemIDs + 1] = entry[1] end
    end
    return GAM.ItemCost.Scan(itemIDs, "crate")
end
