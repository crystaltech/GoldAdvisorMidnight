-- GoldAdvisor_Forever/Today.lua
-- The Today tab's list: what to do next, in the order to do it. A new player
-- first opens a profession or picks one to level. Then: scan, collect
-- mail, post, craft what is ready, queue what runs low, buy materials, and a few
-- good crafts. It only reads; the player clicks.
-- Module: GAM.Today

local ADDON_NAME, GAM = ...
local function L(key, ...)
    local value = GAM.L[key]
    if select("#", ...) > 0 then return string.format(value, ...) end
    return value
end

local Today = {}
GAM.Today = Today

Today.PRICE_MAX_AGE_SECONDS = 24 * 3600   -- a good craft needs prices at least this recent
Today.MAX_PICKS = 3
Today.MAX_SENDS = 2      -- characters to mail something to
local NAMES_SHOWN = 3
local PASS_BUDGET_MS = 6                  -- pricing the known recipes, per frame

local function Now() return (time and time()) or 0 end
local function Money(copper) return GAM.Pricing.FormatPrice(math.floor(copper)) end
local function ItemName(itemID) return C_Item.GetItemNameByID(itemID) or ("item:" .. itemID) end

-- "5 x Linen Cloth, 3 x Wool Cloth and 2 more" from { name, qty } entries.
local function Names(list)
    local parts = {}
    for index = 1, math.min(NAMES_SHOWN, #list) do parts[index] = list[index].qty .. " x " .. list[index].name end
    local text = table.concat(parts, ", ")
    if #list > NAMES_SHOWN then text = text .. L("TD_AND_MORE", #list - NAMES_SHOWN) end
    return text
end

-- ===== Good crafts: pricing the recipes this character knows or could learn =====

-- Pricing takes longer than a frame has, so it is spread over several and
-- the last finished list is shown meanwhile.
local pass = { id = 0, signature = nil, running = false }
-- checkedAt: when the known recipes' listed items were typically priced (the median time).
-- sound: strategy IDs whose prices were good enough to judge; pass: the pass it came from.
local priced = { crafts = {}, toLearn = {}, sound = {}, known = 0, checkedAt = nil, pass = nil }
local onPriced = {}

function Today.OnPriced(callback) onPriced[#onPriced + 1] = callback end
-- Recipes, settings or the time may have changed: price again when next asked.
function Today.Invalidate() pass.signature = nil end

-- The items a strategy makes, or nil when one of them is gear.
function Today.OutputIDs(strat)
    local ids = {}
    for _, output in ipairs(strat.outputs or {}) do
        local id = output.itemIDs and output.itemIDs[1]
        if not id or GAM.CommodityCatalog.IsGear(id) then return nil end
        ids[#ids + 1] = id
    end
    return ids[1] and ids or nil
end

function Today.IsFresh(entry) return Now() - (entry.ts or 0) <= Today.PRICE_MAX_AGE_SECONDS end

-- Every price it rests on is recent and believable, and its materials can be bought.
local function HasSoundPrices(strat, outputIDs)
    local cache = GAM:GetRealmCache()
    for _, id in ipairs(outputIDs) do
        local entry = cache[id]
        if not (entry and Today.IsFresh(entry)) or select(2, GAM.Pricing.UnreliableSale(id)) then return false end
        -- A few units can be one seller's hopeful price, not a market.
        if (GAM.Pricing.ListedUnits(id) or 0) < GAM.Pricing.UNRELIABLE_UNITS then return false end
    end
    for _, reagent in ipairs(strat.reagents or {}) do
        local id = reagent.itemIDs and reagent.itemIDs[1]
        if id and not GAM.VendorPrices.GetPrice(id) then
            local entry = cache[id]
            if not (entry and Today.IsFresh(entry)) or GAM.Pricing.NoneToBuy(id) then return false end
        end
    end
    return true
end

-- What `crafts` of it earn, for each craft and on the gold put in; profit: if already
-- known. nil without a price.
local function EarningsAt(strat, crafts, profit)
    profit = profit or GAM.BatchInfo.Profit(strat.id, strat.patchTag, crafts)
    if not profit then return nil end
    local result = GAM.PricingFacade.CalculateForCrafts(strat, strat.patchTag, crafts)
    local cost = result.netRevenue - profit
    return { perCraft = profit / crafts, roi = cost > 0 and profit / cost * 100 or nil, result = result }
end

-- The default batch is large; when it earns too little, a smaller one may do, or one
-- from materials you own. As { strat, perCraft, roi, result, itemID, size } for the
-- size that earns the most, or nil when that earns too little as well.
local function SmallerBatch(strat, crafts, minimum)
    local size, profit = GAM.BatchInfo.BestSize(strat.id, strat.patchTag, math.max(1, math.floor(crafts)), 0)
    if not profit or profit <= 0 or profit / size < minimum then return nil end
    local earnings = EarningsAt(strat, size, profit)
    earnings.strat, earnings.itemID, earnings.size = strat, Today.OutputIDs(strat)[1], size
    return earnings
end

-- Less for each craft than your minimum, or a margin the Posting tab would warn about.
local function EarnsTooLittle(earnings)
    return not earnings or (earnings.roi or 0) < GAM.Posting.Options().marginWarn * 100
        or earnings.perCraft < (GAM.CraftPlan.MinProfit() or 0)
end

-- How many your sales want of it now, no more than its cooldown allows.
local function WantedNow(craft)
    local ready = GAM.CooldownTracker.GetImmediateCraftCapacity(craft.strat.recipeID)
    if ready == 0 then return 0 end
    local wanted = GAM.Restock.WantedCrafts(craft.itemID, craft.result)
    return math.min(wanted, ready or wanted)
end

-- Sets what the craft is judged and ranked by when `wanted` are asked for:
-- judgedSize and earnings (at that size), and total (what they earn together).
-- Up to the default batch is judged. Where that earns too little, fewer can still earn
-- well from the cheapest listings: the size that earns the most, or what your gold allows.
-- spareGold: a function, since working it out prices the whole queue.
local function Judge(craft, wanted, spareGold)
    if craft.judgedFor == wanted then return end
    local strat = craft.strat
    local size = math.max(1, math.floor(math.min(wanted, craft.size or craft.result.crafts)))
    local earnings = EarningsAt(strat, size)
    if EarnsTooLittle(earnings) then
        local limited = GAM.Restock.LimitCrafts({ strategyID = strat.id, patchTag = strat.patchTag, crafts = size },
            craft.result, spareGold())
        if not limited.blocked and limited.crafts > 0 and limited.crafts < size then
            size, earnings = limited.crafts, EarningsAt(strat, limited.crafts)
        end
    end
    craft.judgedFor, craft.judgedSize, craft.earnings = wanted, size, earnings
    craft.total = earnings and earnings.perCraft * size or 0
    if wanted > size and not craft.size then
        local all = EarningsAt(strat, wanted)
        if not EarnsTooLittle(all) then craft.total = math.max(craft.total, all.perCraft * wanted) end
    end
end

local function PriceRecipes()
    if GAM.AHScan.IsScanning() then return end   -- prices are still coming in
    local signature = GAM.State.GetPriceRevision() .. ":" .. tostring(GAM.CraftPlan.MinProfit())
        .. ":" .. GAM.Posting.Options().marginWarn
    if pass.signature == signature then return end
    pass.id, pass.signature = pass.id + 1, signature
    local id, index, strats = pass.id, 0, GAM.Importer.GetAllStrats()
    local found, times = { crafts = {}, toLearn = {}, sound = {}, known = 0, pass = id }, {}
    local cache, minimum = GAM:GetRealmCache(), GAM.CraftPlan.MinProfit() or 0
    local spareGold
    local function SpareGold()
        spareGold = spareGold or GAM.Restock.SpareGold()
        return spareGold
    end
    local function PriceNext(strat)
        local outputIDs = Today.OutputIDs(strat)
        local knowledge = outputIDs and GAM.Leveling.GetRecipeKnowledge(strat)
        local state = knowledge and knowledge.state
        if state ~= "learned" and state ~= "not-learned" then return end
        local entry = cache[outputIDs[1]]
        if state == "learned" then
            found.known = found.known + 1
            -- A scan that finds none listed keeps the old price and its time.
            if entry and GAM.Pricing.ListedUnits(outputIDs[1]) ~= 0 then times[#times + 1] = entry.ts or 0 end
        end
        if not entry then return end
        if not HasSoundPrices(strat, outputIDs) then return end
        found.sound[strat.id] = true
        local result = GAM.PricingFacade.CalculateCurrent(strat, strat.patchTag)
        local perCraft = result and tonumber(result.profitPerCraft)
        if perCraft and perCraft > 0 and perCraft >= minimum then
            local list = state == "learned" and found.crafts or found.toLearn
            list[#list + 1] = { strat = strat, perCraft = perCraft, roi = result.roi, result = result, itemID = outputIDs[1] }
        elseif perCraft and state == "learned" then
            found.crafts[#found.crafts + 1] = SmallerBatch(strat, result.crafts, minimum)
        end
        -- Judged here, within the time each frame has, rather than all at once in the list.
        local craft = found.crafts[#found.crafts]
        local wanted = craft and craft.strat == strat and WantedNow(craft) or 0
        if wanted > 0 then Judge(craft, wanted, SpareGold) end
    end
    local function Step()
        if id ~= pass.id then return end   -- a newer pass took over
        local clock = debugprofilestop or GetTime
        local started = clock()
        repeat
            index = index + 1
            if strats[index] then GAM.Log.Try("Today: price a recipe", PriceNext, strats[index]) end
        until not strats[index] or clock() - started >= PASS_BUDGET_MS
        if strats[index] then C_Timer.After(0, Step); return end
        table.sort(found.crafts, function(a, b)
            if a.perCraft ~= b.perCraft then return a.perCraft > b.perCraft end
            return tostring(a.strat.id) < tostring(b.strat.id)
        end)
        table.sort(times)
        found.checkedAt = times[math.ceil(#times / 2)]
        priced = found
        for _, callback in ipairs(onPriced) do GAM.Log.Try("Today: recipes priced", callback) end
    end
    C_Timer.After(0, Step)
end

-- Good crafts this character has not learned: { strat, perCraft, result, itemID }.
-- As of the last finished pass; OnPriced tells when a new one is ready.
function Today.CraftsToLearn()
    PriceRecipes()
    return priced.toLearn
end

-- The strategy IDs that could be judged at the prices of the last day, or nil
-- while prices are coming in or being worked through.
function Today.JudgedStrategies()
    if GAM.AHScan.IsScanning() or priced.pass ~= pass.id then return nil end
    return priced.sound
end

-- ===== Steps =====
-- Each step: kind, title, body, and what its button does: tab (open it),
-- strategyID with crafts (queue them), strategyID alone (open its details),
-- profession (open its window).

-- Materials bought at the Auction House that are still in the mail.
local function AddPurchases(steps)
    local confirmed, unconfirmed = {}, {}
    for itemID, delivery in pairs(GAM.CraftPlan.GetData().incoming) do
        local inDoubt = delivery.unconfirmed or 0
        if delivery.quantity > inDoubt then
            confirmed[#confirmed + 1] = { name = ItemName(itemID), qty = delivery.quantity - inDoubt }
        end
        if inDoubt > 0 then unconfirmed[#unconfirmed + 1] = { name = ItemName(itemID), qty = inDoubt } end
    end
    local texts = {}
    local function Describe(list, textKey)
        if #list == 0 then return end
        table.sort(list, function(a, b) return a.name < b.name end)
        texts[#texts + 1] = L(textKey, Names(list))
    end
    Describe(confirmed, "TD_DELIVERY_BODY")
    Describe(unconfirmed, "TD_DELIVERY_UNCONFIRMED")
    if #texts == 0 then return end
    steps[#steps + 1] = { kind = "mail", title = L("TD_DELIVERY"), body = table.concat(texts, " "), tab = "shopping" }
end

-- What your other characters mailed this one.
local function AddFromCharacters(steps)
    local list = {}
    for itemID, qty in pairs(GAM.OtherCharacters.OwnSent()) do list[#list + 1] = { name = ItemName(itemID), qty = qty } end
    if #list == 0 then return end
    table.sort(list, function(a, b) return a.name < b.name end)
    steps[#steps + 1] = { kind = "mail", title = L("TD_FROM_ALTS"), body = L("TD_FROM_ALTS_BODY", Names(list)) }
end

local function AddMail(steps, context)
    AddPurchases(steps)
    AddFromCharacters(steps)
    local returned, needed = 0, false
    for _, row in ipairs(context.posting) do
        returned = returned + (row.mail or 0)
        -- At the Auction House, what is still in the bags can be posted first.
        if (row.mail or 0) > 0 and not (GAM.ahOpen and row.bags > 0) then needed = true end
    end
    if needed then
        steps[#steps + 1] = { kind = "mail", title = L("TD_MAIL", returned), body = L("TD_MAIL_BODY") }
    end
    for _, due in ipairs(GAM.Stock.MailDue()) do
        -- The count above already says this character's auctions came back.
        if not (due.own and due.expired and returned > 0) then
            steps[#steps + 1] = { kind = "mail", title = due.text, body = due.own and L("TD_MAIL_BODY") or L("TD_MAIL_OTHER_BODY") }
        end
    end
end

local function HasRecentPrices() return priced.checkedAt ~= nil and Today.IsFresh({ ts = priced.checkedAt }) end

-- GAF suggests only crafts it knows the character can make, and reads those from
-- the profession window. One card for the first unopened one.
local function AddProfessions(steps, unopened)
    if #unopened == 0 then return end
    local body = L("TD_PROFESSION_BODY")
    if #unopened > 1 then body = body .. " " .. L("TD_PROFESSION_MORE", table.concat(unopened, ", ", 2)) end
    steps[#steps + 1] = { kind = "profession", title = L("TD_PROFESSION", unopened[1]), body = body, profession = unopened[1] }
end

-- Always offered: everything below it depends on the prices, and they change all day.
local function AddScan(steps)
    local body
    if GAM.AHScan.IsScanning() then body = L("TD_SCAN_RUNNING")
    elseif priced.known == 0 then body = L("TD_SCAN_FIRST")
    elseif not priced.checkedAt then body = L("TD_SCAN_NONE", priced.known)
    elseif not HasRecentPrices() then body = L("TD_SCAN_OLD")
    else body = L("TD_SCAN_AGE", GAM.UI.MainWindowCommon.FormatAge(priced.checkedAt)) end
    steps[#steps + 1] = { kind = "scan", title = L("TD_SCAN"), body = body }
end

-- Scanning comes first, except when no profession was opened yet: its window
-- then tells which recipes to scan.
local function AddStart(steps)
    local opened, unopened = GAM.Leveling.OpenedProfessions()
    if #opened > 0 then
        AddScan(steps)
        AddProfessions(steps, unopened)
    elseif #unopened > 0 then
        AddProfessions(steps, unopened)
        AddScan(steps)
    end
end

local function AddPosting(steps, context)
    local list, value = {}, 0
    for _, row in ipairs(context.posting) do
        if row.on and (row.bags or 0) > 0 and (row.qty or 0) > 0 and row.price then
            list[#list + 1] = { name = row.name or ItemName(row.itemID), qty = row.qty }
            value = value + row.qty * row.price
        end
    end
    if #list > 0 then
        steps[#steps + 1] = { kind = "post", title = #list == 1 and L("TD_POST_ONE", list[1].qty, list[1].name) or L("TD_POST", #list),
            body = L("TD_POST_BODY", Names(list), Money(value)), tab = "posting" }
    end
    local cancels = 0
    if GAM.Posting.Options().checkAuctions then
        for _, auction in ipairs((GAM.Posting.Auctions())) do if auction.on then cancels = cancels + 1 end end
    end
    if cancels > 0 then
        steps[#steps + 1] = { kind = "cancel", title = L("TD_CANCEL", cancels), body = L("TD_CANCEL_BODY"), tab = "posting" }
    end
end

local function AddCrafting(steps, context)
    local list = {}
    for _, task in ipairs(context.queue.tasks) do
        local ready = task.ready or 0
        local charges = ready > 0 and GAM.CooldownTracker.GetImmediateCraftCapacity(task.node.recipeID)
        if charges then ready = math.min(ready, charges) end
        if ready > 0 and not task.plan.needsReview then list[#list + 1] = { name = task.node.name, qty = ready } end
    end
    if #list == 0 then return end
    steps[#steps + 1] = { kind = "craft", tab = "queue",
        title = #list == 1 and L("TD_CRAFT_ONE", list[1].qty, list[1].name) or L("TD_CRAFT", #list),
        body = #list == 1 and L("TD_CRAFT_BODY") or Names(list) }
end

local function IsQueued(strategyID)
    for _, plan in ipairs(GAM.CraftPlan.GetData().plans) do
        if plan.strategyID == strategyID then return true end
    end
    return false
end

local function AddCooldowns(steps)
    local tracker = GAM.CooldownTracker
    for _, character in ipairs(tracker.GetCharacters()) do
        for _, row in ipairs((tracker.GetTrackedRows(character.uid))) do
            local _, status = tracker.GetDisplayStatus(row)
            if status == "ready" and not (character.isCurrent and row.strategyID and IsQueued(row.strategyID)) then
                steps[#steps + 1] = { kind = "cooldown", title = L("TD_COOLDOWN", row.name or tostring(row.recipeID)),
                    body = character.isCurrent and L("TD_COOLDOWN_BODY") or L("TD_COOLDOWN_OTHER", character.name) }
            end
        end
    end
end

local function GoldNote(suggestion)
    if not suggestion.goldNote then return "" end
    return (suggestion.crafts > 0 and " " or " " .. L("TD_GOLD_NONE") .. " ") .. suggestion.goldNote
end

-- crafts is set only when the button may queue them; itemID is what they make.
-- wanted: the count before it was lowered to the size that earns the most.
-- listedFor: materials for only that many of `asked` were listed.
local function QueueStep(kind, suggestion, title, body)
    local canQueue = not suggestion.blocked and suggestion.crafts > 0
    return { kind = kind, title = title, body = body, strategyID = canQueue and suggestion.strategyID or nil,
        itemID = suggestion.itemID, patchTag = suggestion.patchTag, crafts = canQueue and suggestion.crafts or nil,
        wanted = suggestion.sizeLimited and (suggestion.asked or suggestion.wanted) or nil,
        asked = suggestion.asked, listedFor = suggestion.listedFor }
end

-- "Cheapest: buy 2 x Cured Medium Hide, about 12s."
local function BundleAdvice(bundle)
    if bundle.need == 0 then return L("TD_CRATE_HAVE", (GAM.ItemCost.BundleName(bundle))) end
    local text = L(bundle.source == "craft" and "TD_CRATE_CRAFT" or "TD_CRATE_BUY",
        (GAM.ItemCost.BundleName(bundle, bundle.need)), Money(bundle.spend))
    return bundle.own > 0 and text .. " " .. L("TD_CRATE_OWN", bundle.own) or text
end

local function AddCrates(steps)
    local crates = GAM.Crates.Held()
    if #crates == 0 then return end
    local title, parts = L("TD_CRATES", #crates), {}
    if #crates == 1 then
        local crate = crates[1]
        title = L("TD_CRATE", (GAM.Crates.ShortName(crate.itemID)))
        parts = { crate.best and BundleAdvice(crate.best) or L("TD_CRATE_NO_PRICE"), L("TD_CRATE_FAVOR", crate.favor) }
        if crate.held > 1 then parts[#parts + 1] = L("TD_CRATE_EACH", crate.held) end
        if crate.resale then parts[#parts + 1] = L("TD_CRATE_EMPTY", Money(crate.resale)) end
        steps[#steps + 1] = { kind = "crate", title = title, body = table.concat(parts, " "), tab = "crates" }
        return
    end
    for index = 1, math.min(NAMES_SHOWN, #crates) do
        local name, best = GAM.Crates.ShortName(crates[index].itemID), crates[index].best
        parts[index] = best and L("TD_CRATES_ONE", name, GAM.ItemCost.BundleName(best), GAM.ItemCost.BundleCost(best))
            or name .. ": " .. L("CR_NO_PRICE")
    end
    local body = table.concat(parts, "; ") .. (#crates > NAMES_SHOWN and L("TD_AND_MORE", #crates - NAMES_SHOWN) or "") .. "."
    steps[#steps + 1] = { kind = "crate", title = title, body = body, tab = "crates" }
end

local function AddWrits(steps)
    local writs = GAM.Writs.Held()
    if #writs == 0 then return end
    if #writs == 1 then
        local writ = writs[1]
        local parts = { writ.bundle.spend and BundleAdvice(writ.bundle) or L("TD_WRIT_NO_PRICE"), L("TD_WRIT_GIVES", writ.reputation) }
        if writ.resale then parts[#parts + 1] = L("TD_WRIT_SELL", Money(writ.resale)) end
        steps[#steps + 1] = { kind = "writ", title = L("TD_WRIT", (GAM.Writs.ItemName(writ))), body = table.concat(parts, " "),
            tab = "writs" }
        return
    end
    local parts = {}
    for index = 1, math.min(NAMES_SHOWN, #writs) do
        parts[index] = L("TD_WRITS_ONE", GAM.Writs.ItemName(writs[index]), GAM.ItemCost.BundleCost(writs[index].bundle))
    end
    local body = table.concat(parts, "; ") .. (#writs > NAMES_SHOWN and L("TD_AND_MORE", #writs - NAMES_SHOWN) or "") .. "."
    steps[#steps + 1] = { kind = "writ", title = L("TD_WRITS", #writs), body = body, tab = "writs" }
end

local function AddRestock(steps)
    for _, keep in ipairs(GAM.Restock.KeepShortages()) do
        local body = L("TD_KEEP_BODY", keep.owned, keep.want)
        if keep.queued > 0 then body = body .. " " .. L("TD_KEEP_QUEUED", keep.queued) end
        body = body .. (keep.blocked and (" " .. keep.blocked) or GoldNote(keep))
        steps[#steps + 1] = QueueStep("keep", keep, L("TD_KEEP", ItemName(keep.itemID)), body)
    end
    local since = ((GetServerTime and GetServerTime()) or Now()) - GAM.Stock.RATE_DAYS * 86400
    local _, stats, options = GAM.Restock.ItemResults(since)
    local analysis, records, batches = GAM.CraftHistoryAnalysis, GAM.Restock.BatchRecords(), {}
    for _, suggestion in ipairs(analysis.Suggestions(stats, options.marginWarn, math.huge)) do
        local restock = suggestion.verdict == "more" and GAM.Restock.FromSales(suggestion.stats.itemID, records)
        if restock and restock.crafts > 0 and not restock.blocked and not GAM.Restock.GetKeep(restock.strategyID)
            and GAM.Restock.CanCraft(restock.strategyID) then
            local strat = GAM.Importer.GetStratByID(restock.strategyID)
            local outputIDs = Today.OutputIDs(strat)
            -- With a cooldown, only the share that can be made now.
            local ready = GAM.BatchInfo.CraftsReady(strat.recipeID)
            local share = ready and math.min(1, ready / restock.crafts) or 1
            batches[#batches + 1] = { restock = restock, profit = (restock.profit or 0) * share,
                sound = outputIDs ~= nil and HasSoundPrices(strat, outputIDs) }
        end
    end
    -- The batch that earns the most now comes first, so it can be queued before others
    -- use up your gold; those with old or doubtful prices come after.
    table.sort(batches, function(a, b)
        if a.sound ~= b.sound then return a.sound end
        if a.profit ~= b.profit then return a.profit > b.profit end
        return a.restock.itemID < b.restock.itemID
    end)
    for index = 1, math.min(analysis.MAX_SUGGESTIONS, #batches) do
        local restock = batches[index].restock
        steps[#steps + 1] = QueueStep("more", restock, L("HT_S_MORE", ItemName(restock.itemID)),
            L("TD_MORE_BODY", restock.perDay, restock.owned) .. GoldNote(restock))
    end
end

local function AddBuying(steps, context)
    local list, fromVendor = {}, 0
    for _, entry in ipairs(GAM.CraftPlan.OpenBuys(context.queue)) do
        list[#list + 1] = { name = entry.name or ItemName(entry.itemID), qty = entry.quantity }
        if GAM.VendorPrices.ResolvePurchase(entry.itemID, entry.quantity) == "vendor" then fromVendor = fromVendor + 1 end
    end
    if #list == 0 then return end
    local cost, unpriced = GAM.CraftPlan.OpenBuysCost()
    local where = fromVendor == 0 and L("TD_BUY_AUCTION") or fromVendor == #list and L("TD_BUY_VENDOR") or L("TD_BUY_BOTH", fromVendor)
    local body = where .. " " .. L("TD_BUY_BODY", Money(cost))
    if #list > 1 then body = Names(list) .. ". " .. body end
    if unpriced > 0 then body = body .. " " .. L("TD_BUY_UNPRICED", unpriced) end
    local short = GAM.CraftPlan.GoldWarning()
    if short then body = body .. " " .. short end
    steps[#steps + 1] = { kind = "buy", tab = "shopping", body = body,
        title = #list == 1 and L("TD_BUY_ONE", list[1].qty, list[1].name) or L("TD_BUY", #list) }
end

-- A good craft worth making now: { craft, crafts to make, how it sells for you },
-- or nil when you have enough of it, it mostly expires, or its margin is so thin
-- that the Posting tab would warn about it.
local function PickFor(craft)
    local results = GAM.Stock.Results(craft.itemID)
    local level = GAM.Demand.Level(results)
    if level == "poor" then return nil end
    local crafts = WantedNow(craft)
    if crafts <= 0 then return nil end
    -- What sells is ranked by what all of it earns, so only by what can be made.
    local sells = level == "sells"
    local listedFor = sells and GAM.CraftPlan.CraftsListed(craft.strat, craft.strat.patchTag, crafts) or crafts
    if listedFor == 0 then return nil end
    Judge(craft, listedFor, GAM.Restock.SpareGold)   -- again only when the count changed since it was priced
    if EarnsTooLittle(craft.earnings) then return nil end
    return { craft = craft, crafts = crafts, results = results, sells = sells }
end

-- What you know sells first, by the profit on what you would sell of it; then
-- what you have not sold yet, by profit per craft.
local function Worth(pick)
    return pick.sells and pick.craft.total or pick.craft.earnings.perCraft
end

local function BetterPick(a, b)
    if a.sells ~= b.sells then return a.sells end
    local worthA, worthB = Worth(a), Worth(b)
    if worthA ~= worthB then return worthA > worthB end
    return tostring(a.craft.strat.id) < tostring(b.craft.strat.id)
end

-- How many of a pick your gold and today's prices allow (LimitCrafts) and what those earn,
-- worked out once; false when it is no good craft after all. Where so many would earn too
-- little it is the size it was judged at; marginWanted is then the count asked for.
local function Limited(pick, spareGold)
    if pick.limited ~= nil then return pick.limited end
    local craft = pick.craft
    local strat = craft.strat
    local function Limit(crafts)
        local out = GAM.Restock.LimitCrafts({ strategyID = strat.id, patchTag = strat.patchTag, crafts = crafts },
            craft.result, spareGold)
        out.earnings = out.crafts > 0 and not out.blocked and EarningsAt(strat, out.crafts, out.profit) or craft.earnings
        return out
    end
    local limited = Limit(pick.crafts)
    if not limited.blocked and EarnsTooLittle(limited.earnings) and limited.crafts > craft.judgedSize then
        limited = Limit(craft.judgedSize)
        limited.marginWanted = pick.crafts
    end
    pick.limited = not limited.blocked and not EarnsTooLittle(limited.earnings) and limited
    return pick.limited
end

-- "3 crafts make 6 items": a recipe can make several at a time.
local function MakesText(crafts, items)
    local whole = math.floor(items + 0.5)
    local made = whole == 1 and L("TD_ITEM_ONE") or L("TD_ITEMS", whole)
    if math.abs(items - whole) > 0.01 then made = L("TD_ITEMS_ABOUT", made) end
    return crafts == 1 and L("TD_CRAFT_MAKES", made) or L("TD_CRAFTS_MAKE", crafts, made)
end

local function PickStep(pick, spareGold)
    local craft, results = pick.craft, pick.results
    local strat = craft.strat
    local out = Limited(pick, spareGold)
    local body = L("TD_PICK_BODY", Money(out.earnings.perCraft), math.floor((out.earnings.roi or 0) + 0.5))
    if results.perDay then
        body = body .. " " .. L("TD_PICK_SELLS", results.perDay, GAM.Stock.Owned(craft.itemID).total)
        if GAM.CraftHistoryAnalysis.OftenExpires(results.sold, results.expired) then
            body = body .. " " .. L("TD_PICK_EXPIRES", results.expired, results.sold + results.expired)
        end
        body = body .. GoldNote(out)
    else
        local known = GAM.Demand.Describe(craft.itemID)
        if known then body = body .. " " .. known .. "." end
        body = body .. (out.crafts > 0
            and " " .. L("TD_PICK_TRY", MakesText(out.crafts, out.crafts * craft.result.outputs[1].expectedQtyRaw / craft.result.crafts))
            or GoldNote(out))
    end
    out.itemID = craft.itemID
    local step = QueueStep("pick", out, L("TD_PICK", strat.stratName), body)
    step.strategyID = strat.id   -- without crafts its button opens the details
    step.marginWanted = out.marginWanted
    return step
end

-- Items more of are already on the way: queued, or offered by a card above.
local function ItemsCovered(steps)
    local covered = {}
    for _, step in ipairs(steps) do if step.crafts and step.itemID then covered[step.itemID] = true end end
    for _, plan in ipairs(GAM.CraftPlan.GetData().plans) do
        local strat = GAM.Importer.GetStratByID(plan.strategyID)
        for _, itemID in ipairs(strat and Today.OutputIDs(strat) or {}) do covered[itemID] = true end
    end
    return covered
end

local function AddPicks(steps)
    local taken, picks = {}, {}
    for _, step in ipairs(steps) do if step.strategyID then taken[step.strategyID] = true end end
    for _, craft in ipairs(priced.crafts) do
        local id = craft.strat.id
        if not (taken[id] or IsQueued(id) or GAM.Restock.GetKeep(id)) then picks[#picks + 1] = PickFor(craft) end
    end
    if #picks == 0 then return end
    table.sort(picks, BetterPick)
    local spareGold = GAM.Restock.SpareGold()
    local added, picked = 0, ItemsCovered(steps)
    local function Add(pick)
        local itemID = pick.craft.itemID
        -- Two recipes can make the same item: suggest the better one.
        -- One that no longer earns, as when materials you had are used up, is left out.
        if picked[itemID] or not Limited(pick, spareGold) then return end
        added, picked[itemID] = added + 1, true
        steps[#steps + 1] = PickStep(pick, spareGold)
    end
    -- One place is for something new you can pay for: crafts that sell would
    -- otherwise leave no room to ever try one.
    local newPick
    for _, pick in ipairs(picks) do
        if not pick.sells and not picked[pick.craft.itemID] then
            local limited = Limited(pick, spareGold)
            if limited and limited.crafts > 0 then newPick = pick; break end
        end
    end
    local mostSelling = Today.MAX_PICKS - (newPick and 1 or 0)
    for _, pick in ipairs(picks) do
        if pick.sells and added < mostSelling then Add(pick) end
    end
    if newPick then Add(newPick) end
    for _, pick in ipairs(picks) do
        if added < Today.MAX_PICKS then Add(pick) end
    end
end

-- What another character's queue needs and this one can spare.
local function AddSending(steps)
    for index, wanted in ipairs(GAM.AltMail.Wanted()) do
        if index > Today.MAX_SENDS then break end
        local list = {}
        for _, item in ipairs(wanted.items) do list[#list + 1] = { name = ItemName(item.itemID), qty = item.qty } end
        steps[#steps + 1] = { kind = "send", title = L("TD_SEND", wanted.name), body = L("TD_SEND_BODY", Names(list)),
            tab = "sendmail", recipient = wanted.key }
    end
end

local function AddLearning(steps)
    local recipe = GAM.RecipesToLearn.Best()
    if not recipe then return end
    steps[#steps + 1] = { kind = "learn", tab = "learn", title = L("TD_LEARN", recipe.name),
        body = GAM.RecipesToLearn.HowText(recipe) .. " " .. (recipe.crafts
            and L(recipe.crafts == 1 and "TD_LEARN_ONE" or "TD_LEARN_BODY", Money(recipe.perCraft), recipe.crafts)
            or L("TD_LEARN_HAVE", Money(recipe.perCraft))) }
end

-- Only a character without a crafting profession has no step at all by now.
local function AddLeveling(steps)
    if #steps > 0 then return end
    steps[1] = { kind = "start", title = L("TD_CHOOSE"), body = L("TD_CHOOSE_BODY") }
end

-- Said under the scan card when no known recipe is worth crafting at recent
-- prices; nil when there is something to do or the scan card says why not.
function Today.EmptyText(steps)
    if priced.known == 0 or not HasRecentPrices() then return nil end
    for _, step in ipairs(steps) do
        if step.kind ~= "scan" and step.kind ~= "profession" then return nil end
    end
    return L("TD_EMPTY_NO_PROFIT", priced.known)
end

-- The list, in the order to work through it. One part failing is logged and
-- leaves the others.
function Today.Steps()
    PriceRecipes()
    local steps = {}
    local context = { posting = GAM.Posting.Rows(), queue = GAM.CraftPlan.Project() }
    for _, add in ipairs({ AddStart, AddMail, AddPosting, AddCrafting, AddCooldowns, AddCrates, AddWrits, AddRestock, AddBuying, AddSending, AddPicks, AddLearning, AddLeveling }) do
        GAM.Log.Try("Today list", add, steps, context)
    end
    return steps
end
