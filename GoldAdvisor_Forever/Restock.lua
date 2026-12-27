-- GoldAdvisor_Forever/Restock.lua
-- How many crafts to queue so an item does not run out: from your own sales
-- (History's "sells well" items) or from a number you chose to keep in
-- stock. Only suggests; crafts are queued by a click.
-- Module: GAM.Restock

local ADDON_NAME, GAM = ...
local function L(key, fallback, ...)
    local value = (GAM.L and GAM.L[key]) or fallback
    if select("#", ...) > 0 then return string.format(value, ...) end
    return value
end

local Restock = {}
GAM.Restock = Restock

local GOLD_SHARE = 0.25  -- at most this share of your gold on one item: its price can fall before it sells
Restock.TEST_UNITS = 5   -- how many to make of something you have no sales rate for

-- Every queue plan as a batch: finished ones from History, current ones live.
function Restock.BatchRecords()
    local list = {}
    for _, record in ipairs(GAM.CraftHistory.ArchivedPlans and GAM.CraftHistory.ArchivedPlans() or {}) do
        list[#list + 1] = record
    end
    local plan = GAM.CraftPlan
    for _, saved in ipairs(plan and plan.GetData and plan.GetData().plans or {}) do
        if plan.BatchRecord then list[#list + 1] = plan.BatchRecord(saved) end
    end
    return list
end

-- The newest batch that made the item with a known strategy and craft count.
local function LatestBatchFor(itemID, records)
    local best, bestT
    for _, record in ipairs(records) do
        if record.strategyID and (record.finalOutputs or {})[itemID] and (record.completed or 0) > 0 then
            local t = record.createdAt or record.archivedAt or 0
            if not best or t >= bestT then best, bestT = record, t end
        end
    end
    return best
end

-- Your results per item since a time: the events, one ItemStats entry per
-- item, and the posting options they were judged with.
function Restock.ItemResults(since)
    local history, analysis = GAM.CraftHistory, GAM.CraftHistoryAnalysis
    local events = history.Events({ since = since })
    local breakEvens, opts = {}, GAM.Posting.Options()
    local plan = GAM.CraftPlan
    -- Finished plans in History keep their break-even (oldest first, newest wins).
    for _, record in ipairs(history.ArchivedPlans and history.ArchivedPlans() or {}) do
        for itemID, value in pairs(record.breakEven or {}) do
            breakEvens[itemID] = GAM.Market.BreakEvenNow(value, record.breakEvenCut)
        end
    end
    if plan and plan.Project and plan.OutputSummary then
        local ok, projection = pcall(plan.Project)
        if ok then
            for _, row in ipairs(plan.OutputSummary(projection)) do
                breakEvens[row.itemID] = row.breakEven and math.ceil(row.breakEven)
            end
        end
    end
    -- What each sale cost: its own batch (oldest first), as in the batches view.
    local saleCosts = {}
    local okBatches, _, costs = pcall(analysis.Batches, Restock.BatchRecords(), history.Events(), history.PlanPurchases,
        GAM.Posting.MarketPrice, GAM.C.AH_CUT,
        function(record) return (history.MaterialCost(record.consumed, record.id, GAM.Posting.MarketPrice)) end)
    if okBatches and costs then saleCosts = costs end
    -- Unsold stock: bags, banks, listed and returned items in the mailbox.
    local stock, memo = GAM.Stock, {}
    local itemStats = analysis.ItemStats(events,
        function(id, units) return (GAM.Posting.YourCost(id, breakEvens[id], opts, memo, units)) end,
        function(id) return stock.Owned(id).total end,
        function(id) return stock.Listed(id) end,
        function(event) return saleCosts[event.id or event] end)
    return events, itemStats, opts
end

-- Units a strategy's queued crafts will still make: stock on the way.
function Restock.QueuedUnits(strategyID, yield)
    local queued = 0
    for _, plan in ipairs(GAM.CraftPlan.GetData().plans) do
        if plan.strategyID == strategyID then
            queued = queued + math.floor(math.max(0, (plan.target or 0) - (plan.completed or 0)) * yield)
        end
    end
    return queued
end

-- Gold left for suggestions after the queue's materials and the gold reserve from Settings.
-- Prices the whole queue, so work it out once for a list.
function Restock.SpareGold()
    local okCommitted, committed = pcall(GAM.CraftPlan.OpenBuysCost)
    committed = okCommitted and tonumber(committed) or 0
    local unreserved = (GetMoney() or 0) * (100 - GAM.CraftPlanBudget.GetReservePercent()) / 100
    return math.max(0, unreserved - committed)
end

local function LossText(perCraft, output)
    local note = GAM.Pricing.ExpectedSaleNote(output)
    if note then
        return L("HT_LOSS_USUAL", "Not suggested now: each craft loses %s. %s", GAM.Pricing.FormatPrice(math.floor(-perCraft)), note)
    end
    return L("HT_LOSS_NOW", "Not suggested now: at current prices each craft loses %s. Scan again later.",
        GAM.Pricing.FormatPrice(math.floor(-perCraft)))
end

local function CostOf(out, crafts)
    return crafts == 0 and 0 or GAM.BatchInfo.MaterialCost(out.strategyID, out.patchTag, crafts)
end

-- The most crafts, up to out.crafts, whose materials your gold pays for: with the `queued`
-- ones no more than an item's share of it, and no more than spareGold for the new ones.
-- Priced at each size, since a bigger batch buys into dearer listings. Second value:
-- why not one more, nil when all fit.
local function AffordableCrafts(out, queued, spareGold)
    if out.crafts == 0 then return 0 end
    local queuedCost, share = CostOf(out, queued), (GetMoney() or 0) * GOLD_SHARE
    if not (queuedCost and CostOf(out, queued + out.crafts)) then return out.crafts end
    local function Shortage(more)
        local cost = CostOf(out, queued + more)
        if cost > share then return L("HT_GOLD_SHARE", "One item gets at most a quarter of your gold, counting what is queued.") end
        if cost - queuedCost > spareGold then return L("HT_GOLD_LEFT", "The queue and your gold reserve leave no gold for more.") end
    end
    local reason = Shortage(out.crafts)
    if not reason then return out.crafts end
    local fits, tooMany = 0, out.crafts
    while tooMany - fits > 1 do
        local middle = math.floor((fits + tooMany) / 2)
        local shortage = Shortage(middle)
        if shortage then tooMany, reason = middle, shortage else fits = middle end
    end
    return fits, reason
end

-- What is listed, today's prices and your gold decide how many of `out.crafts` to suggest:
-- sets out.blocked (why none) or lowers out.crafts (out.goldNote says how gold limits it, or
-- out.sizeLimited when more would earn less; out.wanted is then the count asked for;
-- out.listedFor when the last scan showed materials for only that many of out.asked).
-- out.profit: what those crafts earn. spareGold: SpareGold(), if already known.
function Restock.LimitCrafts(out, result, spareGold)
    local minimum = GAM.CraftPlan.MinProfit()
    local perCraft = result and tonumber(result.profitPerCraft)
    -- History says it sold well, but today's prices decide whether to make more.
    if not perCraft then
        out.blocked = L("TD_KEEP_NO_PRICE", "Scan its prices first.")
        return out
    end
    local output = result.outputs[1]
    if output and not output.vendorPrice and GAM.Pricing.ListedUnits(output.itemID) == 0 then
        out.blocked = L("HT_NOT_LISTED", "Nobody lists it right now, so it has no current price. Scan again later.")
        return out
    end
    local listedFor = GAM.CraftPlan.CraftsListed(GAM.Importer.GetStratByID(out.strategyID), out.patchTag, out.crafts)
    if listedFor < out.crafts then
        out.asked, out.listedFor, out.crafts = out.crafts, listedFor, listedFor
        if listedFor == 0 then
            out.blocked = L("HT_NO_MATERIALS", "Your last scan did not show enough materials for one more. Scan again later.")
            return out
        end
    end
    local wanted = out.crafts
    -- `result` is for the default batch. Where that earns too little, a smaller one
    -- can do better, and its materials cost less for each craft.
    local queued = Restock.QueuedUnits(out.strategyID, 1)
    if perCraft < (minimum or 0) then
        local size, profit = GAM.BatchInfo.BestSize(out.strategyID, out.patchTag, wanted, queued)
        if size == 0 then
            -- Nothing to add; what is queued shows whether the item earns at all.
            out.wanted, out.crafts, out.sizeLimited = wanted, 0, true
            size, profit = GAM.BatchInfo.BestSize(out.strategyID, out.patchTag, queued, 0)
        end
        local earned = profit and profit / size or perCraft
        if earned <= 0 then
            out.blocked = LossText(math.min(earned, perCraft), result.outputs[1])
            return out
        end
        if minimum and earned < minimum then
            out.blocked = L("HT_BELOW_MIN_PROFIT", "Not suggested: profit per craft is %s, below your minimum %s.",
                GAM.Pricing.FormatPrice(math.floor(earned)), GAM.Pricing.FormatPrice(minimum))
            local note = GAM.Pricing.ExpectedSaleNote(result.outputs[1])
            if note then out.blocked = out.blocked .. " " .. note end
            return out
        end
    end
    if GetMoney then out.crafts, out.goldNote = AffordableCrafts(out, queued, spareGold or Restock.SpareGold()) end
    -- Gold is not the reason when what is queued is already the best size.
    if out.goldNote and out.crafts == 0 and queued > 0
        and GAM.BatchInfo.BestSize(out.strategyID, out.patchTag, wanted, queued) == 0 then
        out.wanted, out.sizeLimited, out.goldNote = wanted, true, nil
    end
    if out.crafts > 0 then
        local best, profit = GAM.BatchInfo.BestSize(out.strategyID, out.patchTag, out.crafts, queued)
        if best < out.crafts then
            out.wanted, out.crafts, out.sizeLimited, out.goldNote = wanted, best, true, nil
        end
        out.profit = profit
        -- `result` can be older than the prices.
        if profit and profit < 0 then out.blocked = LossText(profit / best, result.outputs[1]) end
    end
    return out
end

local function CurrentResult(strat, patchTag)
    local ok, result = pcall(GAM.PricingFacade.CalculateCurrent, strat, patchTag or (strat and strat.patchTag))
    return ok and type(result) == "table" and result or nil
end

-- Days of your sales to have in stock: a week, but never more days ahead than
-- the sales the rate is based on (one strong day is not a week).
local function CoverDays(span)
    return math.min(GAM.Stock.WELL_STOCKED_DAYS, math.max(1, math.floor(span or 1)))
end

-- How many crafts to suggest of a priced strategy's item: enough for your own
-- sales, or a few to try while it has no sales rate and none are in stock.
-- 0 when you have enough.
function Restock.WantedCrafts(itemID, result)
    local output = result.outputs[1]
    local yield = result.crafts > 0 and (output.expectedQtyRaw or 0) / result.crafts or 0
    if yield <= 0 then return 0 end
    local perDay, span = GAM.Stock.SalesPerDay(itemID)
    local owned = GAM.Stock.Owned(itemID).total
    if perDay then return GAM.CraftHistoryAnalysis.RestockCrafts(perDay, owned, yield, CoverDays(span)) end
    return owned > 0 and 0 or math.ceil(Restock.TEST_UNITS / yield)
end

-- How many crafts would bring stock up to a week of your own sales, using
-- the real yield of your latest batch, and never more than the gold on hand
-- can buy. nil when there is no batch to repeat.
function Restock.FromSales(itemID, records)
    local record, stock = LatestBatchFor(itemID, records), GAM.Stock
    if not record then return nil end
    local perDay, span = stock.SalesPerDay(itemID)
    local owned = stock.Owned(itemID).total
    local yield = record.finalOutputs[itemID] / record.completed
    local queued = Restock.QueuedUnits(record.strategyID, yield)
    local days = CoverDays(span)
    local out = { strategyID = record.strategyID, patchTag = record.patchTag, itemID = itemID, perDay = perDay, owned = owned,
        queued = queued, days = days,
        crafts = GAM.CraftHistoryAnalysis.RestockCrafts(perDay, owned + queued, yield, days) }
    if out.crafts <= 0 then return out end
    return Restock.LimitCrafts(out, CurrentResult(GAM.Importer.GetStratByID(record.strategyID), record.patchTag))
end

-- ===== Keep some in stock =====

-- Your numbers for this character, saved with its queue: { [strategyID] = units }.
local function KeepList()
    local data = GAM.CraftPlan.GetData()
    data.keep = data.keep or {}
    return data.keep
end

local function OutputID(strat)
    local output = strat and strat.outputs and #strat.outputs == 1 and strat.outputs[1]
    return output and output.itemIDs and output.itemIDs[1]
end

-- Only a craft that makes one item has a count to keep.
function Restock.CanKeep(strat) return OutputID(strat) ~= nil end
function Restock.GetKeep(strategyID) return KeepList()[strategyID] end
function Restock.SetKeep(strategyID, units)
    KeepList()[strategyID] = units and units > 0 and math.floor(units) or nil
end

function Restock.CanCraft(strategyID)
    return not GAM.Leveling.CannotCraft(GAM.Leveling.GetRecipeKnowledge(GAM.Importer.GetStratByID(strategyID)))
end

-- Kept items you have fewer of than you asked for, counting everything owned
-- and what the queue will make. blocked says why no crafts are suggested.
function Restock.KeepShortages()
    local list = {}
    for strategyID, want in pairs(KeepList()) do
        local strat = GAM.Importer.GetStratByID(strategyID)
        local itemID = OutputID(strat)
        local owned = itemID and GAM.Stock.Owned(itemID).total
        local result = owned and owned < want and CurrentResult(strat)
        local yield = result and result.crafts > 0 and result.outputs[1].expectedQtyRaw / result.crafts
        if yield and yield > 0 then
            local queued = Restock.QueuedUnits(strategyID, yield)
            local out = { strategyID = strategyID, patchTag = strat.patchTag, itemID = itemID, want = want, owned = owned,
                queued = queued, crafts = math.ceil((want - owned - queued) / yield) }
            if out.crafts > 0 then
                if not Restock.CanCraft(strategyID) then
                    out.blocked = L("TD_KEEP_CANT_CRAFT", "This character can't craft it.")
                else
                    Restock.LimitCrafts(out, result)
                end
                -- Nothing to do while the best size is already queued.
                if out.blocked or not (out.sizeLimited and out.crafts == 0) then list[#list + 1] = out end
            end
        end
    end
    table.sort(list, function(a, b) return a.itemID < b.itemID end)
    return list
end
