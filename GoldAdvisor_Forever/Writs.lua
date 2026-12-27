-- GoldAdvisor_Forever/Writs.lua
-- Craftsman's Writs: what each one asks for, what getting that and the writ
-- costs, and what a point of reputation costs that way. It only reads; the
-- player buys, crafts and delivers.
-- Module: GAM.Writs

local ADDON_NAME, GAM = ...
local function L(key, ...)
    local value = GAM.L[key]
    if select("#", ...) > 0 then return string.format(value, ...) end
    return value
end

local Writs = {}
GAM.Writs = Writs

local function Money(copper) return GAM.Pricing.FormatPrice(math.floor(copper)) end

function Writs.IsWrit(itemID) return GAM.WritData[itemID] ~= nil end

-- What can be handed over: a piece of gear being worn is counted with the bags,
-- but can't be delivered.
local function Deliverable(itemID)
    local held = GAM.Stock.Owned(itemID).held
    if held > 0 and GAM.CommodityCatalog.IsGear(itemID) and C_Item.IsEquippedItem(itemID) then return held - 1 end
    return held
end

-- Each writ's quest counts once per character.
local function IsDelivered(data) return C_QuestLog.IsQuestFlaggedCompleted(data.quest) end
local function LevelAllows(data) return (UnitLevel("player") or 0) >= data.level end

-- { itemID, reputation, level, maxGold (in its coin pouch, at most), done, usable (at this
-- character's level), held, bundle (what it asks for, see ItemCost.Bundle), price
-- (buying the writ), resale (what selling it leaves), perReputation (item plus writ) }
function Writs.Get(writID)
    local data = GAM.WritData[writID]
    local writ = { itemID = writID, reputation = data.reputation, level = data.level, maxGold = data.maxGold,
        done = IsDelivered(data), usable = LevelAllows(data), held = GAM.Stock.Owned(writID).held,
        bundle = GAM.ItemCost.Bundle(data.item, data.amount, Deliverable(data.item)),
        price = GAM.ItemCost.Buy(writID, 1), resale = GAM.Market.NetSale(writID) }
    -- One you have costs what you could sell it for; without a price that is not known.
    local writCost = writ.price
    if writ.held > 0 then writCost = writ.resale end
    if writ.bundle.cost and writCost then writ.perReputation = (writ.bundle.cost + writCost) / writ.reputation end
    return writ
end

local function Before(a, b)
    if a.done ~= b.done then return b.done end
    if a.usable ~= b.usable then return a.usable end
    if (a.held > 0) ~= (b.held > 0) then return a.held > 0 end
    if (a.perReputation ~= nil) ~= (b.perReputation ~= nil) then return a.perReputation ~= nil end
    if a.perReputation and a.perReputation ~= b.perReputation then return a.perReputation < b.perReputation end
    if (a.bundle.cost ~= nil) ~= (b.bundle.cost ~= nil) then return a.bundle.cost ~= nil end
    local aItem, bItem = (a.bundle.cost or 0) / a.reputation, (b.bundle.cost or 0) / b.reputation
    if aItem ~= bItem then return aItem < bItem end
    return a.itemID < b.itemID
end

-- Every writ: those you have first, then the cheapest reputation; those above
-- your level and the delivered ones come last.
function Writs.List()
    local list = {}
    for writID in pairs(GAM.WritData) do list[#list + 1] = Writs.Get(writID) end
    table.sort(list, Before)
    return list
end

-- The writs in your bags and bank that you can still deliver at your level.
function Writs.Held()
    local list = {}
    for writID, data in pairs(GAM.WritData) do
        if GAM.Stock.Owned(writID).held > 0 and LevelAllows(data) and not IsDelivered(data) then list[#list + 1] = Writs.Get(writID) end
    end
    table.sort(list, Before)
    return list
end

-- ===== Wording =====

-- "Elixir of Wisdom" or "200 x Crafted Solid Shot", and whether the name was loaded.
function Writs.ItemName(writ)
    if writ.bundle.amount > 1 then return GAM.ItemCost.BundleName(writ.bundle) end
    return GAM.ItemCost.Name(writ.bundle.itemID)
end

-- What the writ itself takes: "12s", "no price", or what one you have sells for.
function Writs.WritCost(writ)
    if writ.held > 0 then return writ.resale and L("WR_WRIT_SELL", Money(writ.resale)) or L("WR_WRIT_HELD") end
    return writ.price and Money(writ.price) or L("CR_NO_PRICE")
end

-- Lines for a tooltip: { left, right }.
function Writs.TooltipLines(writ)
    local lines = {
        { (Writs.ItemName(writ)), GAM.ItemCost.BundleCost(writ.bundle) },
        { L("WR_WRIT"), Writs.WritCost(writ) },
        { L("WR_REPUTATION"), writ.done and L("WR_DONE") or tostring(writ.reputation) },
        { L("WR_POUCH"), L("WR_POUCH_MAX", Money(writ.maxGold)) },
    }
    if writ.perReputation then lines[#lines + 1] = { L("WR_PER_REPUTATION"), Money(writ.perReputation) } end
    return lines
end

-- ===== Scan =====

-- Prices the writs this character can still deliver, the items they ask for, and
-- the materials of those it can craft. Returns false away from the Auction House.
function Writs.Scan()
    local itemIDs = {}
    for writID, data in pairs(GAM.WritData) do
        if LevelAllows(data) and not IsDelivered(data) then
            itemIDs[#itemIDs + 1] = writID
            itemIDs[#itemIDs + 1] = data.item
        end
    end
    return GAM.ItemCost.Scan(itemIDs, "writ")
end
