-- GoldAdvisor_Forever/Posting.lua
-- Game side of the Posting tab: rows from Craft Queue outputs, price
-- refresh, the player's own auctions, and the one-click post/cancel button.
-- Rules live in PostingModel; this file only gathers data and calls the API.
-- Module: GAM.Posting

local ADDON_NAME, GAM = ...
local function L(key, fallback, ...)
    local value = (GAM.L and GAM.L[key]) or fallback
    if select("#", ...) > 0 then return string.format(value, ...) end
    return value
end

local Posting = {}
GAM.Posting = Posting
local Model = assert(GAM.PostingModel, "PostingModel must load before Posting")

local REFRESH_TIMEOUT = 60
local STALE_SECONDS = 120   -- your auctions are re-checked when their scan is older
local RECHECK_FRESH_SECONDS = 120   -- Recheck skips prices scanned this recently
local BASELINE_SECONDS = 600   -- a scan this soon after a post still shows who was at its price before it
local READ_RETRIES = 5      -- an incomplete auction list is read again this many times
local READ_RETRY_SECONDS = 1
local session = {
    edits = {},          -- [row.key] = { price, qty, on, postedLeft, replaces }
    cancelEdits = {},    -- [auctionID] = on
    refreshing = {},     -- [itemID] = GetTime() the refresh was queued
    changedAt = {},      -- [itemID] = time() of the last post or cancel seen this session
    auctions = {},       -- own active commodity auctions
    pending = nil,       -- the post/cancel submitted and not yet confirmed
    warning = nil,       -- a post waiting for the player to confirm Blizzard's price warning
    message = nil,
}
Posting.session = session

local function Now() return GetTime and GetTime() or 0 end

-- The auction length to suggest in Settings, from how long the player is
-- usually away and how often auctions expired in the last 14 days; nil
-- when the current length suits, or the prompt was opened this week.
function Posting.DurationHint()
    local stock, history = GAM.Stock, GAM.CraftHistory
    if not (stock and history and stock.Visits) or stock.DurationHintSnoozed() then return nil end
    local now = (GetServerTime and GetServerTime()) or (time and time()) or 0
    local expires = Model.RecentExpires(history.Events({ kind = "expired" }), now)
    local suggest, usual = Model.SuggestDuration(stock.Visits(), expires, Posting.Options().duration)
    if suggest then return suggest, usual, expires end
end

function Posting.Options()
    local opts = GAM.db and GAM.db.options or {}
    local merged = Model.Options(opts.posting)
    merged.ahCut = tonumber(opts.ahCut) or merged.ahCut
    return merged
end

local listeners = {}
function Posting.OnChange(callback) listeners[#listeners + 1] = callback end
-- A scan stores prices item by item, each a change: the windows redraw at
-- most every CHANGE_INTERVAL seconds, with one more after the last change.
local CHANGE_INTERVAL = 0.5
local lastChange, changeQueued = nil, false
local function Changed()
    local now = Now()
    if lastChange and now - lastChange < CHANGE_INTERVAL and C_Timer and C_Timer.After then
        if not changeQueued then
            changeQueued = true
            C_Timer.After(CHANGE_INTERVAL - (now - lastChange), function()
                changeQueued = false
                lastChange = Now()
                for _, callback in ipairs(listeners) do GAM.Log.Try("Posting listener", callback) end
            end)
        end
        return
    end
    lastChange = now
    for _, callback in ipairs(listeners) do GAM.Log.Try("Posting listener", callback) end
end
Posting.Changed = Changed

local function Notify(message)
    session.message = message
    Changed()
end

-- ===== Data =====

-- Returned items waiting in the mailbox (Stock remembers the last inbox read).
local function InMail(itemID)
    return GAM.Stock and GAM.Stock.InMail(itemID) or 0
end

-- Every one carried; for gear this includes soulbound and worn pieces.
local function CarriedCount(itemID)
    return C_Item and C_Item.GetItemCount and C_Item.GetItemCount(itemID, false, false, false) or 0
end

-- What can be posted from the bags; suffix: only that version of a piece of gear.
local function BagCount(itemID, suffix)
    if GAM.CommodityCatalog.IsGear(itemID) then return #GAM.Gear.InBags(itemID, suffix) end
    return CarriedCount(itemID)
end

-- Last known listing for the item: this session's scan when available (no
-- tiers when it found nothing listed), otherwise the saved lowest price with
-- an unknown quantity. itemLevel, itemSuffix: gear only, see Gear.SameVersion. The saved
-- price is the cheapest version's, so it says nothing about one with a suffix.
function Posting.Listing(itemID, itemLevel, itemSuffix)
    local suffixed = (itemSuffix or 0) ~= 0   -- tiers.bySuffix: compared with that suffix only
    local snapshot = GAM.AHScan and GAM.AHScan.GetRawScanSnapshot and GAM.AHScan.GetRawScanSnapshot(itemID)
    if snapshot then
        -- Listings that do not tell their suffix are all compared, as for other gear.
        if suffixed and #snapshot.prices > 0 and not GAM.AuctionHouseResults.HasSuffixes(snapshot.prices) then
            suffixed, itemSuffix = false, nil
        end
        local prices = GAM.Gear.SameVersion(snapshot.prices, itemLevel, itemSuffix)
        local tiers = Model.Tiers(prices, not suffixed and GAM.PriceHistory.Usual(itemID, GAM.PriceHistory.BAIT_MIN_DAYS) or nil)
        tiers.bySuffix = suffixed
        -- A scan that stopped early may have missed this suffix: not known, not "nobody".
        if suffixed and not tiers[1] and not snapshot.full then return {}, nil, nil end
        return tiers, snapshot.ts, prices
    end
    if suffixed then return {}, nil, nil end
    local cache = GAM.GetRealmCache and GAM:GetRealmCache()
    local saved = cache and cache[itemID]
    if saved and tonumber(saved.minPrice) then
        return { { price = tonumber(saved.minPrice), qty = 0, unknown = true }, bait = saved.bait }, saved.ts, nil
    end
    return {}, nil, nil
end

