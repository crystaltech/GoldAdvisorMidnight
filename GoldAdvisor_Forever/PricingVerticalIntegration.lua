-- GoldAdvisor_Forever/PricingVerticalIntegration.lua
-- Recursive producer graph, owned-inventory consumption, and VI display planning.
-- Module: GAM.PricingVerticalIntegration

local ADDON_NAME, GAM = ...
local function L(key, fallback, ...)
    local value = (GAM.L and GAM.L[key]) or fallback
    if select("#", ...) > 0 then return string.format(value, ...) end
    return value
end
local VerticalIntegration = {}
GAM.PricingVerticalIntegration = VerticalIntegration

function VerticalIntegration.Install(Pricing, deps)
    assert(type(Pricing) == "table", "Pricing facade is required")
    assert(type(deps) == "table", "PricingVerticalIntegration dependencies are required")
    local GetOpts = assert(deps.GetOpts, "GetOpts dependency is required")
    local GetPatchDB = assert(deps.GetPatchDB, "GetPatchDB dependency is required")
    local GetItemLabel = assert(deps.GetItemLabel, "GetItemLabel dependency is required")
    local GetActiveRecipeView = assert(deps.GetActiveRecipeView, "GetActiveRecipeView dependency is required")
    local GetInputRankPolicy = assert(deps.GetInputRankPolicy, "GetInputRankPolicy dependency is required")
    local PickItemID = assert(deps.PickItemID, "PickItemID dependency is required")
    local GetResolvedItemIDs = assert(deps.GetResolvedItemIDs, "GetResolvedItemIDs dependency is required")
    local GetOutputQualityForItem = assert(deps.GetOutputQualityForItem, "GetOutputQualityForItem dependency is required")
    local GetLowestOutputQuality = assert(deps.GetLowestOutputQuality, "GetLowestOutputQuality dependency is required")
    local GetHighestOutputQuality = assert(deps.GetHighestOutputQuality, "GetHighestOutputQuality dependency is required")
    local GetResolvedReagentItemIDs = assert(deps.GetResolvedReagentItemIDs, "GetResolvedReagentItemIDs dependency is required")
    local GetRequiredReagentAmountRaw = assert(deps.GetRequiredReagentAmountRaw, "GetRequiredReagentAmountRaw dependency is required")
    local QuantizeRequiredAmount = assert(deps.QuantizeRequiredAmount, "QuantizeRequiredAmount dependency is required")
    local BuildCalcContext = assert(deps.BuildCalcContext, "BuildCalcContext dependency is required")
    local BuildMergedReagentMap = assert(deps.BuildMergedReagentMap, "BuildMergedReagentMap dependency is required")
    local ResolveCheapestAlternative = assert(deps.ResolveCheapestAlternative, "ResolveCheapestAlternative dependency is required")
    local GetDirectEffectivePriceForItem = assert(deps.GetDirectEffectivePriceForItem, "GetDirectEffectivePriceForItem dependency is required")
    local ComputeOutputQuantity = assert(deps.ComputeOutputQuantity, "ComputeOutputQuantity dependency is required")
    local BuildProfileContext = assert(deps.BuildProfileContext, "BuildProfileContext dependency is required")
    local BuildRecipeView = assert(deps.BuildRecipeView, "BuildRecipeView dependency is required")
    local GetRecipeViewForVariantKey = assert(deps.GetRecipeViewForVariantKey, "GetRecipeViewForVariantKey dependency is required")
    local GetV2ExpectedOutputPerCraft = assert(deps.GetV2ExpectedOutputPerCraft, "GetV2ExpectedOutputPerCraft dependency is required")
    local Derivation = deps.Derivation or {}
    local PrepareOptimizedRecipeView
    local BuildEconomicReagentMetrics, BuildReagentMetrics, BuildDisplayReagentMetrics

local function ReadOwnedItemCount(itemID)
    local modernAPI = C_Item and C_Item.GetItemCount
    if type(modernAPI) == "function" then
        local ok, count = pcall(modernAPI, itemID, true, false, true, true)
        if ok and count ~= nil then
            return tonumber(count) or 0
        end
    end
    if type(GetItemCount) == "function" then
        local ok, count = pcall(GetItemCount, itemID, true, false, true)
        if ok and count ~= nil then
            return tonumber(count) or 0
        end
    end
    return 0
end

-- Bags and banks do not change within one repricing pass.
local function GetOwnedItemCount(itemID)
    if GAM.ItemInfoCache then return GAM.ItemInfoCache.OwnedCount(itemID, ReadOwnedItemCount) end
    return ReadOwnedItemCount(itemID)
end
Pricing.GetOwnedItemCount = GetOwnedItemCount

local function CountOwnedReagentItems(itemID, entryIDs)
    local userHave = 0
    if itemID then
        return GetOwnedItemCount(itemID)
    end
    if entryIDs and #entryIDs > 0 then
        for _, reagentID in ipairs(entryIDs) do
            userHave = userHave + GetOwnedItemCount(reagentID)
        end
    end
    return userHave
end

-- An execution plan can encounter the same intermediate through more than one
-- branch. Track what has already been assigned so bag/bank stock is consumed
-- once before the remaining demand is expanded into producer materials.
local function NewInventoryLedger()
    return { remainingByKey = {} }
end

