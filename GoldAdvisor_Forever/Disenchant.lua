-- GoldAdvisor_Forever/Disenchant.lua
-- What gear is worth disenchanted, crafted or in your bags: the average of the dust,
-- essence and shard it gives, at their sale prices. An estimate: the amounts and
-- chances are the published ones for these item levels, not measured in
-- Forever, so profit, sorting and Today never use it. Where sources differ the
-- lower figure is used, and rare extras (a crystal from blue gear) are left out.
-- Module: GAM.Disenchant

local ADDON_NAME, GAM = ...
local Disenchant = {}
GAM.Disenchant = Disenchant

Disenchant.SPELL = 13262

local NAMES = {
    [10940] = "Strange Dust", [11083] = "Soul Dust", [11137] = "Vision Dust", [11176] = "Dream Dust",
    [16204] = "Illusion Dust",
    [10938] = "Lesser Magic Essence", [10939] = "Greater Magic Essence", [10998] = "Lesser Astral Essence",
    [11082] = "Greater Astral Essence", [11134] = "Lesser Mystic Essence", [11135] = "Greater Mystic Essence",
    [11174] = "Lesser Nether Essence", [11175] = "Greater Nether Essence", [16202] = "Lesser Eternal Essence",
    [16203] = "Greater Eternal Essence",
    [10978] = "Small Glimmering Shard", [11084] = "Large Glimmering Shard", [11138] = "Small Glowing Shard",
    [11139] = "Large Glowing Shard", [11177] = "Small Radiant Shard", [11178] = "Large Radiant Shard",
    [14343] = "Small Brilliant Shard", [14344] = "Large Brilliant Shard", [20725] = "Nexus Crystal",
}

-- By highest item level. dust, essence, epic: { itemID, average amount };
-- shard: what blue gear always gives; noGreenShard: green gear gives none here.
local BANDS = {
    { maxLevel = 15, dust = { 10940, 1.5 }, essence = { 10938, 1.5 }, shard = 10978, noGreenShard = true },
    { maxLevel = 20, dust = { 10940, 2.5 }, essence = { 10939, 1.5 }, shard = 10978 },
    { maxLevel = 25, dust = { 10940, 5 }, essence = { 10998, 1.5 }, shard = 10978 },
    { maxLevel = 30, dust = { 11083, 1.5 }, essence = { 11082, 1.5 }, shard = 11084 },
    { maxLevel = 35, dust = { 11083, 3.5 }, essence = { 11134, 1.5 }, shard = 11138 },
    { maxLevel = 40, dust = { 11137, 1.5 }, essence = { 11135, 1.5 }, shard = 11139, epic = { 11177, 3 } },
    { maxLevel = 45, dust = { 11137, 3.5 }, essence = { 11174, 1.5 }, shard = 11177, epic = { 11177, 3 } },
    { maxLevel = 50, dust = { 11176, 1.5 }, essence = { 11175, 1.5 }, shard = 11178, epic = { 11178, 3 } },
    { maxLevel = 55, dust = { 11176, 3.5 }, essence = { 16202, 1.5 }, shard = 14343, epic = { 14343, 3 } },
    { maxLevel = 60, dust = { 16204, 1.5 }, essence = { 16203, 1.5 }, shard = 14344, epic = { 20725, 1 } },
    { maxLevel = math.huge, dust = { 16204, 3.5 }, essence = { 16203, 2 }, shard = 14344, epic = { 20725, 1.5 } },
}
local LOWEST_LEVEL, LOWEST_EPIC_LEVEL = 5, 40   -- the client has no disenchant below these
local GREEN, BLUE = 2, 3
local GREEN_ARMOR = { dust = 0.75, essence = 0.20, shard = 0.03 }
local GREEN_WEAPON = { dust = 0.20, essence = 0.75, shard = 0.03 }

-- What disenchanting a green to epic weapon or piece of armor gives on average:
-- { { itemID, qty } }, nil when its level is too low.
local function MaterialsFor(quality, level, isWeapon)
    if level < LOWEST_LEVEL then return nil end
    local band
    for _, candidate in ipairs(BANDS) do
        if level <= candidate.maxLevel then band = candidate; break end
    end
    if quality == GREEN then
        local chance = isWeapon and GREEN_WEAPON or GREEN_ARMOR
        local materials = {
            { itemID = band.dust[1], qty = band.dust[2] * chance.dust },
            { itemID = band.essence[1], qty = band.essence[2] * chance.essence },
        }
        if not band.noGreenShard then materials[3] = { itemID = band.shard, qty = chance.shard } end
        return materials
    elseif quality == BLUE then
        return { { itemID = band.shard, qty = 1 } }
    elseif level >= LOWEST_EPIC_LEVEL then
        return { { itemID = band.epic[1], qty = band.epic[2] } }
    end
end

-- The same for one of a crafted item; nil also when GAF does not know the item.
function Disenchant.Materials(itemID)
    local item = GAM.DisenchantItems[itemID]
    return item and MaterialsFor(item[1], item[2], item[3])
