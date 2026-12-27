-- GoldAdvisor_Forever/PricingEngine.lua
-- Expected-value pricing orchestration. Pricing.lua owns shared helpers; this
-- module wires them into the mass-crafting engine and attaches public APIs.
-- Module: GAM.PricingEngine

local ADDON_NAME, GAM = ...
local Engine = {}
GAM.PricingEngine = Engine

-- Pure chooser kept outside the WoW pricing context so Auto gear behavior is
-- deterministic and independently regression-testable.
function Engine.SelectGearMetrics(multicraft, resourcefulness)
    if not multicraft then return resourcefulness, "resourcefulness" end
    if not resourcefulness then return multicraft, "multicraft" end
    if multicraft.profit ~= nil and resourcefulness.profit ~= nil then
        if resourcefulness.profit > multicraft.profit then
            return resourcefulness, "resourcefulness"
        end
        return multicraft, "multicraft"
    end
    local multicraftCost = tonumber(multicraft.expectedConsumedCostFull)
    local resourcefulnessCost = tonumber(resourcefulness.expectedConsumedCostFull)
    if multicraftCost and resourcefulnessCost and resourcefulnessCost < multicraftCost then
        return resourcefulness, "resourcefulness"
    end
    return multicraft, "multicraft"
end

function Engine.ResolveStageGearMode(stats, strat, patchTag, rootStrat, rootOverride)
    local mode = strat == rootStrat and rootOverride or nil
    if not mode and stats and type(stats.GetGearModeForStrat) == "function" then
        mode = stats.GetGearModeForStrat(strat, patchTag)
    end
    if mode == "multicraft" or mode == "resourcefulness" then
        return mode
    end
    return "auto"
end

