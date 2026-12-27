-- GoldAdvisor_Forever/Pricing.lua
-- Pricing engine: price lookup, effective price, strat metrics.
-- Module: GAM.Pricing

local ADDON_NAME, GAM = ...
local Pricing = {}
GAM.Pricing = Pricing
local Derivation = GAM.PricingDerivation or {}
local BuildCalcContext, BuildMergedReagentMap, BuildReagentMetrics, BuildDisplayReagentMetrics
local GetOutputBaseYield, GetOutputQuantityBasis, ComputeOutputQuantity, BuildProfileContext
local GetV2ExpectedOutputPerCraft
local PrepareOptimizedRecipeView

-- ===== Internal helpers =====

local function GetOpts()
    return (GAM.GetOptions and GAM:GetOptions()) or (GAM.db and GAM.db.options) or {}
end
local function GetPatchDB(pt) return GAM:GetPatchDB(pt) end
local function GetFormulaProfiles()
    return (GAM.WorkbookGenerated and GAM.WorkbookGenerated.formulaProfiles) or {}
end
local function GetItemLabel(item)
    if not item then return nil end
    return item.name or item.itemRef
end
local function SafeWholeText(n, useCommas)
    if n == nil then return "0" end
    if n == math.huge then return "inf" end
    if n == -math.huge then return "-inf" end
    local whole = math.floor(tonumber(n) or 0)
    local text = tostring(whole)
    if not useCommas then
        return text
    end
    local sign, digits = text:match("^([%-]?)(%d+)$")
    if not digits then
        return text
    end
    return sign .. digits:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "")
end

local function RequestItemData(itemID)
    if not itemID or itemID == 0 then return end
    -- One load request per item per session is enough.
    if GAM.ItemInfoCache then return GAM.ItemInfoCache.RequestLoad(itemID) end
    if C_Item and C_Item.RequestLoadItemDataByID then
        C_Item.RequestLoadItemDataByID(itemID)
    elseif GetItemInfo then
        GetItemInfo(itemID)
    end
end

local function BuildRecipeView(strat, variant)
    local model = GAM.StrategyModel
    return model and model.ResolveRecipeView and model.ResolveRecipeView(strat, variant) or nil
end

local function GetRecipeViewForVariantKey(strat, variantKey)
    if not strat or not variantKey or not strat.rankVariants or not strat.rankVariants[variantKey] then
        return nil
    end
    return BuildRecipeView(strat, strat.rankVariants[variantKey])
end

local function GetActiveRecipeView(strat)
    if not strat then return nil end
    local policy = GetOpts().rankPolicy or "lowest"
    local model = GAM.StrategyModel
    if model and model.ResolveActiveRecipeView then
        return model.ResolveActiveRecipeView(strat, policy)
    end
    local variantView = GetRecipeViewForVariantKey(strat, policy)
    return variantView or BuildRecipeView(strat)
end

local GetInputRankPolicy, PickItemID

-- Public helper so non-pricing helpers (scan buttons, exports, CraftSim push)
-- can use the same rank-policy-resolved reagent/output set as pricing.
function Pricing.GetActiveRecipeView(strat)
    return GetActiveRecipeView(strat)
end

-- Shared helper for non-pricing actions that should mirror the currently displayed
-- strategy view. Outputs always come from the active rank-policy recipe view; reagents
-- may come from the expanded metrics list when a caller passes one in.
function Pricing.GetDisplayedItemSet(strat, patchTag, metrics)
    local active = GetActiveRecipeView(strat)
    if not active then return nil end
    local reagentItems = {}
    local inputPolicy = GetInputRankPolicy and GetInputRankPolicy(strat) or ((GetOpts().rankPolicy or "lowest"))
    local displayedReagents = metrics
        and (metrics.shoppingReagents or metrics.reagents)
        or nil
    if displayedReagents and #displayedReagents > 0 then
        for _, r in ipairs(displayedReagents) do
            reagentItems[#reagentItems + 1] = {
                itemIDs = r.scanItemIDs or (r.itemID and { r.itemID } or {}),
                name = r.name,
            }
        end
    else
        for _, reagent in ipairs(active.reagents or {}) do
            local reagentIDs = reagent.itemIDs or {}
            local pickedID = PickItemID and PickItemID(reagentIDs, patchTag, inputPolicy) or nil
            reagentItems[#reagentItems + 1] = {
                itemIDs = pickedID and { pickedID } or reagentIDs,
                name = GetItemLabel(reagent),
            }
        end
    end
    local output = active.output and {
        itemIDs = active.output.itemIDs or {},
        name = GetItemLabel(active.output),
    } or nil
    local outputs = {}
    for _, out in ipairs(active.outputs or {}) do
        outputs[#outputs + 1] = {
            itemIDs = out.itemIDs or {},
            name = GetItemLabel(out),
        }
    end
    return {
        output = output,
        outputs = outputs,
        reagents = reagentItems,
    }
