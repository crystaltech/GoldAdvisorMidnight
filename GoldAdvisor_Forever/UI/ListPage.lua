-- GoldAdvisor_Forever/UI/ListPage.lua
-- A page of the Strats tab listing items: a name, a line below it and one
-- value per row, details in the tooltip, and a button that scans their prices. Rows can
-- have a box to tick.
-- Module: GAM.UI.ListPage

local ADDON_NAME, GAM = ...
GAM.UI = GAM.UI or {}
local ListPage = {}
GAM.UI.ListPage = ListPage
local Common = GAM.UI.MainWindowCommon

local ROW_HEIGHT, VALUE_WIDTH = 36, 110
local NAME_LOAD_REDRAW_SECONDS = 0.3   -- item names arrive one by one

local function Text(parent, size)
    local fs = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    Common.ApplyFontSize(fs, size)
    fs:SetJustifyH("LEFT"); fs:SetWordWrap(false)
    return fs
end

local function CreateRow(content, index, options)
    local row = CreateFrame("Frame", nil, content)
    row:SetHeight(ROW_HEIGHT)
    row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -(index - 1) * ROW_HEIGHT)
    row:SetPoint("RIGHT", content, "RIGHT", 0, 0)
    row.bg = row:CreateTexture(nil, "BACKGROUND"); row.bg:SetAllPoints()
    row.value = Text(row, 12); row.value:SetPoint("RIGHT", -6, 0)
    row.value:SetWidth(VALUE_WIDTH); row.value:SetJustifyH("RIGHT")
    row.name = Text(row, 12); row.name:SetPoint("TOPLEFT", 6, -4); row.name:SetPoint("RIGHT", row.value, "LEFT", -6, 0)
    row.detail = Text(row, 11); row.detail:SetPoint("TOPLEFT", row.name, "BOTTOMLEFT", 0, -3)
    row.detail:SetPoint("RIGHT", row.value, "LEFT", -6, 0)
    row:EnableMouse(true)
    row._metricTooltip = true   -- its tooltip lists cost and stock itself
    row:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        options.showTooltip(GameTooltip, self.entry.item)
        GameTooltip:Show()
    end)
    row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    if options.onTick then
        row.tick = CreateFrame("CheckButton", nil, row, "UICheckButtonTemplate")
        row.tick:SetSize(24, 24); row.tick:SetPoint("LEFT", 0, 0)
        row.tick:SetScript("OnClick", function(self) options.onTick(row.entry.item, self:GetChecked() and true or false) end)
        row.name:SetPoint("TOPLEFT", 28, -4)
    end
    return row
end

