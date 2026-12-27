-- GoldAdvisor_Forever/Demand.lua
-- How well an item sells: from your own sales and expired auctions, and TSM's
-- regional average when it has one. Shown to the player and used to order
-- Today's good crafts; prices, costs and profit never read it.
-- Module: GAM.Demand

local ADDON_NAME, GAM = ...
local function L(key, ...) return string.format(GAM.L[key], ...) end

local Demand = {}
GAM.Demand = Demand

Demand.MIN_RESULTS = 10   -- finished auctions (units) before an item is said to sell badly

-- "sells": you sold some; "poor": more expired than sold; "unknown": none sold
-- yet and too few expired to tell.
function Demand.Level(results)
    if results.expired > results.sold and results.sold + results.expired >= Demand.MIN_RESULTS then return "poor" end
    return results.sold > 0 and "sells" or "unknown"
end

local function PerDay(rate) return string.format(rate < 10 and "%.1f" or "%.0f", rate) end

-- One short line, or nil when nothing is known. The second value is true for
-- an item that sells badly.
function Demand.Describe(itemID)
    local results = GAM.Stock.Results(itemID)
    local sold, finished = results.sold, results.sold + results.expired
    if Demand.Level(results) == "poor" then return L("DM_POOR", sold, finished), true end
    if results.perDay then return L("DM_SELLS", PerDay(results.perDay), sold, finished) end
    if sold > 0 then return L("DM_NOT_LATELY", sold, finished, GAM.Stock.RECENT_DAYS) end
    if finished > 0 then return L("DM_ONLY_EXPIRED", finished) end
    local regional = GAM.TSMSaleRate.SoldPerDay(itemID)
    return regional and L("DM_REGION", PerDay(regional)) or nil
end

-- What the line is based on, for its tooltip.
function Demand.Tooltip(itemID)
    local results, lines = GAM.Stock.Results(itemID), { L("DM_TIP_BODY", GAM.Stock.RATE_DAYS) }
    if results.last then
        lines[#lines + 1] = L("DM_TIP_RESULTS", results.sold, results.expired)
        lines[#lines + 1] = L("DM_TIP_DATES", date("%b %d", results.first), date("%b %d", results.last))
    else
        lines[#lines + 1] = L("DM_NONE")
    end
    local regional, rate = GAM.TSMSaleRate.SoldPerDay(itemID), GAM.TSMSaleRate.Get(itemID)
    if regional then lines[#lines + 1] = L("DM_TIP_REGION", PerDay(regional)) end
    if rate then lines[#lines + 1] = L("DM_TIP_RATE", rate * 100) end
    return table.concat(lines, "\n")
end
