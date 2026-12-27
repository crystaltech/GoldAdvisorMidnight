-- GoldAdvisor_Forever/Gear.lua
-- Crafted gear: single items sold one piece per auction, unlike stackable
-- goods. Finds the pieces that can be sold and posts them.
-- Module: GAM.Gear

local ADDON_NAME, GAM = ...
local Gear = {}
GAM.Gear = Gear

local UNCOMMON = 2   -- Enum.ItemQuality.Uncommon: green

-- The item level a piece's price is compared at, nil for every level. As in
-- Blizzard's sell window, green gear is compared with listings of any level.
function Gear.CompareLevel(itemID, itemLevel)
    local quality = C_Item.GetItemQualityByID(itemID)
    if not quality or quality == UNCOMMON or (tonumber(itemLevel) or 0) <= 0 then return nil end
    return itemLevel
end

function Gear.LevelAt(location, itemID)
    if not GAM.CommodityCatalog.IsGear(itemID) then return nil end
    return Gear.CompareLevel(itemID, C_Item.GetCurrentItemLevel(location))
end

-- Some gear is made with a random suffix ("of the Owl"). Each suffix is a version of
-- the item with its own price, told apart by the number in its Auction House key; 0 is
-- gear without one.
function Gear.SuffixAt(location)
    -- Protected: whether the client answers this away from the Auction House is not
    -- known, and an error would take every gear row with it.
    local ok, itemKey = pcall(C_AuctionHouse.GetItemKeyFromItem, location)
    if not (ok and itemKey) then return 0, false end
    return itemKey.itemSuffix or 0, true
end

-- Whether two suffixes can be the same one: 0 or nil is one the client did not tell
-- (or a post saved before suffixes were), so it fits any.
function Gear.SuffixFits(a, b)
    a, b = a or 0, b or 0
    return a == b or a == 0 or b == 0
end

-- What one version of an item is filed under: the item ID, or item ID and suffix.
function Gear.VersionKey(itemID, suffix)
    return (suffix or 0) ~= 0 and itemID .. ":" .. suffix or itemID
end

-- A version's own name, suffix included, from its link; nil for gear without a suffix.
function Gear.VersionName(suffix, itemLink)
    return (suffix or 0) ~= 0 and itemLink and itemLink:match("%[(.-)%]") or nil
end

-- The pieces of an item in the bags that are not soulbound:
-- { { location, level, suffix, name, locked } }; suffix: only that version (nil: all).
-- Pieces of a version compared at another level than its first are left for later, so
-- one row never mixes prices.
function Gear.InBags(itemID, suffix)
    local pieces, levels = {}, {}
    -- Asked for every gear recipe when the Posting tab redraws: most are not carried.
    if C_Item.GetItemCount(itemID) == 0 then return pieces end
    for bag = 0, (NUM_TOTAL_EQUIPPED_BAG_SLOTS or 5) do
        for slot = 1, C_Container.GetContainerNumSlots(bag) or 0 do
            local info = C_Container.GetContainerItemID(bag, slot) == itemID and C_Container.GetContainerItemInfo(bag, slot)
            if info and not info.isBound then
                local location = ItemLocation:CreateFromBagAndSlot(bag, slot)
                local level, ownSuffix = Gear.LevelAt(location, itemID), Gear.SuffixAt(location)
                if levels[ownSuffix] == nil then levels[ownSuffix] = level or false end
                if (not suffix or suffix == ownSuffix) and levels[ownSuffix] == (level or false) then
                    pieces[#pieces + 1] = { location = location, level = level, suffix = ownSuffix,
                        name = Gear.VersionName(ownSuffix, info.hyperlink), locked = info.isLocked }
                end
            end
        end
    end
    return pieces
end

-- The same pieces by version, in a fixed order: { { suffix, level, name, count } }.
function Gear.Versions(itemID)
    local versions, bySuffix = {}, {}
    for _, piece in ipairs(Gear.InBags(itemID)) do
        local version = bySuffix[piece.suffix]
        if not version then
            version = { suffix = piece.suffix, level = piece.level, name = piece.name, count = 0 }
            bySuffix[piece.suffix], versions[#versions + 1] = version, version
        end
        version.count = version.count + 1
    end
    table.sort(versions, function(a, b) return a.suffix < b.suffix end)
    return versions
end

-- The deposit for `qty` auctions of one piece each: from a piece in the bags,
-- else what the last post of this item paid; nil when neither is known.
function Gear.Deposit(itemID, qty, durationIndex)
    local piece = Gear.InBags(itemID)[1]
    if piece then
        local ok, value = pcall(C_AuctionHouse.CalculateItemDeposit, piece.location, durationIndex, 1)
        return ok and tonumber(value) and value * qty or nil
    end
    local events = GAM.Posting.EventsByItem()[itemID] or {}
    for index = #events, 1, -1 do
        local event = events[index]
        if event.kind == "post" and event.copper then return event.copper / math.max(1, event.qty or 1) * qty end
    end
end

-- Listings compared with a piece of this level and suffix (nil or 0: any).
function Gear.SameVersion(prices, level, suffix)
    if (suffix or 0) == 0 then suffix = nil end
    if not (level or suffix) then return prices end
    local same = {}
    for _, row in ipairs(prices) do
        if (not level or row.itemLevel == level) and (not suffix or row.itemSuffix == suffix) then same[#same + 1] = row end
    end
    return same
end

-- Other sellers' lowest price for each suffix this session's scan found, ascending;
-- empty for an item that has none or was not scanned.
function Gear.SuffixPrices(itemID)
    local snapshot = GAM.AHScan.GetRawScanSnapshot(itemID)
    local lowest, prices = {}, {}
    for _, row in ipairs(snapshot and snapshot.prices or {}) do   -- cheapest first
        local others = row.quantity > (row.numMine or 0)
        if others and (row.itemSuffix or 0) ~= 0 and not lowest[row.itemSuffix] then
            lowest[row.itemSuffix] = true
            prices[#prices + 1] = row.unitPrice
        end
    end
    return prices
end

-- The Strats list's Gear view: gear only, while gear is included.
function Gear.HiddenFromList(strat)
    local opts = GAM.db and GAM.db.options
    return opts and opts.gearOnly and opts.includeBoE and not strat.boe or false
end