-- options: title, valueTitle, footer, scanLabel, scanTip (texts), empty (what to
--   say when there are no rows, a text or a function returning it; only for a page
--   that can be empty), and
--   scan()     starts the scan; false away from the Auction House
--   entries()  returns the rows { item, name, held, detail, value, muted }, and
--              whether the game still has to load an item name
--   showTooltip(tooltip, item)
--   onTick(item, on)  optional: rows with a ticked field (true or false) get a box
-- bottomSpace: room kept free below the footer for the page's own button (optional).
-- Returns the function that redraws the page, and the page's frame. The page's top left corner is
-- left free for the way back to the list.
function ListPage.Create(parent, options)
    local L = GAM.L
    local rows, nameEvents, redrawQueued = {}, CreateFrame("Frame"), false
    local host = CreateFrame("Frame", nil, parent)
    host:SetAllPoints(parent)
    local scanButton = CreateFrame("Button", nil, host, "UIPanelButtonTemplate")
    scanButton:SetSize(140, 24); scanButton:SetPoint("TOPRIGHT", -4, 0)
    scanButton:SetText(options.scanLabel)
    -- One gold button per page: the page's own button when it has one, else the scan.
    Common.StyleComfortableButton(scanButton, not options.bottomSpace)
    Common.AttachButtonTooltip(scanButton, options.scanLabel, options.scanTip)
    local header = Text(host, 12); header:SetPoint("TOPLEFT", 12, -34)
    header:SetText(options.title)
    local headerValue = Text(host, 12); headerValue:SetPoint("TOPRIGHT", -30, -34)
    headerValue:SetText(options.valueTitle)
    local scroll = CreateFrame("ScrollFrame", nil, host, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", host, "TOPLEFT", 6, -52)
    scroll:SetPoint("BOTTOMRIGHT", host, "BOTTOMRIGHT", -24, 34 + (options.bottomSpace or 0))
    local content = CreateFrame("Frame", nil, scroll); content:SetSize(400, 1); scroll:SetScrollChild(content)
    local footer = Text(host, 10); footer:SetWordWrap(true)
    footer:SetPoint("BOTTOMLEFT", 6, 4 + (options.bottomSpace or 0)); footer:SetPoint("RIGHT", -6, 0)
    footer:SetText(options.footer)
    local empty = Text(content, 12); empty:SetWordWrap(true)
    empty:SetPoint("TOPLEFT", 6, -10); empty:SetPoint("RIGHT", -6, 0)

    local function Refresh()
        -- Visible, not just shown: the page stays shown inside a closed window.
        if not host:IsVisible() then return end
        local accent, body, muted, band = Common.ThemeColor("accent"), Common.ThemeColor("body"),
            Common.ThemeColor("muted"), Common.ThemeColor("band")
        local entries, namesMissing = options.entries()
        content:SetWidth(math.max(1, scroll:GetWidth()))
        for index, entry in ipairs(entries) do
            local row = rows[index] or CreateRow(content, index, options)
            rows[index], row.entry = row, entry
            row:Show()
            if row.tick then row.tick:SetShown(entry.ticked ~= nil); row.tick:SetChecked(entry.ticked) end
            row.name:SetText((entry.held or 0) > 0 and entry.name .. "  " .. Common.ThemeHex("body")
                .. string.format(L["LP_HELD"], entry.held) .. "|r" or entry.name)
            row.detail:SetText(entry.detail)
            row.value:SetText(entry.value or "—")
            row.name:SetTextColor(unpack(entry.muted and muted or accent))
            row.detail:SetTextColor(unpack(entry.muted and muted or body))
            row.value:SetTextColor(unpack(body))
            row.bg:SetColorTexture(band[1], band[2], band[3], index % 2 == 1 and (band[4] or 1) or 0)
        end
        for index = #entries + 1, #rows do rows[index]:Hide() end
        empty:SetShown(#entries == 0); empty:SetTextColor(unpack(muted))
        if #entries == 0 then empty:SetText(type(options.empty) == "function" and options.empty() or options.empty or "") end
        header:SetTextColor(unpack(accent)); headerValue:SetTextColor(unpack(accent)); footer:SetTextColor(unpack(muted))
        content:SetHeight(math.max(1, #entries * ROW_HEIGHT))
        -- Redraw as the game delivers the names it had not loaded yet.
        if namesMissing then nameEvents:RegisterEvent("ITEM_DATA_LOAD_RESULT") else nameEvents:UnregisterAllEvents() end
    end
    if GAM.Log and GAM.Log.Timed then Refresh = GAM.Log.Timed(options.title .. " redraw", Refresh) end

    scanButton:SetScript("OnClick", function()
        if options.scan() then Refresh() else print("|cffff8800[GAF]|r " .. L["ERR_NO_AH"]) end
    end)
    nameEvents:SetScript("OnEvent", function()
        if redrawQueued then return end
        redrawQueued = true
        C_Timer.After(NAME_LOAD_REDRAW_SECONDS, function() redrawQueued = false; Refresh() end)
    end)
    scroll:SetScript("OnSizeChanged", function() Refresh() end)
    host:SetScript("OnShow", function() Refresh() end)
    host:SetScript("OnHide", function() nameEvents:UnregisterAllEvents() end)
    GAM.Posting.OnChange(function() Refresh() end)
    return Refresh, host
end
