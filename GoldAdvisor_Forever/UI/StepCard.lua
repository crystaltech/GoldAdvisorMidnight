-- GoldAdvisor_Forever/UI/StepCard.lua
-- One suggestion or next step: a colored bar, a title, a line or two saying
-- why, and its button. A card whose button acts can have a second, smaller one
-- to look first, which is not gold. Used by the Today and History tabs.
-- Module: GAM.UI.StepCard

local ADDON_NAME, GAM = ...
GAM.UI = GAM.UI or {}
local StepCard = {}
GAM.UI.StepCard = StepCard
local Common = GAM.UI.MainWindowCommon

local function Text(parent, size, template)
    local fs = parent:CreateFontString(nil, "OVERLAY", template)
    Common.ApplyFontSize(fs, size)
    fs:SetJustifyH("LEFT")
    return fs
end

-- actionLabel: the button's text, or nil for no button. color: the bar's
-- { r, g, b }. lookLabel: the second button's text, or nil. Returns the height
-- the card needs at its parent's width.
local function Fill(card, title, body, actionLabel, color, lookLabel)
    local band = Common.ThemeColor("band")
    card.action:SetShown(actionLabel and true or false)
    card.action:SetText(actionLabel or "")
    card.look:SetShown(lookLabel and true or false)
    card.look:SetText(lookLabel or "")
    card.title:ClearAllPoints(); card.title:SetPoint("TOPLEFT", 10, -5)
    if actionLabel then card.title:SetPoint("RIGHT", lookLabel and card.look or card.action, "LEFT", -6, 0) else card.title:SetPoint("RIGHT", -6, 0) end
    -- The body starts below the button so its first line is not covered.
    card.body:ClearAllPoints()
    card.body:SetPoint("TOPLEFT", card.title, "BOTTOMLEFT", 0, actionLabel and -9 or -3)
    card.body:SetPoint("RIGHT", -6, 0)
    card.title:SetText(title); card.body:SetText(body)
    card.title:SetTextColor(unpack(Common.ThemeColor("accent")))
    card.body:SetTextColor(unpack(Common.ThemeColor("body")))
    card.bar:SetColorTexture(color[1], color[2], color[3], 1)
    card.bg:SetColorTexture(band[1], band[2], band[3], band[4] or 1)
    -- Both can take several lines. The widths repeat the anchors above, because the
    -- card itself is placed only after its height is known.
    local width = card:GetParent():GetWidth() - 16
    card.body:SetWidth(math.max(1, width))
    if actionLabel then width = width - card.action:GetWidth() - 6 end
    if lookLabel then width = width - card.look:GetWidth() - 4 end
    card.title:SetWidth(math.max(1, width))
    return (actionLabel and 20 or 14) + card.title:GetStringHeight() + card.body:GetStringHeight()
end

function StepCard.Create(parent)
    local card = CreateFrame("Frame", nil, parent)
    card.bar = card:CreateTexture(nil, "ARTWORK"); card.bar:SetWidth(3)
    card.bar:SetPoint("TOPLEFT"); card.bar:SetPoint("BOTTOMLEFT")
    card.bg = card:CreateTexture(nil, "BACKGROUND"); card.bg:SetAllPoints()
    card.action = CreateFrame("Button", nil, card, "UIPanelButtonTemplate")
    card.action:SetSize(118, 20); card.action:SetPoint("TOPRIGHT", -6, -4)
    Common.StyleComfortableButton(card.action, true)
    card.look = CreateFrame("Button", nil, card, "UIPanelButtonTemplate")
    card.look:SetSize(54, 20); card.look:SetPoint("RIGHT", card.action, "LEFT", -4, 0)
    Common.StyleComfortableButton(card.look, false)
    card.look:Hide()
    card.title = Text(card, 12, "GameFontNormal")
    card.body = Text(card, 11, "GameFontHighlightSmall"); card.body:SetWordWrap(true)
    card.Fill = Fill
    return card
end