end

-- Extra scan targets that are not part of the visible displayed reagent list.
-- Used for flexible reagent groups like `cheapestOf`, where pricing needs every
-- eligible alternative scanned even though only one row is shown in the UI.
function Pricing.GetExtraScanItems(strat, patchTag)
    local active = GetActiveRecipeView(strat)
    if not active then return {} end

    local extras = {}
    for _, reagent in ipairs(active.reagents or {}) do
        if reagent.cheapestOf then
            for _, alt in ipairs(reagent.cheapestOf) do
                local altIDs = alt.itemIDs
                if (not altIDs or #altIDs == 0) and alt.itemRef then
                    local pdb = GetPatchDB(patchTag)
                    altIDs = pdb.rankGroups[alt.itemRef] or {}
                end
                extras[#extras + 1] = {
                    itemIDs = altIDs or {},
                    name = alt.itemRef,
                }
            end
        end
    end
    return extras
end

local PriceSource = assert(
    GAM.PricingPriceSource,
    "PricingPriceSource must load before Pricing")
local priceSource = PriceSource.Install(Pricing, {
    GetOpts = GetOpts,
    GetPatchDB = GetPatchDB,
    GetItemLabel = GetItemLabel,
    RequestItemData = RequestItemData,
    GetActiveRecipeView = GetActiveRecipeView,
    Derivation = Derivation,
})
local GetResolvedItemIDs = priceSource.GetResolvedItemIDs
GetInputRankPolicy = priceSource.GetInputRankPolicy
PickItemID = priceSource.PickItemID
local GetOutputQualityForItem = priceSource.GetOutputQualityForItem
local GetLowestOutputQuality = priceSource.GetLowestOutputQuality
local GetHighestOutputQuality = priceSource.GetHighestOutputQuality
local GetDirectEffectivePriceForItem = priceSource.GetDirectEffectivePriceForItem
local GetOutputPriceForItem = priceSource.GetOutputPriceForItem

-- FormatPrice(copper) → "1,234g 56s 78c" string (handles negatives)
function Pricing.FormatPrice(copper)
    if not copper or copper == 0 then return "0g" end
    local neg = copper < 0
    copper = math.floor(math.abs(copper))
    local g = math.floor(copper / 10000)
    local s = math.floor((copper % 10000) / 100)
    local c = copper % 100
    local parts = {}
    if g > 0 then parts[#parts+1] = "|cffffd700" .. SafeWholeText(g, true) .. "g|r" end
    if s > 0 then parts[#parts+1] = "|cffc0c0c0" .. SafeWholeText(s) .. "s|r" end
    if c > 0 or #parts == 0 then parts[#parts+1] = "|cffae8f0a" .. SafeWholeText(c) .. "c|r" end
    local result = table.concat(parts, " ")
    return neg and ("-" .. result) or result
end


-- ===== Stat scaling (Workbook-driven formula profiles) =====

-- ===== Chain expansion for shopping list =====

-- ===== Core calculation =====

local Recipe = assert(GAM.PricingRecipe, "PricingRecipe must load before Pricing")
local recipe = Recipe.Install(Pricing, {
    GetFormulaProfiles = GetFormulaProfiles,
    GetOpts = GetOpts,
    GetItemLabel = GetItemLabel,
    GetInputRankPolicy = GetInputRankPolicy,
    PickItemID = PickItemID,
})
GetOutputBaseYield = recipe.GetOutputBaseYield
GetOutputQuantityBasis = recipe.GetOutputQuantityBasis
ComputeOutputQuantity = recipe.ComputeOutputQuantity
BuildProfileContext = recipe.BuildProfileContext
BuildCalcContext = recipe.BuildCalcContext
local GetResolvedReagentItemIDs = recipe.GetResolvedReagentItemIDs
local GetRequiredReagentAmountRaw = recipe.GetRequiredReagentAmountRaw
local QuantizeRequiredAmount = recipe.QuantizeRequiredAmount
BuildMergedReagentMap = recipe.BuildMergedReagentMap
local ResolveCheapestAlternative = recipe.ResolveCheapestAlternative

local VerticalIntegration = assert(
    GAM.PricingVerticalIntegration,
    "PricingVerticalIntegration must load before Pricing")
local verticalIntegration = VerticalIntegration.Install(Pricing, {
    GetOpts = GetOpts,
    GetPatchDB = GetPatchDB,
    GetItemLabel = GetItemLabel,
    GetActiveRecipeView = GetActiveRecipeView,
    GetInputRankPolicy = GetInputRankPolicy,
    PickItemID = PickItemID,
    GetResolvedItemIDs = GetResolvedItemIDs,
    GetOutputQualityForItem = GetOutputQualityForItem,
    GetLowestOutputQuality = GetLowestOutputQuality,
    GetHighestOutputQuality = GetHighestOutputQuality,
    GetResolvedReagentItemIDs = GetResolvedReagentItemIDs,
    GetRequiredReagentAmountRaw = GetRequiredReagentAmountRaw,
    QuantizeRequiredAmount = QuantizeRequiredAmount,
    BuildCalcContext = BuildCalcContext,
    BuildMergedReagentMap = BuildMergedReagentMap,
    ResolveCheapestAlternative = ResolveCheapestAlternative,
    GetDirectEffectivePriceForItem = GetDirectEffectivePriceForItem,
    ComputeOutputQuantity = ComputeOutputQuantity,
    BuildProfileContext = BuildProfileContext,
    BuildRecipeView = BuildRecipeView,
    GetRecipeViewForVariantKey = GetRecipeViewForVariantKey,
    GetV2ExpectedOutputPerCraft = function(...) return GetV2ExpectedOutputPerCraft(...) end,
    Derivation = Derivation,
})
PrepareOptimizedRecipeView = verticalIntegration.PrepareOptimizedRecipeView
local GetScaledStartingAmountForCrafts = verticalIntegration.GetScaledStartingAmountForCrafts
local ResolveGraphNodeEntry = verticalIntegration.ResolveGraphNodeEntry
local FindProducerMatch = verticalIntegration.FindProducerMatch
BuildReagentMetrics = verticalIntegration.BuildReagentMetrics
BuildDisplayReagentMetrics = verticalIntegration.BuildDisplayReagentMetrics

local function GetPrimaryOutput(ctx)
    return (ctx.active.outputs and ctx.active.outputs[1]) or ctx.active.output or {}
end

local function GetPrimaryInputQuality(ctx)
    if ctx and ctx.reachableOutputQuality and (GetInputRankPolicy(ctx.strat) == "optimal" or GetInputRankPolicy(ctx.strat) == "highest") then
        return ctx.reachableOutputQuality
    end
    if ctx and ctx.targetOutputQuality and (GetInputRankPolicy(ctx.strat) == "optimal" or GetInputRankPolicy(ctx.strat) == "highest") then
        return ctx.targetOutputQuality
    end
    if ctx.strat.qualityPolicy == "force_q1_inputs" then
        return 1
    end
    if ctx.strat.qualityPolicy == "force_q2_inputs" then
        return 2
    end
    if not (ctx.active.reagents and #ctx.active.reagents > 0) then
        return nil
    end

    local firstReagent = ctx.active.reagents[1]
    local pickedID
    if firstReagent.cheapestOf then
        local required = QuantizeRequiredAmount(
            GetRequiredReagentAmountRaw(firstReagent, ctx.startingAmt, ctx.crafts),
            "nearest")
        local resolved = ResolveCheapestAlternative(firstReagent, ctx, required)
        pickedID = resolved and resolved.itemID or nil
    else
        local reagentIDs = GetResolvedReagentItemIDs(firstReagent, ctx.pdb)
        if not (reagentIDs and #reagentIDs > 0) then
            return nil
        end
        pickedID = PickItemID(reagentIDs, ctx.patchTag, GetInputRankPolicy(ctx.strat))
    end
    local api = C_TradeSkillUI and C_TradeSkillUI.GetItemReagentQualityByItemInfo
    if api and pickedID then
        local quality = GAM.ItemInfoCache and GAM.ItemInfoCache.ItemInfo(api, pickedID) or api(pickedID)
        if quality and quality > 0 then
            return quality
        end
    end
    return nil
end

local function GetOutputPriceQty(_ctx)
    -- Output revenue is a sell-side quote. Buying through multiple listings is
    -- appropriate for reagent acquisition, but averaging upward through the
    -- order book can wildly overvalue a thin commodity output. Price outputs
    -- at the current lowest listing; keep quantity-aware depth on inputs.
    return 1
end

if GAM.PricingEngine and type(GAM.PricingEngine.Install) == "function" then
    GAM.PricingEngine.Install(Pricing, {
        GetOpts = GetOpts,
        GetPatchDB = GetPatchDB,
        GetFormulaProfiles = GetFormulaProfiles,
        GetItemLabel = GetItemLabel,
        GetActiveRecipeView = GetActiveRecipeView,
        BuildCalcContext = BuildCalcContext,
        BuildReagentMetrics = BuildReagentMetrics,
        BuildDisplayReagentMetrics = BuildDisplayReagentMetrics,
        GetOutputBaseYield = GetOutputBaseYield,
        GetOutputQuantityBasis = GetOutputQuantityBasis,
        GetPrimaryOutput = GetPrimaryOutput,
        GetPrimaryInputQuality = GetPrimaryInputQuality,
        GetOutputPriceQty = GetOutputPriceQty,
        GetOutputPriceForItem = GetOutputPriceForItem,
        GetInputRankPolicy = GetInputRankPolicy,
        QuantizeRequiredAmount = QuantizeRequiredAmount,
        ResolveGraphNodeEntry = ResolveGraphNodeEntry,
        FindProducerMatch = FindProducerMatch,
        GetScaledStartingAmountForCrafts = GetScaledStartingAmountForCrafts,
        GetRequiredReagentAmountRaw = GetRequiredReagentAmountRaw,
        GetDirectEffectivePriceForItem = GetDirectEffectivePriceForItem,
        PrepareOptimizedRecipeView = PrepareOptimizedRecipeView,
    })
end

GetV2ExpectedOutputPerCraft = Pricing.GetV2ExpectedOutputPerCraft

local function ShallowCloneArrayOfTables(source)
    local out = {}
    for i, entry in ipairs(source or {}) do
        local cloned = {}
        for key, value in pairs(entry) do
            if type(value) == "table" then
                local inner = {}
                for innerKey, innerValue in pairs(value) do
                    if type(innerValue) == "table" then
                        local nested = {}
                        for nestedKey, nestedValue in pairs(innerValue) do
                            nested[nestedKey] = nestedValue
                        end
                        inner[innerKey] = nested
                    else
                        inner[innerKey] = innerValue
                    end
                end
                cloned[key] = inner
            else
                cloned[key] = value
            end
        end
        out[i] = cloned
    end
    return out
end

function Pricing.GetCrushingAnalyzerData(strat, patchTag, baseMetrics, calculateMetrics)
    if not strat or strat.id ~= "jewelcrafting__crushing__midnight_1" then
        return nil
    end

    patchTag = patchTag or GAM.C.DEFAULT_PATCH
    local active = GetActiveRecipeView(strat)
    local reagent = active and active.reagents and active.reagents[1] or nil
    if not (reagent and reagent.cheapestOf and #reagent.cheapestOf > 0) then
        return nil
    end

    local function CalculateAnalyzerMetrics(strategy)
        if calculateMetrics then
            return calculateMetrics(strategy, patchTag)
        end
        return Pricing.CalculateStratMetricsV2(strategy, patchTag)
    end

    local currentMetrics = baseMetrics or CalculateAnalyzerMetrics(strat)
    local currentRecipeReagents = currentMetrics
        and (currentMetrics.recipeReagents or currentMetrics.costReagents)
        or nil
    local selectedItemID = currentMetrics
        and currentRecipeReagents
        and currentRecipeReagents[1]
        and currentRecipeReagents[1].selectedAlternativeItemID
        or nil
    local selectedCrafts = currentMetrics and currentMetrics.crafts or nil
    local selectedStartingAmount = currentMetrics and currentMetrics.startingAmount or nil
    local pdb = GetPatchDB(patchTag)
    local inputPolicy = GetInputRankPolicy(strat)
    local entries = {}

    for _, alt in ipairs(reagent.cheapestOf) do
        local altIDs = alt.itemIDs
        if (not altIDs or #altIDs == 0) and alt.itemRef then
            altIDs = pdb.rankGroups[alt.itemRef] or {}
        end

        local tempStrat = {}
        for key, value in pairs(strat) do
            tempStrat[key] = value
        end
        tempStrat.rankVariants = nil
        tempStrat.reagents = ShallowCloneArrayOfTables(active.reagents)
        tempStrat.outputs = ShallowCloneArrayOfTables(active.outputs or {})
        tempStrat.output = tempStrat.outputs[1] or active.output or (active.outputs and active.outputs[1]) or strat.output
        if selectedStartingAmount and selectedStartingAmount > 0 then
            tempStrat.defaultStartingAmount = selectedStartingAmount
        end
        if selectedCrafts and selectedCrafts > 0 then
            tempStrat.defaultCrafts = selectedCrafts
        end

        local altReagent = tempStrat.reagents[1] or {}
        altReagent.cheapestOf = nil
        altReagent.itemRef = alt.itemRef or altReagent.itemRef
        altReagent.name = alt.itemRef or altReagent.name
        altReagent.itemIDs = altIDs or {}
        tempStrat.reagents[1] = altReagent

        local altMetrics = CalculateAnalyzerMetrics(tempStrat)
        local pickedAltID = PickItemID(altIDs, patchTag, inputPolicy)
        local altRecipeReagents = altMetrics
            and (altMetrics.recipeReagents or altMetrics.costReagents)
            or nil
        local altCostReagent = altRecipeReagents and altRecipeReagents[1] or nil
        entries[#entries + 1] = {
            name = alt.itemRef or altReagent.name or "?",
            itemID = pickedAltID,
            unitPrice = altCostReagent and altCostReagent.unitPrice or nil,
            profit = altMetrics and altMetrics.profit or nil,
            roi = altMetrics and altMetrics.roi or nil,
            breakEvenSell = altMetrics and altMetrics.breakEvenSell or nil,
            isSelected = selectedItemID and pickedAltID and (selectedItemID == pickedAltID) or false,
        }
    end

    return {
        selectedItemID = selectedItemID,
        crafts = selectedCrafts,
        startingAmount = selectedStartingAmount,
        entries = entries,
    }
end

-- StorePrice(itemID, price, minPrice, curve, bait) — called by AHScan after scan.
-- `curve` is the compact price-by-quantity summary from BuildDepthCurve.
-- A market this thin whose lowest listing is this many times the item's
-- normal price is not believed for selling (a lone troll listing); after
-- this long it is accepted as the new level.
Pricing.UNRELIABLE_UNITS = 20
Pricing.UNRELIABLE_RATIO = 3
Pricing.UNRELIABLE_ACCEPT_SECONDS = 48 * 3600

-- Other ranks of the same item (from the strategies' item lists): a lower
-- rank normally sells for no more than a higher one.
local rankSiblings
function Pricing.RankSiblings(itemID)
    if not rankSiblings then
        rankSiblings = {}
        local function Add(item)
            local ids = item and item.itemIDs
            if not (ids and #ids > 1) then return end
            for _, a in ipairs(ids) do
                rankSiblings[a] = rankSiblings[a] or {}
                for _, b in ipairs(ids) do if b ~= a then rankSiblings[a][b] = true end end
            end
        end
        local ok, strats = pcall(function() return GAM.Importer and GAM.Importer.GetAllStrats() end)
        for _, strat in ipairs(ok and strats or {}) do
            Add(strat.output)
            for _, o in ipairs(strat.outputs or {}) do Add(o) end
            for _, r in ipairs(strat.reagents or {}) do Add(r) end
        end
    end
    return rankSiblings[itemID]
end

-- The lowest normal price of a higher rank of this item, or nil.
local function HigherRankReference(cache, itemID)
    local ranks = GAM.ItemRanks or {}
    local mine = ranks[itemID]
    if not mine then return nil end
    local ref
    for other in pairs(Pricing.RankSiblings(itemID) or {}) do
        if (ranks[other] or 0) > mine then
            local entry = cache[other]
            local value = entry and (entry.normal or entry.minPrice)
            if value and value > 0 and (not ref or value < ref) then ref = value end
        end
    end
    return ref
end

-- Whether an item's lowest listing is believed as a sale price. Returns the item's normal
-- price, since when the listing is not believed (nil when it is), and what to use instead.
local function JudgeLowest(cache, itemID, lowest, curve, now)
    local old = cache[itemID]
    -- The item's normal lowest price, from GAM's own scans: it follows a lower
    -- price at once and a higher one slowly, and a suspicious scan does not
    -- move it.
    local normal = old and old.normal
    local listed = type(curve) == "table" and tonumber(curve.listed) or nil
    local thin = listed and listed < Pricing.UNRELIABLE_UNITS
    local ratio = Pricing.UNRELIABLE_RATIO
    local higher = HigherRankReference(cache, itemID)
    -- A lower rank far above its higher rank: a troll, however long it stays.
    local overRank = thin and higher and lowest > higher * ratio
    local overOwn = thin and normal and lowest > normal * ratio
    if higher and normal and normal > higher * ratio then normal = higher end   -- a troll learned as normal
    local suspicious = (overRank or overOwn) and true or false
    local since = suspicious and (old and old.unreliableSince or now) or nil
    local saleRef = nil
    if suspicious and not overRank and now - since >= Pricing.UNRELIABLE_ACCEPT_SECONDS then
        suspicious, since, normal = false, nil, lowest   -- it has stayed: the new level
    elseif suspicious then
        saleRef = overRank and math.min(normal or higher, higher) or normal
    elseif normal and lowest > normal then
        normal = math.floor(normal * 0.75 + lowest * 0.25 + 0.5)
    else
        normal = lowest
    end
    return normal, since, saleRef
end

-- bait: likely bait at the lowest price (PostingModel.FindBait), kept so the Posting
-- tab still knows after /reload. Costs and sale values do not read it.
function Pricing.StorePrice(itemID, price, minPrice, curve, bait)
    if not itemID or not price then return end
    local cache, now = GAM:GetRealmCache(), time()
    local lowest = tonumber(minPrice) or price
    local normal, since, saleRef = JudgeLowest(cache, itemID, lowest, curve, now)
    -- Store only price + timestamp; raw order-book arrays are no longer persisted
    -- to SavedVariables (they caused progressive lag after multiple scans).
    cache[itemID] = {
        price = price,
        minPrice = lowest,
        curve = type(curve) == "table" and curve or nil,
        ts    = now,
        normal = normal,
        unreliable = since and true or nil,
        unreliableSince = since,
        saleRef = saleRef,
        bait = bait,
    }
    if not since then GAM.PriceHistory.Record(itemID, bait and bait.nextPrice or lowest) end
    if GAM.State and GAM.State.BumpPriceRevision then GAM.State.BumpPriceRevision(itemID) end
    if GAM.Log.Verbose then GAM.Log.Verbose("Stored price: itemID=%s price=%s", tostring(itemID), tostring(price)) end
end

-- The listings left after the player bought the cheapest ones. This is no new look at
-- the market: the prices keep their age, and the normal and usual prices don't move.
function Pricing.StoreLeft(itemID, price, lowest, curve, bait)
    local cache = GAM:GetRealmCache()
    local entry = cache[itemID]
    if not entry then return end
    -- A price not believed before the purchase isn't believed for having gone up.
    if not entry.unreliable then
        local _, since, saleRef = JudgeLowest(cache, itemID, lowest, curve, time())
        entry.unreliable, entry.unreliableSince, entry.saleRef = since and true or nil, since, saleRef
    end
    entry.price, entry.minPrice, entry.curve, entry.bait = price, lowest, curve, bait
    if GAM.State and GAM.State.BumpPriceRevision then GAM.State.BumpPriceRevision(itemID) end
end

-- What the Auction House quoted per unit, by quantity, when that was more than a vendor
-- asks. It is newer than the last scan; a new scan replaces these records.
function Pricing.StoreQuote(itemID, quantity, unitPrice)
    local entry = GAM:GetRealmCache()[itemID]
    if not entry then return end
    entry.quotes = entry.quotes or {}
    if entry.quotes[quantity] == unitPrice then return end
    entry.quotes[quantity] = unitPrice
    GAM.State.BumpPriceRevision(itemID)
end

-- What those quotes say per unit about buying `quantity`. The cheapest listings go first,
-- so more units never cost less each. Returns the least it can cost (from quotes for as
-- many or fewer) and the most (from quotes for more); each nil when no quote says.
function Pricing.QuotesSinceScan(itemID, quantity)
    local entry = GAM:GetRealmCache()[itemID]
    local least, most
    for quoted, unitPrice in pairs(entry and entry.quotes or {}) do
        if quoted <= quantity then least = math.max(least or 0, unitPrice)
        else most = math.min(most or math.huge, unitPrice) end
    end
    return least, most
end

-- Nobody lists the item, by a completed scan or because the player bought the last ones:
-- the saved depth says so (0 listed, whole market read). The last prices stay as a
-- reference, with the time they were seen, so they go stale as usual.
function Pricing.StoreNotListed(itemID)
    local entry = itemID and GAM:GetRealmCache()[itemID]
    if entry then
        entry.curve = { listed = 0, full = true, points = entry.curve and entry.curve.points or {} }
    end
    if GAM.State and GAM.State.BumpPriceRevision then GAM.State.BumpPriceRevision(itemID) end
end

-- A sale price GAM does not believe (see StorePrice): returns the item's
-- normal price (nil when it has none) and true; otherwise nil, false.
function Pricing.UnreliableSale(itemID)
    local entry = itemID and GAM:GetRealmCache()[itemID]
    if entry and entry.unreliable then return entry.saleRef or entry.normal, true end
    return nil, false
end

-- What to count on when selling later: the price, but no more than SALE_OVER_USUAL times
-- the usual one. A price far above usual has mostly fallen back by the next scan, however
-- many are listed (measured 2026-12-25, ROADMAP F18). Second value: the usual price when
-- it lowered the price.
Pricing.SALE_OVER_USUAL = 1.25
function Pricing.ExpectedSale(itemID, price)
    local usual = price and GAM.PriceHistory.Usual(itemID)
    local most = usual and math.floor(usual * Pricing.SALE_OVER_USUAL + 0.5)
    if most and price > most then return most, usual end
    return price, nil
end

-- One line for tooltips when a result's output counts on that instead of the lowest
-- listing; nil when it does not, also when a vendor's price or a troll's decides.
function Pricing.ExpectedSaleNote(output)
    local entry = output and output.itemID and GAM:GetRealmCache()[output.itemID]
    if not entry or output.vendorPrice or Pricing.ListedUnits(output.itemID) == 0 then return nil end
    local counted, usual = Pricing.ExpectedSale(output.itemID, entry.minPrice)
    if not usual or output.unitPrice ~= counted then return nil end
    return string.format(GAM.L["SALE_COUNTS_ON"], Pricing.FormatPrice(counted), Pricing.FormatPrice(entry.minPrice))
end

-- Units listed for this item at the last scan of the active market (every seller), from
-- the saved depth summary, so it survives /reload. Second value: whether that count is the
-- whole market (false when the scan stopped early; then it is only a lower bound).
function Pricing.ListedUnits(itemID)
    local entry = itemID and GAM:GetRealmCache()[itemID]
    local curve = entry and entry.curve
    local listed = curve and tonumber(curve.listed)
    if not listed then return nil end
    return listed, curve.full ~= false
end

-- The same without the player's own auctions: how many can be bought.
function Pricing.BuyableUnits(itemID)
    local listed, wholeMarket = Pricing.ListedUnits(itemID)
    if not listed then return nil end
    return listed - (GAM:GetRealmCache()[itemID].curve.own or 0), wholeMarket
end

-- Whether the last scan read the whole market and nobody else lists the item.
function Pricing.NoneToBuy(itemID)
    local buyable, wholeMarket = Pricing.BuyableUnits(itemID)
    return buyable == 0 and wholeMarket
end

-- ===== Manual input prices =====
-- Off by default (options.manualPricesEnabled). A manual price is kept for this
-- session only unless options.manualPricesKeep is on; then it is saved in the
-- patch DB. Only one store is live at a time: toggling "keep" moves the prices
-- across. Turning the feature off ignores both stores without deleting them.
-- Manual prices value materials only; sale prices always come from the market.
local sessionOverrides = {} -- [patchTag][itemID] = copper; never saved

local function BumpRevision()
    if GAM.State and GAM.State.BumpPriceRevision then GAM.State.BumpPriceRevision() end
end

local function KeepManualPrices() return GetOpts().manualPricesKeep == true end

local function OverrideStore(patchTag, create)
    patchTag = patchTag or GAM.C.DEFAULT_PATCH
    if KeepManualPrices() then
        local pdb = GetPatchDB(patchTag)
        if create and type(pdb.priceOverrides) ~= "table" then pdb.priceOverrides = {} end
        return pdb.priceOverrides
    end
    if create and not sessionOverrides[patchTag] then sessionOverrides[patchTag] = {} end
    return sessionOverrides[patchTag]
end

function Pricing.ManualPricesEnabled()
    return GetOpts().manualPricesEnabled == true
end

-- GetPriceOverride(itemID, patchTag) → copper or nil
function Pricing.GetPriceOverride(itemID, patchTag)
    if not itemID or not Pricing.ManualPricesEnabled() then return nil end
    local store = OverrideStore(patchTag)
    return store and store[itemID] or nil
end

-- SetPriceOverride(itemID, price, patchTag) → true when stored
function Pricing.SetPriceOverride(itemID, price, patchTag)
    price = tonumber(price)
    if not itemID or not price or price < 0 or price ~= price or price == math.huge then
        return false
    end
    OverrideStore(patchTag, true)[itemID] = math.floor(price + 0.5)
    BumpRevision()
    return true
end

-- ClearPriceOverride(itemID, patchTag)
function Pricing.ClearPriceOverride(itemID, patchTag)
    local store = OverrideStore(patchTag)
    if itemID and store and store[itemID] ~= nil then
        store[itemID] = nil
        BumpRevision()
    end
end

-- ClearAllPriceOverrides() clears session and saved manual prices for every patch.
function Pricing.ClearAllPriceOverrides()
    wipe(sessionOverrides)
    for _, pdb in pairs((GAM.db and GAM.db.patch) or {}) do
        if type(pdb) == "table" and type(pdb.priceOverrides) == "table" then
            wipe(pdb.priceOverrides)
        end
    end
    BumpRevision()
end

-- CountPriceOverrides() → number of manual prices in the live store (all patches).
function Pricing.CountPriceOverrides()
    local count = 0
    if KeepManualPrices() then
        for _, pdb in pairs((GAM.db and GAM.db.patch) or {}) do
            for _ in pairs(type(pdb) == "table" and type(pdb.priceOverrides) == "table"
                and pdb.priceOverrides or {}) do
                count = count + 1
            end
        end
    else
        for _, store in pairs(sessionOverrides) do
            for _ in pairs(store) do count = count + 1 end
        end
    end
    return count
end

-- SetKeepManualPrices(keep): saving on moves this session's prices into the
-- patch DB; saving off moves saved prices into the session so they still apply
-- until logout, then are gone.
function Pricing.SetKeepManualPrices(keep)
    keep = keep and true or false
    if keep == KeepManualPrices() then return end
    if keep then
        for patchTag, store in pairs(sessionOverrides) do
            local pdb = GetPatchDB(patchTag)
            pdb.priceOverrides = type(pdb.priceOverrides) == "table" and pdb.priceOverrides or {}
            for itemID, price in pairs(store) do pdb.priceOverrides[itemID] = price end
        end
        wipe(sessionOverrides)
    else
        for patchTag, pdb in pairs((GAM.db and GAM.db.patch) or {}) do
            if type(pdb) == "table" and type(pdb.priceOverrides) == "table" and next(pdb.priceOverrides) then
                local store = sessionOverrides[patchTag] or {}
                sessionOverrides[patchTag] = store
                for itemID, price in pairs(pdb.priceOverrides) do store[itemID] = price end
                wipe(pdb.priceOverrides)
            end
        end
    end
    GetOpts().manualPricesKeep = keep
    BumpRevision()
end

-- ParseMoneyText("12g 50s", "12.5", "12.5g", "50s", "75c") → copper or nil.
-- A bare number is gold.
function Pricing.ParseMoneyText(text)
    text = tostring(text or ""):lower():gsub(",", "."):gsub("%s+", "")
    if text == "" then return nil end
    local bare = tonumber(text)
    if bare then
        return bare >= 0 and math.floor(bare * 10000 + 0.5) or nil
    end
    local total, rest = 0, text
    for _, unit in ipairs({ { "g", 10000 }, { "s", 100 }, { "c", 1 } }) do
        local value, after = rest:match("^([%d%.]+)" .. unit[1] .. "(.*)$")
        if value then
            local n = tonumber(value)
            if not n then return nil end
            total = total + n * unit[2]
            rest = after
        end
    end
    if rest ~= "" then return nil end
    return math.floor(total + 0.5)
end
