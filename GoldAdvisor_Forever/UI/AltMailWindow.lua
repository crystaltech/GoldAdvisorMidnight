-- GoldAdvisor_Forever/UI/AltMailWindow.lua
-- The Mail to alts page of the Strats tab, opened from the Tools menu or a Today card:
-- pick a character, tick what to send, one button.
-- Module: GAM.UI.AltMailWindow

local ADDON_NAME, GAM = ...
GAM.UI = GAM.UI or {}
local UI = {}
GAM.UI.AltMailWindow = UI
local Common = GAM.UI.MainWindowCommon

local ROW_HEIGHT, TOP = 26, 30          -- the way back to the list is above TOP
local NAME_WIDTH, NAME_HEIGHT, GAP = 118, 22, 4
local MAX_NAMES = 12
local host, header, scroll, content, footer, status, sendButton
local nameButtons, rows = {}, {}
local editing = false

local function L(key, ...) return string.format(GAM.L[key], ...) end

local function Text(parent, size)
    local fs = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    Common.ApplyFontSize(fs, size)
    fs:SetJustifyH("LEFT"); fs:SetWordWrap(false)
    return fs
end

local function NameButton(index)
    if nameButtons[index] then return nameButtons[index] end
    local button = CreateFrame("Button", nil, host, "UIPanelButtonTemplate")
    button:SetSize(NAME_WIDTH, NAME_HEIGHT)
    button:SetScript("OnClick", function(self) GAM.AltMail.SetRecipient(self.key); UI.Refresh() end)
    button:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(GAM.OtherCharacters.Name(self.key), 1, 1, 1)
        GameTooltip:AddLine(L("AM_LAST_PLAYED", Common.FormatAge(GAM.OtherCharacters.LastPlayed(self.key))), 1, 0.82, 0, true)
        GameTooltip:Show()
    end)
    button:SetScript("OnLeave", function() GameTooltip:Hide() end)
    nameButtons[index] = button
    return button
end

local function Row(index)
    if rows[index] then return rows[index] end
    local row = CreateFrame("Frame", nil, content)
    row:SetHeight(ROW_HEIGHT)
    row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -(index - 1) * ROW_HEIGHT)
    row:SetPoint("RIGHT", content, "RIGHT", 0, 0)
    row.bg = row:CreateTexture(nil, "BACKGROUND"); row.bg:SetAllPoints()
    row.tick = CreateFrame("CheckButton", nil, row, "UICheckButtonTemplate")
    row.tick:SetSize(22, 22); row.tick:SetPoint("LEFT", 0, 0)
    row.tick:SetScript("OnClick", function(self)
        GAM.AltMail.SetEdit(UI.recipient, row.data.itemID, "on", self:GetChecked() and true or false)
        UI.Refresh()
    end)
    row.icon = row:CreateTexture(nil, "ARTWORK"); row.icon:SetSize(16, 16); row.icon:SetPoint("LEFT", 24, 0)
    local qty = CreateFrame("EditBox", nil, row, "InputBoxTemplate")
    qty:SetSize(48, 20); qty:SetPoint("RIGHT", -6, 0)
    qty:SetAutoFocus(false); qty:SetNumeric(true); qty:SetJustifyH("RIGHT")
    qty:SetTextInsets(0, 6, 0, 0)   -- clear of the right border
    qty:SetScript("OnEditFocusGained", function(self) editing = true; self:HighlightText() end)
    qty:SetScript("OnEscapePressed", function(self) self.cancel = true; self:ClearFocus() end)
    qty:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    qty:SetScript("OnEditFocusLost", function(self)
        editing = false
        local value = tonumber(self:GetText())
        if not self.cancel and value and value > 0 then
            GAM.AltMail.SetEdit(UI.recipient, row.data.itemID, "qty", math.floor(value))
        end
        self.cancel = nil
        UI.Refresh()
    end)
    row.qty = qty
    row.need = Text(row, 11); row.need:SetPoint("RIGHT", qty, "LEFT", -12, 0); row.need:SetJustifyH("RIGHT")
    row.name = Text(row, 11); row.name:SetPoint("LEFT", row.icon, "RIGHT", 4, 0); row.name:SetPoint("RIGHT", row.need, "LEFT", -6, 0)
    row:EnableMouse(true)
    row:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetItemByID(self.data.itemID)
        if self.data.free < self.data.have then
            GameTooltip:AddLine(L("AM_TIP_RESERVED", self.data.have - self.data.free), 1, 0.77, 0.42, true)
        end
        GameTooltip:Show()
    end)
    row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    rows[index] = row
    return row
end