function Engine.Install(Pricing, deps)
    if type(Pricing) ~= "table" or type(deps) ~= "table" then
        return false, "missing-dependencies"
    end

    local FormulaV2 = GAM.PricingFormula or {}

    local GetOpts = deps.GetOpts
    local GetPatchDB = deps.GetPatchDB
    local GetFormulaProfiles = deps.GetFormulaProfiles
    local GetItemLabel = deps.GetItemLabel
    local GetActiveRecipeView = deps.GetActiveRecipeView
    local BuildCalcContext = deps.BuildCalcContext
    local BuildReagentMetrics = deps.BuildReagentMetrics
    local BuildDisplayReagentMetrics = deps.BuildDisplayReagentMetrics
    local GetOutputBaseYield = deps.GetOutputBaseYield
    local GetOutputQuantityBasis = deps.GetOutputQuantityBasis
    local GetPrimaryOutput = deps.GetPrimaryOutput
    local GetPrimaryInputQuality = deps.GetPrimaryInputQuality
    local GetOutputPriceQty = deps.GetOutputPriceQty
    local GetOutputPriceForItem = deps.GetOutputPriceForItem
    local GetInputRankPolicy = deps.GetInputRankPolicy
    local QuantizeRequiredAmount = deps.QuantizeRequiredAmount
    local ResolveGraphNodeEntry = deps.ResolveGraphNodeEntry
    local FindProducerMatch = deps.FindProducerMatch
    local GetScaledStartingAmountForCrafts = deps.GetScaledStartingAmountForCrafts
    local GetRequiredReagentAmountRaw = deps.GetRequiredReagentAmountRaw
    local GetDirectEffectivePriceForItem = deps.GetDirectEffectivePriceForItem
    local PrepareOptimizedRecipeView = deps.PrepareOptimizedRecipeView

    local function GetFormulaV2()
        FormulaV2 = GAM.PricingFormula or FormulaV2 or {}
        return FormulaV2
    end

    local function GetV2ProfileDef(strat)
        if not strat or strat.calcMode ~= "formula" or not strat.formulaProfile then
            return nil
        end
        return GetFormulaProfiles()[strat.formulaProfile]
    end

    local function GetV2StatPercent(opts, key)
        if not key then
            return 0
        end
        return math.max(0, (tonumber(opts and opts[key]) or 0) / 100)
    end

    local function GetV2NodeExtra(opts, key, defaultValue)
        local raw = nil
        if key and opts then
            raw = opts[key]
        end
        if raw == nil then
            raw = defaultValue or 0
        end
        local value = (tonumber(raw) or 0) / 100
        if value < 0 then
            return 0
        end
        return value
    end

    local function BuildV2FormulaInput(strat, opts, baseYield, crafts, requiredCraftCost, constants)
        local profileDef = GetV2ProfileDef(strat)
        local input = {
            crafts = crafts or 0,
            baseYield = baseYield or 0,
            requiredCraftCost = requiredCraftCost or 0,
            mcPercent = 0,
            resPercent = 0,
            mcExtra = 0,
            resExtra = 0,
            supportsMulticraft = false,
            supportsResourcefulness = false,
            statSource = "options",
        }

        if profileDef then
            input.supportsMulticraft = profileDef.multiKey ~= nil
            input.supportsResourcefulness = profileDef.resKey ~= nil
            input.mcPercent = GetV2StatPercent(opts, profileDef.multiKey)
            input.resPercent = GetV2StatPercent(opts, profileDef.resKey)
            input.mcExtra = input.supportsMulticraft
                and GetV2NodeExtra(opts, profileDef.mcNodeKey, profileDef.defaultMcNode)
                or 0
            input.resExtra = input.supportsResourcefulness
                and GetV2NodeExtra(opts, profileDef.rsNodeKey, profileDef.defaultRsNode)
                or 0
        end

        if constants and constants.multicraftConstants then
            input.multicraftConstants = constants.multicraftConstants
        end
        if constants and constants.resourcefulnessSaveBase then
            input.resourcefulnessSaveBase = constants.resourcefulnessSaveBase
        end

        return input, profileDef
    end

    local function GetV2PricingMode(strat, opts)
        local mode = tostring(opts and opts.v2PricingMode or ""):lower()
        if mode == "fixed_crafts" or mode == "fixedcrafts" or mode == "craftsim" then
            return "fixed_crafts"
        end
        if mode == "exhaust_materials" or mode == "exhaust" or mode == "exhaustmaterials"
                or mode == "fixed_input" or mode == "fixedinput" or mode == "spreadsheet" then
            return "exhaust_materials"
        end

        local defaultMode = tostring(
            (GAM.C and GAM.C.DEFAULT_V2_PRICING_MODE) or "exhaust_materials"):lower()
        if defaultMode == "fixed_crafts" then
            return "fixed_crafts"
        end
        return "exhaust_materials"
    end

    local function GetV2StatsForStrat(strat, opts, ctx, modeOverride)
        local stats = GAM.CraftingStats
        local resolver = stats and stats.ResolveForStrat
        if type(resolver) ~= "function" then
            return nil, "no-stat-resolver"
        end

        -- The selected strategy can override its own gear while Auto compares
        -- root results. Every nested VI producer must still honor the gear plan
        -- saved on that producer (for example Res milling feeding MC ink).
        local gearMode = modeOverride or Engine.ResolveStageGearMode(
            stats,
            strat,
            ctx and ctx.patchTag,
            ctx and ctx.strat,
            ctx and ctx.gearModeOverride)
        local profileKey = strat and (strat.statProfileKey or strat.formulaProfile) or nil
        local cacheKey = table.concat({
            tostring(strat and (strat.id or strat.stratName) or "?"),
            tostring(profileKey or "-"),
            tostring(strat and strat.recipeID or "-"),
            tostring(gearMode),
        }, ":")

        if type(ctx) == "table" and type(ctx.v2StatResolutions) == "table" then
            local cached = ctx.v2StatResolutions[cacheKey]
            if cached == false then
                return nil, "stat-resolver-unavailable"
            end
            if cached ~= nil then
                return cached, nil
            end
        end

        local resolverOpts = opts or GetOpts()
        if gearMode ~= "auto" then
            resolverOpts = {}
            for key, value in pairs(opts or GetOpts()) do resolverOpts[key] = value end
            resolverOpts._gamGearModeOverride = gearMode
        end
        local ok, snapshot = pcall(function()
            return resolver(strat, resolverOpts)
        end)
        if not ok or type(snapshot) ~= "table" then
            if type(ctx) == "table" and type(ctx.v2StatResolutions) == "table" then
                ctx.v2StatResolutions[cacheKey] = false
            end
            return nil, ok and "stat-resolver-empty" or "stat-resolver-error"
        end

        -- Keep per-stage gear metadata on the calculation result without
        -- mutating a resolver-owned/cached snapshot.
        local annotated = {}
        for key, value in pairs(snapshot) do annotated[key] = value end
        local available = stats.GetAvailableGearPresetModes
            and stats.GetAvailableGearPresetModes(strat)
            or {}
        annotated.gearModeRequested = gearMode
        annotated.gearModeResolved = snapshot.gearModeResolved or (gearMode ~= "auto" and available[gearMode]
            and gearMode
            or "current")
        annotated.gearPresetMissing = gearMode ~= "auto" and not available[gearMode] or false
        snapshot = annotated

        if type(ctx) == "table" and type(ctx.v2StatResolutions) == "table" then
            ctx.v2StatResolutions[cacheKey] = snapshot
        end
        return snapshot, nil
    end

    local function ApplyV2ResolvedStats(input, snapshot)
        if type(input) ~= "table" or type(snapshot) ~= "table" then
            return
        end

        local used = false
        if snapshot.supportsMulticraft ~= nil then
            input.supportsMulticraft = snapshot.supportsMulticraft and true or false
            used = true
        end
        if snapshot.supportsResourcefulness ~= nil then
            input.supportsResourcefulness = snapshot.supportsResourcefulness and true or false
            used = true
        end

        if input.supportsMulticraft then
            local multiPercent = tonumber(snapshot.multiPercent)
            if multiPercent ~= nil then
                input.mcPercent = math.max(0, math.min(1, multiPercent / 100))
                used = true
            end
            local multiExtra = tonumber(snapshot.multiExtra)
            if multiExtra ~= nil then
                input.mcExtra = math.max(0, multiExtra)
                used = true
            end
        else
            input.mcPercent = 0
            input.mcExtra = 0
        end

        if input.supportsResourcefulness then
            local resPercent = tonumber(snapshot.resPercent)
            if resPercent ~= nil then
                input.resPercent = math.max(0, math.min(1, resPercent / 100))
                used = true
            end
            local resExtra = tonumber(snapshot.resExtra)
            if resExtra ~= nil then
                input.resExtra = math.max(0, resExtra)
                used = true
            end
        else
            input.resPercent = 0
            input.resExtra = 0
        end

        if snapshot.multicraftConstants then
            input.multicraftConstants = snapshot.multicraftConstants
        end
        if snapshot.mcConstant ~= nil then
            input.multicraftConstants = input.multicraftConstants or {}
            input.multicraftConstants.DEFAULT = tonumber(snapshot.mcConstant) or input.multicraftConstants.DEFAULT
        end
        if snapshot.resourcefulnessSaveBase ~= nil then
            input.resourcefulnessSaveBase = math.max(0, tonumber(snapshot.resourcefulnessSaveBase) or 0)
        end

        if used then
            input.statSource = snapshot.statSource or snapshot.source or input.statSource
            input.statQuality = snapshot.statQuality
            input.nodeHash = snapshot.nodeHash
            input.crafterUID = snapshot.crafterUID
            input.crafterName = snapshot.crafterName
            input.crafterRealm = snapshot.crafterRealm
            input.crossCharacter = snapshot.crossCharacter and true or nil
        end
    end

    local function CalculateV2Formula(strat, opts, baseYield, crafts, requiredCraftCost, constants, statSnapshot, statFallbackReason)
        local formula = GetFormulaV2()
        local input, profileDef = BuildV2FormulaInput(strat, opts, baseYield, crafts, requiredCraftCost, constants)
        input.statFallbackReason = (statSnapshot and statSnapshot.fallbackReason) or statFallbackReason
        input.pricingMode = GetV2PricingMode(strat, opts)
        ApplyV2ResolvedStats(input, statSnapshot)
        local result
        if input.pricingMode == "exhaust_materials"
                and formula
                and type(formula.CalculateExhaustMaterials) == "function" then
            result = formula.CalculateExhaustMaterials(input)
        elseif formula and type(formula.CalculateFixedCrafts) == "function" then
            result = formula.CalculateFixedCrafts(input)
        else
            result = {
                expectedYieldPerCraft = input.baseYield,
                expectedOutput = (input.crafts or 0) * (input.baseYield or 0),
                requiredCraftCost = input.requiredCraftCost or 0,
                averageSavedCost = 0,
                expectedConsumedCost = input.requiredCraftCost or 0,
            }
        end
        -- Forever Legacy perks (Master Chef): expected extra items per craft.
        -- Applied here so Details, queue break-evens and Posting all agree.
        local extra, perk = 0, nil
        if GAM.Legacy and GAM.Legacy.ExtraOutputPerCraft then
            extra, perk = GAM.Legacy.ExtraOutputPerCraft(strat)
        end
        if extra and extra > 0 then
            local crafts = tonumber(result.effectiveCrafts) or tonumber(input.crafts) or 0
            local perCraft = tonumber(result.expectedYieldPerCraft) or tonumber(input.baseYield) or 0
            result.expectedYieldPerCraft = perCraft + extra
            result.expectedYieldPerActualCraft = (tonumber(result.expectedYieldPerActualCraft) or perCraft) + extra
            result.expectedOutput = (tonumber(result.expectedOutput) or 0) + crafts * extra
            if result.expectedOutput > 0 and result.expectedConsumedCost then
                result.expectedCostPerItem = result.expectedConsumedCost / result.expectedOutput
            end
            result.legacyBonus = perk
        end
        result.profileKey = statSnapshot and statSnapshot.profileKey
            or (strat and (strat.statProfileKey or strat.formulaProfile))
            or nil
        result.recipeID = statSnapshot and statSnapshot.recipeID or (strat and strat.recipeID) or nil
        result.recipeName = statSnapshot and statSnapshot.recipeName or (strat and strat.recipeName) or nil
        result.profileDef = profileDef
        result.statSource = input.statSource
        result.statFallbackReason = input.statFallbackReason
        result.statQuality = input.statQuality
        result.nodeHash = input.nodeHash
        result.crafterUID = input.crafterUID
        result.crafterName = input.crafterName
        result.crafterRealm = input.crafterRealm
        result.crossCharacter = input.crossCharacter
        result.gearModeRequested = statSnapshot and statSnapshot.gearModeRequested or "auto"
        result.gearModeResolved = statSnapshot and statSnapshot.gearModeResolved or "current"
        result.gearPresetMissing = statSnapshot and statSnapshot.gearPresetMissing and true or false
        result.gearRequirement = statSnapshot and statSnapshot.gearRequirement
        result.gearStatValidity = statSnapshot and statSnapshot.gearStatValidity
        result.pricingMode = input.pricingMode
        result.yieldMultiplier = formula and formula.YieldMultiplier and formula.YieldMultiplier(result) or 1
        result.nodeStats = statSnapshot and statSnapshot.nodeStats or nil
        result.nodeBonusDetails = statSnapshot and statSnapshot.nodeBonusDetails or nil
        result.totalStats = statSnapshot and statSnapshot.totalStats or nil
        return result
    end

    local function ComputeV2OutputQuantity(outputDef, ctx, strat)
        if not outputDef then
            return 0, 0, nil
        end
        strat = strat or ctx.strat
        local baseYield = GetOutputBaseYield(outputDef) or 0
        local basis = GetOutputQuantityBasis(outputDef, ctx.startingAmt, ctx.crafts) or 0
        local formulaResult = CalculateV2Formula(
            strat,
            ctx.opts,
            baseYield,
            basis,
            0,
            nil,
            GetV2StatsForStrat(strat, ctx.opts, ctx))
        local qtyRaw = formulaResult.expectedOutput or 0
        return qtyRaw, math.floor(qtyRaw + 0.5), formulaResult
    end

    local function GetV2ExpectedOutputPerCraft(strat, active, ctx, statSnapshot)
        if not strat or not active then
            return nil
        end
        local output = (active.outputs and active.outputs[1]) or active.output
        if not output then
            return nil
        end
        local baseYield = GetOutputBaseYield(output) or 0
        local formulaResult = CalculateV2Formula(
            strat,
            (ctx and ctx.opts) or GetOpts(),
            baseYield,
            1,
            0,
            nil,
            statSnapshot or GetV2StatsForStrat(strat, (ctx and ctx.opts) or GetOpts(), ctx))
        -- The first result is deliberately the output expected from one
        -- material pool.  Execution planning also needs the formula metadata:
        -- exhaust-materials profiles can turn one pool into more than one
        -- actual craft attempt through Resourcefulness.  Keep the public
        -- numeric result intact for pricing callers while exposing that
        -- distinction to the queue planner as an optional second return.
        return formulaResult and formulaResult.expectedOutput or baseYield, formulaResult
    end

    -- Sale value of `quantity` units: the Auction House after its cut, or a vendor when
    -- that pays more. Second value: the vendor's price each, when it is the better sale.
    local function SaleValue(ctx, itemID, quantity, price)
        local vendorPrice = GAM.VendorPrices.PaysMore(itemID, price, ctx.ahCut)
        if vendorPrice then return math.floor(quantity * vendorPrice), vendorPrice end
        return math.floor(quantity * price * (1 - ctx.ahCut)), nil
    end

    local function BuildV2SingleOutputMetrics(ctx, primaryOut, outputItemID, outputQtyRaw, outPrice, outMissingPrice, missingPrices)
        local netRevenue, vendorPrice = nil, nil
        if outMissingPrice then
            missingPrices[#missingPrices + 1] = GetItemLabel(primaryOut) or "Output"
        elseif outPrice and outputQtyRaw > 0 then
            netRevenue, vendorPrice = SaleValue(ctx, outputItemID, outputQtyRaw, outPrice)
        end
        return nil, netRevenue, vendorPrice
    end

    local function BuildV2MultiOutputMetrics(ctx, outputPreferredQuality, missingPrices)
        local totalRevenue = 0
        local allHavePrices = true
        local outResults = {}
        local hasStale = false
        local priceQty = GetOutputPriceQty(ctx)

        for _, outputDef in ipairs(ctx.active.outputs) do
            local outputQtyRaw, outputQty, formulaResult = ComputeV2OutputQuantity(outputDef, ctx)
            local price, stale, outputItemID = GetOutputPriceForItem(
                outputDef, ctx.patchTag, outputPreferredQuality, priceQty, ctx.strat and ctx.strat.recipeID)
            if stale then
                hasStale = true
            end
            local netRevenue, vendorPrice
            if price then netRevenue, vendorPrice = SaleValue(ctx, outputItemID, outputQtyRaw, price) end
            if not price then
                allHavePrices = false
                missingPrices[#missingPrices + 1] = GetItemLabel(outputDef) or "Output"
            else
                totalRevenue = totalRevenue + netRevenue
            end
            outResults[#outResults + 1] = {
                name = GetItemLabel(outputDef),
                itemID = outputItemID,
                unitPrice = price,
                expectedQty = outputQty,
                expectedQtyRaw = outputQtyRaw,
                netRevenue = netRevenue,
                vendorPrice = vendorPrice,
                isStale = stale,
                missingPrice = not price,
                formula = formulaResult,
            }
        end

        return outResults, allHavePrices and totalRevenue or nil, hasStale
    end

    local function BuildV2OutputMetrics(ctx)
        local primaryOut = GetPrimaryOutput(ctx)
        if not primaryOut.name and not primaryOut.itemRef and not primaryOut.itemIDs then
            return nil
        end

        local missingPrices = {}
        local outputQtyRaw, outputQty, formulaResult = ComputeV2OutputQuantity(primaryOut, ctx)
        local primaryQuality = GetPrimaryInputQuality(ctx)
        local outputPreferredQuality = ctx.reachableOutputQuality
            or ((ctx.strat.outputQualityMode == "match_input") and primaryQuality or nil)
        local priceQty = GetOutputPriceQty(ctx)
        local outPrice, outStale, outputItemID = GetOutputPriceForItem(
            primaryOut, ctx.patchTag, outputPreferredQuality, priceQty, ctx.strat and ctx.strat.recipeID)
        local outMissingPrice = not outPrice
        local isMultiOutput = ctx.active.outputs and #ctx.active.outputs > 1
        local outputs, netRevenue, extraStale, vendorPrice

        if isMultiOutput then
            outputs, netRevenue, extraStale = BuildV2MultiOutputMetrics(ctx, outputPreferredQuality, missingPrices)
        else
            outputs, netRevenue, vendorPrice = BuildV2SingleOutputMetrics(ctx, primaryOut, outputItemID, outputQtyRaw, outPrice, outMissingPrice, missingPrices)
            extraStale = false
        end

        return {
            primaryOut = primaryOut,
            outputQtyRaw = outputQtyRaw,
            output = {
                name = GetItemLabel(primaryOut),
                itemID = outputItemID,
                unitPrice = outPrice,
                expectedQty = outputQty,
                expectedQtyRaw = outputQtyRaw,
                netRevenue = (not isMultiOutput) and netRevenue or nil,
                vendorPrice = vendorPrice,
                isStale = outStale,
                missingPrice = outMissingPrice,
                formula = formulaResult,
            },
            outputs = outputs,
            netRevenue = netRevenue,
            hasStale = outStale or extraStale,
            isMultiOutput = isMultiOutput,
            missingPrices = missingPrices,
        }
    end

    local BuildV2RecipeEconomicCost

    local function MergeMissingPrices(target, source)
        for _, name in ipairs(source or {}) do
            target[#target + 1] = name
        end
    end

    local function HasMissingEconomicCost(result)
        return type(result) ~= "table"
            or (type(result.missingPrices) == "table" and #result.missingPrices > 0)
    end

    local function PreferProducerEconomicCost(directCost, producerCost)
        local directMissing = HasMissingEconomicCost(directCost)
        local producerMissing = HasMissingEconomicCost(producerCost)
        if directMissing ~= producerMissing then
            return directMissing and not producerMissing
        end
        if directMissing then
            return false
        end
        return (producerCost.expectedConsumedCostFull or math.huge)
            < (directCost.expectedConsumedCostFull or math.huge)
    end

    local function StoreV2EconomicChoice(ctx, itemID, source, producer, directCost, producerCost, capacityDetails)
        if type(ctx) ~= "table" or type(ctx.v2EconomicChoices) ~= "table" or not itemID then
            return
        end
        ctx.v2EconomicChoices[tostring(itemID)] = {
            source = source,
            producerName = producer and producer.strat and producer.strat.stratName or nil,
            producerRecipeView = producer and producer.active or nil,
            producerFormula = producerCost and producerCost.formula or nil,
            directExpectedCost = directCost and directCost.expectedConsumedCostFull or nil,
            producerExpectedCost = producerCost and producerCost.expectedConsumedCostFull or nil,
            directRequiredCost = directCost and directCost.requiredCostFull or nil,
            producerRequiredCost = producerCost and producerCost.requiredCostFull or nil,
            directMissing = HasMissingEconomicCost(directCost),
            producerMissing = HasMissingEconomicCost(producerCost),
            craftCapacity = producer and producer.craftCapacity or nil,
            craftsPlanned = capacityDetails and capacityDetails.craftsPlanned or nil,
            craftedOutputQty = capacityDetails and capacityDetails.craftedOutputQty or nil,
            directOutputQty = capacityDetails and capacityDetails.directOutputQty or nil,
        }
    end

    local function GetProducerCraftAllowance(state, producer, wantedCrafts)
        wantedCrafts = math.max(0, tonumber(wantedCrafts) or 0)
        local capacity = producer and tonumber(producer.craftCapacity) or nil
        if capacity == nil then return wantedCrafts, nil end
        state.producerCraftsRemaining = state.producerCraftsRemaining or {}
        local key = tostring(producer.key or producer.strat and producer.strat.recipeID or "producer")
        local remaining = state.producerCraftsRemaining[key]
        if remaining == nil then remaining = math.max(0, capacity) end
        return math.min(wantedCrafts, remaining), key
    end

    local function ConsumeProducerCraftAllowance(state, key, producer, crafts)
        if not key then return end
        local remaining = state.producerCraftsRemaining[key]
        if remaining == nil then remaining = math.max(0, tonumber(producer.craftCapacity) or 0) end
        state.producerCraftsRemaining[key] = math.max(0, remaining - (tonumber(crafts) or 0))
    end

    local function CombineEconomicCosts(first, second)
        local missing = {}
        MergeMissingPrices(missing, first and first.missingPrices)
        MergeMissingPrices(missing, second and second.missingPrices)
        return {
            requiredCostFull = (first and first.requiredCostFull or 0)
                + (second and second.requiredCostFull or 0),
            expectedConsumedCostFull = (first and first.expectedConsumedCostFull or 0)
                + (second and second.expectedConsumedCostFull or 0),
            hasStale = (first and first.hasStale or false) or (second and second.hasStale or false),
            missingPrices = missing,
        }
    end

    local function RecordV2StatUsage(ctx, strat, formulaResult)
        if type(ctx) ~= "table" or type(ctx.v2StatUsages) ~= "table" or type(formulaResult) ~= "table" then
            return
        end

        ctx.v2StatUsages[#ctx.v2StatUsages + 1] = {
            role = strat == ctx.strat and "root" or "producer",
            stratID = strat and strat.id or nil,
            stratName = strat and strat.stratName or nil,
            profileKey = formulaResult.profileKey,
            statSource = formulaResult.statSource,
            statFallbackReason = formulaResult.statFallbackReason,
            crafterUID = formulaResult.crafterUID,
            crafterName = formulaResult.crafterName,
            crafterRealm = formulaResult.crafterRealm,
            crossCharacter = formulaResult.crossCharacter,
            nodeHash = formulaResult.nodeHash,
            nodeBonusDetails = formulaResult.nodeBonusDetails,
            mcPercent = formulaResult.mcPercent,
            mcExtra = formulaResult.mcExtra,
            resPercent = formulaResult.resPercent,
            resExtra = formulaResult.resExtra,
            pricingMode = formulaResult.pricingMode,
            expectedYieldPerCraft = formulaResult.expectedYieldPerCraft,
            expectedYieldPerActualCraft = formulaResult.expectedYieldPerActualCraft,
            effectiveCrafts = formulaResult.effectiveCrafts,
            consumptionFactor = formulaResult.consumptionFactor,
            yieldMultiplier = formulaResult.yieldMultiplier,
            gearModeRequested = formulaResult.gearModeRequested,
            gearModeResolved = formulaResult.gearModeResolved,
            gearPresetMissing = formulaResult.gearPresetMissing,
            gearRequirement = formulaResult.gearRequirement,
            gearStatValidity = formulaResult.gearStatValidity,
        }
    end

    local function BuildV2LeafEconomicCost(ctx, resolvedEntry, requiredQty)
        if resolvedEntry and resolvedEntry.excludeFromCost then
            return {
                requiredCostFull = 0,
                expectedConsumedCostFull = 0,
                hasStale = false,
                missingPrices = {},
            }
        end

        local inputPolicy = GetInputRankPolicy(ctx.strat)
        local itemID = resolvedEntry and resolvedEntry.itemID or nil
        local itemIDs = (resolvedEntry and resolvedEntry.itemIDs) or (itemID and { itemID }) or {}
        -- This is the buy-the-intermediate side of the V2 comparison.  Do not
        -- route it through GetEffectivePriceForItem: with VI enabled that
        -- compatibility API derives pigments/ingots/bolts from their producer
        -- materials, making the "direct" and producer branches the same path.
        local price, stale = GetDirectEffectivePriceForItem({
            itemIDs = itemID and { itemID } or itemIDs,
            name = resolvedEntry and resolvedEntry.name or nil,
            rankPolicyOverride = inputPolicy,
        }, ctx.patchTag, requiredQty)

        if not price then
            return {
                requiredCostFull = 0,
                expectedConsumedCostFull = 0,
                hasStale = stale and true or false,
                missingPrices = { (resolvedEntry and resolvedEntry.name) or "Reagent" },
            }
        end

        local cost = requiredQty * price
        return {
            requiredCostFull = cost,
            expectedConsumedCostFull = cost,
            hasStale = stale and true or false,
            missingPrices = {},
        }
    end

    local function CopyMap(source)
        local copy = {}
        for key, value in pairs(source or {}) do copy[key] = value end
        return copy
    end

    -- Compare equal starting batches, just as root Auto does. Price the exact
    -- requested intermediate, using its own allocation and recursive input cost.
    -- Trial branches must not consume charges or publish losing gear/VI choices.
    local function SelectProducerAutoStats(ctx, producer, requiredQty, state)
        local strat = producer.strat
        local stats = GAM.CraftingStats
        if Engine.ResolveStageGearMode(stats, strat, ctx.patchTag, ctx.strat, ctx.gearModeOverride) ~= "auto"
                or not GetV2ProfileDef(strat) then return nil end
        local modes = stats and (stats.GetAutoGearPresetModes or stats.GetAvailableGearPresetModes)
        local available = modes and modes(strat) or {}
        local snapshots = {}
        for _, mode in ipairs({ "multicraft", "resourcefulness" }) do
            if available[mode] then
                local snapshot = GetV2StatsForStrat(strat, ctx.opts, ctx, mode)
                if snapshot and snapshot.gearStatValidity == "observed" and snapshot.gearRequirement
                        and (snapshot.supportsMulticraft or snapshot.supportsResourcefulness) then
                    snapshots[mode] = CopyMap(snapshot)
                    snapshots[mode].gearModeRequested = "auto"
                end
            end
        end
        if not snapshots.multicraft then return snapshots.resourcefulness end
        if not snapshots.resourcefulness then return snapshots.multicraft end

        local output = (producer.active.outputs and producer.active.outputs[1]) or producer.active.output
        local baseYield = GetOutputBaseYield(output) or 0
        if baseYield <= 0 then return nil end
        local crafts = GetProducerCraftAllowance(state, producer, requiredQty / baseYield)
        if crafts <= 0 then return nil end
        -- Each trial prices the intermediate's own chain, whose intermediates
        -- choose again inside both trials, so a deep chain (rune <- ink <-
        -- pigment) made the same decision many times. Within one price check
        -- the same producer, craft count and chain state give the same answer.
        -- Trials copy ctx shallowly, so they share this memo.
        ctx.autoStatsMemo = ctx.autoStatsMemo or {}
        -- The output item is part of the key: one recipe can appear at two
        -- output ranks in one chain, with different prices and winners.
        local memoParts = { tostring(producer.key), tostring(producer.outputItemID), string.format("%.4f", crafts) }
        for _, map in ipairs({ state.activeProducerKeys or {}, state.producerCraftsRemaining or {} }) do
            local keys = {}
            for key, value in pairs(map) do keys[#keys + 1] = tostring(key) .. "=" .. tostring(value) end
            table.sort(keys)
            memoParts[#memoParts + 1] = table.concat(keys, ",")
        end
        local memoKey = table.concat(memoParts, "|")
        local remembered = ctx.autoStatsMemo[memoKey]
        if remembered then return snapshots[remembered] end
        local candidates = {}
        for _, mode in ipairs({ "multicraft", "resourcefulness" }) do
            local trial = CopyMap(ctx)
            trial.v2StatResolutions = CopyMap(ctx.v2StatResolutions)
            trial.v2StatUsages, trial.v2EconomicChoices = {}, {}
            local trialState = { activeProducerKeys = CopyMap(state.activeProducerKeys),
                producerCraftsRemaining = CopyMap(state.producerCraftsRemaining) }
            trialState.activeProducerKeys[producer.key] = true
            local active = PrepareOptimizedRecipeView(trial, strat, producer.active, crafts, producer.outputItemID)
                or producer.active
            local cost = BuildV2RecipeEconomicCost(trial, strat, active, crafts, trialState, snapshots[mode])
            local price = GetOutputPriceForItem({ itemIDs = { producer.outputItemID } },
                ctx.patchTag, nil, GetOutputPriceQty(trial), strat.recipeID)
            if price and not HasMissingEconomicCost(cost) then
                cost.profit = math.floor((cost.formula.expectedOutput or 0) * price * (1 - ctx.ahCut))
                    - cost.expectedConsumedCostFull
            end
            candidates[mode] = cost
        end
        local _, mode = Engine.SelectGearMetrics(candidates.multicraft, candidates.resourcefulness)
        ctx.autoStatsMemo[memoKey] = mode
        return snapshots[mode]
    end

    local function BuildV2ReagentEconomicCost(ctx, node, requiredQty, state)
        if not node or not requiredQty or requiredQty <= 0 then
            return {
                requiredCostFull = 0,
                expectedConsumedCostFull = 0,
                hasStale = false,
                missingPrices = {},
            }
        end

        local qtyForPricing = math.max(1, QuantizeRequiredAmount(requiredQty, "nearest"))
        local resolvedEntry = ResolveGraphNodeEntry(ctx, node, qtyForPricing)
        if not resolvedEntry then
            return {
                requiredCostFull = 0,
                expectedConsumedCostFull = 0,
                hasStale = false,
                missingPrices = { GetItemLabel(node) or "Reagent" },
            }
        end

        local directCost = BuildV2LeafEconomicCost(ctx, resolvedEntry, requiredQty)

        if resolvedEntry.excludeFromCost or resolvedEntry.skipDerivation or not ctx.chainActive then
            return directCost
        end

        local producer = FindProducerMatch(ctx, resolvedEntry.itemID, state)
        if not producer then
            return directCost
        end

        local selectedStats = SelectProducerAutoStats(ctx, producer, requiredQty, state)
        local expectedOutputPerCraft = GetV2ExpectedOutputPerCraft(
            producer.strat,
            producer.active,
            ctx, selectedStats)
        if not expectedOutputPerCraft or expectedOutputPerCraft <= 0 then
            return directCost
        end

        local craftsNeeded = requiredQty / expectedOutputPerCraft
        local craftsAllowed, capacityKey = GetProducerCraftAllowance(state, producer, craftsNeeded)
        if craftsAllowed <= 0 then
            StoreV2EconomicChoice(ctx, resolvedEntry.itemID, "direct", producer, directCost, nil, {
                craftsPlanned = 0,
                craftedOutputQty = 0,
                directOutputQty = requiredQty,
            })
            return directCost
        end
        if type(PrepareOptimizedRecipeView) == "function" then
            local optimizedActive = PrepareOptimizedRecipeView(
                ctx, producer.strat, producer.active, craftsAllowed, producer.outputItemID)
            producer.active = optimizedActive or producer.active
        end
        local key = producer.key
        state.activeProducerKeys[key] = true
        local producerCost = BuildV2RecipeEconomicCost(ctx, producer.strat, producer.active, craftsAllowed, state, selectedStats)
        state.activeProducerKeys[key] = nil
        local craftedOutputQty = math.min(requiredQty, craftsAllowed * expectedOutputPerCraft)
        local comparableDirectCost = BuildV2LeafEconomicCost(ctx, resolvedEntry, craftedOutputQty)
        if PreferProducerEconomicCost(comparableDirectCost, producerCost) then
            ConsumeProducerCraftAllowance(state, capacityKey, producer, craftsAllowed)
            local directOutputQty = math.max(0, requiredQty - craftedOutputQty)
            local source = directOutputQty > 1e-9 and "hybrid" or "producer"
            local selectedCost = producerCost
            if directOutputQty > 1e-9 then
                selectedCost = CombineEconomicCosts(
                    producerCost,
                    BuildV2LeafEconomicCost(ctx, resolvedEntry, directOutputQty))
                selectedCost.formula = producerCost.formula
            end
            StoreV2EconomicChoice(ctx, resolvedEntry.itemID, source, producer, directCost, selectedCost, {
                craftsPlanned = craftsAllowed,
                craftedOutputQty = craftedOutputQty,
                directOutputQty = directOutputQty,
            })
            return selectedCost
        end
        StoreV2EconomicChoice(ctx, resolvedEntry.itemID, "direct", producer, directCost, producerCost)
        return directCost
    end

    BuildV2RecipeEconomicCost = function(ctx, strat, active, crafts, state, statSnapshot)
        local startingAmt = GetScaledStartingAmountForCrafts(active, crafts)
        local requiredCostFull = 0
        local childExpectedCost = 0
        local hasStale = false
        local missingPrices = {}

        for _, reagent in ipairs(active.reagents or {}) do
            local childQty = GetRequiredReagentAmountRaw(reagent, startingAmt, crafts)
            local child = BuildV2ReagentEconomicCost(ctx, reagent, childQty, state)
            requiredCostFull = requiredCostFull + (child.requiredCostFull or 0)
            childExpectedCost = childExpectedCost + (child.expectedConsumedCostFull or 0)
            hasStale = hasStale or child.hasStale
            MergeMissingPrices(missingPrices, child.missingPrices)
        end

        local primaryOut = (active.outputs and active.outputs[1]) or active.output
        local baseYield = GetOutputBaseYield(primaryOut) or 0
        local formulaResult = CalculateV2Formula(
            strat,
            ctx.opts,
            baseYield,
            crafts,
            childExpectedCost,
            nil,
            statSnapshot or GetV2StatsForStrat(strat, ctx.opts, ctx))
        RecordV2StatUsage(ctx, strat, formulaResult)

        return {
            crafts = crafts,
            startingAmount = startingAmt,
            requiredCostFull = requiredCostFull,
            expectedConsumedCostFull = formulaResult.expectedConsumedCost or childExpectedCost,
            averageSavedCost = formulaResult.averageSavedCost or 0,
            formula = formulaResult,
            hasStale = hasStale,
            missingPrices = missingPrices,
        }
    end

    local function BuildV2EconomicMetrics(ctx)
        local state = {
            activeProducerKeys = {},
            producerCraftsRemaining = {},
        }
        return BuildV2RecipeEconomicCost(ctx, ctx.strat, ctx.active, ctx.crafts, state)
    end

    local function BuildV2FinalMetrics(ctx, outputData, displayReagentData, costReagentData, economicData)
        economicData = economicData or BuildV2EconomicMetrics(ctx)
        local missingPrices = {}
        local seenMissing = {}

        local function AddMissingNames(names)
            for _, name in ipairs(names or {}) do
                if name and not seenMissing[name] then
                    seenMissing[name] = true
                    missingPrices[#missingPrices + 1] = name
                end
            end
        end

        AddMissingNames(economicData.missingPrices)
        AddMissingNames(displayReagentData and displayReagentData.missingPrices)
        local materialsPriced = #missingPrices == 0
        AddMissingNames(outputData.missingPrices)

        local profit = nil
        local roi = nil
        local breakEven = nil
        if outputData.netRevenue and #missingPrices == 0 then
            profit = outputData.netRevenue - economicData.expectedConsumedCostFull
            if economicData.expectedConsumedCostFull > 0 then
                roi = (profit / economicData.expectedConsumedCostFull) * 100
            end
        end
        -- An unpriced material would make the break-even too low to sell at.
        if materialsPriced and economicData.expectedConsumedCostFull > 0 and outputData.outputQtyRaw > 0 and not outputData.isMultiOutput then
            breakEven = economicData.expectedConsumedCostFull / (outputData.outputQtyRaw * (1 - ctx.ahCut))
        end

        return {
            model = "v2",
            startingAmount = ctx.startingAmt,
            crafts = ctx.crafts,
            reagents = displayReagentData and displayReagentData.reagentResults or nil,
            costReagents = costReagentData and costReagentData.reagentResults or nil,
            output = outputData.output,
            outputs = outputData.outputs,
            requiredCostFull = economicData.requiredCostFull,
            expectedConsumedCostFull = economicData.expectedConsumedCostFull,
            averageSavedCost = economicData.averageSavedCost,
            totalCostToBuy = displayReagentData and displayReagentData.totalCostToBuy or nil,
            totalCostFull = economicData.requiredCostFull,
            netRevenue = outputData.netRevenue,
            profit = profit,
            roi = roi,
            breakEvenSell = breakEven,
            missingPrices = missingPrices,
            hasStale = economicData.hasStale
                or (displayReagentData and displayReagentData.hasStale)
                or outputData.hasStale,
            selectionNotes = costReagentData and costReagentData.selectionNotes or nil,
            formula = economicData.formula,
            statUsages = ctx.v2StatUsages,
            economicChoices = ctx.v2EconomicChoices,
            rankMixPlan = ctx.rankMixPlan,
            -- A missing live operation snapshot must not turn a successful AH
            -- scan into an all-dash strategy list. When Blizzard does provide
            -- an all-high reachable quality, output pricing is pinned to it.
            rankMixStatus = ctx.rankMixReason == "saved-crafter-reach" and "saved"
                or (ctx.rankMixReason == "salvage-skill" or ctx.rankMixReason == "salvage-skill-unknown")
                    and "salvage"
                or ctx.rankMixPlan
                and (ctx.rankMixReason == "target-quality-unreachable" and "reachable" or "verified")
                or ctx.rankMixReason and "fallback" or nil,
            rankMixReason = ctx.rankMixReason,
            rankMixCrafter = ctx.rankMixCrafter,
            rankMixMaterialPolicy = GetInputRankPolicy(ctx.strat),
            rankMixTargetQuality = ctx.targetOutputQuality,
            rankMixOutputQuality = ctx.reachableOutputQuality,
            rankMixHighSkill = ctx.rankMixPlan and ctx.rankMixPlan.highSkill or nil,
            rankMixRequiredSkill = ctx.rankMixPlan and ctx.rankMixPlan.requiredSkill or nil,
            rankMixSkillDeficit = ctx.rankMixPlan and ctx.rankMixPlan.skillDeficit or nil,
            rankMixConcentrationCost = ctx.rankMixPlan and ctx.rankMixPlan.concentrationCost or nil,
            gearModeRequested = ctx.gearModeRequested,
            gearModeResolved = ctx.gearModeResolved,
            gearPresetMissing = ctx.gearPresetMissing and true or false,
        }
    end

    local function CalculateStratMetricsV2Once(strat, patchTag, craftQty, gearModeOverride, runtimeOverrides, globalStartingCrafts)
        local opts = GetOpts()
        local ahCut = opts.ahCut or GAM.C.AH_CUT
        local pdb = GetPatchDB(patchTag)
        local active = GetActiveRecipeView(strat)
        if not active or type(active.reagents) ~= "table" or #active.reagents == 0 then
            return nil
        end

        local ctx = BuildCalcContext(
            strat, active, patchTag, craftQty, opts, pdb, ahCut, runtimeOverrides,
            globalStartingCrafts)
        if type(PrepareOptimizedRecipeView) == "function" then
            local optimizedActive, rankMixPlan, rankMixReason, targetOutputQuality, reachableOutputQuality, rankMixCrafter =
                PrepareOptimizedRecipeView(ctx, strat, ctx.active, ctx.crafts)
            ctx.active = optimizedActive or ctx.active
            ctx.rankMixCrafter = rankMixCrafter
            ctx.rankMixPlan = rankMixPlan
            ctx.rankMixReason = rankMixReason
            ctx.targetOutputQuality = targetOutputQuality
            ctx.reachableOutputQuality = reachableOutputQuality
        end
        ctx.v2StatResolutions = {}
        ctx.v2StatUsages = {}
        ctx.v2EconomicChoices = {}
        ctx.v2ExecutionPlan = true
        ctx.gearModeOverride = gearModeOverride
        local costReagentData = BuildReagentMetrics(ctx)
        local outputData = BuildV2OutputMetrics(ctx)
        if not outputData then
            return nil
        end
        local economicData = BuildV2EconomicMetrics(ctx)
        local displayReagentData = BuildDisplayReagentMetrics(ctx, costReagentData and costReagentData.reagentResults)
        return BuildV2FinalMetrics(ctx, outputData, displayReagentData, costReagentData, economicData)
    end

    function Pricing.CalculateStratMetricsV2(strat, patchTag, craftQty, runtimeOverrides, globalStartingCrafts)
        if not strat then return nil end
        patchTag = patchTag or GAM.C.DEFAULT_PATCH
        craftQty = craftQty or 1

        local stats = GAM.CraftingStats
        local requested = stats and stats.GetGearModeForStrat
            and stats.GetGearModeForStrat(strat, patchTag)
            or "auto"
        local available = stats and stats.GetAvailableGearPresetModes
            and stats.GetAvailableGearPresetModes(strat)
            or { multicraft = false, resourcefulness = false }
        local autoModes = stats and stats.GetAutoGearPresetModes
            and stats.GetAutoGearPresetModes(strat) or available
        local resolved
        local metrics

        if requested == "multicraft" or requested == "resourcefulness" then
            resolved = requested
            metrics = CalculateStratMetricsV2Once(
                strat, patchTag, craftQty, requested,
                runtimeOverrides, globalStartingCrafts)
        elseif autoModes.multicraft and autoModes.resourcefulness then
            local multicraft = CalculateStratMetricsV2Once(
                strat, patchTag, craftQty, "multicraft", runtimeOverrides, globalStartingCrafts)
            local resourcefulness = CalculateStratMetricsV2Once(
                strat, patchTag, craftQty, "resourcefulness", runtimeOverrides, globalStartingCrafts)
            metrics, resolved = Engine.SelectGearMetrics(multicraft, resourcefulness)
        elseif autoModes.multicraft or autoModes.resourcefulness then
            resolved = autoModes.multicraft and "multicraft" or "resourcefulness"
            metrics = CalculateStratMetricsV2Once(
                strat, patchTag, craftQty, resolved, runtimeOverrides, globalStartingCrafts)
        else
            resolved = "current"
            metrics = CalculateStratMetricsV2Once(
                strat, patchTag, craftQty, nil, runtimeOverrides, globalStartingCrafts)
        end

        if metrics then
            metrics.gearModeRequested = requested
            metrics.gearModeResolved = resolved
            metrics.gearPresetMissing = requested ~= "auto"
                and not available[requested]
                or false
            if type(metrics.formula) == "table" then
                metrics.formula.gearModeRequested = requested
                metrics.formula.gearModeResolved = resolved
                metrics.formula.gearPresetMissing = metrics.gearPresetMissing
            end
        end
        return metrics
    end

    Pricing.GetFormulaV2 = GetFormulaV2
    Pricing.GetV2ExpectedOutputPerCraft = GetV2ExpectedOutputPerCraft
    return true
end
