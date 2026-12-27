-- GoldAdvisor_Forever/Market.lua
-- Which Auction House market prices and the AH cut belong to.
-- Module: GAM.Market
--
-- Forever megaservers have one AH per faction plus a cross-faction neutral AH
-- in the goblin towns, which takes a higher cut. Each market keeps its own
-- price book (realm key "<realm>-<Alliance|Horde|Neutral>"). The market is
-- detected when the AH opens and remembered, so planning away from the AH uses
-- the last market visited.

local ADDON_NAME, GAM = ...
local Market = {}
GAM.Market = Market

-- Forever UiMap IDs (wago UiMap, build 1.60.1.70707) of zones whose AH is the
-- neutral one: Booty Bay, Gadgetzan, Everlook.
local NEUTRAL_AH_MAPS = {
    [1434] = "Stranglethorn Vale",
    [1446] = "Tanaris",
    [1452] = "Winterspring",
}

local function PlayerFaction()
    local faction = UnitFactionGroup and UnitFactionGroup("player")
    if faction == "Alliance" or faction == "Horde" then
        return faction
    end
    return "Neutral"
end

local function CurrentMapChain()
    local getBest = C_Map and C_Map.GetBestMapForUnit
    local getInfo = C_Map and C_Map.GetMapInfo
    local mapID = getBest and getBest("player")
    local chain = {}
    while mapID and mapID > 0 and #chain < 8 do
        chain[#chain + 1] = mapID
        local info = getInfo and getInfo(mapID)
        mapID = info and info.parentMapID
    end
    return chain
end

function Market.DetectAtAuctionHouse()
    for _, mapID in ipairs(CurrentMapChain()) do
        if NEUTRAL_AH_MAPS[mapID] then
            return "Neutral"
        end
    end
    return PlayerFaction()
end

function Market.GetActive()
    local opts = GAM.db and GAM.db.options
    local market = opts and opts.activeMarket
    if market == "Alliance" or market == "Horde" or market == "Neutral" then
        return market
    end
    return PlayerFaction()
end

function Market.GetCut(market)
    local cuts = GAM.C.AH_CUT_BY_MARKET or {}
    return cuts[market or Market.GetActive()] or GAM.C.AH_CUT
end

-- A saved break-even at the active market's cut. savedCut is the cut it was
-- worked out with; nil (saved before the cut was kept) counts as a faction AH's,
-- which gives the higher cost, so the item is never offered under it.
function Market.BreakEvenNow(breakEven, savedCut)
    savedCut = savedCut or GAM.C.AH_CUT
    local cut = Market.GetCut()
    if not breakEven or savedCut == cut then return breakEven end
    return breakEven * (1 - savedCut) / (1 - cut)
end

-- The price one of a scanned item sells for (a price book's entry): the lowest
-- listing, or the item's normal price when that one is a troll's; nil when
-- nothing is listed. Second value: whether it is a troll's.
local function SalePrice(entry)
    if entry.curve and entry.curve.listed == 0 then return nil, entry.unreliable end
    if entry.unreliable then return entry.saleRef or entry.normal, true end
    return entry.minPrice, false
end

-- What selling one at the active Auction House leaves after its cut; nil when
-- it has no price or nothing is listed.
function Market.NetSale(itemID)
    local entry = GAM:GetRealmCache()[itemID]
    local price = entry and SalePrice(entry)
    return price and math.floor(price * (1 - Market.GetCut())) or nil
end

-- The same for something you still have to make: a price far above usual is not counted on.
function Market.ExpectedNetSale(itemID)
    local entry = GAM:GetRealmCache()[itemID]
    local price = entry and GAM.Pricing.ExpectedSale(itemID, (SalePrice(entry)))
    return price and math.floor(price * (1 - Market.GetCut())) or nil
end

-- Where one of an item can be sold, best first: your faction's Auction House, the
-- neutral one and a vendor. { place, net (after the cut; nil when nothing is listed),
-- listed, partial (the scan stopped early: at least that many), unreliable, ts }; a house
-- never scanned for the item is { place }. Prices are the lowest listing, or the item's
-- normal price when that one is a troll's (unreliable).
function Market.SalePlaces(itemID)
    local places = {}
    local faction = PlayerFaction()
    for _, market in ipairs(faction == "Neutral" and { "Neutral" } or { faction, "Neutral" }) do
        local book = GAM.db.priceCache[GAM:GetMarketKey(market)]
        local entry = book and book[itemID]
        local place = { place = market }
        if entry then
            local price, unreliable = SalePrice(entry)
            place.unreliable = unreliable or nil
            local curve = entry.curve or {}
            place.listed, place.partial, place.ts = curve.listed, curve.full == false, entry.ts
            if price then place.net = math.floor(price * (1 - Market.GetCut(market))) end
        end
        places[#places + 1] = place
    end
    local vendor = GAM.ForeverVendorSell and GAM.ForeverVendorSell[itemID]
    if vendor then places[#places + 1] = { place = "Vendor", net = vendor } end
    table.sort(places, function(a, b)
        if (a.net or 0) ~= (b.net or 0) then return (a.net or 0) > (b.net or 0) end
        return a.place < b.place
    end)
    return places
end

-- Switch price book and cut. Returns true when the market changed.
function Market.SetActive(market)
    local opts = GAM.db and GAM.db.options
    if not opts then
        return false
    end
    local previous = Market.GetActive()
    opts.activeMarket = market
    opts.ahCut = Market.GetCut(market)
    GAM.realmKey = nil
    if previous ~= market then
        -- This session's listings belong to the market just left; its price book
        -- keeps them. This also bumps the price revision.
        GAM.AuctionHouseResults.ClearSessionCaches()
        GAM.Log.Info("Auction House market: %s (%d%% cut).", market, math.floor(opts.ahCut * 100 + 0.5))
        return true
    end
    return false
end

-- The player's pick in Settings. While an Auction House is open it decides: its
-- listings must not be saved to another market's price book.
function Market.Choose(market)
    if not GAM.ahOpen then Market.SetActive(market) end
end

function Market.OnAuctionHouseShow()
    Market.SetActive(Market.DetectAtAuctionHouse())
end

-- Login: keep the remembered market and make sure the cut matches it.
function Market.Init()
    Market.SetActive(Market.GetActive())
end