end

function Disenchant.MaterialName(itemID)
    return C_Item.GetItemNameByID(itemID) or NAMES[itemID]
end

-- What the materials should sell for after the active Auction House's cut; nil and the
-- unpriced ones' names when some price is missing.
local function ValueOf(materials)
    local total, missing = 0, {}
    for _, material in ipairs(materials) do
        local net = GAM.Market.ExpectedNetSale(material.itemID)
        if net then total = total + net * material.qty else missing[#missing + 1] = Disenchant.MaterialName(material.itemID) end
    end
    if #missing > 0 then return nil, missing end
    return math.floor(total)
end

-- The average value of disenchanting one crafted item; nil when it cannot be
-- disenchanted. Second value: see ValueOf.
function Disenchant.Value(itemID)
    local materials = Disenchant.Materials(itemID)
    if not materials then return nil end
    return ValueOf(materials)
end

-- One line for the strategy details and item tooltips: the value and whether it
-- beats selling the piece (here or to a vendor), or which price is missing.
function Disenchant.Describe(itemID)
    local L = GAM.L
    local value, missing = Disenchant.Value(itemID)
    if missing then
        local more = #missing > 1 and string.format(L["TD_AND_MORE"], #missing - 1) or ""
        return string.format(L["IT_NO_PRICE_FOR"], missing[1] .. more), true
    elseif not value then
        return nil
    end
    local text = string.format(L["DE_ABOUT"], GAM.Pricing.FormatPrice(value))
    -- Without an Auction House price there is nothing to say it beats.
    local sale = GAM.Market.ExpectedNetSale(itemID)
    if sale and value > math.max(sale, GAM.ForeverVendorSell[itemID] or 0) then text = text .. ", " .. L["DE_BEATS_SELLING"] end
    return text
end

-- ===== The Disenchanting page =====

local EPIC, WEAPON, ARMOR = 4, 2, 4   -- Enum.ItemQuality.Epic, Enum.ItemClass
local ticked = {}                     -- [item GUID] = true: pieces picked to disenchant, this session

local function CanBeDisenchanted(info)
    if not info or (info.quality or 0) < GREEN or info.quality > EPIC or GAM.NotDisenchantable[info.itemID] then return false end
    local class = select(6, C_Item.GetItemInfoInstant(info.itemID))
    return class == WEAPON or class == ARMOR
end

-- What a vendor pays for an item; nil until the game has loaded an item GAF has no price for.
local function VendorPrice(itemID)
    return GAM.ForeverVendorSell[itemID] or select(11, C_Item.GetItemInfo(itemID))
end

-- What selling a piece on the Auction House leaves after its cut: the price (nil without
-- one), whether it is this piece's own and not another suffix's or item level's, and what
-- the next dearer listing would leave: a single cheap one is no reason to destroy a piece.
local function AuctionSale(piece, location, level)
    local suffix, known = GAM.Gear.SuffixAt(location)
    local compareLevel = GAM.Gear.CompareLevel(piece.itemID, level)
    local tiers, _, prices = GAM.Posting.Listing(piece.itemID, compareLevel, suffix)
    local function Net(tier) return tier and math.floor(tier.price * (1 - GAM.Market.GetCut())) end
    if tiers.bySuffix and tiers[1] then return Net(tiers[1]), true, Net(tiers[2]) end
    local suffixOwn = known and suffix == 0 and not (prices and GAM.AuctionHouseResults.HasSuffixes(prices))
    local _, unreliable = GAM.Pricing.UnreliableSale(piece.itemID)
    if compareLevel and prices and tiers[1] and not unreliable then return Net(tiers[1]), suffixOwn, Net(tiers[2]) end
    -- The saved price, and the usual one used instead of a troll's, can be another item level's.
    local sale = GAM.Market.NetSale(piece.itemID)
    return sale, sale ~= nil and suffixOwn and not compareLevel, Net(tiers[2])
end

-- The weapons and armor in the bags that can be disenchanted: { itemID, link, bag, slot,
-- guid, bound, materials, value, missing (unpriced materials), sale, saleOwn (false when
-- that is another version's price), vendor (nil while not loaded), better ("disenchant",
-- "sell", or nil when that is not certain), gain, on }, best first.
-- Pieces of a saved equipment set are left out.
function Disenchant.InBags()
    local pieces = {}
    for bag = 0, (NUM_BAG_SLOTS or 4) do
        for slot = 1, C_Container.GetContainerNumSlots(bag) or 0 do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            if CanBeDisenchanted(info) and not info.isLocked and not C_Container.GetContainerItemEquipmentSetInfo(bag, slot) then
                local location = ItemLocation:CreateFromBagAndSlot(bag, slot)
                local level = C_Item.GetCurrentItemLevel(location) or 0
                local isWeapon = select(6, C_Item.GetItemInfoInstant(info.itemID)) == WEAPON
                local materials = MaterialsFor(info.quality, level, isWeapon)
                if materials then
                    local piece = { itemID = info.itemID, link = info.hyperlink, bag = bag, slot = slot, bound = info.isBound,
                        guid = C_Item.GetItemGUID(location), materials = materials }
                    piece.value, piece.missing = ValueOf(materials)
                    piece.vendor, piece.on = VendorPrice(piece.itemID), ticked[piece.guid] == true
                    local nextSale
                    if not piece.bound then piece.sale, piece.saleOwn, nextSale = AuctionSale(piece, location, level) end
                    if piece.value then
                        piece.gain = piece.value - math.max(piece.sale or 0, piece.vendor or 0)
                        local certainSale = math.max(piece.saleOwn and piece.sale or 0, piece.vendor or 0)
                        if piece.value <= certainSale then
                            piece.better = "sell"
                        elseif piece.vendor and (piece.bound or piece.saleOwn) and piece.value > (nextSale or 0) then
                            piece.better = "disenchant"
                        end
                    end
                    pieces[#pieces + 1] = piece
                end
            end
        end
    end
    local ORDER = { disenchant = 1, sell = 3 }
    table.sort(pieces, function(a, b)
        local first, second = ORDER[a.better] or 2, ORDER[b.better] or 2
        if first ~= second then return first < second end
        if (a.gain or 0) ~= (b.gain or 0) then return (a.gain or 0) > (b.gain or 0) end
        if a.bag ~= b.bag then return a.bag < b.bag end
        return a.slot < b.slot
    end)
    return pieces
end

function Disenchant.Tick(piece, on) ticked[piece.guid] = on or nil end

-- Whether a piece is still where it was when the list was read.
function Disenchant.IsInPlace(piece)
    local location = ItemLocation:CreateFromBagAndSlot(piece.bag, piece.slot)
    return C_Item.DoesItemExist(location) and C_Item.GetItemGUID(location) == piece.guid
end

function Disenchant.IsKnown() return C_SpellBook.IsSpellKnown(Disenchant.SPELL) end

-- Gear recipes this character knows whose result can be disenchanted.
local function KnownRecipes()
    local known, recipes = (GAM.db.leveling or {})[UnitGUID("player")] or {}, {}
    for _, raw in ipairs(GAM.RecipesBoE) do
        local profession = known[raw.profession]
        if profession and profession.known and profession.known[raw.recipeID] and GAM.DisenchantItems[raw.outputs[1].itemIDs[1]] then
            recipes[#recipes + 1] = raw
        end
    end
    return recipes
end

-- Crafts that bring more disenchanted than their materials cost and than selling them:
-- { itemID, strategyID, cost, value, gain, sale (at the listed price; nil without one) }, best first.
-- Worked out again when a price, a recipe or the intermediates setting changes.
local crafts = { key = nil, list = {} }
function Disenchant.Crafts()
    local recipes = KnownRecipes()
    local key = GAM.State.GetPriceRevision() .. ":" .. #recipes .. ":" .. GAM.Market.GetActive()
        .. ":" .. tostring(GAM.IsVerticalIntegrationEnabled(GAM.db.options))
    if crafts.key == key then return crafts.list end
    local list = {}
    for _, raw in ipairs(recipes) do
        local itemID = raw.outputs[1].itemIDs[1]
        local value = Disenchant.Value(itemID)
        local sellsForLess = value and value > math.max(GAM.Market.ExpectedNetSale(itemID) or 0, VendorPrice(itemID) or 0)
        local cost = sellsForLess and GAM.ItemCost.Craft(itemID, 1)
        if cost and value > cost then
            list[#list + 1] = { itemID = itemID, strategyID = raw.id, cost = cost, value = value, gain = value - cost,
                sale = GAM.Market.NetSale(itemID) }
        end
    end
    table.sort(list, function(a, b)
        if a.gain ~= b.gain then return a.gain > b.gain end
        return a.itemID < b.itemID
    end)
    crafts = { key = key, list = list }
    return list
end

-- Prices the pieces in the bags, what they give, and the crafts this character knows.
function Disenchant.Scan()
    local itemIDs, seen, strategies = {}, {}, {}
    local function Add(itemID)
        if not seen[itemID] then seen[itemID] = true; itemIDs[#itemIDs + 1] = itemID end
    end
    for _, piece in ipairs(Disenchant.InBags()) do
        if not piece.bound then Add(piece.itemID) end
        for _, material in ipairs(piece.materials) do Add(material.itemID) end
    end
    for _, raw in ipairs(KnownRecipes()) do
        local itemID = raw.outputs[1].itemIDs[1]
        for _, material in ipairs(Disenchant.Materials(itemID) or {}) do Add(material.itemID) end
        for _, strat in ipairs(GAM.Importer.GearRecipes(itemID)) do strategies[#strategies + 1] = strat end
    end
    return GAM.ItemCost.Scan(itemIDs, "disenchant", strategies)
end
