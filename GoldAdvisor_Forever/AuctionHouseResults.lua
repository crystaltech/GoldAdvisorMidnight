-- GoldAdvisor_Forever/AuctionHouseResults.lua
-- Auction result collection, item-key persistence, raw depth caches, and
-- quantity-aware price statistics. Query lifecycle belongs to AuctionHouseQuery.
-- Module: GAM.AuctionHouseResults

local ADDON_NAME, GAM = ...
local Results = {}
GAM.AuctionHouseResults = Results

local itemKeyCache  = {}
local commodityCache = {}
local itemCache      = {}

local function GetItemKeyDB()
    if GAM.State and GAM.State.GetItemKeyDB then
        return GAM.State.GetItemKeyDB()
    end
    local db = GAM.db or _G[ADDON_NAME .. "DB"]
    return (db and db.itemKeyDB) or {}
end

local function NormalizeTargetQty(targetQty)
    local qty = tonumber(targetQty) or GAM.C.MARKET_SAMPLE_UNITS or 50
    return math.max(1, math.floor(qty + 0.5))
end

local function EnsureResultsSorted(results)
    if not results or results._gamSortedByUnitPrice then return end
    table.sort(results, function(a, b)
        return (a.unitPrice or math.huge) < (b.unitPrice or math.huge)
    end)
    results._gamSortedByUnitPrice = true
end