local function ConsumeOwnedFromLedger(ledger, itemID, entryIDs, required)
    required = tonumber(required) or 0
    if not ledger or required <= 0 then return 0 end

    local key
    if itemID then
        key = "item:" .. tostring(itemID)
    elseif entryIDs and #entryIDs > 0 then
        local ids = {}
        for _, id in ipairs(entryIDs) do ids[#ids + 1] = tonumber(id) or id end
        table.sort(ids, function(a, b) return tostring(a) < tostring(b) end)
        key = "pool:" .. table.concat(ids, ",")
    end
    if not key then return 0 end

    local remaining = ledger.remainingByKey[key]
    if remaining == nil then
        remaining = CountOwnedReagentItems(itemID, entryIDs)
    end
    local consumed = math.min(required, math.max(0, tonumber(remaining) or 0))
    ledger.remainingByKey[key] = math.max(0, remaining - consumed)
    return consumed
end

local function GetCheapestAlternativeScanIDs(entry, ctx)
    if not (entry and entry.cheapestOf) then
        return nil
    end
    local seen = {}
    local scanIDs = {}
    for _, alt in ipairs(entry.cheapestOf) do
        local altIDs = alt.itemIDs
        if (not altIDs or #altIDs == 0) and alt.itemRef then
            altIDs = ctx.pdb.rankGroups[alt.itemRef] or {}
        end
        for _, altID in ipairs(altIDs or {}) do
            if not seen[altID] then
                seen[altID] = true
                scanIDs[#scanIDs + 1] = altID
            end
        end
    end
    return (#scanIDs > 0) and scanIDs or nil
end

local function MergeUniqueItemIDs(target, source)
    if not source or #source == 0 then
        return target
    end
    target = target or {}
    local seen = {}
    for _, itemID in ipairs(target) do
        seen[itemID] = true
    end
    for _, itemID in ipairs(source) do
        if itemID and not seen[itemID] then
            seen[itemID] = true
            target[#target + 1] = itemID
        end
    end
    return target
end

local function GetScaledStartingAmountForCrafts(active, crafts)
    local defaultCrafts = (active and active.defaultCrafts) or (active and active.defaultStartingAmount) or 1
    local defaultStartingAmount = (active and active.defaultStartingAmount) or defaultCrafts
    if defaultCrafts and defaultCrafts > 0 then
        return crafts * (defaultStartingAmount / defaultCrafts)
    end
    return crafts
end

local function AddGraphLeafEntry(leafMap, leafOrder, entry)
    local key = entry.key or entry.itemID or entry.name or tostring(#leafOrder + 1)
    local existing = leafMap[key]
    if existing then
        existing.qty = (existing.qty or 0) + (entry.qty or 0)
        existing.excludeFromCost = existing.excludeFromCost or entry.excludeFromCost
        existing.skipDerivation = existing.skipDerivation or entry.skipDerivation
        existing.scanItemIDs = MergeUniqueItemIDs(existing.scanItemIDs, entry.scanItemIDs)
        return
    end
    leafMap[key] = {
        itemID = entry.itemID,
        itemIDs = entry.itemIDs,
        name = entry.name,
        qty = entry.qty or 0,
        excludeFromCost = entry.excludeFromCost and true or false,
        skipDerivation = entry.skipDerivation and true or false,
        scanItemIDs = entry.scanItemIDs,
        crafted = entry.crafted and true or false,
    }
    leafOrder[#leafOrder + 1] = key
end

local function ResolveGraphNodeEntry(ctx, node, qtyForPricing)
    if not node then
        return nil
    end

    local inputPolicy = GetInputRankPolicy(ctx.strat)
    local displayName = GetItemLabel(node)
    local itemIDs = GetResolvedReagentItemIDs(node, ctx.pdb)
    local itemID = nil
    local scanItemIDs = nil
    local selectedAlternativeName = nil
    local selectedAlternativeItemID = nil

    if node.cheapestOf then
        local resolved = ResolveCheapestAlternative(node, ctx, qtyForPricing)
        scanItemIDs = GetCheapestAlternativeScanIDs(node, ctx)
        if resolved then
            itemIDs = resolved.itemIDs or itemIDs
            itemID = resolved.itemID
            displayName = resolved.name or displayName
            selectedAlternativeName = resolved.name
            selectedAlternativeItemID = resolved.itemID
        end
    end

    if not itemID then
        itemID = PickItemID(itemIDs, ctx.patchTag, inputPolicy)
    end

    return {
        itemID = itemID,
        itemIDs = itemIDs,
        name = displayName,
        scanItemIDs = scanItemIDs or (itemID and { itemID } or itemIDs),
        excludeFromCost = node.excludeFromCost and true or false,
        skipDerivation = node.skipDerivation and true or false,
        selectedAlternativeName = selectedAlternativeName,
        selectedAlternativeItemID = selectedAlternativeItemID,
        selectionMode = node.cheapestOf and "cheapest_pool" or nil,
    }
end

local function GetProducerCandidateResolvedOutputID(candidate, patchTag, requestedItemID)
    if not candidate or not candidate.stratID or not (GAM.Importer and GAM.Importer.GetStratByID) then
        return nil, nil, nil
    end

    local strat = GAM.Importer.GetStratByID(candidate.stratID)
    if not strat then
        return nil, nil, nil
    end

    local active = candidate.variantKey and GetRecipeViewForVariantKey(strat, candidate.variantKey) or BuildRecipeView(strat)
    local output = active and ((active.outputs and active.outputs[1]) or active.output) or nil
    if not output then
        return strat, active, nil
    end

    local outputPolicy = nil
    if candidate.variantKey == "lowest" or candidate.variantKey == "highest" then
        outputPolicy = candidate.variantKey
    end

    local outputItemIDs = GetResolvedItemIDs(output, patchTag)
    for _, outputItemID in ipairs(outputItemIDs or {}) do
        if tonumber(outputItemID) == tonumber(requestedItemID) then
            return strat, active, outputItemID
        end
    end
    return strat, active, PickItemID(outputItemIDs, patchTag, outputPolicy)
end

local function GetExpectedOutputPerCraft(strat, active, opts)
    if not strat or not active then
        return nil
    end
    local output = (active.outputs and active.outputs[1]) or active.output
    if not output then
        return nil
    end
    local profile = BuildProfileContext(strat, opts or GetOpts())
    local qtyRaw = ComputeOutputQuantity(
        output, strat, profile.profileDef, profile.statDenom, profile.statMCp, profile.statMCm_tot, 1, 1)
    return qtyRaw
end

-- Salvage strategies whose output rank follows skill, which rank 2 materials
-- raise: milling, prospecting and recycling (match_input in the catalog) and
-- Midnight Crushing (gem and stone ranks both add skill).
local SALVAGE_SKILL_RECIPES = { [1231132] = true }

local function IsSalvageSkillStrategy(strat)
    return strat.outputQualityMode == "match_input" or SALVAGE_SKILL_RECIPES[tonumber(strat.recipeID)] == true
end

-- The rank-mix optimizer cannot score salvage (the item goes in the salvage
-- slot), so the rank comes from this character's skill, else a saved one.
-- Unknown skill prices rank 1: never a rank the crafter may not reach.
local function PrepareSalvageView(ctx, strat, active)
    local output = (active.outputs and active.outputs[1]) or active.output
    local topQuality = GetHighestOutputQuality(output, ctx.patchTag, strat.recipeID)
    if not topQuality or topQuality <= 1 then
        return active
    end
    local policy = GetInputRankPolicy(strat)
    local optimizer = GAM.ReagentMixOptimizer
    local reach, source, crafter
    if optimizer and type(optimizer.SalvageReach) == "function" then
        reach, source, crafter = optimizer.SalvageReach(
            strat.recipeID, policy == "highest" or policy == "optimal", topQuality)
    end
    if not reach then
        return active, nil, "salvage-skill-unknown", topQuality, 1
    end
    if source == "saved" then
        return active, nil, "saved-crafter-reach", topQuality, reach, crafter
    end
    return active, nil, "salvage-skill", topQuality, reach
end

PrepareOptimizedRecipeView = function(ctx, strat, active, crafts, targetOutputItemID)
    if ctx and strat and active and IsSalvageSkillStrategy(strat) then
        return PrepareSalvageView(ctx, strat, active)
    end
    local policy = strat and GetInputRankPolicy(strat)
    if not ctx or not strat or not active or (policy ~= "optimal" and policy ~= "highest") then
        return active
    end
    -- One output item (Refine makes rank 2; each Shatter variant makes one
    -- rank): no rank to reach, and a reach would only mislabel the output.
    local fixedOutput = (active.outputs and active.outputs[1]) or active.output
    if fixedOutput and type(fixedOutput.itemIDs) == "table" and #fixedOutput.itemIDs == 1 then
        return active
    end

    local output = (active.outputs and active.outputs[1]) or active.output
    local targetQuality = GetOutputQualityForItem(targetOutputItemID, strat.recipeID)
        or GetHighestOutputQuality(output, ctx.patchTag, strat.recipeID)
    if not targetQuality or targetQuality <= 0 then
        return active
    end
    local fallbackQuality = GetLowestOutputQuality(output, ctx.patchTag, strat.recipeID)

    local optimizer = GAM.ReagentMixOptimizer
    if not optimizer or type(optimizer.BuildLivePlan) ~= "function" then
        return active, nil, "optimizer-unavailable", targetQuality, fallbackQuality
    end

    local function BuildPlan()
        return optimizer.BuildLivePlan({
            recipeID = strat.recipeID,
            targetQuality = targetQuality,
            crafts = crafts,
            recipeView = active,
            highestOnly = policy == "highest",
            -- Each rank at the cheaper of its own Auction House price and its
            -- crafted cost. The crafted cost (intermediates on) is the same
            -- for every rank of an ink or pigment, so on its own it priced
            -- rank 1 inks like rank 2 and the mix used rank 2 for a rank 1
            -- output. This only chooses the mix; its cost is worked out later.
            priceGetter = function(itemID, quantity)
                local item = { itemIDs = { itemID }, rankPolicyOverride = "highest" }
                local derived, derivedStale = Pricing.GetEffectivePriceForItem(item, ctx.patchTag, quantity)
                local direct, directStale = GetDirectEffectivePriceForItem(item, ctx.patchTag, quantity)
                derived, direct = tonumber(derived), tonumber(direct)
                if direct and (not derived or direct < derived) then return direct, directStale end
                return derived, derivedStale
            end,
        })
    end
    -- An intermediate (an ink, a pigment) is planned again inside every
    -- strategy that uses it, each pricing every material mix. The same
    -- recipe, materials and craft count give the same plan within a frame.
    local plan, reason, diagnostic
    if GAM.ItemInfoCache then
        local opts = GetOpts()
        local sig = { tostring(strat.recipeID), tostring(targetQuality), tostring(crafts), policy,
            tostring(ctx.patchTag), tostring(opts.pigmentCostSource), tostring(opts.ingotCostSource),
            tostring(opts.boltCostSource) }
        for _, reagent in ipairs(active.reagents or {}) do
            sig[#sig + 1] = table.concat(reagent.itemIDs or {}, ",")
            for _, alternative in ipairs(reagent.cheapestOf or {}) do
                sig[#sig + 1] = "/" .. table.concat(alternative.itemIDs or {}, ",")
            end
        end
        plan, reason, diagnostic = GAM.ItemInfoCache.ThisFrame("rankMixPlan", table.concat(sig, ";"), BuildPlan)
    else
        plan, reason, diagnostic = BuildPlan()
    end
    local knows = type(optimizer.KnowsRecipe) == "function" and optimizer.KnowsRecipe(strat.recipeID)
    if plan and knows and type(optimizer.SaveReach) == "function" then
        optimizer.SaveReach(strat.recipeID, plan.highestReachableQuality, plan)
    end
    -- A recipe this character does not know: use the rank its crafter saved,
    -- with the mix it verified (else the policy's materials; no cheaper mix
    -- can be verified from here).
    if knows ~= true and type(optimizer.SavedReach) == "function" then
        local saved, crafter, _, mix = optimizer.SavedReach(strat.recipeID)
        if saved and (knows == false or not plan) then
            local reach = math.max(1, math.min(targetQuality, saved))
            local savedPlan = mix and { rows = mix, verifiedQuality = reach, saved = true } or nil
            local applied = savedPlan and optimizer.ApplyPlan(active, savedPlan)
            return applied or active, applied and savedPlan or nil, "saved-crafter-reach", targetQuality,
                reach, crafter
        end
        if knows == false and not plan then
            return active, nil, "recipe-not-known-here", targetQuality, fallbackQuality
        end
    end
    if not plan then
        local reachableQuality = diagnostic and tonumber(diagnostic.reachableQuality) or nil
        return active, nil, reason or "rank-mix-unavailable", targetQuality,
            reachableQuality or fallbackQuality
    end

    local optimized, applyReason = optimizer.ApplyPlan(active, plan)
    if not optimized then
        return active, nil, applyReason or "rank-mix-apply-failed", targetQuality,
            tonumber(plan.verifiedQuality)
    end
    return optimized, plan, reason, targetQuality, tonumber(plan.verifiedQuality)
end

local function GetPlannerExpectedOutputPerCraft(ctx, producer)
    local choice = ctx and ctx.v2EconomicChoices and ctx.v2EconomicChoices[tostring(producer.outputItemID)]
    if choice and choice.producerFormula then
        return choice.producerFormula.expectedYieldPerCraft, choice.producerFormula
    end
    if ctx and ctx.v2ExecutionPlan and GetV2ExpectedOutputPerCraft then
        return GetV2ExpectedOutputPerCraft(producer.strat, producer.active, ctx)
    end
    return GetExpectedOutputPerCraft(producer.strat, producer.active, ctx and ctx.opts)
end

-- Display yield per queued recipe execution, excluding extra attempts from
-- Resourcefulness (the economic planner also exposes yield per material pool).
local function GetExecutionOutputPerCraft(ctx, strat, active, outputItemID)
    local choice = ctx and ctx.v2EconomicChoices and ctx.v2EconomicChoices[tostring(outputItemID)]
    if choice and choice.producerFormula then return choice.producerFormula.expectedYieldPerActualCraft end
    local output, formula = GetV2ExpectedOutputPerCraft(strat, active, ctx)
    return formula and formula.expectedYieldPerActualCraft or output
end

local function FindProducerMatch(ctx, itemID, state)
    if not ctx.chainActive or not itemID or not (GAM.Importer and GAM.Importer.GetProducerCandidates) then
        return nil
    end

    local candidates = GAM.Importer.GetProducerCandidates(itemID, ctx.patchTag)
    local orderedCandidates = {}
    local preferredVariantKey = nil
    local getStratByID = GAM.Importer and GAM.Importer.GetStratByID

    -- Ranked recipe variants commonly expose the complete output ID pool on
    -- every variant. The output ID alone therefore cannot distinguish the
    -- lowest producer from the highest producer. Prefer the variant that
    -- actually owns the requested output rank; fall back to the current input
    -- policy when the client has not resolved output quality yet.
    for _, candidate in ipairs(candidates or {}) do
        local candidateStrat = candidate and candidate.stratID
            and type(getStratByID) == "function"
            and getStratByID(candidate.stratID)
            or nil
        local requestedQuality = candidateStrat
            and GetOutputQualityForItem(itemID, candidateStrat.recipeID)
            or nil
        if requestedQuality then
            preferredVariantKey = requestedQuality >= 2 and "highest" or "lowest"
            break
        end
    end
    if not preferredVariantKey then
        local inputPolicy = GetInputRankPolicy(ctx.strat)
        preferredVariantKey = (inputPolicy == "highest" or inputPolicy == "optimal")
            and "highest" or "lowest"
    end

    for index, candidate in ipairs(candidates or {}) do
        orderedCandidates[#orderedCandidates + 1] = {
            candidate = candidate,
            index = index,
            priority = candidate and candidate.variantKey == preferredVariantKey and 0
                or (candidate and candidate.variantKey == nil and 1 or 2),
        }
    end
    table.sort(orderedCandidates, function(a, b)
        if a.priority == b.priority then return a.index < b.index end
        return a.priority < b.priority
    end)

    for _, ordered in ipairs(orderedCandidates) do
        local candidate = ordered.candidate
        local strat, active, candidateOutputID = GetProducerCandidateResolvedOutputID(
            candidate, ctx.patchTag, itemID)
        if strat
                and Derivation.CanVerticallyIntegrate(ctx.strat, strat)
                and active
                and candidateOutputID == itemID
                and type(active.outputs) == "table"
                and #active.outputs == 1 then
            local key = tostring(candidate.stratID) .. "::" .. tostring(candidate.variantKey or "base")
            if not (state.activeProducerKeys and state.activeProducerKeys[key]) then
                local craftCapacity, capacityReason = nil, nil
                local tracker = GAM.CooldownTracker
                if tracker and type(tracker.GetImmediateCraftCapacity) == "function" then
                    -- Every reagent of every chained strategy asks; charges
                    -- only change between frames, so share one answer.
                    local function Read() return tracker.GetImmediateCraftCapacity(strat.recipeID) end
                    if GAM.ItemInfoCache then
                        craftCapacity, capacityReason = GAM.ItemInfoCache.ThisFrame(
                            "craftCapacity", tonumber(strat.recipeID), Read)
                    else
                        craftCapacity, capacityReason = Read()
                    end
                end
                if craftCapacity == nil or craftCapacity > 0 then
                    return {
                        key = key,
                        strat = strat,
                        active = active,
                        outputItemID = candidateOutputID,
                        craftCapacity = craftCapacity,
                        craftCapacityReason = capacityReason,
                    }
                end
                -- Try another producer, if one exists. A depleted charged or
                -- actively cooling recipe cannot satisfy this dependency now.
            end
        end
    end

    return nil
end

local function TakeProducerCraftCapacity(state, producer, wantedCrafts)
    wantedCrafts = math.max(0, tonumber(wantedCrafts) or 0)
    local capacity = producer and tonumber(producer.craftCapacity) or nil
    if capacity == nil then return wantedCrafts end
    state.producerCraftsRemaining = state.producerCraftsRemaining or {}
    local key = tostring(producer.key or producer.strat and producer.strat.recipeID or "producer")
    local remaining = state.producerCraftsRemaining[key]
    if remaining == nil then remaining = math.max(0, capacity) end
    local granted = math.min(wantedCrafts, remaining)
    state.producerCraftsRemaining[key] = math.max(0, remaining - granted)
    return granted
end

local function BuildGraphLeafPlan(ctx, mode)
    local leafMap = {}
    local leafOrder = {}
    local state = {
        activeProducerKeys = {},
        inventoryLedger = mode == "execution" and NewInventoryLedger() or nil,
        producerCraftsRemaining = {},
        craftSteps = {},
    }
    local rootOrder, rootMap = BuildMergedReagentMap(ctx, "none")

    local function AddResolvedLeaf(resolvedEntry, qty)
        if not resolvedEntry or not qty or qty <= 0 then
            return
        end
        AddGraphLeafEntry(leafMap, leafOrder, {
            itemID = resolvedEntry.itemID,
            itemIDs = resolvedEntry.itemIDs,
            name = resolvedEntry.name,
            qty = qty,
            excludeFromCost = resolvedEntry.excludeFromCost,
            skipDerivation = resolvedEntry.skipDerivation,
            scanItemIDs = resolvedEntry.scanItemIDs,
        })
    end

    local function ExpandNode(node, requiredQty, depth)
        if not node or not requiredQty or requiredQty <= 0 or depth > 12 then
            return
        end

        local qtyForPricing = math.max(1, QuantizeRequiredAmount(requiredQty, "nearest"))
        local resolvedEntry = ResolveGraphNodeEntry(ctx, node, qtyForPricing)
        if not resolvedEntry then
            return
        end

        if resolvedEntry.excludeFromCost then
            if mode == "execution" and depth == 0 then
                AddResolvedLeaf(resolvedEntry, requiredQty)
            end
            return
        end

        if resolvedEntry.skipDerivation or not ctx.chainActive then
            AddResolvedLeaf(resolvedEntry, requiredQty)
            return
        end

        -- V2 records whether buying the intermediate or crafting it was the
        -- selected economic path. Execution rows must follow that same choice;
        -- otherwise the visible shopping plan can disagree with the totals.
        local economicChoice = mode == "execution"
            and ctx.v2EconomicChoices
            and resolvedEntry.itemID
            and ctx.v2EconomicChoices[tostring(resolvedEntry.itemID)]
            or nil
        if mode == "execution"
                and not Derivation.ShouldExpandDisplayIntermediate(mode, economicChoice) then
            AddResolvedLeaf(resolvedEntry, requiredQty)
            return
        end

        local producer = FindProducerMatch(ctx, resolvedEntry.itemID, state)
        if not producer then
            AddResolvedLeaf(resolvedEntry, requiredQty)
            return
        end

        local expectedOutputPerCraft = GetPlannerExpectedOutputPerCraft(ctx, producer)
        if not expectedOutputPerCraft or expectedOutputPerCraft <= 0 then
            AddResolvedLeaf(resolvedEntry, requiredQty)
            return
        end

        local requiredToProduce = requiredQty
        if mode == "execution" then
            local ownedUsed = ConsumeOwnedFromLedger(
                state.inventoryLedger,
                resolvedEntry.itemID,
                resolvedEntry.itemIDs,
                requiredQty)
            -- Owned intermediates stay visible (need 0) instead of vanishing
            -- when they cover the recipe; they are still part of its cost.
            if ownedUsed > 0 then AddResolvedLeaf(resolvedEntry, ownedUsed) end
            requiredToProduce = math.max(0, requiredQty - ownedUsed)
        end
        if requiredToProduce <= 0 then
            return
        end

        local craftsNeeded = requiredToProduce / expectedOutputPerCraft
        if mode == "execution" then
            craftsNeeded = QuantizeRequiredAmount(craftsNeeded, "ceil")
        end
        if not craftsNeeded or craftsNeeded <= 0 then
            return
        end

        local craftsToProduce = TakeProducerCraftCapacity(state, producer, craftsNeeded)
        local producibleQty = craftsToProduce * expectedOutputPerCraft
        local unmetQty = math.max(0, requiredToProduce - producibleQty)
        if unmetQty > 1e-9 then
            AddResolvedLeaf(resolvedEntry, unmetQty)
        end
        if craftsToProduce <= 0 then return end
        if mode == "execution" then
            -- Every recipe input stays visible: the crafted intermediate is shown
            -- (need 0, not priced) ahead of the materials used to craft it.
            AddGraphLeafEntry(leafMap, leafOrder, {
                key = "crafted:" .. tostring(resolvedEntry.itemID or resolvedEntry.name),
                crafted = true,
                itemID = resolvedEntry.itemID,
                itemIDs = resolvedEntry.itemIDs,
                name = resolvedEntry.name,
                qty = math.min(requiredToProduce, producibleQty),
            })
        end

        local optimizedActive = PrepareOptimizedRecipeView(
            ctx, producer.strat, producer.active, craftsToProduce, producer.outputItemID)
        producer.active = optimizedActive or producer.active

        local scaledStartingAmt = GetScaledStartingAmountForCrafts(producer.active, craftsToProduce)
        local craftStep = {
            recipeID = tonumber(producer.strat.recipeID),
            producerStratID = producer.strat.id,
            producerStratName = producer.strat.stratName,
            craftsToProduce = math.floor(craftsToProduce + 1e-9),
            craftsExecution = math.floor(craftsToProduce + 1e-9),
            expectedOutputPerCraft = GetExecutionOutputPerCraft(ctx, producer.strat, producer.active, producer.outputItemID),
            outputItemID = producer.outputItemID,
            variantKey = producer.key,
            reagents = {},
        }
        state.activeProducerKeys[producer.key] = true
        for _, reagent in ipairs(producer.active.reagents or {}) do
            -- Only expand inputs for the crafts the live cooldown capacity
            -- actually granted. Passing craftsNeeded here made qtyPerCraft
            -- reagents retain the uncapped producer demand while the unmet
            -- intermediate was also added as an AH purchase.
            local childQty = GetRequiredReagentAmountRaw(
                reagent, scaledStartingAmt, craftsToProduce)
            craftStep.reagents[#craftStep.reagents + 1] = {
                itemID = reagent.itemIDs and reagent.itemIDs[1],
                itemIDs = reagent.itemIDs,
                quantity = tonumber(reagent.quantityPerCraft or reagent.qtyPerCraft) or 0,
                quantityTotal = childQty,
                name = reagent.name,
            }
            ExpandNode(reagent, childQty, depth + 1)
        end
        state.activeProducerKeys[producer.key] = nil
        -- Postorder is the only safe queue order for a dependency chain.
        state.craftSteps[#state.craftSteps + 1] = craftStep
    end

    for _, key in ipairs(rootOrder) do
        local rootEntry = rootMap[key]
        ExpandNode(rootEntry, rootEntry.qty or 0, 0)
    end

    return {
        leafMap = leafMap,
        leafOrder = leafOrder,
        craftSteps = state.craftSteps,
    }
end

-- Return every leaf material needed to price the selected strategy's available
-- same-profession craft chain.  The normal strategy scan already includes the
-- direct reagent, but V2 cannot compare direct-versus-crafted cost unless the
-- producer's underlying materials have prices as well.
-- A persistent crafting snapshot uses base recipe quantities, never economic
-- proc multipliers. Capture producers even when inventory currently covers them:
-- another queued plan may reserve that inventory before this one is executed.
function Pricing.BuildCraftPlanSnapshot(strat, patchTag, result)
    local opts = GetOpts()
    patchTag = patchTag or GAM.C.DEFAULT_PATCH
    local economicChoices = result and (result.economicChoices
        or (result.diagnostics and result.diagnostics.economicChoices)) or {}
    local crafts = math.floor(tonumber(result and result.crafts) or 0)
    if crafts < 1 then error(L("WF_STARTING_CRAFT_REQUIRED", "Set at least one starting craft before adding this strategy.")) end
    local nodes, visiting = {}, {}
    local usages = result and (result.statUsages or (result.diagnostics and result.diagnostics.statUsages)) or {}
    local usageByStrategy = {}
    for _, usage in ipairs(usages) do usageByStrategy[usage.stratID] = usage end
    local function Build(source, active, outputID, depth, batchCrafts, selectedChoice)
        if depth > 12 then error(L("WF_DEPENDENCY_DEPTH", "Craft plan dependency depth exceeded.")) end
        local key = tostring(source.id) .. ":" .. tostring(outputID or "final")
        if visiting[key] then error(L("WF_CIRCULAR_PLAN", "Craft plan has a circular dependency.")) end
        if nodes[key] then return key end
        if not tonumber(source.recipeID) then error(L("WF_MISSING_RECIPE_ID", "No recipe ID for %s", tostring(source.stratName))) end
        visiting[key] = true
        local ctx = BuildCalcContext(source, active, patchTag, 1, opts,
            GetPatchDB(patchTag), opts.ahCut or GAM.C.AH_CUT)
        ctx.v2ExecutionPlan, ctx.v2StatResolutions = true, {}
        local savedMix = depth == 0 and result and (result.rankMixPlan
            or (result.diagnostics and result.diagnostics.rankMixPlan)) or nil
        if selectedChoice and selectedChoice.producerRecipeView then
            active = selectedChoice.producerRecipeView
        elseif savedMix and GAM.ReagentMixOptimizer then
            local optimized, reason = GAM.ReagentMixOptimizer.ApplyPlan(active, savedMix)
            if not optimized then error(L("WF_MIX_NOT_PRESERVED", "Cannot preserve calculated reagent mix: %s", tostring(reason))) end
            active = optimized
        else
            active = PrepareOptimizedRecipeView(ctx, source, active, batchCrafts, outputID) or active
        end
        local node = { key = key, recipeID = source.recipeID, name = source.stratName,
            profession = source.profession, reagents = {}, outputs = {},
            outputItemID = outputID, baseYield = 0, gearMode = "current", station = source.station }
        local usage = depth == 0 and result and (result.formula or (result.diagnostics and result.diagnostics.formula))
            or (selectedChoice and selectedChoice.producerFormula) or usageByStrategy[source.id]
        if usage then
            node.gearMode = usage.gearModeResolved or "current"
            node.gearRequirement = usage.gearRequirement and GAM.CraftingStatsCache
                and GAM.CraftingStatsCache.CopySerializableTable(usage.gearRequirement)
            node.gearStatValidity = usage.gearStatValidity
            node.statProfileKey = usage.profileKey
            -- Forever: fixed-yield recipes have no stats to verify at craft time.
            if usage.mcPercent or usage.resPercent or usage.mcExtra or usage.resExtra then
                node.plannedStats = { multiPercent = usage.mcPercent and usage.mcPercent * 100,
                    resPercent = usage.resPercent and usage.resPercent * 100,
                    multiExtra = usage.mcExtra, resExtra = usage.resExtra, nodeHash = usage.nodeHash,
                    crafterUID = usage.crafterUID }
            end
            -- Expected output per base output, so the queue's break-even for
            -- this step counts procs like the Details tab does.
            node.yieldMultiplier = tonumber(usage.yieldMultiplier)
        end
        if selectedChoice and tonumber(selectedChoice.craftCapacity) then
            node.craftLimit = math.max(0, math.floor(selectedChoice.craftCapacity))
        end
        for _, output in ipairs(active.outputs or {}) do
            local ids = GetResolvedItemIDs(output, patchTag)
            for _, id in ipairs(ids or {}) do node.outputs[#node.outputs + 1] = id end
        end
        local output = active.outputs and active.outputs[1]
        if #(active.outputs or {}) == 1 then
            node.outputItemID = outputID or PickItemID(GetResolvedItemIDs(output, patchTag), patchTag, GetInputRankPolicy(source))
            node.baseYield = math.floor(tonumber(output.baseYieldPerCraft) or 0)
            -- Salvage schematics report a placeholder quantity, not the yield
            -- (CraftPlan ignores it for the same reason), so keep the data yield.
            local recipeInfo = C_TradeSkillUI and C_TradeSkillUI.GetRecipeInfo
                and select(2, pcall(C_TradeSkillUI.GetRecipeInfo, source.recipeID))
            local isSalvage = type(recipeInfo) == "table" and recipeInfo.isSalvageRecipe
            if not isSalvage and C_TradeSkillUI and C_TradeSkillUI.GetRecipeSchematic then
                local ok, schematic = pcall(C_TradeSkillUI.GetRecipeSchematic, source.recipeID, false)
                if ok and schematic and tonumber(schematic.quantityMin) then
                    node.baseYield = math.min(node.baseYield, math.max(0, math.floor(schematic.quantityMin)))
                end
            end
        end
        node.targetQuality = node.outputItemID and GetOutputQualityForItem(node.outputItemID, source.recipeID) or nil
        nodes[key] = node
        local scaled = GetScaledStartingAmountForCrafts(active, 1)
        for _, reagent in ipairs(active.reagents or {}) do
            local quantity = GetRequiredReagentAmountRaw(reagent, scaled, 1)
            if quantity and quantity > 0 then
                local resolved = ResolveGraphNodeEntry(ctx, reagent, quantity * batchCrafts)
                if not (resolved and resolved.itemID) then error(L("WF_UNRESOLVED_REAGENT", "Unresolved reagent for %s", node.name)) end
                if math.abs(quantity - math.floor(quantity + 0.5)) > 1e-7 then
                    error(L("WF_WHOLE_REAGENT_REQUIRED", "Recipe needs a verified whole-craft reagent quantity: %s", node.name))
                end
                local row = { itemID = resolved.itemID, quantity = math.floor(quantity + 0.5), name = resolved.name }
                local economicChoice = economicChoices[tostring(row.itemID)] or economicChoices[row.itemID]
                -- Persist the selected purchase as a terminal reagent. Otherwise
                -- the saved queue replaces a cheaper AH input with its producer.
                if ctx.chainActive and not resolved.skipDerivation and not resolved.excludeFromCost
                        and Derivation.ShouldExpandDisplayIntermediate("execution", economicChoice) then
                    local producer = FindProducerMatch(ctx, row.itemID, { activeProducerKeys = {} })
                    local producerOutput = producer and producer.active.outputs and producer.active.outputs[1]
                    -- Random multi-output recipes cannot promise a specific item.
                    if producer and producerOutput and (tonumber(producerOutput.baseYieldPerCraft) or 0) >= 1 then
                        local producerCrafts = economicChoice and tonumber(economicChoice.craftsPlanned)
                            or math.ceil(quantity * batchCrafts / producerOutput.baseYieldPerCraft)
                        row.producer = Build(producer.strat, producer.active, row.itemID, depth + 1,
                            math.max(1, producerCrafts), economicChoice)
                    end
                end
                node.reagents[#node.reagents + 1] = row
            end
        end
        visiting[key] = nil
        return key
    end
    local rootOutput = result and ((result.outputs and result.outputs[1]) or result.output)
    local root = Build(strat, GetActiveRecipeView(strat), rootOutput and rootOutput.itemID, 0, crafts)
    return { name = strat.stratName, strategyID = strat.id, patchTag = patchTag,
        root = root, nodes = nodes, target = crafts, completed = 0,
        breakEven = result.breakEvenSell, breakEvenCut = result.breakEvenSell and GAM.Market.GetCut() or nil,
        outputs = {}, history = {},
        vi = GAM.IsVerticalIntegrationEnabled(opts),
        rankPolicy = opts.rankPolicy }
end

function Pricing.GetVerticalIntegrationScanItems(strat, patchTag)
    if not strat then return {} end

    patchTag = patchTag or GAM.C.DEFAULT_PATCH
    local opts = GetOpts()
    local active = GetActiveRecipeView(strat)
    if not active then return {} end

    local ctx = BuildCalcContext(
        strat,
        active,
        patchTag,
        1,
        opts,
        GetPatchDB(patchTag),
        opts.ahCut or GAM.C.AH_CUT)
    if not ctx.chainActive then return {} end

    ctx.v2ExecutionPlan = true
    ctx.v2StatResolutions = {}

    local plan = BuildGraphLeafPlan(ctx, "economic")
    local items = {}
    for _, key in ipairs(plan.leafOrder or {}) do
        local leaf = plan.leafMap[key]
        if leaf and not leaf.excludeFromCost then
            items[#items + 1] = {
                itemIDs = leaf.scanItemIDs or leaf.itemIDs or (leaf.itemID and { leaf.itemID }) or {},
                name = leaf.name,
            }
        end
    end
    return items
end

-- What buying `quantity` takes from your bags: a vendor's packs are sold whole.
function Pricing.CostToBuy(itemID, quantity, unitPrice)
    if quantity == 0 then return 0 end
    if not unitPrice then return nil end
    local _, vendorPrice, _, vendorTotal = GAM.VendorPrices.ResolvePurchase(itemID, quantity)
    return vendorTotal and vendorPrice == unitPrice and vendorTotal or quantity * unitPrice
end

local function BuildGraphLeafMetrics(ctx, mode)
    local plan = BuildGraphLeafPlan(ctx, mode)
    local results = {}
    local totalCostToBuy = 0
    local totalCostRequired = 0
    local hasStale = false
    local missingPrices = {}
    local quantityMode = (mode == "economic") and "none" or "nearest"
    local inputPolicy = GetInputRankPolicy(ctx.strat)

    for _, key in ipairs(plan.leafOrder or {}) do
        local entry = plan.leafMap[key]
        local requiredRaw = tonumber(entry and entry.qty) or 0
        local required = QuantizeRequiredAmount(requiredRaw, quantityMode)
        local itemID = entry and entry.itemID or nil
        local itemIDs = (entry and entry.itemIDs) or (itemID and { itemID }) or {}
        if entry and entry.crafted then
            -- Crafted intermediate: its cost is carried by the materials below it.
            results[#results + 1] = {
                name = entry.name, itemID = itemID, sourceItemIDs = itemIDs,
                scanItemIDs = itemID and { itemID } or itemIDs,
                required = required, requiredRaw = requiredRaw, have = 0, needToBuy = 0,
                totalCost = 0, totalCostFull = 0, crafted = true,
                sourceNote = (GAM.L and GAM.L["UI_CRAFTED"]) or "crafted",
            }
        else
            -- Producer expansion has already decided which nodes are crafted and
            -- which are terminal purchases.  Price every terminal row directly;
            -- applying legacy derivation here can label a row as an intermediate
            -- AH purchase while attaching its raw-material craft cost.
            local price, stale = GetDirectEffectivePriceForItem({
                itemIDs = itemID and { itemID } or itemIDs,
                name = entry and entry.name or nil,
                rankPolicyOverride = inputPolicy,
            }, ctx.patchTag, (mode == "economic") and requiredRaw or required)
            local userHave = CountOwnedReagentItems(itemID, itemIDs)
            local needToBuy = math.max(0, required - userHave)
            local totalCost = (entry and entry.excludeFromCost) and 0 or Pricing.CostToBuy(itemID, needToBuy, price)
            local totalCostFull = (entry and entry.excludeFromCost) and 0
                or (price and (required * price) or nil)
            local missingPrice = (entry and not entry.excludeFromCost) and (needToBuy > 0) and not price

            if stale then
                hasStale = true
            end

            if missingPrice then
                missingPrices[#missingPrices + 1] = entry.name
            else
                totalCostToBuy = totalCostToBuy + (totalCost or 0)
                totalCostRequired = totalCostRequired + (totalCostFull or 0)
            end

            results[#results + 1] = {
                name = entry.name,
                itemID = itemID,
                sourceItemIDs = itemIDs,
                scanItemIDs = entry.scanItemIDs or (itemID and { itemID } or itemIDs),
                unitPrice = price,
                required = required,
                requiredRaw = requiredRaw,
                have = userHave,
                needToBuy = needToBuy,
                totalCost = totalCost,
                totalCostFull = totalCostFull,
                isStale = stale,
                missingPrice = missingPrice,
                excludeFromCost = entry.excludeFromCost and true or false,
                skipDerivation = entry.skipDerivation and true or false,
            }
        end
    end

    return {
        reagentResults = results,
        totalCostToBuy = totalCostToBuy,
        totalCostRequired = totalCostRequired,
        hasStale = hasStale,
        missingPrices = missingPrices,
        executionSteps = mode == "execution" and plan.craftSteps or nil,
    }
end

local function SummarizeDisplayReagentRows(rows)
    local totalCostToBuy = 0
    local totalCostRequired = 0
    local hasStale = false
    local missingPrices = {}

    for _, row in ipairs(rows or {}) do
        if row.isStale then
            hasStale = true
        end
        if row.missingPrice then
            missingPrices[#missingPrices + 1] = row.name
        else
            totalCostToBuy = totalCostToBuy + (row.totalCost or 0)
            totalCostRequired = totalCostRequired + (row.totalCostFull or 0)
        end
    end

    return {
        reagentResults = rows or {},
        totalCostToBuy = totalCostToBuy,
        totalCostRequired = totalCostRequired,
        hasStale = hasStale,
        missingPrices = missingPrices,
    }
end

local function CloneContextForSingleReagent(ctx, reagent)
    local copy = {}
    for key, value in pairs(ctx or {}) do
        copy[key] = value
    end
    local active = {}
    for key, value in pairs(ctx.active or {}) do
        active[key] = value
    end
    active.reagents = { reagent }
    copy.active = active
    return copy
end

local function BuildDirectDisplayReagentMetrics(ctx, modelReagents)
    local rows = {}

    for index, reagent in ipairs(ctx.active.reagents or {}) do
        local requiredRaw = GetRequiredReagentAmountRaw(reagent, ctx.startingAmt, ctx.crafts)
        local required = QuantizeRequiredAmount(requiredRaw, "nearest")
        local qtyForPricing = math.max(1, required)
        local resolvedEntry = ResolveGraphNodeEntry(ctx, reagent, qtyForPricing)
        local model = modelReagents and modelReagents[index] or nil
        local itemID = resolvedEntry and resolvedEntry.itemID or (model and model.itemID) or nil
        local itemIDs = resolvedEntry and resolvedEntry.itemIDs or (model and model.sourceItemIDs) or {}
        local displayName = resolvedEntry and resolvedEntry.name or (model and model.name) or GetItemLabel(reagent)
        local excludeFromCost = reagent.excludeFromCost and true or false
        local userHave = CountOwnedReagentItems(itemID, itemIDs)
        local needToBuy = math.max(0, required - userHave)
        local unitPrice = model and model.unitPrice or nil
        local totalCost = model and model.totalCost or nil
        local totalCostFull = model and model.totalCostFull or nil
        local isStale = model and model.isStale or false
        local sourceNote = nil

        if ctx.chainActive and resolvedEntry and not resolvedEntry.excludeFromCost and not resolvedEntry.skipDerivation then
            local economicChoice = ctx.v2EconomicChoices
                and resolvedEntry.itemID
                and ctx.v2EconomicChoices[tostring(resolvedEntry.itemID)]
                or nil
            local producer = (not economicChoice or economicChoice.source == "producer")
                and FindProducerMatch(ctx, resolvedEntry.itemID, { activeProducerKeys = {} })
                or nil
            if producer then
                local singleCtx = CloneContextForSingleReagent(ctx, reagent)
                local chainMetrics = BuildGraphLeafMetrics(singleCtx, "economic")
                if chainMetrics then
                    local chainMissing = #(chainMetrics.missingPrices or {}) > 0
                    if chainMissing then
                        totalCostFull = nil
                        totalCost = nil
                        unitPrice = nil
                    elseif chainMetrics.totalCostRequired and chainMetrics.totalCostRequired > 0 then
                        totalCostFull = chainMetrics.totalCostRequired
                        totalCost = chainMetrics.totalCostToBuy
                        unitPrice = (requiredRaw and requiredRaw > 0)
                            and math.floor((chainMetrics.totalCostRequired / requiredRaw) + 0.5)
                            or unitPrice
                    end
                    isStale = chainMetrics.hasStale
                    sourceNote = "via " .. tostring(producer.strat and producer.strat.stratName or "craft chain")
                end
            end
        end

        if not unitPrice and model then
            unitPrice = model.unitPrice
        end
        if not totalCostFull and unitPrice then
            totalCostFull = excludeFromCost and 0 or (required * unitPrice)
        end
        if not totalCost and unitPrice then
            totalCost = excludeFromCost and 0 or Pricing.CostToBuy(itemID, needToBuy, unitPrice)
        end
        local missingPrice = (not excludeFromCost) and (needToBuy > 0) and not unitPrice

        rows[#rows + 1] = {
            name = displayName,
            itemID = itemID,
            sourceItemIDs = itemIDs,
            scanItemIDs = resolvedEntry and resolvedEntry.scanItemIDs or (model and model.scanItemIDs),
            unitPrice = unitPrice,
            required = required,
            requiredRaw = requiredRaw,
            have = userHave,
            needToBuy = needToBuy,
            totalCost = totalCost,
            totalCostFull = totalCostFull,
            isStale = isStale,
            missingPrice = missingPrice,
            excludeFromCost = excludeFromCost,
            skipDerivation = reagent.skipDerivation and true or false,
            sourceNote = sourceNote,
            selectedAlternativeName = model and model.selectedAlternativeName or nil,
            selectedAlternativeItemID = model and model.selectedAlternativeItemID or nil,
            selectionMode = model and model.selectionMode or nil,
        }
    end

    return SummarizeDisplayReagentRows(rows)
end

BuildEconomicReagentMetrics = function(ctx)
    return BuildGraphLeafMetrics(ctx, "economic")
end

-- The material rows of the selected recipe (recipeReagents in the result).
-- The totals and stale/missing flags shown to the player come from the
-- economic metrics; only the rows and selection notes are used from here.
BuildReagentMetrics = function(ctx)
    local mergedOrder, mergedMap = BuildMergedReagentMap(ctx)
    local reagentResults = {}
    local selectionNotes = {}
    local inputPolicy = GetInputRankPolicy(ctx.strat)

    for _, key in ipairs(mergedOrder) do
        local entry = mergedMap[key]
        local entryIDs = entry.itemIDs
        local required = math.floor(entry.qty + 0.5)
        local excludeFromCost = entry.excludeFromCost and true or false
        local itemID, price, stale, displayName

        if entry.cheapestOf then
            local resolved = ResolveCheapestAlternative(entry, ctx, required)
            if resolved then
                entryIDs = resolved.itemIDs
                itemID = resolved.itemID
                displayName = resolved.name
                price = resolved.price
                stale = resolved.stale
            else
                entryIDs = entry.itemIDs
                itemID = PickItemID(entryIDs, ctx.patchTag, inputPolicy)
                displayName = entry.name
                price = nil
                stale = false
            end
        else
            itemID      = PickItemID(entryIDs, ctx.patchTag, inputPolicy)
            displayName = entry.name
            local itemProxy = {
                itemIDs = itemID and { itemID } or entryIDs,
                name = entry.name,
                skipDerivation = entry.skipDerivation and true or false,
                rankPolicyOverride = inputPolicy,
            }
            price, stale = Pricing.GetEffectivePriceForItem(itemProxy, ctx.patchTag, required)
        end

        local userHave = CountOwnedReagentItems(itemID, entryIDs)
        local needToBuy = math.max(0, required - userHave)

        local totalCost = excludeFromCost and 0 or Pricing.CostToBuy(itemID, needToBuy, price)
        local totalCostFull = excludeFromCost and 0 or (price and (required * price) or nil)
        local missingPrice = (not excludeFromCost) and (needToBuy > 0) and not price

        reagentResults[#reagentResults + 1] = {
            name = displayName,
            itemID = itemID,
            sourceItemIDs = entryIDs,
            scanItemIDs = GetCheapestAlternativeScanIDs(entry, ctx),
            unitPrice = price,
            required = required,
            have = userHave,
            needToBuy = needToBuy,
            totalCost = totalCost,
            totalCostFull = totalCostFull,
            isStale = stale,
            missingPrice = missingPrice,
            excludeFromCost = excludeFromCost,
            skipDerivation = entry.skipDerivation and true or false,
            selectedAlternativeName = entry.cheapestOf and displayName or nil,
            selectedAlternativeItemID = entry.cheapestOf and itemID or nil,
            selectionMode = entry.cheapestOf and "cheapest_pool" or nil,
        }

        if entry.cheapestOf and displayName then
            selectionNotes[#selectionNotes + 1] = displayName
        end
    end

    return {
        reagentResults = reagentResults,
        selectionNotes = selectionNotes,
    }
end

BuildDisplayReagentMetrics = function(ctx, modelReagents)
    -- The visible input list must describe the active acquisition plan. With VI
    -- disabled, show the selected recipe's direct reagents. With VI enabled,
    -- replace craftable intermediates with the recursively expanded materials
    -- the player needs to execute that plan.
    local displayMode = Derivation.GetDisplayPlanMode(ctx.chainActive)
    if displayMode == "execution" then
        return BuildGraphLeafMetrics(ctx, displayMode)
    end
    return BuildDirectDisplayReagentMetrics(ctx, modelReagents)
end

    return {
        PrepareOptimizedRecipeView = PrepareOptimizedRecipeView,
        GetScaledStartingAmountForCrafts = GetScaledStartingAmountForCrafts,
        ResolveGraphNodeEntry = ResolveGraphNodeEntry,
        FindProducerMatch = FindProducerMatch,
        BuildEconomicReagentMetrics = BuildEconomicReagentMetrics,
        BuildReagentMetrics = BuildReagentMetrics,
        BuildDisplayReagentMetrics = BuildDisplayReagentMetrics,
    }
end