-- History grouped by item, oldest first. Rebuilt only when events are
-- added or pruned: the auction checks read it for every auction.
local eventsCache = { key = nil }
local function EventsByItem()
    local history = GAM.CraftHistory
    local store = history and history.Store and history.Store()
    local events = store and store.events
    local first, last = events and events[1], events and events[#events]
    local key = events and (#events .. ":" .. tostring(first and first.id) .. ":" .. tostring(last and last.id))
    if key and eventsCache.key == key then return eventsCache.byItem end
    local byItem = {}
    for _, event in ipairs(history and history.Events() or {}) do
        local id = event.itemID
        if id ~= nil then
            local list = byItem[id]
            if not list then list = {}; byItem[id] = list end
            list[#list + 1] = event
        end
    end
    eventsCache = { key = key, byItem = byItem }
    return byItem
end
Posting.EventsByItem = EventsByItem

local function MarketPrice(itemID)
    return GAM.Pricing and GAM.Pricing.GetUnitPrice and GAM.Pricing.GetUnitPrice(itemID) or nil
end
Posting.MarketPrice = MarketPrice

-- Every queue plan, current and finished, the last crafted first.
local function NewestBatches(history, plan)
    local analysis, batches = GAM.CraftHistoryAnalysis, {}
    local firstCrafts = analysis.FirstCrafts(history.Events())
    for _, saved in ipairs(plan.GetData().plans) do
        batches[#batches + 1] = { id = saved.id, outputs = saved.outputs, start = analysis.BatchStart(saved, firstCrafts),
            consumed = plan.UsedMaterials and plan.UsedMaterials(saved) }
    end
    for _, record in ipairs(history.ArchivedPlans and history.ArchivedPlans() or {}) do
        batches[#batches + 1] = { id = record.id, outputs = record.finalOutputs, consumed = record.consumed,
            start = analysis.BatchStart(record, firstCrafts) }
    end
    table.sort(batches, function(a, b) return a.start > b.start end)
    return batches
end

-- What the player actually paid per item, for final outputs of queue plans.
-- Plans whose batches counted the materials they used cost those materials
-- at the price paid; older plans use the market-valued break-even minus the
-- savings on recorded purchases. units: only the newest that many made, which is
-- what is left when that many are unsold (sales use up the oldest batches first);
-- all of them when nil. A batch whose cost is unknown is left out, so the others stand
-- for it. Returns cost per item, and the share of it backed by recorded purchase
-- prices (0-1).
function Posting.YourCost(itemID, breakEven, opts, memo, units)
    local history, plan = GAM.CraftHistory, GAM.CraftPlan
    if not (history and plan) then return nil end
    memo = memo or {}
    memo.purchases = memo.purchases or {}
    memo.batches = memo.batches or NewestBatches(history, plan)
    local produced, costSum, backed = 0, 0, 0
    for _, source in ipairs(memo.batches) do
        local made = source.outputs and source.outputs[itemID] or 0
        -- How many of this batch are among the newest `units`.
        local counted = math.min(made, (units or math.huge) - produced)
        if counted > 0 then
            local total = 0
            for _, qty in pairs(source.outputs) do total = total + qty end
            local used, share = nil, 0
            if source.consumed then used, share = history.MaterialCost(source.consumed, source.id, MarketPrice) end
            if used then
                -- Split the batch's material cost over everything it made.
                local cost = used * counted / total
                produced, costSum, backed = produced + counted, costSum + cost, backed + cost * share
            elseif breakEven then
                local purchases = memo.purchases[source.id]
                if not purchases then purchases = history.PlanPurchases(source.id); memo.purchases[source.id] = purchases end
                local market, paid = 0, 0
                for reagentID, bought in pairs(purchases) do
                    local unit = MarketPrice(reagentID)
                    if unit then market, paid = market + unit * bought.qty, paid + bought.copper end
                end
                if market > 0 then
                    local materialValue = breakEven * (1 - opts.ahCut) * made
                    local cost = math.max(0, materialValue - (market - paid)) * counted / made
                    produced, costSum = produced + counted, costSum + cost
                    backed = backed + cost * math.min(1, market / materialValue)
                end
            end
        end
    end
    if produced <= 0 then return nil, 0 end
    return math.floor(costSum / produced), costSum > 0 and math.min(1, backed / costSum) or 0
end

-- Every item a GAM strategy makes -> the strategies that make it, and every
-- material a strategy uses -> true. Rank variants are included.
local outputIndex, reagentIndex
local function BuildIndexes()
    local importer = GAM.Importer
    local strats = importer and importer.GetAllStrats and importer.GetAllStrats() or {}
    if #strats == 0 then return {}, {} end
    local outputs, reagents = {}, {}
    local function AddOutput(output, strat)
        for _, id in ipairs(output and output.itemIDs or {}) do
            outputs[id] = outputs[id] or {}
            local list = outputs[id]
            if list[#list] ~= strat then list[#list + 1] = strat end
        end
    end
    local function AddReagents(list)
        for _, reagent in ipairs(list or {}) do
            for _, id in ipairs(reagent.itemIDs or {}) do reagents[id] = true end
        end
    end
    for _, strat in ipairs(strats) do
        AddOutput(strat.output, strat)
        for _, output in ipairs(strat.outputs or {}) do AddOutput(output, strat) end
        AddReagents(strat.reagents)
        for _, variant in pairs(strat.rankVariants or {}) do
            AddOutput(variant.output, strat)
            for _, output in ipairs(variant.outputs or {}) do AddOutput(output, strat) end
            AddReagents(variant.reagents)
        end
    end
    outputIndex, reagentIndex = outputs, reagents
    return outputs, reagents
end

local function OutputIndex()
    if outputIndex then return outputIndex end
    return (BuildIndexes())
end
Posting.OutputIndex = OutputIndex

function Posting.ReagentIndex()
    if reagentIndex then return reagentIndex end
    local _, reagents = BuildIndexes()
    return reagents
end

-- Strategy data can be reloaded (Settings > Tools); rebuild the indexes then.
local breakEvenCache = { revision = nil, values = {} }
function Posting.InvalidateOutputIndex()
    outputIndex, reagentIndex = nil, nil
    breakEvenCache = { revision = nil, values = {} }
end

-- Break-even for an item made outside the queue: the current estimate of
-- the strategies that make it. The highest one is used, the safer floor.
-- A scan changes prices one item at a time: a sale item that no strategy
-- uses as a material only affects the strategies that make it, so only
-- their outputs are worked out again. Any other change clears everything.
local function DropAffected(changed)
    local outputs, reagents = OutputIndex(), Posting.ReagentIndex()
    local values = breakEvenCache.values
    for _, id in ipairs(changed) do
        if reagents[id] or not outputs[id] then return false end
        for _, strat in ipairs(outputs[id]) do
            local function Drop(output) for _, out in ipairs(output and output.itemIDs or {}) do values[out] = nil end end
            Drop(strat.output)
            for _, output in ipairs(strat.outputs or {}) do Drop(output) end
            for _, variant in pairs(strat.rankVariants or {}) do
                Drop(variant.output)
                for _, output in ipairs(variant.outputs or {}) do Drop(output) end
            end
        end
    end
    return true
end
local function SyncBreakEvenCache()
    -- Crafting stats (a profession sweep, gear sets) change every estimate.
    local stats = GAM.CraftingStats
    local statsRevision = stats and stats.GetRevision and stats.GetRevision() or 0
    if breakEvenCache.statsRevision ~= statsRevision then
        breakEvenCache = { revision = nil, values = {}, statsRevision = statsRevision }
    end
    local state = GAM.State
    local revision = state and state.GetPriceRevision and state.GetPriceRevision()
    if breakEvenCache.revision ~= revision then
        local changed = state and state.PriceChangesSince and state.PriceChangesSince(breakEvenCache.revision)
        if changed and DropAffected(changed) then
            breakEvenCache.revision = revision
        else
            breakEvenCache = { revision = revision, values = {}, statsRevision = statsRevision }
        end
    end
end

-- A cached break-even without working it out: value, known.
function Posting.PeekBreakEven(itemID)
    SyncBreakEvenCache()
    local cached = breakEvenCache.values[itemID]
    if cached == nil then return nil, false end
    return cached or nil, true
end

function Posting.StrategyBreakEven(itemID)
    SyncBreakEvenCache()
    local cached = breakEvenCache.values[itemID]
    if cached ~= nil then return cached or nil end
    local best
    local facade = GAM.PricingFacade
    for _, strat in ipairs(facade and facade.CalculateCurrent and OutputIndex()[itemID] or {}) do
        local ok, result = pcall(facade.CalculateCurrent, strat, strat.patchTag)
        local value = ok and type(result) == "table" and tonumber(result.breakEvenSell)
        if value and value > 0 and (not best or value > best) then best = math.ceil(value) end
    end
    breakEvenCache.values[itemID] = best or false
    return best
end

-- Break-evens for "other" rows (strategy items not from the queue) are worked
-- out a few per frame instead of all at once. A bag full of strategy items
-- made the first Posting visit price hundreds of strategies in one frame.
-- Those rows start unticked, so the value only adds warnings and a price
-- floor; the tab redraws once the batch is done.
-- One item can have several strategies (ranks), so a frame also stops once
-- it has spent its time budget (always at least one item).
local BREAK_EVEN_PER_FRAME, BREAK_EVEN_FRAME_MS = 6, 12
local breakEvenFill = { queue = {}, queued = {}, next = 1, running = false }
local function FillBreakEvens()
    local fill = breakEvenFill
    local clock = type(debugprofilestop) == "function" and debugprofilestop or nil
    local started = clock and clock()
    for done = 1, BREAK_EVEN_PER_FRAME do
        local itemID = fill.queue[fill.next]
        if not itemID then break end
        if done > 1 and started and clock() - started >= BREAK_EVEN_FRAME_MS then break end
        fill.next = fill.next + 1
        fill.queued[itemID] = nil
        -- One failing item must not stop the rest (or leave the fill stuck).
        GAM.Log.Try("Posting break-even", Posting.StrategyBreakEven, itemID)
    end
    if fill.queue[fill.next] then
        C_Timer.After(0, FillBreakEvens)
    else
        fill.queue, fill.next, fill.running = {}, 1, false
        Changed()
    end
end
local function OtherBreakEven(itemID)
    local value, known = Posting.PeekBreakEven(itemID)
    if known then return value, false end
    if not (C_Timer and C_Timer.After) then return Posting.StrategyBreakEven(itemID), false end
    local fill = breakEvenFill
    if not fill.queued[itemID] then
        fill.queued[itemID] = true
        fill.queue[#fill.queue + 1] = itemID
    end
    if not fill.running then
        fill.running = true
        C_Timer.After(0, FillBreakEvens)
    end
    return nil, true
end

-- Verbose: each row's price, break-even and why it is ticked or not,
-- logged at the Auction House when that changes (the tab redraws often).
local ROW_REASONS = {
    { "below", "below break-even" }, { "lowMargin", "low margin" }, { "unreliable", "unreliable lowest price" },
    { "bait", "likely bait at the lowest price" },
    { "streak", "keeps expiring" }, { "covered", "already listed enough" }, { "thin", "small top price tier" },
    { "versionUnpriced", "no price for this suffix" }, { "versionHigh", "suffix listed far above the others" },
    { "noCompetition", "no other sellers" }, { "noPrice", "no price" },
}
local loggedRows = {}
local function LogRow(row)
    local Log = GAM.Log
    -- Only at the Auction House, where the rows are acted on.
    if not (GAM.ahOpen and Log and Log.Enabled and Log.Enabled("VERBOSE")) then return end
    local reasons = {}
    for _, pair in ipairs(ROW_REASONS) do
        if row.flags and row.flags[pair[1]] then reasons[#reasons + 1] = pair[2] end
    end
    if row.other then reasons[#reasons + 1] = "other item, starts unticked" end
    local text = string.format("%s: %s x%d at %s, break-even %s, %s, %s%s", Log.Item(row.itemID), row.status or "?",
        row.qty or 0, Log.Money(row.price), Log.Money(row.breakEven), row.on and "ticked" or "unticked",
        #reasons > 0 and table.concat(reasons, ", ") or "no warnings",
        row.fromPaid and ", break-even from price paid" or "")
    -- Logged when the outcome changes, not every price move.
    local key = string.format("%s|%s|%s", row.status or "?", row.on and "on" or "off", table.concat(reasons, ","))
    if loggedRows[row.key] ~= key then
        loggedRows[row.key] = key
        Log.Verbose("Posting: row %s", text)
    end
end

-- A price check of the item is queued or running.
function Posting.IsRefreshing(itemID)
    local queued = session.refreshing[itemID]
    return queued ~= nil and Now() - queued < REFRESH_TIMEOUT
end

function Posting.Rows()
    local plan = GAM.CraftPlan
    if not (plan and plan.Project and plan.OutputSummary) then return {} end
    local ok, projection = pcall(plan.Project)
    if not ok then return {} end
    local opts, rows = Posting.Options(), {}
    local summaries, fromQueue = plan.OutputSummary(projection), {}
    for _, summary in ipairs(summaries) do fromQueue[summary.itemID] = true end
    -- Items from finished plans that moved to History keep the plan's break-even.
    local archived = GAM.CraftHistory and GAM.CraftHistory.ArchivedPlans and GAM.CraftHistory.ArchivedPlans() or {}
    for index = #archived, 1, -1 do
        local record = archived[index]
        for itemID in pairs(record.outputs or {}) do
            if not fromQueue[itemID] and plan.Count then
                fromQueue[itemID] = true
                local free = math.max(0, plan.Count(itemID) - ((projection.reserved or {})[itemID] or 0))
                if free > 0 or InMail(itemID) > 0 then
                    summaries[#summaries + 1] = { itemID = itemID, free = free,
                        breakEven = GAM.Market.BreakEvenNow(record.breakEven and record.breakEven[itemID], record.breakEvenCut) }
                end
            end
        end
    end
    -- Other strategy outputs in bags or bank, made before tracking or outside the queue.
    if opts.includeOther and plan.Count then
        local others = {}
        -- Only items with some in bags: bank stockpiles of materials would flood the list.
        for itemID in pairs(OutputIndex()) do
            if not fromQueue[itemID] and (BagCount(itemID) > 0 or InMail(itemID) > 0) then
                local free = math.max(0, plan.Count(itemID) - ((projection.reserved or {})[itemID] or 0))
                if free > 0 or InMail(itemID) > 0 then
                    others[#others + 1] = { itemID = itemID, free = free, other = true }
                end
            end
        end
        table.sort(others, function(a, b) return a.itemID < b.itemID end)
        local history = GAM.CraftHistory
        for _, other in ipairs(others) do
            other.breakEven, other.breakEvenPending = OtherBreakEven(other.itemID)
            -- Bought rather than crafted (work orders, shopping lists): what
            -- you paid sets the floor, so it is never shown as profit to sell
            -- under your purchase price.
            local paid = history and history.PaidUnitPrice and history.PaidUnitPrice(other.itemID)
            if paid and paid > 0 then
                other.paid = paid
                local floor = math.ceil(paid / (1 - opts.ahCut))
                if not other.breakEven or floor > other.breakEven then other.breakEven, other.fromPaid = floor, true end
            end
            summaries[#summaries + 1] = other
        end
    end
    local byItem, memo = EventsByItem(), {}
    -- One row per item; gear with random suffixes has one per suffix carried (version).
    -- What is in the bank or mail is shown on the item's first row. Expiries and what
    -- sells per day are the whole item's: they only untick a suffix too many.
    local function AddRow(summary, isGear, version, bags, bank, mail)
        local id = summary.itemID
        if bags > 0 or bank > 0 or mail > 0 then
            local tiers, ts, prices = Posting.Listing(id, version.level, version.suffix)
            local rate = GAM.TSMSaleRate
            local row = Model.BuildRow({
                itemID = id, bags = bags, bank = bank, mail = mail,
                breakEven = summary.breakEven and math.ceil(summary.breakEven) or nil,
                market = GAM.Pricing and GAM.Pricing.GetUnitPrice and GAM.Pricing.GetUnitPrice(id, true),
                tiers = tiers, soldPerDay = rate and rate.SoldPerDay and rate.SoldPerDay(id),
                listed = GAM.Stock and GAM.Stock.Listed and GAM.Stock.Listed(id) or 0,
                streak = Model.ExpiryStreak(byItem[id]),
                recentExpires = Model.RecentExpires(byItem[id], (GetServerTime and GetServerTime()) or (time and time()) or 0),
            }, opts)
            row.ts, row.prices, row.produced, row.other = ts, prices, summary.produced, summary.other
            row.gear, row.itemSuffix, row.name = isGear, version.suffix, version.name
            row.key = GAM.Gear.VersionKey(id, version.suffix)
            row.paid, row.fromPaid = summary.paid, summary.fromPaid
            -- The lowest listing is far above the item's normal price in a very
            -- thin market (a lone troll post): suggest the normal price, unticked.
            local normal, unreliable
            -- That normal price is the cheapest suffix's, so not for a suffix with its own.
            if not (row.tiers.bySuffix and row.tiers[1]) then normal, unreliable = GAM.Pricing.UnreliableSale(id) end
            if unreliable then
                row.unreliable, row.normal, row.on = true, normal, false
                if normal then row.price = normal end
            end
            -- A suffix nobody lists, or that was not looked up yet, has no price of its own,
            -- and one or two listings far above the cheapest suffix may never sell.
            if (version.suffix or 0) ~= 0 then
                row.versionUnpriced = row.tiers[1] == nil
                row.versionHigh = row.tiers.bySuffix and Model.VersionHigh(row.tiers, GAM.Gear.SuffixPrices(id)[1])
                if row.versionUnpriced or row.versionHigh then row.on = false end
            end
            -- Items not from the queue may be the player's own materials: start unticked.
            if row.other then row.on = false end
            row.refreshing = Posting.IsRefreshing(id)
            if not row.other then row.cost, row.costShare = Posting.YourCost(id, row.breakEven, opts, memo, GAM.Stock.Owned(id).total) end
            local edit = session.edits[row.key]
            -- Unticked after posting: more in bags since then (returned or newly
            -- crafted items) means there is something new to post.
            if edit and edit.postedLeft and row.bags > edit.postedLeft then
                session.edits[row.key], edit = nil, nil
            end
            if edit then
                -- No more than was cancelled goes back up.
                if edit.replaces then row.qty = math.min(row.qty, edit.replaces) end
                if edit.price then row.price = edit.price end
                if edit.qty then row.qty = math.max(1, math.min(edit.qty, row.bags)) end
                if edit.on ~= nil then row.on = edit.on and row.bags > 0 end
            end
            if row.bags <= 0 then row.on = false; row.qty = 0 end
            row.status = Model.Status(row, opts)
            row.flags = Model.Flags(row, opts)
            LogRow(row)
            rows[#rows + 1] = row
        end
    end
    for _, summary in ipairs(summaries) do
        local id = summary.itemID
        local free = math.max(0, summary.free or 0)
        local bank, mail = math.max(0, free - CarriedCount(id)), InMail(id)
        local isGear = GAM.CommodityCatalog.IsGear(id)
        local versions = isGear and GAM.Gear.Versions(id) or {}
        if #versions == 0 then
            AddRow(summary, isGear, {}, isGear and 0 or math.min(BagCount(id), free), bank, mail)
        end
        for index, version in ipairs(versions) do
            local bags = math.min(version.count, free)
            free = free - bags
            AddRow(summary, isGear, version, bags, index == 1 and bank or 0, index == 1 and mail or 0)
        end
    end
    return rows
end

-- key: a row's key.
function Posting.SetEdit(key, field, value)
    session.edits[key] = session.edits[key] or {}
    session.edits[key][field] = value
    Changed()
end

function Posting.SetCancel(auctionID, on)
    session.cancelEdits[auctionID] = on and true or false
    Changed()
end

function Posting.Deposit(itemID, qty, duration)
    local api = C_AuctionHouse
    if not (api and api.CalculateCommodityDeposit) or not qty or qty <= 0 then return nil end
    if GAM.CommodityCatalog.IsGear(itemID) then return GAM.Gear.Deposit(itemID, qty, Model.DurationIndex(duration) or 1) end
    local ok, value = pcall(api.CalculateCommodityDeposit, itemID, Model.DurationIndex(duration) or 1, qty)
    return ok and tonumber(value) or nil
end

-- ===== Price refresh =====

-- Price checks GAM starts on its own (Auction House opened, auction list
-- read): only with the setting on and a GAM window open. Recheck and the
-- Scan buttons always work.
function Posting.AutoScanAllowed()
    if not Posting.Options().autoScan then return false end
    local window = GAM.UI and GAM.UI.MainWindow
    return window and window.IsShown and window.IsShown() and true or false
end

function Posting.RefreshPrices(itemIDs, force)
    local scan = GAM.AHScan
    local queue = scan and (scan.QueueFreshItemScan or scan.QueueItemScan)
    if not (GAM.ahOpen and queue) then return end
    local now, queued = Now(), false
    for _, id in ipairs(itemIDs or {}) do
        local last = session.refreshing[id]
        if force or not last or now - last >= REFRESH_TIMEOUT then
            session.refreshing[id] = now
            queue(id, function()
                session.refreshing[id] = nil
                Changed()
            end, "posting")
            queued = true
        end
    end
    if queued and scan.StartScan and not (scan.IsScanning and scan.IsScanning()) then scan.StartScan() end
    -- A failed refresh never calls back; redraw once the timeout has passed.
    if queued and C_Timer and C_Timer.After then C_Timer.After(REFRESH_TIMEOUT + 1, Changed) end
    Changed()
end

-- The Recheck button: re-read your auctions and re-check every item's price.
-- A price scanned this session in the last RECHECK_FRESH_SECONDS, with no
-- post or cancel of the item since (that scan cannot show your new auction).
-- Scan times and postedLocal both use the local clock (time()).
function Posting.IsFresh(itemID)
    local _, ts, prices = Posting.Listing(itemID)
    if not (prices and ts) then return false end
    if ((time and time()) or 0) - ts > RECHECK_FRESH_SECONDS then return false end
    local changed = session.changedAt[itemID]
    if changed and changed >= ts then return false end
    local events = EventsByItem()[itemID] or {}
    for index = #events, 1, -1 do
        local event = events[index]
        if event.kind == "post" and event.postedLocal and event.postedLocal >= ts then return false end
    end
    return true
end

-- The Recheck button: re-read your auctions and re-check prices, skipping
-- items scanned in the last two minutes unless you posted or cancelled them since.
function Posting.Recheck()
    if not GAM.ahOpen then Notify(L("PT_OPEN_AH", "Open the Auction House to post.")); return end
    local ids, seen, skipped = {}, {}, 0
    local function Add(itemID)
        if seen[itemID] then return end
        seen[itemID] = true
        if Posting.IsFresh(itemID) then skipped = skipped + 1 else ids[#ids + 1] = itemID end
    end
    for _, row in ipairs(Posting.Rows()) do Add(row.itemID) end
    for _, auction in ipairs(session.auctions) do Add(auction.itemID) end
    Posting.QueryOwned()
    if #ids > 0 then Posting.RefreshPrices(ids, true) end
    if GAM.Log and GAM.Log.Debug then
        GAM.Log.Debug("Posting: Recheck scans %d items, skips %d scanned in the last %d s", #ids, skipped,
            RECHECK_FRESH_SECONDS)
    end
    if #ids == 0 then
        Notify(L("PT_RECHECK_FRESH", "Prices were scanned in the last 2 minutes. Rechecking your auctions only."))
    elseif skipped > 0 then
        Notify(L("PT_RECHECKING_SOME", "Rechecking %d items (%d scanned in the last 2 minutes are skipped)...",
            #ids, skipped))
    else
        Notify(L("PT_RECHECKING", "Rechecking %d items...", #ids))
    end
end

-- ===== Own auctions =====

-- Blizzard's Auctions tab keeps the list current itself; a query of GAM's
-- own while it is open would reset that tab's list.
local function AuctionsTabOpen()
    local frame = AuctionHouseFrame and AuctionHouseFrame.AuctionsFrame
    return frame and frame.IsShown and frame:IsShown() or false
end

local function QueryOwned()
    local api = C_AuctionHouse
    if not (GAM.ahOpen and api and api.QueryOwnedAuctions) then return end
    if AuctionsTabOpen() then
        session.queryWanted = "tab"
        Posting.OnOwnedUpdated()
        return
    end
    -- A query sent while the Auction House is throttled is dropped: send it
    -- when the Auction House is ready again.
    if api.IsThrottledMessageSystemReady and not api.IsThrottledMessageSystemReady() then
        session.queryWanted = "throttle"
        return
    end
    session.queryWanted = nil
    pcall(api.QueryOwnedAuctions, {})
end
Posting.QueryOwned = QueryOwned

-- Called when Blizzard's Auctions tab closes or the Auction House is ready.
function Posting.RunWantedQuery()
    if session.queryWanted and not AuctionsTabOpen() then QueryOwned() end
end

local function TrackedItems()
    local tracked = {}
    local plan = GAM.CraftPlan
    if plan and plan.OutputSummary and plan.Project then
        local ok, projection = pcall(plan.Project)
        if ok then
            for _, summary in ipairs(plan.OutputSummary(projection)) do
                tracked[summary.itemID] = summary.breakEven and math.ceil(summary.breakEven) or false
            end
        end
    end
    if GAM.CraftHistory then
        for _, record in ipairs(GAM.CraftHistory.ArchivedPlans and GAM.CraftHistory.ArchivedPlans() or {}) do
            for itemID in pairs(record.outputs or {}) do
                if tracked[itemID] == nil then
                    local breakEven = GAM.Market.BreakEvenNow(record.breakEven and record.breakEven[itemID], record.breakEvenCut)
                    tracked[itemID] = breakEven and math.ceil(breakEven) or false
                end
            end
        end
        for _, event in ipairs(GAM.CraftHistory.Events({ kind = "post" })) do
            if tracked[event.itemID] == nil then tracked[event.itemID] = false end
        end
    end
    return tracked
end
Posting.TrackedItems = TrackedItems

-- The latest post of this item (and suffix) at this price: its baseline of other sellers
-- and when it was posted (local clock, same as scan timestamps).
local function PostAt(itemID, itemSuffix, price)
    local events, unsure = EventsByItem()[itemID] or {}, nil
    for index = #events, 1, -1 do
        local event = events[index]
        if event.kind == "post" and event.unitPrice == price then
            if (event.itemSuffix or 0) == (itemSuffix or 0) then return event end
            if not unsure and GAM.Gear.SuffixFits(event.itemSuffix, itemSuffix) then unsure = event end
        end
    end
    return unsure
end

local function Evaluate(auction, opts)
    local tiers, ts, prices = Posting.Listing(auction.itemID, auction.itemLevel, auction.itemSuffix)
    local post = PostAt(auction.itemID, auction.itemSuffix, auction.price)
    local postedLocal = post and post.postedLocal
    -- A scan older than the post cannot contain it: treat the price as unknown.
    local stale = postedLocal and ts and ts < postedLocal
    -- Posted before the item was scanned: the first scan tells who was there.
    if postedLocal and not post.othersAtPrice and prices and not stale and ts - postedLocal <= BASELINE_SECONDS then
        post.othersAtPrice = Model.OthersAtPrice(prices, auction.price)
    end
    auction.lowest = not stale and tiers[1] and not tiers[1].unknown and tiers[1].price or nil
    -- Bait at or below this auction's price is no reason to cancel it.
    auction.bait = auction.lowest and tiers.bait and tiers.bait.price <= auction.price and tiers.bait or nil
    if auction.bait then auction.lowest = auction.bait.nextPrice end
    -- A fresh scan with no other seller: you are the only one.
    auction.alone = not stale and prices ~= nil and tiers[1] == nil or false
    -- Blizzard's cancel cost, and whether the player can pay it.
    local api = C_AuctionHouse
    if auction.cancelCost == nil then
        local ok, cost = false, nil
        if api and api.GetCancelCost then ok, cost = pcall(api.GetCancelCost, auction.auctionID) end
        auction.cancelCost = ok and tonumber(cost) or false
    end
    auction.cantAfford = GetMoney and (auction.cancelCost or 0) > (GetMoney() or 0) or false
    local baseline = post and post.othersAtPrice
    auction.postedAfter = not stale and Model.PostedAfter(prices, auction.price, baseline) or false
    auction.ahead, auction.aheadExact = nil, nil
    if prices and not stale then auction.ahead, auction.aheadExact = Model.UnitsAhead(prices, auction.price, baseline) end
    auction.stale = stale
    -- When this item was last cancelled (re-cancel guard).
    auction.now = (GetServerTime and GetServerTime()) or (time and time()) or 0
    auction.lastCancel, auction.cancelTimes = nil, {}
    local since = auction.now - 24 * 3600
    for _, event in ipairs(EventsByItem()[auction.itemID] or {}) do
        if event.kind == "cancel" and (event.t or 0) >= since and GAM.Gear.SuffixFits(event.itemSuffix, auction.itemSuffix) then
            auction.cancelTimes[#auction.cancelTimes + 1] = event.t or 0
            if not auction.lastCancel or (event.t or 0) > auction.lastCancel then auction.lastCancel = event.t end
        end
    end
    auction.state = Model.AuctionState(auction, opts)
end

-- The deposit an auction loses when cancelled: what its own post paid, or for
-- an auction with no recorded post, an estimate at the item's last post length.
function Posting.AuctionDeposit(auctionID, itemID, qty)
    local events, lastDuration = EventsByItem()[itemID] or {}, nil
    for index = #events, 1, -1 do
        local event = events[index]
        if event.kind == "post" then
            if event.auctionID == auctionID then return math.floor((event.copper or 0) * qty / event.qty) end
            lastDuration = lastDuration or event.duration
        end
    end
    return Posting.Deposit(itemID, qty, lastDuration or Posting.Options().duration) or 0
end

-- Reads again shortly: Blizzard sends the list in parts, and rows can arrive
-- before their item data.
local function RetryRead()
    session.readRetries = (session.readRetries or 0) + 1
    if session.readRetries > READ_RETRIES then
        -- Give up until the next update; the last complete list stays shown.
        session.auctionsReading = nil
        if GAM.Log and GAM.Log.Debug then GAM.Log.Debug("Posting: auction list still incomplete, kept the last one") end
        return
    end
    if session.retryQueued or not (C_Timer and C_Timer.After) then return end
    session.retryQueued = true
    C_Timer.After(READ_RETRY_SECONDS, function()
        session.retryQueued = nil
        if GAM.ahOpen then Posting.OnOwnedUpdated() end
    end)
end

-- Returns true when the whole list was read. An incomplete list never
-- replaces the last complete one.
function Posting.ReadOwned()
    local api = C_AuctionHouse
    if not (api and api.GetNumOwnedAuctions and api.GetOwnedAuctionInfo) then return false end
    if api.HasFullOwnedAuctionResults and not api.HasFullOwnedAuctionResults() then
        session.auctionsReading = true
        RetryRead()
        Changed()
        return false
    end
    local tracked, opts, list, soldPending = TrackedItems(), Posting.Options(), {}, {}
    local soldIDs = {}
    for index = 1, api.GetNumOwnedAuctions() or 0 do
        local ok, info = pcall(api.GetOwnedAuctionInfo, index)
        if not (ok and info and info.itemKey and info.itemKey.itemID) then
            session.auctionsReading = true
            RetryRead()
            Changed()
            return false
        end
        local itemID = info.itemKey.itemID
        -- Any item a GAM strategy makes is watched too, not only queue outputs.
        if itemID and tracked[itemID] == nil and OutputIndex()[itemID] then
            tracked[itemID] = Posting.StrategyBreakEven(itemID) or false
        end
        -- Sold entries stay in the list until the sale mail arrives (about an
        -- hour). The sale is recorded when that mail is collected.
        -- Units sold per auction (a commodity auction can sell in parts).
        if itemID and info.status == 1 then soldIDs[info.auctionID] = (soldIDs[info.auctionID] or 0) + (info.quantity or 0) end
        if itemID and info.status == 1 and tracked[itemID] ~= nil then
            soldPending[itemID] = (soldPending[itemID] or 0) + (info.quantity or 0)
        end
        if itemID and info.status == 0 and tracked[itemID] ~= nil and info.buyoutAmount then
            local auction = {
                auctionID = info.auctionID, itemID = itemID, qty = info.quantity or 0,
                price = info.buyoutAmount, timeLeft = info.timeLeftSeconds,
                breakEven = tracked[itemID] or nil,
                itemLevel = GAM.CommodityCatalog.IsGear(itemID) and GAM.Gear.CompareLevel(itemID, info.itemKey.itemLevel) or nil,
                itemSuffix = info.itemKey.itemSuffix, name = GAM.Gear.VersionName(info.itemKey.itemSuffix, info.itemLink),
            }
            Evaluate(auction, opts)
            auction.deposit = Posting.AuctionDeposit(auction.auctionID, itemID, auction.qty)
            local edit = session.cancelEdits[auction.auctionID]
            auction.on = Model.Cancellable(auction)
                and (edit == nil and Model.CancelDefault(auction, opts) or edit == true)
            list[#list + 1] = auction
        end
    end
    table.sort(list, function(a, b) return a.auctionID < b.auctionID end)
    -- Undercuts happen after posting: re-check listed items whose scan is
    -- missing or old (they may not be on the post list any more).
    local stale, seen, clock = {}, {}, time and time() or 0
    for _, auction in ipairs(list) do
        if not seen[auction.itemID] then
            seen[auction.itemID] = true
            local _, ts, prices = Posting.Listing(auction.itemID, auction.itemLevel, auction.itemSuffix)
            if auction.stale or not auction.lowest or not prices or not ts or clock - ts > STALE_SECONDS then
                stale[#stale + 1] = auction.itemID
            end
        end
    end
    if #stale > 0 and Posting.AutoScanAllowed() then Posting.RefreshPrices(stale) end
    session.auctions = list
    session.soldPending = soldPending
    if GAM.HistoryCapture and GAM.HistoryCapture.Settle then
        GAM.Log.Try("History settle", GAM.HistoryCapture.Settle, list, soldIDs)
    end
    if GAM.Stock then GAM.Stock.SaveListed(list, soldPending, soldIDs) end
    session.auctionsLoaded, session.auctionsReading, session.readRetries = true, nil, 0
    Changed()
    return true
end

-- A complete read also lets finished plans move to History.
function Posting.OnOwnedUpdated()
    if Posting.ReadOwned() and GAM.CraftPlan and GAM.CraftPlan.ArchiveFinished then
        GAM.Log.Try("Craft Queue archive", GAM.CraftPlan.ArchiveFinished)
    end
end

function Posting.Auctions()
    -- Re-evaluate against the latest prices and settings each time.
    local opts = Posting.Options()
    for _, auction in ipairs(session.auctions) do
        Evaluate(auction, opts)
        auction.refreshing = Posting.IsRefreshing(auction.itemID)
        local edit = session.cancelEdits[auction.auctionID]
        auction.on = Model.Cancellable(auction)
            and (edit == nil and Model.CancelDefault(auction, opts) or edit == true)
    end
    return session.auctions, session.auctionsLoaded
end

-- ===== The one button =====

local function FindBagLocation(itemID, isGear, suffix)
    if not (C_Container and ItemLocation) then return nil end
    if isGear then
        for _, piece in ipairs(GAM.Gear.InBags(itemID, suffix)) do
            if not piece.locked then return piece.location end
        end
        return nil
    end
    -- Crafted reagents land in the reagent bag (after the regular bags).
    for bag = 0, (NUM_TOTAL_EQUIPPED_BAG_SLOTS or 5) do
        for slot = 1, C_Container.GetContainerNumSlots(bag) or 0 do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            if info and info.itemID == itemID and not info.isLocked then
                return ItemLocation:CreateFromBagAndSlot(bag, slot)
            end
        end
    end
end

-- Gear goes up one piece per press, with a buyout and no bid; stacks as a commodity.
local function SendPost(pending)
    local api = C_AuctionHouse
    if pending.gear then return pcall(api.PostItem, pending.location, pending.durationEnum, 1, nil, pending.price) end
    return pcall(api.PostCommodity, pending.location, pending.durationEnum, pending.qty, pending.price)
end
local function ConfirmPost(pending)
    local api = C_AuctionHouse
    if pending.gear then return pcall(api.ConfirmPostItem, pending.location, pending.durationEnum, 1, nil, pending.price) end
    return pcall(api.ConfirmPostCommodity, pending.location, pending.durationEnum, pending.qty, pending.price)
end

local function Timeout(pending)
    if C_Timer and C_Timer.After then
        C_Timer.After(10, function()
            if session.pending == pending then
                session.pending = nil
                Notify(L("PT_NO_RESPONSE", "The Auction House did not respond. Press the button again."))
            end
        end)
    end
end

-- What the button will do next, for its label and its click: "cancel"/"post"/
-- "confirm", target. With auction checks off the tab lists no auctions, so none
-- is cancelled either.
function Posting.NextAction(rows, auctions)
    if session.warning then return "confirm", session.warning end
    local cancels = Posting.Options().checkAuctions and (auctions or Posting.Auctions()) or {}
    return Model.NextAction(cancels, rows or Posting.Rows())
end

function Posting.IsBusy() return session.pending ~= nil end

-- Called from the button's OnClick: each post and cancel needs a click.
function Posting.DoNext()
    if session.pending then return false end
    if not GAM.ahOpen then Notify(L("PT_OPEN_AH", "Open the Auction House to post.")); return false end
    if InCombatLockdown and InCombatLockdown() then Notify(L("WF_LEAVE_COMBAT", "Leave combat before crafting.")); return false end
    local api = C_AuctionHouse
    local kind, target = Posting.NextAction()
    if kind == "confirm" then
        session.warning = nil
        session.pending = target
        local ok = ConfirmPost(target)
        if not ok then session.pending = nil; Notify(L("PT_POST_FAILED", "The post failed. Check the item and try again.")) end
        Timeout(target)
        Changed()
        return ok
    elseif kind == "cancel" then
        local pending = { kind = "cancel", auctionID = target.auctionID, itemID = target.itemID,
            qty = target.qty, deposit = target.deposit, price = target.price, state = target.state,
            lowest = target.lowest }
        session.pending = pending
        local ok = pcall(api.CancelAuction, target.auctionID)
        if not ok then session.pending = nil; Notify(L("PT_CANCEL_FAILED", "The cancel failed. Try again.")); return false end
        Timeout(pending)
        Changed()
        return true
    elseif kind == "post" then
        local opts = Posting.Options()
        local location = FindBagLocation(target.itemID, target.gear, target.itemSuffix)
        if not location then Notify(L("PT_NOT_IN_BAGS", "The item is not in your bags (or is locked).")); return false end
        if target.gear and not api.IsSellItemValid(location, false) then
            session.edits[target.key] = { on = false }
            Notify(L("PT_NOT_SELLABLE"))
            return false
        end
        local qty = target.gear and 1 or target.qty
        if not target.gear and api.GetAvailablePostCount then
            local ok, available = pcall(api.GetAvailablePostCount, location)
            if ok and tonumber(available) then qty = math.min(qty, available) end
        end
        if qty <= 0 then Notify(L("PT_NOT_IN_BAGS", "The item is not in your bags (or is locked).")); return false end
        local pending = { kind = "post", itemID = target.itemID, key = target.key, itemSuffix = target.itemSuffix,
            name = target.name, qty = qty, price = target.price,
            duration = opts.duration, durationEnum = Model.DurationIndex(opts.duration), location = location,
            deposit = Posting.Deposit(target.itemID, qty, opts.duration) or 0,
            gear = target.gear, more = target.qty - qty }
        session.pending = pending
        local ok = SendPost(pending)
        if not ok then session.pending = nil; Notify(L("PT_POST_FAILED", "The post failed. Check the item and try again.")); return false end
        Timeout(pending)
        Changed()
        return true
    end
    return false
end

-- ===== Events =====

local function OnPosted(auctionID)
    local pending = session.pending
    local Log = GAM.Log
    if Log and Log.Enabled and Log.Enabled("DEBUG") then
        if pending and pending.kind == "post" then
            Log.Debug("Posting: posted %s x%d at %s each, %dh, deposit %s (auction %s)", Log.Item(pending.itemID),
                pending.qty, Log.Money(pending.price), pending.duration or 0, Log.Money(pending.deposit), tostring(auctionID))
        else
            Log.Debug("Posting: auction %s created outside the Posting button", tostring(auctionID))
        end
    end
    if not pending or pending.kind ~= "post" then return end
    -- HistoryCapture records the post (from any addon); this only updates the tab.
    session.pending = nil
    -- Untick after posting; the rest stays for next time.
    -- What stayed in bags; more than this later is new stock to post.
    -- Gear goes up piece by piece: the row stays ticked until all of them are.
    session.edits[pending.key] = pending.gear and pending.more > 0
        and { on = true, qty = pending.more, price = pending.price }
        or { on = false, postedLeft = BagCount(pending.itemID, pending.itemSuffix) }
    session.changedAt[pending.itemID] = time and time() or 0
    session.message = L("PT_POSTED", "Posted %d.", pending.qty)
    QueryOwned()
    Changed()
end

-- Records one cancelled auction (once) and releases its tick; Stock counts
-- the items coming back by mail from the record. HistoryCapture calls it for every cancel of a
-- tracked auction, whichever addon made it.
local function RecordCancel(target)
    local store = GAM.CraftHistory and GAM.CraftHistory.Store()
    store = store or {}
    store.cancelledAuctions = store.cancelledAuctions or {}
    if store.cancelledAuctions[target.auctionID] then return end
    store.cancelledAuctions[target.auctionID] = true
    -- A scan from before the cancel no longer matches the listings.
    if target.itemID then session.changedAt[target.itemID] = time and time() or 0 end
    if GAM.CraftHistory then
        GAM.CraftHistory.Record("cancel", { itemID = target.itemID, qty = target.qty, copper = target.deposit or 0,
            auctionID = target.auctionID, itemSuffix = target.itemSuffix })
    end
    session.cancelEdits[target.auctionID] = nil
    for index, auction in ipairs(session.auctions) do
        if auction.auctionID == target.auctionID then table.remove(session.auctions, index); break end
    end
    local bags = BagCount(target.itemID, target.itemSuffix)
    local key = GAM.Gear.VersionKey(target.itemID, target.itemSuffix)
    -- Posted this visit, so unticked until more arrives: what is still in the
    -- bags can take the cancelled auction's place without a trip to the mailbox.
    local edit = session.edits[key]
    if bags > 0 and edit and (edit.postedLeft or edit.replaces) then
        session.edits[key] = { replaces = (edit.replaces or 0) + target.qty }
    end
    session.message = bags > 0 and L("PT_CANCELLED_IN_BAGS", nil, bags) or L("PT_CANCELLED")
    return true
end
Posting.RecordCancel = RecordCancel

-- The cancel is recorded by HistoryCapture; this releases the button.
-- Why the Posting tab ticked an auction to cancel, for the log.
local CANCEL_REASONS = { under = "undercut", matched = "matched by a newer listing", higher = "repost higher" }

local function OnCancelled()
    local pending = session.pending
    local Log = GAM.Log
    if pending and pending.kind == "cancel" and Log and Log.Enabled and Log.Enabled("DEBUG") then
        Log.Debug("Posting: cancelled %s x%d at %s each (%s, lowest %s), deposit lost %s", Log.Item(pending.itemID),
            pending.qty or 0, Log.Money(pending.price), CANCEL_REASONS[pending.state] or tostring(pending.state),
            Log.Money(pending.lowest), Log.Money(pending.deposit))
    end
    if pending and pending.kind == "cancel" then session.pending = nil end
    QueryOwned()
    Changed()
end

function Posting.OnEvent(event, ...)
    if event == "AUCTION_HOUSE_SHOW" then
        -- A new visit starts from the rules: edits from the last visit used
        -- prices that are out of date, and unticks hid items since returned.
        session.pending, session.warning, session.edits, session.cancelEdits = nil, nil, {}, {}
        if GAM.Stock then GAM.Stock.RecordVisit() end
        -- Blizzard's Auctions tab: query once it closes.
        local tab = AuctionHouseFrame and AuctionHouseFrame.AuctionsFrame
        if tab and tab.HookScript and not Posting.tabHooked then
            Posting.tabHooked = true
            tab:HookScript("OnHide", function() Posting.RunWantedQuery() end)
        end
        QueryOwned()
        -- After the window has had its chance to open with the Auction House.
        local function Refresh()
            if not (GAM.ahOpen and Posting.AutoScanAllowed()) then return end
            local ids = {}
            for _, row in ipairs(Posting.Rows()) do ids[#ids + 1] = row.itemID end
            Posting.RefreshPrices(ids)
        end
        if C_Timer and C_Timer.After then C_Timer.After(0.5, Refresh) else Refresh() end
    elseif event == "AUCTION_HOUSE_CLOSED" then
        if GAM.Stock then GAM.Stock.RecordVisit() end
        session.pending, session.warning, session.refreshing = nil, nil, {}
        session.queryWanted, session.auctionsReading, session.readRetries = nil, nil, 0
        Changed()
    elseif event == "OWNED_AUCTIONS_UPDATED" then
        session.readRetries = 0
        Posting.OnOwnedUpdated()
    elseif event == "AUCTION_HOUSE_THROTTLED_SYSTEM_READY" then
        Posting.RunWantedQuery()
    elseif event == "AUCTION_HOUSE_AUCTION_CREATED" then
        OnPosted(...)
    elseif event == "AUCTION_HOUSE_POST_WARNING" then
        local pending = session.pending
        if pending and pending.kind == "post" then
            if GAM.Log and GAM.Log.Enabled and GAM.Log.Enabled("DEBUG") then
                GAM.Log.Debug("Posting: Blizzard price warning for %s at %s; waiting for a second press",
                    GAM.Log.Item(pending.itemID), GAM.Log.Money(pending.price))
            end
            session.pending, session.warning = nil, pending
            Notify(L("PT_PRICE_WARNING", "Blizzard warns this price is unusual. Press the button again to confirm."))
        end
    elseif event == "AUCTION_HOUSE_POST_ERROR" then
        if session.pending and session.pending.kind == "post" then
            if GAM.Log and GAM.Log.Enabled and GAM.Log.Enabled("DEBUG") then
                GAM.Log.Debug("Posting: post failed for %s x%d at %s", GAM.Log.Item(session.pending.itemID),
                    session.pending.qty or 0, GAM.Log.Money(session.pending.price))
            end
            session.pending = nil
            Notify(L("PT_POST_FAILED", "The post failed. Check the item and try again."))
        end
    elseif event == "AUCTION_CANCELED" then
        OnCancelled(...)
    elseif event == "BAG_UPDATE_DELAYED" then
        Changed()
    end
end

function Posting.Init()
    if Posting.frame or not CreateFrame then return end
    local frame = CreateFrame("Frame")
    for _, event in ipairs({ "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED", "OWNED_AUCTIONS_UPDATED",
            "AUCTION_HOUSE_AUCTION_CREATED", "AUCTION_HOUSE_POST_WARNING", "AUCTION_HOUSE_POST_ERROR",
            "AUCTION_CANCELED", "BAG_UPDATE_DELAYED", "AUCTION_HOUSE_THROTTLED_SYSTEM_READY" }) do
        pcall(frame.RegisterEvent, frame, event)
    end
    frame:SetScript("OnEvent", function(_, event, ...) Posting.OnEvent(event, ...) end)
    Posting.frame = frame
end