-- The prices a quarter and three quarters of the way through the cheapest `window` units,
-- from price buckets instead of one entry per unit, and how many units that were.
local function Quartiles(rows, window)
    local buckets, total = {}, 0
    for _, row in ipairs(rows) do
        local price = row and tonumber(row.unitPrice)
        local available = row and (tonumber(row.quantity) or 0) or 0
        if price and price > 0 and available > 0 then
            local take = math.min(available, window - total)
            if take <= 0 then break end
            buckets[#buckets + 1] = { price, take }
            total = total + take
        end
    end
    local function Quantile(p)
        local target, seen = math.max(1, math.floor((total + 1) * p)), 0
        for _, bucket in ipairs(buckets) do
            seen = seen + bucket[2]
            if seen >= target then return bucket[1] end
        end
        return buckets[#buckets][1]
    end
    return Quantile(0.25), Quantile(0.75), total
end

-- Outlier fences for rows with at least one unit:
--   lower: Q1 - 1.5 x IQR of the first `window` units (as in CraftSimEnhancer); when
--     most units share one price (IQR 0) anything cheaper is bait. Needs MARKET_FENCE_MIN_UNITS.
--   upper: the higher of Q3 + 3 x IQR and 3 x Q3 - generous, so a market that
--     climbs with depth is never trimmed, only listings far above it (a
--     troll post). The higher of that for the window and for every listing: next
--     to a cheap block that fills the window, normal ones would look overpriced.
--     Dear listings that are a quarter of the market count as normal. Needs 3 units.
-- Each is nil when there are too few units to judge.
local UPPER_MIN_UNITS = 3
local function UpperFence(q1, q3) return math.max(q3 + 3 * (q3 - q1), q3 * 3) end
local function Fences(rows, window)
    local q1, q3, total = Quartiles(rows, window)
    if total < UPPER_MIN_UNITS then return nil, nil end
    local marketQ1, marketQ3 = Quartiles(rows, math.huge)
    local upper = math.max(UpperFence(q1, q3), UpperFence(marketQ1, marketQ3))
    if total < (GAM.C.MARKET_FENCE_MIN_UNITS or 8) then return nil, upper end
    if q3 <= q1 then return q1, upper end
    return math.max(0, q1 - 1.5 * (q3 - q1)), upper
end

-- The rows less what is the player's own, which cannot be bought (a commodity row
-- combines every seller at one price; numMine is the player's share of it).
function Results.OthersRows(rows)
    local others, own = {}, false
    for _, row in ipairs(rows) do
        local mine = row.mine and (tonumber(row.numMine) or 0) or 0
        own = own or mine > 0
        if (row.quantity or 0) > mine then
            others[#others + 1] = { unitPrice = row.unitPrice, quantity = row.quantity - mine }
        end
    end
    return own and others or rows
end

-- Cost of buying `targetQty` units, erring toward the higher price:
--   * the player's own auctions are left out; when nobody else lists the item their
--     price is still the estimate, with no units available;
--   * bait below the lower fence is skipped, so it cannot make inputs look cheap;
--   * listings far above the upper fence (troll posts) are skipped too: nobody
--     would buy them, and a few must not set the price of an item;
--   * expensive units inside the fences are kept, because they would be paid;
--   * units the market does not list are priced at the highest kept price.
-- One unit is the sell-side quote: the lowest listing, bait included, so sale
-- prices are never raised by filtering. The second return is always that raw
-- lowest listing. Returns avg, lowest, highest, filledUnits, depth.
function Results.ComputeStatsFromRows(rows, targetQty)
    if not rows or #rows == 0 then return nil end
    targetQty = NormalizeTargetQty(targetQty)
    EnsureResultsSorted(rows)

    local lowest
    for _, row in ipairs(rows) do
        local price = row and tonumber(row.unitPrice)
        if price and price > 0 and (tonumber(row.quantity) or 0) > 0 then lowest = price; break end
    end
    if not lowest then return nil end

    local others = Results.OthersRows(rows)
    local noneToBuy = #others == 0
    if targetQty > 1 and not noneToBuy then rows = others end

    local fence, upper
    if targetQty > 1 then fence, upper = Fences(rows, math.max(targetQty, GAM.C.MARKET_SAMPLE_UNITS or 50)) end
    local trimmed = 0
    local function Fill(skipBelow)
        local filled, sum, highest, bait = 0, 0, nil, 0
        trimmed = 0
        for _, row in ipairs(rows) do
            local price = row and tonumber(row.unitPrice)
            local available = row and (tonumber(row.quantity) or 0) or 0
            if price and price > 0 and available > 0 then
                if upper and price > upper then
                    trimmed = trimmed + available
                elseif skipBelow and price < skipBelow then
                    bait = bait + available
                else
                    local take = math.min(available, targetQty - filled)
                    if take > 0 then
                        filled, sum, highest = filled + take, sum + price * take, price
                    end
                    if filled >= targetQty then break end
                end
            end
        end
        return filled, sum, highest, bait
    end
    local filled, sum, highest, bait = Fill(fence)
    if filled == 0 then
        -- Everything was below the fence: too odd a market to call bait.
        fence = nil
        filled, sum, highest, bait = Fill(nil)
    end

    -- Every unit not filled from real-price listings costs the highest listed
    -- price. Skipped bait still exists, so it counts toward availability (at
    -- that higher price) rather than making the market look thin.
    local shortfall = targetQty - filled
    local avg = (sum + shortfall * highest) / targetQty
    local available = noneToBuy and 0 or filled + math.min(shortfall, bait)
    return avg, lowest, highest, available, {
        requested = targetQty,
        filled = available,
        incomplete = available < targetQty,
        baitUnits = bait,
        lowerFence = fence,
        trimmedUnits = trimmed,
        upperFence = upper,
    }
end

-- Compact price-by-quantity summary saved with each scanned price, so the
-- needed-quantity cost (bait rule and short-market rule included) is still
-- known after /reload, when the live listings are gone.
-- full: every listing was read, so `listed` is the whole market (false: a lower bound).
-- own: how many of `listed` are the player's (nil: none).
function Results.BuildDepthCurve(rows, full)
    if not rows or #rows == 0 then return nil end
    local points = {}
    for _, qty in ipairs(GAM.C.DEPTH_CURVE_POINTS or {}) do
        local avg = Results.ComputeStatsFromRows(rows, qty)
        if avg then points[#points + 1] = { qty, math.floor(avg + 0.5) } end
    end
    local listed = Results.GetListedQuantity(rows)
    local own = listed - Results.GetListedQuantity(Results.OthersRows(rows))
    return #points > 0 and { listed = listed, own = own > 0 and own or nil, full = full and true or false,
        points = points } or nil
end

-- Needed-quantity cost from a saved curve. Quantities between saved points
-- are interpolated; smaller ones use the first point (never cheaper than
-- that sample); larger ones use the last point.
function Results.PriceFromCurve(curve, qty)
    local points = curve and curve.points
    if not (points and #points > 0 and qty and qty > 0) then return nil end
    if qty <= points[1][1] then return points[1][2] end
    for index = 2, #points do
        local lowQty, lowAvg = points[index - 1][1], points[index - 1][2]
        local highQty, highAvg = points[index][1], points[index][2]
        if qty <= highQty then
            return lowAvg + (highAvg - lowAvg) * (qty - lowQty) / (highQty - lowQty)
        end
    end
    return points[#points][2]
end

function Results.ComputeStatsForCache(cached, targetQty)
    if not (cached and cached.prices and #cached.prices > 0) then return nil end
    local normalizedQty = NormalizeTargetQty(targetQty)
    cached.statsByQty = cached.statsByQty or {}
    local stats = cached.statsByQty[normalizedQty]
    if not stats then
        local avg, minPrice, maxPrice, count, depth = Results.ComputeStatsFromRows(cached.prices, normalizedQty)
        if not avg then return nil end
        stats = { avg = avg, minP = minPrice, maxP = maxPrice, count = count, depth = depth }
        cached.statsByQty[normalizedQty] = stats
    end
    return stats.avg, stats.minP, stats.maxP, stats.count, stats.depth
end

-- Weapons and armor are always searched with a plain key: one with a level or suffix
-- would only find that version of them.
local WEAPON, ARMOR = 2, 4   -- Enum.ItemClass
local function KeepsFoundKey(itemID)
    local class = select(6, C_Item.GetItemInfoInstant(itemID))
    return not (class == WEAPON or class == ARMOR or GAM.CommodityCatalog.IsGear(itemID))
end

function Results.GetCachedItemKey(itemID)
    if not itemID or itemID == 0 then return nil end
    if itemKeyCache[itemID] then return itemKeyCache[itemID] end
    local saved = KeepsFoundKey(itemID) and GetItemKeyDB()[itemID]
    if saved then
        itemKeyCache[itemID] = C_AuctionHouse.MakeItemKey(
            itemID, saved.itemLevel or 0, saved.itemSuffix or 0, saved.battlePetSpeciesID or 0)
    else
        itemKeyCache[itemID] = C_AuctionHouse.MakeItemKey(itemID, 0, 0, 0)
    end
    return itemKeyCache[itemID]
end

-- Recipes and writs: sold one by one like gear, but not gear. nil while the
-- client has not loaded the item.
function Results.IsSoldSinglyByLevel(itemKey)
    local info = C_AuctionHouse.GetItemKeyInfo(itemKey)
    if not info then return nil end
    return not info.isCommodity and not info.isEquipment
end

-- The key to search an item's listings with. Recipes and writs are listed under
-- their item level, and the Auction House does not answer a search without it.
function Results.GetSearchKey(itemID)
    local itemKey = Results.GetCachedItemKey(itemID)
    if itemKey and itemKey.itemLevel == 0 and Results.IsSoldSinglyByLevel(itemKey) then
        local itemLevel = select(4, C_Item.GetItemInfo(itemID))
        if itemLevel then
            itemKey = C_AuctionHouse.MakeItemKey(itemID, itemLevel)
            itemKeyCache[itemID] = itemKey
        end
    end
    return itemKey
end

function Results.StoreDiscoveredItemKey(itemKey)
    if not (itemKey and itemKey.itemID and KeepsFoundKey(itemKey.itemID)) then return end
    local itemID = itemKey.itemID
    itemKeyCache[itemID] = itemKey
    if itemKey.itemLevel ~= 0 or itemKey.itemSuffix ~= 0 or itemKey.battlePetSpeciesID ~= 0 then
        local db = GetItemKeyDB()
        db[itemID] = {
            itemLevel = itemKey.itemLevel or 0,
            itemSuffix = itemKey.itemSuffix or 0,
            battlePetSpeciesID = itemKey.battlePetSpeciesID or 0,
        }
    end
end

function Results.PreWarmItemKeys()
    local count = 0
    for itemID, saved in pairs(GetItemKeyDB()) do
        if not itemKeyCache[itemID] and KeepsFoundKey(itemID) then
            itemKeyCache[itemID] = C_AuctionHouse.MakeItemKey(
                itemID, saved.itemLevel or 0, saved.itemSuffix or 0, saved.battlePetSpeciesID or 0)
            count = count + 1
        end
    end
    return count
end

function Results.ReadCommodityRows(itemID)
    local ok, numResults = pcall(C_AuctionHouse.GetNumCommoditySearchResults, itemID)
    if not ok or not numResults then return {} end
    local rows = {}
    for index = 1, numResults do
        local rowOK, result = pcall(C_AuctionHouse.GetCommoditySearchResultInfo, itemID, index)
        local price = rowOK and result and tonumber(result.unitPrice)
        local quantity = rowOK and result and (tonumber(result.quantity) or 0) or 0
        if price and price > 0 and quantity > 0 then
            -- A commodity row combines every seller at one price. mine/numMine
            -- tell Posting how much of the row is the player's own.
            rows[#rows + 1] = { unitPrice = price, quantity = quantity,
                mine = result.containsOwnerItem and true or false,
                numMine = tonumber(result.numOwnerItems) or 0, order = index,
                timeLeft = tonumber(result.timeLeftSeconds) }
        end
    end
    EnsureResultsSorted(rows)
    return rows
end

function Results.ReadItemRows(itemKey)
    if not itemKey then return {} end
    local ok, numResults = pcall(C_AuctionHouse.GetNumItemSearchResults, itemKey)
    if not ok or not numResults then return {} end
    local rows = {}
    for index = 1, numResults do
        local rowOK, result = pcall(C_AuctionHouse.GetItemSearchResultInfo, itemKey, index)
        if rowOK and result and result.buyoutAmount and result.buyoutAmount > 0 then
            local quantity = tonumber(result.quantity) or 1
            -- The buyout is for one item, as in Blizzard's sell window. In a row
            -- shared with other sellers at least one item each is theirs.
            local others = math.max(0, (tonumber(result.totalNumberOfOwners) or 1) - 1)
            rows[#rows + 1] = {
                unitPrice = result.buyoutAmount,
                quantity = quantity,
                mine = result.containsOwnerItem and true or false,
                numMine = result.containsOwnerItem and math.max(1, quantity - others) or 0,
                order = index,
                timeLeft = tonumber(result.timeLeftSeconds),
                itemLevel = result.itemKey and tonumber(result.itemKey.itemLevel) or nil,
                itemSuffix = result.itemKey and tonumber(result.itemKey.itemSuffix) or nil,
            }
        end
    end
    EnsureResultsSorted(rows)
    return rows
end

function Results.HasSuffixes(rows)
    for _, row in ipairs(rows) do if (row.itemSuffix or 0) ~= 0 then return true end end
    return false
end

function Results.GetListedQuantity(rows)
    local quantity = 0
    for _, row in ipairs(rows or {}) do
        quantity = quantity + (tonumber(row.quantity) or 0)
    end
    return quantity
end

-- How many units other sellers offer, without listings far above the rest. Judged over the
-- whole market: next to a small cheap block alone, the normal listings would look overpriced.
function Results.BuyableUnits(rows)
    local others = Results.OthersRows(rows)
    return select(4, Results.ComputeStatsFromRows(others, Results.GetListedQuantity(others))) or 0
end

-- full: every listing was read (false: the scan stopped at the depth it
-- needed, so more may be listed than these rows show).
function Results.StoreCommodityRows(itemID, rows, targetQty, full)
    if not rows or #rows == 0 then return nil end
    local cached = { prices = rows, ts = time(), full = full }
    commodityCache[itemID], itemCache[itemID] = cached, nil
    if GAM.State and GAM.State.BumpPriceRevision then GAM.State.BumpPriceRevision(itemID) end
    return Results.ComputeStatsForCache(cached, targetQty)
end

function Results.StoreItemRows(itemID, rows, targetQty, full)
    if not rows or #rows == 0 then return nil end
    local cached = { prices = rows, ts = time(), full = full }
    itemCache[itemID], commodityCache[itemID] = cached, nil
    if GAM.State and GAM.State.BumpPriceRevision then GAM.State.BumpPriceRevision(itemID) end
    return Results.ComputeStatsForCache(cached, targetQty)
end

-- A completed search found nobody listing the item. The empty result replaces
-- what an earlier scan saw, so no old stock or price tiers are left.
function Results.StoreNotListed(itemID, resultType)
    local isCommodity = resultType ~= "item"
    local cached = { prices = {}, ts = time(), full = true }
    commodityCache[itemID] = isCommodity and cached or nil
    itemCache[itemID] = not isCommodity and cached or nil
end

-- The player bought `qty` of a commodity: the cheapest units of other sellers leave this
-- session's listings, which stay as old as their scan. Returns the rows left and whether
-- they are the whole market; nil when there were no listings to take from. A scan that
-- stopped early keeps one unit at its dearest price: more are listed, for that or more.
function Results.TakeBought(itemID, qty)
    local cached = commodityCache[itemID]
    if not cached or #cached.prices == 0 then return nil end
    local rows, left, othersLeft = {}, qty, false
    for _, row in ipairs(cached.prices) do   -- cheapest first
        local others = math.max(0, row.quantity - (row.mine and row.numMine or 0))
        local taken = math.min(left, others)
        left, othersLeft = left - taken, othersLeft or taken < others
        if taken < row.quantity then
            local rest = {}
            for field, value in pairs(row) do rest[field] = value end
            rest.quantity = row.quantity - taken
            rows[#rows + 1] = rest
        end
    end
    if not othersLeft and not cached.full then
        rows[#rows + 1] = { unitPrice = cached.prices[#cached.prices].unitPrice, quantity = 1, numMine = 0 }
    end
    commodityCache[itemID] = { prices = rows, ts = cached.ts, full = cached.full }
    return rows, cached.full and true or false
end

-- buying: one unit costs the lowest price of another seller. Without it one unit is the
-- sell-side quote (see ComputeStatsFromRows).
function Results.ComputePriceForQty(itemID, requiredQty, buying)
    if not itemID or not requiredQty or requiredQty <= 0 then return nil end
    local cached
    if commodityCache[itemID] and #commodityCache[itemID].prices > 0 then
        cached = commodityCache[itemID]
    elseif itemCache[itemID] and #itemCache[itemID].prices > 0 then
        cached = itemCache[itemID]
    end
    if cached then
        local avg, minPrice, maxPrice, count, depth = Results.ComputeStatsForCache(cached, requiredQty)
        if buying and avg and NormalizeTargetQty(requiredQty) == 1 then
            local cheapest = Results.OthersRows(cached.prices)[1]
            avg = cheapest and cheapest.unitPrice or avg
        end
        local stale = not cached.ts or (time() - cached.ts) > (GAM.C.PRICE_STALE_SECONDS or 600)
        return avg, minPrice, maxPrice, count, stale, depth
    end
    return nil
end

function Results.GetCachedResults(itemID)
    return commodityCache[itemID]
end

-- This session's last scan of the item, nil before one; `prices` is empty when
-- the scan found nothing listed.
function Results.GetRawScanSnapshot(itemID)
    if not itemID then return nil end
    local source, cached = "commodity", commodityCache[itemID]
    if not cached then source, cached = "item", itemCache[itemID] end
    if not cached then return nil end
    -- Stored results never change once stored (a new scan stores a new
    -- table), so the sorted copy is built once. Callers only read it.
    if cached.snapshot then return cached.snapshot end

    local prices = {}
    for index, row in ipairs(cached.prices) do
        prices[index] = { unitPrice = row.unitPrice, quantity = row.quantity or 0, mine = row.mine,
            numMine = row.numMine, order = row.order, timeLeft = row.timeLeft,
            itemLevel = row.itemLevel, itemSuffix = row.itemSuffix }
    end
    table.sort(prices, function(a, b)
        if a.unitPrice == b.unitPrice then return a.quantity > b.quantity end
        return a.unitPrice < b.unitPrice
    end)
    cached.snapshot = { itemID = itemID, source = source, ts = cached.ts, prices = prices, full = cached.full }
    return cached.snapshot
end

function Results.ClearSessionCaches()
    wipe(commodityCache)
    wipe(itemCache)
    if GAM.State and GAM.State.BumpPriceRevision then GAM.State.BumpPriceRevision() end
end
