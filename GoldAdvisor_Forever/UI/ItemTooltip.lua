-- GoldAdvisor_Forever/UI/ItemTooltip.lua
-- Lines on the game's item tooltips for items a strategy makes or uses: what
-- one costs to craft, the profit after the cut, how many you own and how it sells;
-- on a Waylaid Crate, what fills it, and on a Craftsman's Writ, what it asks for.
-- Off with one switch in Settings (options.itemTooltips).
-- Module: GAM.UI.ItemTooltip

local ADDON_NAME, GAM = ...
GAM.UI = GAM.UI or {}
local ItemTooltip = {}
GAM.UI.ItemTooltip = ItemTooltip
local Common = GAM.UI.MainWindowCommon

local MARKET_LABELS = { Alliance = "UI_AH_ALLIANCE", Horde = "UI_AH_HORDE", Neutral = "UI_AH_NEUTRAL" }

-- The estimate for one item, from the Strats tab's numbers. An item several
-- recipes make uses the dearest one, like Posting's break-even. Returns the
-- result and its output entry, or nil.
local function CraftEstimate(itemID)
    local best, bestOutput, bestCost
    for _, strat in ipairs(GAM.Posting.OutputIndex()[itemID] or {}) do
        local result = GAM.PricingFacade.CalculateCurrent(strat, strat.patchTag)
        local output = result and #result.outputs == 1 and result.outputs[1]
        if output and (output.expectedQtyRaw or 0) > 0 then
            local cost = result.expectedConsumedCostFull / output.expectedQtyRaw
            if not best or cost > bestCost then best, bestOutput, bestCost = result, output, cost end
        end
    end
    return best, bestOutput
end

-- Adds cost and profit; returns why the profit counts on less than the lowest listing, if it does.
local function AddCraftLines(lines, itemID)
    local result, output = CraftEstimate(itemID)
    if not result then return end
    local L, missing = GAM.L, {}
    for _, name in ipairs(result.missingPrices) do
        if not (output.missingPrice and name == output.name) then missing[#missing + 1] = name end
    end
    if #missing > 0 then
        -- Never scanned: nothing useful to say yet.
        if not output.missingPrice then
            local names = missing[1] .. (#missing > 1 and string.format(L["TD_AND_MORE"], #missing - 1) or "")
            lines[#lines + 1] = { L["IT_COST"], string.format(L["IT_NO_PRICE_FOR"], names) }
        end
        return
    end
    lines[#lines + 1] = { L["IT_COST"], GAM.Pricing.FormatPrice(math.floor(result.expectedConsumedCostFull / output.expectedQtyRaw)) }
    local profit = result.profit and Common.SignedMoney(math.floor(result.profit / output.expectedQtyRaw))
    if profit and output.vendorPrice then profit = profit .. " " .. L["IT_VENDOR"] end
    lines[#lines + 1] = { L["IT_PROFIT"], profit or L["IT_NO_SALE_PRICE"] }
    return GAM.Pricing.ExpectedSaleNote(output)
end

local function OwnedText(itemID)
    local L, owned = GAM.L, GAM.Stock.Owned(itemID)
    if owned.total <= 0 then return nil end
    if owned.held == owned.total then return tostring(owned.total) end
    local parts = {}
    for _, part in ipairs({ { owned.held, "IT_HERE" }, { owned.listed, "IT_LISTED" }, { owned.mail, "IT_IN_MAIL" },
            { owned.others, "IT_ON_OTHERS" } }) do
        if part[1] > 0 then parts[#parts + 1] = string.format(L[part[2]], part[1]) end
    end
    return string.format("%d (%s)", owned.total, table.concat(parts, ", "))
end

local function AddHeader(tooltip, pricedItemID)
    -- Which prices these are, and how old.
    local entry, market = GAM:GetRealmCache()[pricedItemID], GAM.L[MARKET_LABELS[GAM.Market.GetActive()]]
    tooltip:AddDoubleLine(GAM.C.ADDON_DISPLAY_NAME, entry and (market .. ", " .. Common.FormatAge(entry.ts)) or market,
        1, 0.82, 0, 0.6, 0.6, 0.6)
end

-- A Waylaid Crate: everything that fills it, the cheapest in gold.
local function AddCrateLines(tooltip, crateID)
    local crate = GAM.Crates.Get(crateID)
    AddHeader(tooltip, crate.best and crate.best.itemID or crateID)
    for _, line in ipairs(GAM.Crates.TooltipLines(crate)) do
        local g, b = line[3] and 0.82 or 1, line[3] and 0 or 1
        tooltip:AddDoubleLine(line[1], line[2], 0.8, 0.8, 0.85, 1, g, b)
    end
end

local function AddWritLines(tooltip, writID)
    local writ = GAM.Writs.Get(writID)
    AddHeader(tooltip, writ.bundle.itemID)
    for _, line in ipairs(GAM.Writs.TooltipLines(writ)) do tooltip:AddDoubleLine(line[1], line[2], 0.8, 0.8, 0.85, 1, 1, 1) end
end

local function AddLines(tooltip, itemID)
    if GAM.Crates.IsCrate(itemID) then AddCrateLines(tooltip, itemID); return end
    if GAM.Writs.IsWrit(itemID) then AddWritLines(tooltip, itemID); return end
    if not (GAM.Posting.OutputIndex()[itemID] or GAM.Posting.ReagentIndex()[itemID]) then return end
    local L, lines = GAM.L, {}
    local saleNote = AddCraftLines(lines, itemID)
    local disenchant, missing = GAM.Disenchant.Describe(itemID)
    -- Before any scan a missing price says nothing useful.
    if disenchant and (not missing or #lines > 0) then lines[#lines + 1] = { L["IT_DISENCHANT"], disenchant } end
    local priced = #lines > 0
    local owned = OwnedText(itemID)
    if owned then lines[#lines + 1] = { L["IT_OWNED"], owned } end
    local demand, poor = GAM.Demand.Describe(itemID)
    if demand then lines[#lines + 1] = { L["IT_DEMAND"], poor and "|cffffaa33" .. demand .. "|r" or demand } end
    if #lines == 0 then return end
    if priced then
        AddHeader(tooltip, itemID)
    else
        tooltip:AddLine(GAM.C.ADDON_DISPLAY_NAME, 1, 0.82, 0)
    end
    for _, line in ipairs(lines) do tooltip:AddDoubleLine(line[1], line[2], 0.8, 0.8, 0.85, 1, 1, 1) end
    if saleNote then tooltip:AddLine(saleNote, 1, 0.82, 0, true) end
end

local function OnItemTooltip(tooltip, data)
    if tooltip ~= GameTooltip and tooltip ~= ItemRefTooltip then return end
    if not (GAM.db and GAM.db.options.itemTooltips) then return end
    -- The game can hide an item's ID from addons; such a value must not be compared or used as a key.
    if issecretvalue and issecretvalue(data.id) or not data.id then return end
    -- GAF's own strategy rows list cost, value and stock themselves.
    local owner = tooltip:GetOwner()
    if owner and owner._metricTooltip then return end
    AddLines(tooltip, data.id)
end

function ItemTooltip.Init()
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tooltip, data)
        GAM.Log.Try("Item tooltip", OnItemTooltip, tooltip, data)
    end)
end
