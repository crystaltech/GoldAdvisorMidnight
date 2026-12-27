-- GoldAdvisor_Forever/UI/WritWindow.lua
-- The Craftsman's Writs page of the Strats tab, opened from its profession
-- menu: every writ with what its item costs, the cheapest reputation first.
-- Module: GAM.UI.WritWindow

local ADDON_NAME, GAM = ...
GAM.UI = GAM.UI or {}
local UI = {}
GAM.UI.WritWindow = UI

local function L(key, ...) return string.format(GAM.L[key], ...) end

local function ShowTooltip(tooltip, writ)
    tooltip:SetText(GAM.ItemCost.Name(writ.itemID), 1, 0.82, 0)
    for _, line in ipairs(GAM.Writs.TooltipLines(writ)) do
        tooltip:AddDoubleLine(line[1], line[2], 0.8, 0.8, 0.85, 1, 1, 1)
    end
    tooltip:AddLine(L("WR_TIP_NOTE"), 0.65, 0.65, 0.65, true)
end

local function Detail(writ)
    if writ.done then return writ.held > 0 and L("WR_DONE_HELD", writ.held) or L("WR_DONE_ROW") end
    local text = L("WR_ROW", GAM.ItemCost.BundleCost(writ.bundle), GAM.Writs.WritCost(writ)) .. " "
        .. L("WR_ROW_REPUTATION", writ.reputation)
    return writ.usable and text or L("CR_NEEDS_LEVEL", writ.level) .. " " .. text
end

local function Entries()
    local entries, namesMissing = {}, false
    for index, writ in ipairs(GAM.Writs.List()) do
        local name, loaded = GAM.Writs.ItemName(writ)
        namesMissing = namesMissing or not loaded
        -- The row says itself whether you have the writ: "you have 1" beside the
        -- item's name would read as the item.
        entries[index] = { item = writ, name = name, held = 0, detail = Detail(writ), muted = writ.done or not writ.usable,
            value = writ.done and L("WR_DONE") or writ.perReputation and GAM.Pricing.FormatPrice(math.floor(writ.perReputation)) }
    end
    return entries, namesMissing
end

function UI.Embed(parent)
    UI.Refresh = GAM.UI.ListPage.Create(parent, { title = L("WR_TITLE"), valueTitle = L("WR_PER_REPUTATION"),
        footer = L("WR_FOOTER"), scanLabel = L("WR_SCAN"), scanTip = L("WR_SCAN_TIP"), scan = GAM.Writs.Scan,
        entries = Entries, showTooltip = ShowTooltip })
end
