-- GoldAdvisor_Forever/UI/RecipesToLearnWindow.lua
-- The Recipes to Learn page of the Strats tab, opened from the Tools menu:
-- recipes you lack that would make a profit, the quickest to pay back first.
-- Module: GAM.UI.RecipesToLearnWindow

local ADDON_NAME, GAM = ...
GAM.UI = GAM.UI or {}
local UI = {}
GAM.UI.RecipesToLearnWindow = UI

local function L(key, ...) return string.format(GAM.L[key], ...) end

local function ShowTooltip(tooltip, recipe)
    tooltip:SetText(recipe.name, 1, 0.82, 0)
    for _, line in ipairs(GAM.RecipesToLearn.TooltipLines(recipe)) do
        if line[2] then tooltip:AddDoubleLine(line[1], line[2], 0.8, 0.8, 0.85, 1, 1, 1)
        else tooltip:AddLine(line[1], 0.8, 0.8, 0.85, true) end
    end
    tooltip:AddLine(L("RL_TIP_NOTE"), 0.65, 0.65, 0.65, true)
end

local function Entries()
    local entries = {}
    for index, recipe in ipairs(GAM.RecipesToLearn.List()) do
        local detail = L("RL_ROW", GAM.Pricing.FormatPrice(math.floor(recipe.perCraft)), GAM.RecipesToLearn.HowText(recipe))
        local needs = GAM.RecipesToLearn.NeedsText(recipe)
        entries[index] = { item = recipe, name = recipe.name, held = 0, detail = needs and needs .. " " .. detail or detail,
            muted = not recipe.ready, value = recipe.from == "have" and L("RL_USE") or recipe.crafts and tostring(recipe.crafts) }
    end
    return entries, false
end

function UI.Embed(parent)
    UI.Refresh = GAM.UI.ListPage.Create(parent, { title = L("RL_TITLE"), valueTitle = L("RL_PAYBACK"),
        footer = L("RL_FOOTER"), empty = GAM.RecipesToLearn.EmptyText, scanLabel = L("RL_SCAN"), scanTip = L("RL_SCAN_TIP"),
        scan = GAM.RecipesToLearn.Scan, entries = Entries, showTooltip = ShowTooltip })
    GAM.Today.OnPriced(function() UI.Refresh() end)
end