-- The characters to choose from, as many beside each other as fit. Returns their height.
local function DrawNames(recipient)
    local keys = GAM.OtherCharacters.Keys()
    table.sort(keys, function(a, b) return GAM.OtherCharacters.LastPlayed(a) > GAM.OtherCharacters.LastPlayed(b) end)
    local perLine = math.max(1, math.floor((host:GetWidth() - 6) / (NAME_WIDTH + GAP)))
    local shown = math.min(#keys, MAX_NAMES)
    for index = 1, shown do
        local button = NameButton(index)
        button.key = keys[index]
        button:SetText(GAM.OtherCharacters.Name(keys[index]))
        button:ClearAllPoints()
        button:SetPoint("TOPLEFT", host, "TOPLEFT", 6 + ((index - 1) % perLine) * (NAME_WIDTH + GAP),
            -TOP - math.floor((index - 1) / perLine) * (NAME_HEIGHT + GAP))
        Common.StyleComfortableButton(button, keys[index] == recipient)
        button:SetEnabled(not GAM.AltMail.IsBusy())
        button:Show()
    end
    for index = shown + 1, #nameButtons do nameButtons[index]:Hide() end
    return math.ceil(shown / perLine) * (NAME_HEIGHT + GAP)
end

local function DrawButton(recipient, list)
    local ticked, mail = 0, GAM.AltMail.PlanMail(list)
    for _, row in ipairs(list) do if row.on and row.qty > 0 then ticked = ticked + 1 end end
    local label
    if not GAM.AltMail.session.open then label = L("AM_OPEN_MAILBOX")
    elseif ticked == 0 then label = L("AM_NOTHING_TICKED")
    else label = L(ticked == 1 and "AM_SEND_ONE" or "AM_SEND", ticked, GAM.OtherCharacters.Name(recipient)) end
    sendButton:SetText(label)
    sendButton:SetEnabled(GAM.AltMail.session.open and ticked > 0)
    status:SetText(GAM.AltMail.session.message or (mail.more and L("AM_MORE", ATTACHMENTS_MAX_SEND or 12)) or "")
end

function UI.Refresh()
    -- Visible, not just shown: the page stays shown inside a closed window.
    if not (host and host:IsVisible()) or editing then return end
    if GAM.AltMail.IsBusy() then   -- the stacks being mailed are locked: keep the list as it was
        sendButton:SetText(L("AM_SENDING")); sendButton:SetEnabled(false)
        return
    end
    local accent, body, muted, band = Common.ThemeColor("accent"), Common.ThemeColor("body"),
        Common.ThemeColor("muted"), Common.ThemeColor("band")
    local recipient = GAM.AltMail.Recipient()
    UI.recipient = recipient
    local top = TOP + DrawNames(recipient) + 4
    local list = recipient and GAM.AltMail.Rows(recipient) or {}
    header:ClearAllPoints(); header:SetPoint("TOPLEFT", 12, -top); header:SetPoint("RIGHT", -30, 0)
    header:SetText(not recipient and L("AM_NO_CHARACTERS") or #list == 0 and L("AM_NO_ITEMS")
        or L("AM_ITEMS", GAM.OtherCharacters.Name(recipient)))
    scroll:SetPoint("TOPLEFT", host, "TOPLEFT", 6, -top - (recipient and 20 or 48))
    content:SetWidth(math.max(1, scroll:GetWidth()))
    for index, data in ipairs(list) do
        local row = Row(index)
        row.data = data
        row:Show()
        row.tick:SetChecked(data.on)
        row.icon:SetTexture(C_Item.GetItemIconByID(data.itemID))
        row.name:SetText((GAM.ItemCost.Name(data.itemID)) .. "  " .. Common.ThemeHex("muted") .. "(" .. data.have .. ")|r")
        row.need:SetText(data.need > 0 and L("AM_NEEDS", data.need) or "")
        row.qty:SetText(tostring(data.qty))
        row.name:SetTextColor(unpack(body)); row.need:SetTextColor(unpack(accent))
        row.name:SetAlpha(data.on and 1 or 0.6)
        row.bg:SetColorTexture(band[1], band[2], band[3], index % 2 == 1 and (band[4] or 1) or 0)
    end
    for index = #list + 1, #rows do rows[index]:Hide() end
    content:SetHeight(math.max(1, #list * ROW_HEIGHT))
    header:SetTextColor(unpack(accent)); footer:SetTextColor(unpack(muted)); status:SetTextColor(unpack(accent))
    DrawButton(recipient, list)
end
if GAM.Log and GAM.Log.Timed then UI.Refresh = GAM.Log.Timed("Mail to alts redraw", UI.Refresh) end

function UI.Embed(parent)
    if host then return end
    host = CreateFrame("Frame", nil, parent)
    host:SetAllPoints(parent)
    header = Text(host, 12); header:SetWordWrap(true)
    footer = Text(host, 10); footer:SetWordWrap(true)
    footer:SetPoint("BOTTOMLEFT", 6, 36); footer:SetPoint("RIGHT", -6, 0); footer:SetText(L("AM_FOOTER"))
    status = Text(host, 11); status:SetWordWrap(true)
    status:SetPoint("BOTTOMLEFT", 6, 64); status:SetPoint("RIGHT", -6, 0)
    scroll = CreateFrame("ScrollFrame", nil, host, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("BOTTOMRIGHT", host, "BOTTOMRIGHT", -24, 92)
    content = CreateFrame("Frame", nil, scroll); content:SetSize(400, 1); scroll:SetScrollChild(content)
    scroll:SetScript("OnSizeChanged", function() UI.Refresh() end)
    sendButton = CreateFrame("Button", nil, host, "UIPanelButtonTemplate")
    sendButton:SetHeight(28); sendButton:SetPoint("BOTTOMLEFT", 6, 4); sendButton:SetPoint("BOTTOMRIGHT", -6, 4)
    Common.StyleComfortableButton(sendButton, true)
    sendButton:SetScript("OnClick", function() GAM.AltMail.Send(); UI.Refresh() end)
    host:SetScript("OnShow", function() UI.Refresh() end)
    GAM.Posting.OnChange(function() UI.Refresh() end)
end
