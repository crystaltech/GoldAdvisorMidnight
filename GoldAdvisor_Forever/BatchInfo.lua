-- GoldAdvisor_Forever/BatchInfo.lua
-- What a batch of crafts takes and earns at today's prices: its profit, the size
-- that earns the most, crafting time and bag slots. Suggested counts stop at that
-- size, Today ranks them by the profit and shows the rest in a card's tooltip.
-- Module: GAM.BatchInfo

local ADDON_NAME, GAM = ...
local BatchInfo = {}
GAM.BatchInfo = BatchInfo

local function Price(strategyID, patchTag, crafts)
    local strat = GAM.Importer.GetStratByID(strategyID)
    if not strat then return nil end
    return GAM.PricingFacade.CalculateForCrafts(strat, patchTag or strat.patchTag, crafts), strat
end

-- False when the plan crafts the material, or some of it, instead of buying it:
-- the result then charges what goes into it, not the material's own price.
local function IsBought(result, itemID)
    local choice = result.diagnostics.economicChoices[tostring(itemID)]
    return not choice or choice.source == "direct"
end

-- What the queued crafts of other strategies will use of what you hold: { [itemID] = units }.
local function HeldForOthers(strategyID)
    local others = {}
    for _, plan in ipairs(GAM.CraftPlan.GetData().plans) do
        if plan.strategyID ~= strategyID and not plan.paused then others[#others + 1] = plan end
    end
    return GAM.CraftPlanModel.Project(others, GAM.CraftPlan.Held).reserved
end

-- The result prices all of a material at the average for buying all of it. What is
-- already owned is not bought at the dear end: it counts at the price of a normal
-- sample, because the lowest listing alone can be bait. Returns how much less that is.
local function OwnedSaving(result, strategyID, patchTag)
    local saving, taken = 0, HeldForOthers(strategyID)
    for _, reagent in ipairs(result.recipeReagents) do
        local free = math.max(0, GAM.CraftPlan.Held(reagent.itemID) - (taken[reagent.itemID] or 0))
        local owned = math.min(free, reagent.required or 0)
        if owned > 0 and reagent.unitPrice and not reagent.excludeFromCost and IsBought(result, reagent.itemID) then
            local toBuy = reagent.required - owned
            local sample = math.min(reagent.required, GAM.C.MARKET_SAMPLE_UNITS)
            local priceOfOwned = GAM.Pricing.GetEffectivePrice(reagent.itemID, patchTag, sample)
            local priceOfRest = toBuy > 0 and GAM.Pricing.GetEffectivePrice(reagent.itemID, patchTag, toBuy) or 0
            if priceOfOwned and priceOfRest then
                saving = saving + reagent.required * reagent.unitPrice - owned * priceOfOwned - toBuy * priceOfRest
            end
        end
    end
    return saving
end

-- Priced for that many crafts: a big batch buys deeper into the listings.
function BatchInfo.Profit(strategyID, patchTag, crafts)
    local result, strat = Price(strategyID, patchTag, crafts)
    return result and result.profit and result.profit + OwnedSaving(result, strategyID, patchTag or strat.patchTag)
end

-- What that many crafts' materials are worth, owned ones included; nil without a price.
function BatchInfo.MaterialCost(strategyID, patchTag, crafts)
    local result, strat = Price(strategyID, patchTag, crafts)
    local cost = result and tonumber(result.requiredCostFull)
    return cost and cost - OwnedSaving(result, strategyID, patchTag or strat.patchTag)
end

-- How many of `crafts` more to make on top of `queued` ones, which use up the
-- cheapest materials first: about as many as earn the most. Second value: what
-- those crafts add, nil without a price.
local FINE_SIZES = 10
function BatchInfo.BestSize(strategyID, patchTag, crafts, queued)
    local function Added(more, before)
        local profit = BatchInfo.Profit(strategyID, patchTag, queued + more)
        return profit and profit - before
    end
    local before = queued == 0 and 0 or Added(0, 0)
    local first = before and Added(1, before)
    if not first then return crafts, nil end
    -- The first craft uses the cheapest materials: when it loses, so does every size.
    -- Sales are counted in whole coppers, which can hide up to one it earns.
    if queued == 0 and first <= -1 then return 1, first end
    local best, most = crafts, Added(crafts, before)
    if not most then return crafts, nil end
    -- As much for each craft as for the first one: nothing gets dearer.
    if first > 0 and most >= first * crafts then return crafts, most end
    -- On a tie the smaller size stays.
    local tried = { [crafts] = true }
    local function Try(more)
        if tried[more] then return end
        tried[more] = true
        local added = Added(more, before)
        if added and (added > most or added == most and more < best) then best, most = more, added end
    end
    local function TryBetween(low, high)
        for index = 0, FINE_SIZES do Try(math.floor(low + (high - low) * index / FINE_SIZES + 0.5)) end
    end
    -- With crafts queued none may be the best; otherwise at least one is suggested.
    local least = queued == 0 and 1 or 0
    -- Halving finds a small best size however many are asked for.
    local size = crafts
    while size > 1 do
        size = math.floor(size / 2)
        Try(size)
    end
    Try(least)
    if best == crafts then
        for _, share in ipairs({ 0.75, 0.9, 0.95 }) do Try(math.floor(crafts * share)) end
    end
    if best == crafts then return crafts, most end
    -- Closer and closer around the best so far.
    local width = best
    for _ = 1, 3 do
        TryBetween(math.max(least, best - width), math.min(crafts, best + width))
        width = width * 2 / FINE_SIZES
    end
    return best, most
end

local function SlotsFor(itemID, quantity)
    local stack = C_Item.GetItemMaxStackSizeByID(itemID)
    return stack and stack > 0 and math.ceil(quantity / stack) or nil
end

-- Everything the batch uses, as the Craft Queue would plan it with none of the
-- materials owned yet: what goes into the bags, and every craft, including
-- the materials it is cheaper to craft than to buy.
local function WholeBatch(strat, patchTag, result, crafts)
    local plan = GAM.Pricing.BuildCraftPlanSnapshot(strat, patchTag, result)
    plan.target = crafts
    return GAM.CraftPlanModel.Project({ plan }, function() return 0 end)
end

-- The recipes with a cooldown, by recipe ID: fixed data, so read once.
local cooldownRecipes
local function HasCooldown(recipeID)
    if not cooldownRecipes then
        cooldownRecipes = {}
        for _, strat in ipairs(GAM.Importer.GetAllStrats()) do
            if (strat.cooldownSec or 0) > 0 then cooldownRecipes[strat.recipeID] = true end
        end
    end
    return cooldownRecipes[recipeID] == true
end

-- How many crafts of a recipe can be made right now, or nil without a limit.
-- The game reports no limit for a cooldown that is ready; that is one craft.
function BatchInfo.CraftsReady(recipeID)
    return GAM.CooldownTracker.GetImmediateCraftCapacity(recipeID) or (HasCooldown(recipeID) and 1 or nil)
end

-- True when a cooldown stops the batch from being made in one go.
local function WaitsForCooldown(tasks)
    for _, task in ipairs(tasks) do
        local ready = BatchInfo.CraftsReady(task.node.recipeID)
        if ready and ready < task.crafts then return true end
    end
    return false
end

-- The game's cast time for each craft; the short pause between casts is not in it.
local function CraftSeconds(tasks)
    local seconds = 0
    for _, task in ipairs(tasks) do
        local spell = C_Spell.GetSpellInfo(task.node.recipeID)
        if not (spell and spell.castTime and spell.castTime > 0) then return nil end
        seconds = seconds + task.crafts * spell.castTime / 1000
    end
    return seconds
end

local function MaterialSlots(buys)
    local slots = 0
    for _, buy in ipairs(buys) do
        local needed = SlotsFor(buy.itemID, buy.quantity)
        if not needed then return nil end
        slots = slots + needed
    end
    return slots
end

-- When the oldest Auction House price behind the batch was scanned.
local function OldestPrice(itemID, buys)
    local cache = GAM:GetRealmCache()
    local oldest = cache[itemID] and cache[itemID].ts
    for _, buy in ipairs(buys) do
        local entry = not GAM.VendorPrices.GetPrice(buy.itemID) and cache[buy.itemID]
        if entry and entry.ts then oldest = math.min(oldest or entry.ts, entry.ts) end
    end
    return oldest
end

-- { profit, units, seconds, profitPerMinute, materialSlots, productSlots,
-- pricedAt, salesDays, waitsForCooldown, saleNote (why it counts on less than the lowest
-- listing) }, or nil without a price. The profit is
-- what the batch adds to the crafts of it already queued. What the game
-- or your sales cannot tell is nil, never guessed.
function BatchInfo.Describe(strategyID, patchTag, crafts)
    local result, strat = Price(strategyID, patchTag, crafts)
    local output = result and result.profit and result.outputs[1]
    if not output then return nil end
    patchTag = patchTag or strat.patchTag
    local batch = WholeBatch(strat, patchTag, result, crafts)
    local itemID = strat.outputs[1].itemIDs[1]
    local queued = GAM.Restock.QueuedUnits(strategyID, 1)
    local profit = BatchInfo.Profit(strategyID, patchTag, queued + crafts)
    if queued > 0 then profit = profit - BatchInfo.Profit(strategyID, patchTag, queued) end
    local info = { profit = profit, units = math.floor(output.expectedQtyRaw + 0.5) }
    info.waitsForCooldown = WaitsForCooldown(batch.tasks)
    info.seconds = not info.waitsForCooldown and CraftSeconds(batch.tasks) or nil
    info.profitPerMinute = info.seconds and info.profit / (info.seconds / 60)
    info.materialSlots = MaterialSlots(batch.buys)
    info.productSlots = SlotsFor(itemID, info.units)
    info.pricedAt = OldestPrice(itemID, batch.buys)
    info.saleNote = GAM.Pricing.ExpectedSaleNote(output)
    local perDay = GAM.Stock.SalesPerDay(itemID)
    info.salesDays = perDay and info.units / perDay
    return info
end
