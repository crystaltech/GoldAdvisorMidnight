-- GoldAdvisor_Forever/UI/InputPopup.lua
-- One small window that asks for one value: your price for a material, or how
-- many of an item to keep in stock.
-- Module: GAM.UI.InputPopup

local ADDON_NAME, GAM = ...
GAM.UI = GAM.UI or {}
local InputPopup = {}
GAM.UI.InputPopup = InputPopup

local WindowManager = GAM.UI.WindowManager
local popup

local function BuildPopup()
    popup = CreateFrame("Frame", GAM.RuntimeName("GAMManualPricePopup"), UIParent, "BackdropTemplate")
    popup:SetSize(340, 150)
    popup:SetPoint("CENTER")
    popup:SetMovable(true)
    popup:EnableMouse(true)
    popup:RegisterForDrag("LeftButton")
    popup:SetScript("OnDragStart", popup.StartMoving)
    popup:SetScript("OnDragStop", popup.StopMovingOrSizing)
    popup:SetClampedToScreen(true)
    popup:SetBackdrop({
        bgFile   = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        tile = true, tileSize = 32, edgeSize = 32,
        insets = { left = 11, right = 12, top = 12, bottom = 11 },
    })
    popup:SetBackdropColor(0, 0, 0, 1)
    popup:Hide()
    WindowManager.Register(popup, "modal")

    popup.title = popup:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    popup._gamTitle = popup.title
    popup.title:SetPoint("TOPLEFT", popup, "TOPLEFT", 20, -18)
    popup.title:SetPoint("TOPRIGHT", popup, "TOPRIGHT", -20, -18)
    popup.title:SetJustifyH("LEFT")
    popup.title:SetWordWrap(false)

    popup.info = popup:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    popup.info:SetPoint("TOPLEFT", popup.title, "BOTTOMLEFT", 0, -6)
    popup.info:SetJustifyH("LEFT")

    local editBox = CreateFrame("EditBox", nil, popup, "InputBoxTemplate")
    editBox:SetSize(140, 24)
    editBox:SetPoint("TOPLEFT", popup.info, "BOTTOMLEFT", 6, -8)
    editBox:SetAutoFocus(false)
    editBox:SetMaxLetters(20)
    popup.editBox = editBox

    popup.help = popup:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    popup.help:SetPoint("LEFT", editBox, "RIGHT", 8, 0)
    popup.help:SetTextColor(0.68, 0.68, 0.72)

    local function Close() popup:Hide() end
    local function Save()
        local problem = popup.request.onSave(editBox:GetText())
        if problem then popup.info:SetText("|cffff5555" .. problem .. "|r") else Close() end
    end
    local function Clear()
        popup.request.onClear()
        Close()
    end
    editBox:SetScript("OnEnterPressed", Save)
    editBox:SetScript("OnEscapePressed", Close)

    local saveBtn = CreateFrame("Button", nil, popup, "UIPanelButtonTemplate")
    saveBtn:SetSize(90, 22)
    saveBtn:SetPoint("BOTTOMRIGHT", popup, "BOTTOMRIGHT", -16, 14)
    saveBtn:SetScript("OnClick", Save)
    popup.saveBtn = saveBtn

    local clearBtn = CreateFrame("Button", nil, popup, "UIPanelButtonTemplate")
    clearBtn:SetSize(110, 22)
    clearBtn:SetPoint("RIGHT", saveBtn, "LEFT", -6, 0)
    clearBtn:SetScript("OnClick", Clear)
    popup.clearBtn = clearBtn

    local cancelBtn = CreateFrame("Button", nil, popup, "UIPanelButtonTemplate")
    cancelBtn:SetSize(80, 22)
    cancelBtn:SetPoint("RIGHT", clearBtn, "LEFT", -6, 0)
    cancelBtn:SetText(CANCEL or "Cancel")
    cancelBtn:SetScript("OnClick", Close)
end

-- request: title, info (a line under it), help (the format, beside the box),
-- value, saveLabel, onSave(text) -> nil or what is wrong with it,
-- clearLabel, canClear, onClear().
function InputPopup.Open(request)
    if not popup then BuildPopup() end
    popup.request = request
    popup:SetScale((GAM.db and GAM.db.options and GAM.db.options.uiScale) or 1)
    popup.title:SetText(request.title)
    popup.info:SetText(request.info)
    popup.help:SetText(request.help)
    popup.editBox:SetText(request.value)
    popup.saveBtn:SetText(request.saveLabel)
    popup.clearBtn:SetText(request.clearLabel)
    popup.clearBtn:SetEnabled(request.canClear and true or false)
    popup:Show()
    WindowManager.Present(popup)
    popup.editBox:SetFocus()
    popup.editBox:HighlightText()
end
