-- GoldAdvisor_Forever/Settings.lua
-- Draggable standalone settings window. The Blizzard 12.1 canvas host can
-- present addon-owned anchored frames without its surrounding chrome, so GAM
-- keeps one deterministic layout for minimap, slash-command, and button entry.
-- Vertical navigation, measured setting rows, and one scroll viewport per page.
-- Module: GAM.Settings

local ADDON_NAME, GAM = ...

-- Capture Blizzard Settings API before any local `Settings` variable shadows it.
local BlizzardSettingsAPI = Settings

local SettingsMod = {}
GAM.Settings = SettingsMod
local WindowManager = GAM.UI.WindowManager
local Common = GAM.UI.MainWindowCommon

local panel          -- plain canvas frame (registered with Blizzard)
local wrapper        -- standalone popup wrapper (only built on Blizzard API failure)
local category       -- Blizzard Settings category reference
local categoryID     -- resolved category ID for OpenToCategory/OpenSettingsPanel
local nativeMode     -- true if Blizzard registration succeeded
local categoryPanel  -- stable Blizzard canvas that launches the standalone UI

local function LogWarn(fmt, ...)
    if GAM.Log and GAM.Log.Warn then
        GAM.Log.Warn(fmt, ...)
    end
end

local function ResolveCategoryID(cat)
    if not cat then return nil end
    if type(cat) == "table" then
        if type(cat.GetID) == "function" then
            local ok, id = pcall(cat.GetID, cat)
            if ok and id ~= nil then return id end
        end
        if cat.ID ~= nil then return cat.ID end
    end
    return cat
end

local function RegisterSettingsCategory()
    if category then return true end
    BlizzardSettingsAPI = _G.Settings

    if not categoryPanel then
        categoryPanel = CreateFrame("Frame", GAM.RuntimeName("GAMSettingsCategoryPanel"), UIParent)
        categoryPanel.name = GAM.L["SETTINGS_NAME"] or "Gold Advisor Forever"
        categoryPanel:Hide()

        local title = categoryPanel:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
        title:SetPoint("TOPLEFT", categoryPanel, "TOPLEFT", 24, -24)
        title:SetText(categoryPanel.name)

        local note = categoryPanel:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
        note:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -14)
        note:SetText("Gold Advisor settings open in their own movable window.")

        local openButton = CreateFrame("Button", nil, categoryPanel, "UIPanelButtonTemplate")
        openButton:SetSize(180, 26)
        openButton:SetPoint("TOPLEFT", note, "BOTTOMLEFT", 0, -18)
        openButton:SetText("Open Gold Advisor Settings")
        openButton:SetScript("OnClick", function()
            if SettingsMod.ShowStandalone then SettingsMod.ShowStandalone() end
        end)
        categoryPanel:SetScript("OnShow", function()
            if SettingsMod.ShowStandalone then SettingsMod.ShowStandalone() end
        end)
    end

    if BlizzardSettingsAPI and BlizzardSettingsAPI.RegisterCanvasLayoutCategory then
        local ok, cat = pcall(BlizzardSettingsAPI.RegisterCanvasLayoutCategory, categoryPanel, categoryPanel.name)
        if ok and cat then
            local registered, err = pcall(BlizzardSettingsAPI.RegisterAddOnCategory, cat)
            if not registered then
                LogWarn("Settings category registration failed: %s", tostring(err))
                return false
            end
            category = cat
            categoryID = ResolveCategoryID(cat)
            return true
        end
    elseif BlizzardSettingsAPI and BlizzardSettingsAPI.RegisterAddOnCategory then
        local ok, cat = pcall(BlizzardSettingsAPI.RegisterAddOnCategory, categoryPanel)
        if ok then
            category = cat or categoryPanel
            categoryID = ResolveCategoryID(category)
            return true
        end
    elseif InterfaceOptions_AddCategory then
        local ok = pcall(InterfaceOptions_AddCategory, categoryPanel)
        if ok then
            category = categoryPanel
            categoryID = ResolveCategoryID(categoryPanel) or categoryPanel.name
            return true
        end
    end
    return false
end

local function GetOpts()
    return (GAM.GetOptions and GAM:GetOptions()) or (GAM.db and GAM.db.options) or {}
end

local function ClearPriceCache()
    if GAM.State and GAM.State.ClearPriceCache then
        GAM.State.ClearPriceCache()
        return
    end
    if GAM.db and GAM.db.priceCache then
        wipe(GAM.db.priceCache)
    end
end

-- Apply a scale factor to all main addon frames
local function ApplyScaleToFrames(scale)
    local targets = {
        "GoldAdvisorMidnightMainWindow",
        "GoldAdvisorMidnightDebugLog", "GAMQuickBuyWindow", "GAMCooldownTrackerWindow",
        "GAMCrushingAnalyzer", "GAMARPExportPopup",
    }
    -- Iterate names: a table of frame values contains holes for unopened
    -- windows, and ipairs stops at the first hole.
    for _, name in ipairs(targets) do
        local f = _G[GAM.RuntimeName(name)]
        if f then f:SetScale(scale) end
    end
end

-- Gold accent color used throughout
local GOLD_R, GOLD_G, GOLD_B         = 1.0, 0.82, 0.0

-- Page, card, and row helpers live in GAM.UI.SettingsLayout (shared with the
-- Debug Log). They are bound in BuildPanel so this file still loads alone.
local Layout
local NewText, MakeSectionHeader, AddText, AddRow, AddCustom, LayoutPage
local MakeSlider, MakeCheckbox, MakeButton, MeasureButtonWidth, LayoutButtonsTop, NextWidgetName

local function MakeColorControl(parent, color)
    local button = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    button:SetSize(170, 28)
    button:SetText("")
    local swatch = button:CreateTexture(nil, "ARTWORK")
    swatch:SetPoint("LEFT", button, "LEFT", 8, 0)
    swatch:SetSize(18, 18)
    local label = button:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    label:SetPoint("LEFT", swatch, "RIGHT", 8, 0)
    label:SetPoint("RIGHT", button, "RIGHT", -8, 0)
    label:SetJustifyH("LEFT")
    label:SetText("Choose color")
    button.swatch = swatch
    button.labelFS = label
    button:SetScript("OnDisable", function(self)
        self:SetAlpha(0.55)
    end)
    button:SetScript("OnEnable", function(self)
        self:SetAlpha(1)
    end)
    if color then
        swatch:SetColorTexture(color[1], color[2], color[3], color[4] or 1)
    end
    return button
end

local function OpenColorPicker(color, onChanged)
    if not ColorPickerFrame then return false end
    local previous = { color[1], color[2], color[3], color[4] or 1 }
    local function ReadPickerColor()
        local r, g, b = ColorPickerFrame:GetColorRGB()
        local a = previous[4]
        if ColorPickerFrame.GetColorAlpha then
            a = ColorPickerFrame:GetColorAlpha()
        elseif ColorPickerFrame.opacity then
            a = 1 - ColorPickerFrame.opacity
        end
        onChanged({ r, g, b, a })
    end
    local info = {
        r = previous[1], g = previous[2], b = previous[3], opacity = previous[4],
        hasOpacity = true,
        swatchFunc = ReadPickerColor,
        opacityFunc = ReadPickerColor,
        cancelFunc = function()
            onChanged(previous)
        end,
    }
    if ColorPickerFrame.SetupColorPickerAndShow then
        ColorPickerFrame:SetupColorPickerAndShow(info)
    else
        ColorPickerFrame.func = ReadPickerColor
        ColorPickerFrame.opacityFunc = ReadPickerColor
        ColorPickerFrame.cancelFunc = info.cancelFunc
        ColorPickerFrame.hasOpacity = true
        ColorPickerFrame:SetColorRGB(previous[1], previous[2], previous[3])
        if ColorPickerFrame.SetColorAlpha then ColorPickerFrame:SetColorAlpha(previous[4]) end
        ColorPickerFrame:Show()
    end
    return true
end

-- Rank policy uses a cycle button, avoiding pop-out menus inside scroll frames.

-- Formats an integer with thousands-separator commas: 50000 → "50,000"
local function FmtQty(n)
    local s = tostring(math.floor(n))
    return s:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "")
end

local function GetOptionValue(o, key, default)
    if not o then
        return default
    end
    local value = o[key]
    if value == nil then
        return default
    end
    return value
end

local function BuildPanel()
    -- Resolve at initialization too, so an earlier file load cannot retain nil.
    Common = assert(GAM.UI.MainWindowCommon, "Settings requires MainWindowCommon")
    Layout = assert(GAM.UI.SettingsLayout, "Settings requires SettingsLayout")
    NewText, MakeSectionHeader, AddText, AddRow, AddCustom, LayoutPage =
        Layout.NewText, Layout.MakeSectionHeader, Layout.AddText, Layout.AddRow,
        Layout.AddCustom, Layout.LayoutPage
    MakeSlider, MakeCheckbox, MakeButton, MeasureButtonWidth, LayoutButtonsTop, NextWidgetName =
        Layout.MakeSlider, Layout.MakeCheckbox, Layout.MakeButton, Layout.MeasureButtonWidth,
        Layout.LayoutButtonsTop, Layout.NextWidgetName
    local L    = GAM.L
    local opts = GetOpts()

    panel = CreateFrame("Frame", GAM.RuntimeName("GoldAdvisorMidnightSettingsPanel"), UIParent)
    panel:SetSize(760, 570)
    panel:SetPoint("CENTER", UIParent, "CENTER")
    panel:Hide()

    local navDefs = {
        { key = "general", label = "General", description = "Scanning and addon display." },
        { key = "appearance", label = "Appearance", description = "Shared colors for the addon UI." },
        { key = "pricing", label = "Pricing", description = "Default quantities and material prices." },
        { key = "posting", label = L["SETTINGS_SECTION_POSTING"], description = L["SETTINGS_POSTING_DESC"] },
        { key = "tools", label = "Tools", description = "Reload strategy data and manage the price cache." },
        { key = "about", label = "About", description = GAM.C.ADDON_DISPLAY_NAME .. " contributors and acknowledgments." },
    }

    local shell = Layout.CreateShell(panel, navDefs, { bottomKey = "about" })
    local pages, pageHost = shell.pages, shell.pageHost
    local SelectSettingsSection = shell.Select

    local content = pages.general.content
    local function FinalizeContentLayout()
        for _, page in pairs(pages) do
            if page.content == content then LayoutPage(page); break end
        end
    end

    -- ── Scan Settings ──────────────────────────────────────────────────────
    MakeSectionHeader(content, L["SETTINGS_SECTION_SCAN"])

    local slScanDelay, _ = MakeSlider(content, L["OPT_SCAN_DELAY"], L["OPT_SCAN_DELAY_TIP"],
        1, 10, 0.5)
    slScanDelay:SetValue(opts.scanDelay)

    local slVerbosity, _ = MakeSlider(content, L["OPT_VERBOSITY"], L["OPT_VERBOSITY_TIP"],
        0, 3, 1)
    slVerbosity:SetValue(opts.debugVerbosity)

    -- ── Display ────────────────────────────────────────────────────────────
    MakeSectionHeader(content, L["SETTINGS_SECTION_DISPLAY"])

    local cbMinimap = MakeCheckbox(content, L["OPT_MINIMAP"])
    cbMinimap:SetChecked(not opts.minimapHidden)

    local cbItemTooltips = MakeCheckbox(content, L["OPT_ITEM_TOOLTIPS"], L["OPT_ITEM_TOOLTIPS_TIP"])
    cbItemTooltips:SetChecked(opts.itemTooltips == true)

    local cbFadeMoving = MakeCheckbox(content, L["OPT_FADE_MOVING"], L["OPT_FADE_MOVING_TIP"])
    cbFadeMoving:SetChecked(opts.fadeWhileMoving == true)

    local slScale, slScaleVal = MakeSlider(content, L["OPT_UI_SCALE"], L["OPT_UI_SCALE_TIP"],
        GAM.C.MIN_UI_SCALE, GAM.C.MAX_UI_SCALE, 0.05)
    slScale:SetValue(opts.uiScale or GAM.C.DEFAULT_UI_SCALE)
    -- Override OnValueChanged to also apply scale live
    slScale:SetScript("OnValueChanged", function(self, v)
        slScaleVal:SetText(string.format("%.2f", v))
        ApplyScaleToFrames(v)
    end)

    local cbRememberAHState = MakeCheckbox(content, L["OPT_REMEMBER_AH_STATE"])
    cbRememberAHState:SetChecked(opts.rememberAHWindowState ~= false)
    cbRememberAHState:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(L["TT_OPT_REMEMBER_AH_STATE_TITLE"], 1, 1, 1)
        GameTooltip:AddLine(L["TT_OPT_REMEMBER_AH_STATE_BODY"], 1, 0.82, 0, true)
        GameTooltip:Show()
    end)
    cbRememberAHState:SetScript("OnLeave", function() GameTooltip:Hide() end)

    -- ── Appearance profiles ─────────────────────────────────────────────────
    FinalizeContentLayout()
    content = pages.appearance.content
    MakeSectionHeader(content, "Appearance profiles")
    local appearanceHint = NewText(content,
        "Choose a shared color profile for this addon. Profiles are saved account-wide, " ..
        "so the same profile can be selected by your other characters. Each character " ..
        "can use a different profile.", "GameFontHighlight")
    appearanceHint:SetTextColor(0.72, 0.72, 0.76)
    AddText(content, appearanceHint)

    local appearanceProfileName = Common.GetActiveThemeProfileName()
    local profileButton = CreateFrame("Button", nil, content, "UIPanelButtonTemplate")
    profileButton:SetSize(170, 28)
    AddRow(content, "Active profile", profileButton, "Default uses the addon’s current colors.", 170)

    local newProfileBox = CreateFrame("EditBox", nil, content, "InputBoxTemplate")
    newProfileBox:SetSize(170, 26)
    newProfileBox:SetAutoFocus(false)
    newProfileBox:SetMaxLetters(32)
    AddRow(content, "New profile name", newProfileBox, "Create a named copy of the active profile.", 170)

    local createProfileButton = MakeButton(content, "Create profile", 170)
    AddRow(content, "Save as profile", createProfileButton, nil, 170)

    local resetProfileButton = MakeButton(content, "Reset profile colors", 170)
    AddRow(content, "Reset colors", resetProfileButton,
        "Restores the selected custom profile to the addon’s current default colors.", 170)

    local deleteProfileButton = MakeButton(content, "Delete profile", 170)
    AddRow(content, "Delete profile", deleteProfileButton, "Deletes the selected custom profile.", 170)

    local appearanceRows = {}
    local function RefreshAppearanceControls()
        appearanceProfileName = Common.GetActiveThemeProfileName()
        profileButton:SetText(appearanceProfileName)
        local editable = appearanceProfileName ~= Common.THEME_PROFILE_DEFAULT
        resetProfileButton:SetEnabled(editable)
        deleteProfileButton:SetEnabled(editable)
        for _, row in ipairs(appearanceRows) do
            local color = Common.GetThemeProfile(appearanceProfileName)[row.key]
            row.control.swatch:SetColorTexture(color[1], color[2], color[3], color[4] or 1)
            row.control:SetEnabled(editable)
            row.control.labelFS:SetText(string.format("%.0f%%  %.0f%%  %.0f%%",
                color[1] * 100, color[2] * 100, color[3] * 100))
        end
    end

    profileButton:SetScript("OnClick", function()
        local names = Common.GetThemeProfileNames()
        local current = 1
        for i, name in ipairs(names) do
            if name == appearanceProfileName then current = i break end
        end
        local nextName = names[(current % #names) + 1]
        if Common.SetActiveThemeProfile(nextName) then
            Common.RefreshTheme()
            RefreshAppearanceControls()
        end
    end)

    local function CreateNamedProfile()
        local name = tostring(newProfileBox:GetText() or ""):match("^%s*(.-)%s*$")
        if name == "" then
            return
        end
        if Common.CreateThemeProfile(name, appearanceProfileName) then
            newProfileBox:SetText("")
            Common.RefreshTheme()
            RefreshAppearanceControls()
        else
            LogWarn("Could not create appearance profile '%s'.", name)
        end
    end
    createProfileButton:SetScript("OnClick", CreateNamedProfile)
    newProfileBox:SetScript("OnEnterPressed", CreateNamedProfile)

    resetProfileButton:SetScript("OnClick", function()
        if Common.ResetThemeProfile(appearanceProfileName) then
            Common.RefreshTheme()
            RefreshAppearanceControls()
        end
    end)
    deleteProfileButton:SetScript("OnClick", function()
        if Common.DeleteThemeProfile(appearanceProfileName) then
            Common.RefreshTheme()
            RefreshAppearanceControls()
        end
    end)

    for _, def in ipairs(Common.GetThemeColorDefinitions()) do
        local control = MakeColorControl(content)
        local row = { key = def.key, control = control }
        appearanceRows[#appearanceRows + 1] = row
        AddRow(content, def.label, control, def.help, 170, 44)
        control:SetScript("OnClick", function()
            if appearanceProfileName == Common.THEME_PROFILE_DEFAULT then return end
            local current = Common.GetThemeProfile(appearanceProfileName)[def.key]
            OpenColorPicker(current, function(color)
                if Common.SetThemeProfileColor(appearanceProfileName, def.key, color) then
                    Common.RefreshTheme()
                    RefreshAppearanceControls()
                end
            end)
        end)
    end
    RefreshAppearanceControls()

    -- ── Pricing ────────────────────────────────────────────────────────────
    FinalizeContentLayout()
    content = pages.pricing.content
    MakeSectionHeader(content, L["SETTINGS_SECTION_PRICING"])

    local ebGlobalStartingCrafts

    local startingCraftsLabel = content:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    startingCraftsLabel:SetText("Default starting crafts")

    ebGlobalStartingCrafts = CreateFrame("EditBox", nil, content, "InputBoxTemplate")
    ebGlobalStartingCrafts:SetSize(90, 26)
    ebGlobalStartingCrafts:SetAutoFocus(false)
    ebGlobalStartingCrafts:SetNumeric(true)
    ebGlobalStartingCrafts:SetMaxLetters(7)
    ebGlobalStartingCrafts:SetText(tostring(
        (GAM.State and GAM.State.GetGlobalStartingCrafts
            and GAM.State.GetGlobalStartingCrafts()) or GAM.C.DEFAULT_STARTING_CRAFTS))

    local startingCraftsHelp = content:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    startingCraftsHelp:SetText(string.format(
        "Used by strategies without an override (%s-%s). Per-strategy values still take priority.",
        FmtQty(GAM.C.MIN_STARTING_CRAFTS), FmtQty(GAM.C.MAX_STARTING_CRAFTS)))
    startingCraftsHelp:SetTextColor(0.68, 0.68, 0.72)
    AddRow(content, startingCraftsLabel, ebGlobalStartingCrafts, startingCraftsHelp, 90)

    local function NormalizeGlobalStartingCraftsBox()
        local value, err = GAM.State.NormalizeStartingCrafts(ebGlobalStartingCrafts:GetText())
        if not value then
            value = GAM.State.GetGlobalStartingCrafts()
            if err then
                GAM.Log.Warn("Invalid global starting crafts in Settings: %s", tostring(err))
            end
        end
        ebGlobalStartingCrafts:SetText(tostring(value))
        ebGlobalStartingCrafts:ClearFocus()
        return value
    end
    ebGlobalStartingCrafts:SetScript("OnEnterPressed", NormalizeGlobalStartingCraftsBox)
    ebGlobalStartingCrafts:SetScript("OnEditFocusLost", NormalizeGlobalStartingCraftsBox)
    ebGlobalStartingCrafts:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("Default Starting Crafts", 1, 1, 1)
        GameTooltip:AddLine(
            "Sets the initial craft count for every strategy that does not have its own saved value.",
            1, 0.82, 0, true)
        GameTooltip:Show()
    end)
    ebGlobalStartingCrafts:SetScript("OnLeave", function() GameTooltip:Hide() end)

    -- Auction House market: faction AH or the cross-faction neutral AH.
    -- Opening an AH picks it automatically; this sets it for planning elsewhere.
    local marketTexts = { Alliance = "Alliance AH", Horde = "Horde AH", Neutral = "Neutral AH (goblin towns)" }
    local function MarketChoices()
        local faction = UnitFactionGroup and UnitFactionGroup("player")
        if faction == "Alliance" or faction == "Horde" then return { faction, "Neutral" } end
        return { "Neutral" }
    end
    local marketCurrent = GAM.Market and GAM.Market.GetActive() or "Neutral"
    local marketBtn = CreateFrame("Button", nil, content, "UIPanelButtonTemplate")
    marketBtn:SetSize(200, 28)
    local function ShowMarket()
        local cut = GAM.Market and GAM.Market.GetCut(marketCurrent) or GAM.C.AH_CUT
        marketBtn:SetText(string.format("%s, %d%%", marketTexts[marketCurrent] or marketCurrent,
            math.floor(cut * 100 + 0.5)))
    end
    marketBtn:SetScript("OnClick", function()
        local choices = MarketChoices()
        for index, value in ipairs(choices) do
            if value == marketCurrent then marketCurrent = choices[index % #choices + 1]; ShowMarket(); return end
        end
        marketCurrent = choices[1]
        ShowMarket()
    end)
    ShowMarket()
    AddRow(content, "Auction House", marketBtn,
        "Prices and the AH cut used for estimates. Each AH keeps its own prices; opening one switches to it, and it stays active while open.", 200)

    -- Market depth is automatic; explain it instead of asking for a number.
    AddText(content, "Material costs use the Auction House listings for the exact quantity each "
        .. "strategy needs. Unusually cheap bait listings are ignored, and units the market does "
        .. "not list are priced at the highest listed price, so estimates err toward higher costs. "
        .. "Crafted items are valued at the lowest listing, but at no more than 1.25 times their usual price.")

    -- Shopping budget check: share of gold kept unspent.
    local function ClampReserve(value)
        local n = math.floor(tonumber(value) or GAM.C.DEFAULT_GOLD_RESERVE_PCT)
        return math.max(GAM.C.MIN_GOLD_RESERVE_PCT, math.min(GAM.C.MAX_GOLD_RESERVE_PCT, n))
    end
    local ebGoldReserve = CreateFrame("EditBox", nil, content, "InputBoxTemplate")
    ebGoldReserve:SetSize(90, 26)
    ebGoldReserve:SetAutoFocus(false)
    ebGoldReserve:SetNumeric(true)
    ebGoldReserve:SetMaxLetters(2)
    ebGoldReserve:SetText(tostring(ClampReserve(opts.goldReservePct)))
    local function NormalizeGoldReserve()
        local value = ClampReserve(ebGoldReserve:GetText())
        ebGoldReserve:SetText(tostring(value))
        ebGoldReserve:ClearFocus()
        return value
    end
    ebGoldReserve:SetScript("OnEnterPressed", NormalizeGoldReserve)
    ebGoldReserve:SetScript("OnEditFocusLost", NormalizeGoldReserve)
    AddRow(content, "Gold reserve (%)", ebGoldReserve, string.format(
        "Suggested crafts keep this share of your gold. Shopping warns when the queue's materials would leave less than this share of your gold, and suggests craft counts that fit (%d-%d%%).",
        GAM.C.MIN_GOLD_RESERVE_PCT, GAM.C.MAX_GOLD_RESERVE_PCT), 90)

    -- BoE gear: off by default. It sells one item at a time and is posted by hand.
    local boeCount = GAM.CommodityManifest and GAM.CommodityManifest.boeStrategyCount or 0
    local cbIncludeBoE = MakeCheckbox(content, L["OPT_INCLUDE_BOE"] or "Include BoE gear",
        string.format(L["OPT_INCLUDE_BOE_TIP"]
            or "Adds %d BoE gear recipes to the strategy list. Gear sells one at a time, so scan before crafting; the Posting tab posts one piece per press.",
            boeCount))
    cbIncludeBoE:SetChecked(opts.includeBoE == true)

    -- On by default; the scan menu in the main window has the same tick.
    local cbSkipUnlearned = MakeCheckbox(content, L["OPT_SKIP_UNLEARNED"], L["OPT_SKIP_UNLEARNED_TIP"])
    cbSkipUnlearned:SetChecked(opts.scanSkipUncraftable ~= false)

    -- The same choice as "Intermediates" above a wide window's strategy list.
    local cbCraftIntermediates = MakeCheckbox(content, L["OPT_CRAFT_INTERMEDIATES"], L["TT_VI_BODY"])
    cbCraftIntermediates:SetChecked(GAM.IsVerticalIntegrationEnabled(opts))

    -- Manual material prices: off by default, session-only unless saved.
    MakeSectionHeader(content, L["SETTINGS_SECTION_MANUAL_PRICES"])
    local cbManualPrices = MakeCheckbox(content, L["OPT_MANUAL_PRICES"], L["OPT_MANUAL_PRICES_TIP"])
    cbManualPrices:SetChecked(opts.manualPricesEnabled == true)
    local cbKeepManualPrices = MakeCheckbox(content, L["OPT_MANUAL_PRICES_KEEP"], L["OPT_MANUAL_PRICES_KEEP_TIP"])
    cbKeepManualPrices:SetChecked(opts.manualPricesKeep == true)
    local function SyncManualPriceControls()
        cbKeepManualPrices:SetEnabled(cbManualPrices:GetChecked() and true or false)
    end
    cbManualPrices:HookScript("OnClick", SyncManualPriceControls)
    SyncManualPriceControls()
    local btnClearManualPrices = MakeButton(content, L["BTN_CLEAR_MANUAL_PRICES"], 170)
    local function RefreshManualPriceCount()
        local count = GAM.Pricing and GAM.Pricing.CountPriceOverrides
            and GAM.Pricing.CountPriceOverrides() or 0
        btnClearManualPrices:SetText(string.format(L["BTN_CLEAR_MANUAL_PRICES"], count))
        btnClearManualPrices:SetEnabled(count > 0)
    end
    btnClearManualPrices:SetScript("OnClick", function()
        if GAM.Pricing and GAM.Pricing.ClearAllPriceOverrides then GAM.Pricing.ClearAllPriceOverrides() end
        RefreshManualPriceCount()
        if GAM.UI and GAM.UI.MainWindow and GAM.UI.MainWindow.Refresh then GAM.UI.MainWindow.Refresh() end
    end)
    AddRow(content, L["OPT_MANUAL_PRICES_CLEAR"], btnClearManualPrices, nil, 170)
    RefreshManualPriceCount()

    -- ── Posting ────────────────────────────────────────────────────────────
    FinalizeContentLayout()
    content = pages.posting.content
    local postOpts = GAM.PostingModel.Options(opts.posting)
    MakeSectionHeader(content, L["SETTINGS_SECTION_POSTING"])

    local function CycleButton(width, values, labels, current)
        local state = { value = current }
        local btn = CreateFrame("Button", nil, content, "UIPanelButtonTemplate")
        btn:SetSize(width, 28)
        local function Show() btn:SetText(labels[state.value] or tostring(state.value)) end
        btn:SetScript("OnClick", function()
            for index, value in ipairs(values) do
                if value == state.value then state.value = values[index % #values + 1]; break end
            end
            Show()
        end)
        state.Set = function(value) state.value = value; Show() end
        Show()
        return btn, state
    end
    local durationBtn, durationState = CycleButton(180, GAM.PostingModel.DURATION_HOURS,
        { [2] = L["OPT_POST_2H"], [8] = L["OPT_POST_8H"], [24] = L["OPT_POST_24H"] }, postOpts.duration)
    AddRow(content, L["OPT_POST_DURATION"], durationBtn, L["OPT_POST_DURATION_TIP"], 180)
    local startQtyBtn, startQtyState = CycleButton(220, { "rec", "all" },
        { rec = L["OPT_POST_QTY_REC"], all = L["OPT_POST_QTY_ALL"] }, postOpts.startQty)
    AddRow(content, L["OPT_POST_START_QTY"], startQtyBtn, L["OPT_POST_START_QTY_TIP"], 220)
    local cbSkipBelow = MakeCheckbox(content, L["OPT_POST_SKIP_BELOW"])
    cbSkipBelow:SetChecked(postOpts.skipBelow)
    local cbIncludeOther = MakeCheckbox(content, L["OPT_POST_INCLUDE_OTHER"])
    cbIncludeOther:SetChecked(postOpts.includeOther)
    local slMarginWarn = MakeSlider(content, L["OPT_POST_MARGIN_WARN"], L["OPT_POST_MARGIN_WARN_TIP"], 0, 100, 5)
    slMarginWarn:SetValue(math.floor(postOpts.marginWarn * 100 + 0.5))
    local slThin = MakeSlider(content, L["OPT_POST_THIN"], L["OPT_POST_THIN_TIP"], 0, 50, 5)
    slThin:SetValue(math.floor(postOpts.thinPct * 100 + 0.5))
    local slStreak = MakeSlider(content, L["OPT_POST_STREAK"], L["OPT_POST_STREAK_TIP"], 0, 10, 1)
    slStreak:SetValue(postOpts.streakLimit)

    local cbAutoScan = MakeCheckbox(content, L["OPT_POST_AUTO_SCAN"], L["OPT_POST_AUTO_SCAN_TIP"])
    cbAutoScan:SetChecked(postOpts.autoScan)

    MakeSectionHeader(content, L["SETTINGS_SECTION_YOUR_AUCTIONS"])
    local cbCheckAuctions = MakeCheckbox(content, L["OPT_POST_CHECK_AUCTIONS"])
    cbCheckAuctions:SetChecked(postOpts.checkAuctions)
    local slMaxExpires = MakeSlider(content, L["OPT_POST_MAX_EXPIRES"], L["OPT_POST_MAX_EXPIRES_TIP"], 0, 20, 1)
    slMaxExpires:SetValue(postOpts.maxExpires)
    local cbCancelUndercut = MakeCheckbox(content, L["OPT_POST_CANCEL_UNDERCUT"])
    cbCancelUndercut:SetChecked(postOpts.cancelUndercut)
    local cbMatched = MakeCheckbox(content, L["OPT_POST_MATCHED"])
    cbMatched:SetChecked(postOpts.matchedIsUndercut)
    local cbRepostHigher = MakeCheckbox(content, L["OPT_POST_REPOST_HIGHER"])
    cbRepostHigher:SetChecked(postOpts.repostHigher)
    local slCancelDeposit = MakeSlider(content, L["OPT_POST_CANCEL_DEPOSIT"], L["OPT_POST_CANCEL_DEPOSIT_TIP"], 0, 20, 1)
    slCancelDeposit:SetValue(math.floor(postOpts.cancelDepositPct * 100 + 0.5))
    AddText(content, L["OPT_POST_AUCTIONS_HELP"])

    MakeSectionHeader(content, L["SETTINGS_SECTION_HISTORY"])
    local historyDaysBtn, historyDaysState = CycleButton(140, { 30, 90, 180, 365 },
        { [30] = L["OPT_HISTORY_30"], [90] = L["OPT_HISTORY_90"], [180] = L["OPT_HISTORY_180"], [365] = L["OPT_HISTORY_365"] },
        tonumber(opts.historyDays) or 180)
    AddRow(content, L["OPT_HISTORY_KEEP"], historyDaysBtn, L["OPT_HISTORY_KEEP_TIP"], 140)
    -- Minimum profit per craft, in gold (0 = off): Add to Queue and Craft more.
    local ebMinProfit = CreateFrame("EditBox", nil, content, "InputBoxTemplate")
    ebMinProfit:SetSize(90, 26); ebMinProfit:SetAutoFocus(false); ebMinProfit:SetNumeric(true); ebMinProfit:SetMaxLetters(7)
    ebMinProfit:SetText(tostring(math.floor((tonumber(opts.minProfitPerCraft) or 0) / 10000)))
    ebMinProfit:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    AddRow(content, L["OPT_MIN_PROFIT"], ebMinProfit, L["OPT_MIN_PROFIT_TIP"], 90)
    local btnClearHistory = MakeButton(content, L["BTN_CLEAR_HISTORY"], 140)
    btnClearHistory:SetScript("OnClick", function()
        StaticPopupDialogs["GAM_CLEAR_HISTORY"] = StaticPopupDialogs["GAM_CLEAR_HISTORY"] or {
            text = L["MSG_CLEAR_HISTORY_CONFIRM"], button1 = YES, button2 = NO,
            timeout = 0, whileDead = true, hideOnEscape = true,
            OnAccept = function()
                if GAM.CraftHistory then GAM.CraftHistory.Clear() end
                if GAM.Posting then GAM.Posting.Changed() end
            end,
        }
        StaticPopup_Show("GAM_CLEAR_HISTORY")
    end)
    AddRow(content, L["OPT_HISTORY_CLEAR"], btnClearHistory, L["OPT_HISTORY_CLEAR_TIP"], 140)

    -- ── Actions ────────────────────────────────────────────────────────────
    FinalizeContentLayout()
    content = pages.tools.content
    MakeSectionHeader(content, L["SETTINGS_SECTION_ACTIONS"])

    -- Maintenance actions use the same labeled rows as preferences.
    local btnReload = MakeButton(content, L["BTN_RELOAD_DATA"], 120)
    btnReload:SetScript("OnClick", function()
        GAM.Importer.Init()
        GAM.Log.Info("Data reloaded.")
        print("|cffff8800[GAF]|r " .. L["MSG_DATA_RELOADED"])
    end)

    local btnClear = MakeButton(content, L["BTN_CLEAR_CACHE"], 120)
    btnClear:SetScript("OnClick", function()
        ClearPriceCache()
        GAM.Log.Info("Price cache cleared.")
        print("|cffff8800[GAF]|r " .. L["MSG_CACHE_CLEARED"])
    end)

    local btnLog = MakeButton(content, L["BTN_OPEN_LOG"], 100)
    btnLog:SetScript("OnClick", function()
        if GAM.UI and GAM.UI.DebugLog then
            GAM.UI.DebugLog.Show()
        end
    end)

    AddRow(content, "Strategy data", btnReload, "Reload the bundled strategy data.", 150)
    AddRow(content, "Price cache", btnClear, "Clear saved prices, then scan again for fresh results.", 150)
    AddRow(content, "Diagnostics", btnLog, "Open the Debug Log to filter messages and run troubleshooting checks.", 150)
    -- ── Credits & Thanks ───────────────────────────────────────────────────
    FinalizeContentLayout()
    content = pages.about.content
    local about = CreateFrame("Frame", nil, content)
    local aboutTitle = NewText(about, L["SETTINGS_NAME"], "GameFontNormalLarge")
    aboutTitle:SetTextColor(0.95, 0.95, 0.97)
    local aboutIntro = NewText(about, "Crafting strategy, pricing, and profession insights.", "GameFontHighlight")
    aboutIntro:SetTextColor(0.72, 0.72, 0.76)
    local creditsTitle = NewText(about, L["SETTINGS_SECTION_CREDITS"], "GameFontNormal")
    local contributors = {}
    for _, def in ipairs({
        { "Eloncs", "The game economy spreadsheet that powers every strategy in this addon." },
        { "Brrerker", "Creator of arp_tracker, an invaluable reference for Auction House scanning patterns." },
        { "WoW-Professions", "Their WoW: Forever guides (wow-professions.com/forever) tell the leveling plan who teaches and sells recipes, from what skill, where to farm cloth and leather and catch fish, how much Merchant's Favor each Waylaid Crate gives and recipes cost, and who drops the camp blueprints." },
    }) do
        local name = NewText(about, def[1], "GameFontNormalLarge")
        local description = NewText(about, def[2], "GameFontHighlight")
        description:SetTextColor(0.82, 0.82, 0.85)
        local rule = about:CreateTexture(nil, "BACKGROUND")
        rule:SetColorTexture(1, 1, 1, 0.10)
        contributors[#contributors + 1] = { name = name, description = description, rule = rule }
    end
    local thanks = NewText(about,
        "And to the wider WoW addon community on Wago, CurseForge, and GitHub: thank you. " ..
        "This addon stands on your shoulders.", "GameFontHighlight")
    thanks:SetTextColor(0.72, 0.72, 0.76)
    AddCustom(content, about, function(width)
        for _, fs in ipairs({ aboutTitle, aboutIntro, creditsTitle, thanks }) do fs:SetWidth(width) end
        aboutTitle:ClearAllPoints()
        aboutTitle:SetPoint("TOPLEFT", 0, 0)
        aboutIntro:ClearAllPoints()
        aboutIntro:SetPoint("TOPLEFT", aboutTitle, "BOTTOMLEFT", 0, -10)
        local top = aboutTitle:GetStringHeight() + aboutIntro:GetStringHeight() + 42
        creditsTitle:ClearAllPoints()
        creditsTitle:SetPoint("TOPLEFT", about, "TOPLEFT", 0, -top)
        top = top + creditsTitle:GetStringHeight() + 24
        local natural = top + thanks:GetStringHeight() + 24
        for _, entry in ipairs(contributors) do
            entry.name:SetWidth(width)
            entry.description:SetWidth(width)
            natural = natural + entry.name:GetStringHeight() + entry.description:GetStringHeight() + 38
        end
        local height = math.max(natural, pages.about.scroll:GetHeight() - 48)
        local extraGap = (height - natural) / #contributors
        for _, entry in ipairs(contributors) do
            entry.name:ClearAllPoints()
            entry.name:SetPoint("TOPLEFT", about, "TOPLEFT", 0, -top)
            entry.description:ClearAllPoints()
            entry.description:SetPoint("TOPLEFT", entry.name, "BOTTOMLEFT", 0, -8)
            top = top + entry.name:GetStringHeight() + entry.description:GetStringHeight() + 24
            entry.rule:ClearAllPoints()
            entry.rule:SetPoint("TOPLEFT", about, "TOPLEFT", 0, -top)
            entry.rule:SetSize(width, 1)
            top = top + 14 + extraGap
        end
        thanks:ClearAllPoints()
        thanks:SetPoint("TOPLEFT", about, "TOPLEFT", 0, -top - 12)
        return height
    end)

    FinalizeContentLayout()

    -- Fixed footer for the standalone fallback; native Settings owns its footer.
    local footer = CreateFrame("Frame", nil, panel)
    footer:SetPoint("BOTTOMLEFT", pageHost, "BOTTOMLEFT", 0, 0)
    footer:SetPoint("BOTTOMRIGHT", pageHost, "BOTTOMRIGHT", 0, 0)
    footer:SetHeight(38)
    footer:Hide()
    local applyBtn = MakeButton(footer, L["BTN_APPLY_CLOSE"], 150)
    applyBtn:SetPoint("RIGHT", 0, 0)
    applyBtn:SetWidth(MeasureButtonWidth(footer, applyBtn:GetText(), 150, 260, 24))
    panel._setStandalone = function()
        footer:Show()
        shell.SetBottomInset(46)
    end
    SelectSettingsSection("general")
    panel._selectSection = SelectSettingsSection

    -- ── Apply logic ────────────────────────────────────────────────────────
    local function ApplySettings()
        local currentOpts = GetOpts()
        local prevStartingCrafts = GAM.State.GetGlobalStartingCrafts()
        currentOpts.scanDelay = slScanDelay:GetValue()
        currentOpts.debugVerbosity = slVerbosity:GetValue()
        currentOpts.minimapHidden = not cbMinimap:GetChecked()
        currentOpts.itemTooltips = cbItemTooltips:GetChecked() and true or false
        currentOpts.fadeWhileMoving = cbFadeMoving:GetChecked() and true or false
        currentOpts.rememberAHWindowState = cbRememberAHState:GetChecked()
        currentOpts.uiScale = slScale:GetValue()
        if GAM.Market then
            GAM.Market.Choose(marketCurrent)
            marketCurrent = GAM.Market.GetActive()
            ShowMarket()
        end
        ApplyScaleToFrames(currentOpts.uiScale)

        local globalStartingCrafts = NormalizeGlobalStartingCraftsBox()
        GAM.State.SetGlobalStartingCrafts(globalStartingCrafts)

        currentOpts.goldReservePct = NormalizeGoldReserve()
        local includeBoE = cbIncludeBoE:GetChecked() and true or false
        if includeBoE ~= (currentOpts.includeBoE == true) then
            currentOpts.includeBoE = includeBoE
            -- The strategy list changes; MainWindow.Refresh below redraws it.
            GAM.Importer.Init()
        end
        currentOpts.scanSkipUncraftable = cbSkipUnlearned:GetChecked() and true or false
        local craftIntermediates = cbCraftIntermediates:GetChecked() and true or false
        if craftIntermediates ~= GAM.IsVerticalIntegrationEnabled(currentOpts) then
            GAM.SetVerticalIntegration(currentOpts, craftIntermediates)
        end
        local manualEnabled = cbManualPrices:GetChecked() and true or false
        if manualEnabled ~= (currentOpts.manualPricesEnabled == true) then
            currentOpts.manualPricesEnabled = manualEnabled
            if GAM.State and GAM.State.BumpPriceRevision then GAM.State.BumpPriceRevision() end
        end
        if GAM.Pricing and GAM.Pricing.SetKeepManualPrices then
            GAM.Pricing.SetKeepManualPrices(cbKeepManualPrices:GetChecked())
        end
        local prevPosting = GAM.PostingModel.Options(currentOpts.posting)
        local function Slider(slider, fallback) return tonumber((slider:GetValue())) or fallback end
        currentOpts.posting = {
            duration = durationState.value, startQty = startQtyState.value,
            skipBelow = cbSkipBelow:GetChecked() and true or false,
            includeOther = cbIncludeOther:GetChecked() and true or false,
            marginWarn = Slider(slMarginWarn, prevPosting.marginWarn * 100) / 100,
            thinPct = Slider(slThin, prevPosting.thinPct * 100) / 100,
            streakLimit = math.floor(Slider(slStreak, prevPosting.streakLimit)),
            maxExpires = math.floor(Slider(slMaxExpires, prevPosting.maxExpires)),
            checkAuctions = cbCheckAuctions:GetChecked() and true or false,
            autoScan = cbAutoScan:GetChecked() and true or false,
            cancelUndercut = cbCancelUndercut:GetChecked() and true or false,
            matchedIsUndercut = cbMatched:GetChecked() and true or false,
            repostHigher = cbRepostHigher:GetChecked() and true or false,
            cancelDepositPct = Slider(slCancelDeposit, prevPosting.cancelDepositPct * 100) / 100,
        }
        currentOpts.historyDays = historyDaysState.value
        currentOpts.minProfitPerCraft = math.max(0, math.floor(tonumber(ebMinProfit:GetText()) or 0)) * 10000
        if GAM.CraftHistory and GAM.CraftHistory.Prune then GAM.Log.Try("History pruning", GAM.CraftHistory.Prune) end
        if GAM.Posting and GAM.Posting.Changed then GAM.Posting.Changed() end

        GAM.Log.SetLevel(currentOpts.debugVerbosity)
        if GAM.AHScan then
            GAM.AHScan.SetScanDelay(currentOpts.scanDelay)
        end
        GAM.Minimap.SetShown(not currentOpts.minimapHidden)

        if globalStartingCrafts ~= prevStartingCrafts then
            GAM.Log.Info("Global starting crafts changed: %d -> %d",
                prevStartingCrafts, globalStartingCrafts)
        end

        if GAM.UI and GAM.UI.MainWindow and GAM.UI.MainWindow.Refresh then
            GAM.UI.MainWindow.Refresh()
        end
        if GAM.UI and GAM.UI.CraftPlanWindow and GAM.UI.CraftPlanWindow.Refresh then
            GAM.UI.CraftPlanWindow.Refresh()
        end

        GAM.Log.Info("Settings saved.")
    end

    local function RefreshControlsFromOptions(o)
        if not o then return end
        RefreshAppearanceControls()
        slScanDelay:SetValue(GetOptionValue(o, "scanDelay", GAM.C.DEFAULT_SCAN_DELAY))
        slVerbosity:SetValue(GetOptionValue(o, "debugVerbosity", GAM.C.DEFAULT_VERBOSITY))
        cbMinimap:SetChecked(not o.minimapHidden)
        cbItemTooltips:SetChecked(o.itemTooltips == true)
        cbFadeMoving:SetChecked(o.fadeWhileMoving == true)
        cbRememberAHState:SetChecked(o.rememberAHWindowState ~= false)
        slScale:SetValue(GetOptionValue(o, "uiScale", GAM.C.DEFAULT_UI_SCALE))
        ebGoldReserve:SetText(tostring(ClampReserve(o.goldReservePct)))
        cbIncludeBoE:SetChecked(o.includeBoE == true)
        cbSkipUnlearned:SetChecked(o.scanSkipUncraftable ~= false)
        cbCraftIntermediates:SetChecked(GAM.IsVerticalIntegrationEnabled(o))
        cbManualPrices:SetChecked(o.manualPricesEnabled == true)
        cbKeepManualPrices:SetChecked(o.manualPricesKeep == true)
        SyncManualPriceControls()
        RefreshManualPriceCount()
        local po = GAM.PostingModel.Options(o.posting)
        durationState.Set(po.duration); startQtyState.Set(po.startQty)
        cbSkipBelow:SetChecked(po.skipBelow)
        cbIncludeOther:SetChecked(po.includeOther)
        slMarginWarn:SetValue(math.floor(po.marginWarn * 100 + 0.5))
        slThin:SetValue(math.floor(po.thinPct * 100 + 0.5))
        slStreak:SetValue(po.streakLimit)
        slMaxExpires:SetValue(po.maxExpires)
        cbCheckAuctions:SetChecked(po.checkAuctions)
        cbAutoScan:SetChecked(po.autoScan)
        cbCancelUndercut:SetChecked(po.cancelUndercut)
        cbMatched:SetChecked(po.matchedIsUndercut)
        cbRepostHigher:SetChecked(po.repostHigher)
        slCancelDeposit:SetValue(math.floor(po.cancelDepositPct * 100 + 0.5))
        historyDaysState.Set(tonumber(o.historyDays) or 180)
        ebMinProfit:SetText(tostring(math.floor((tonumber(o.minProfitPerCraft) or 0) / 10000)))
        ebGlobalStartingCrafts:SetText(tostring(
            (GAM.State and GAM.State.GetGlobalStartingCrafts
                and GAM.State.GetGlobalStartingCrafts()) or GAM.C.DEFAULT_STARTING_CRAFTS))
        marketCurrent = GAM.Market and GAM.Market.GetActive() or marketCurrent
        ShowMarket()
    end

    -- Re-sync controls from opts whenever the panel is shown
    -- (covers changes made via the V2 left panel since settings was last opened)
    panel:SetScript("OnShow", function()
        RefreshControlsFromOptions(GetOpts())
        SelectSettingsSection(shell.selected)
    end)

    -- Blizzard Settings ok/cancel callbacks
    panel.name   = L["SETTINGS_NAME"]
    panel.okay = ApplySettings
    panel.cancel = function()
        RefreshControlsFromOptions(GetOpts())
    end
    panel.refresh = function()
        RefreshControlsFromOptions(GetOpts())
    end
    panel._refreshGlobalStartingCrafts = function()
        ebGlobalStartingCrafts:SetText(tostring(GAM.State.GetGlobalStartingCrafts()))
    end
    panel.OnCommit = panel.okay
    panel.OnRefresh = panel.refresh
    panel.OnDefault = function() end
    panel.default = panel.OnDefault

    -- Closing discards drafts. Only the explicit apply action commits them.
    panel:SetScript("OnHide", function()
        if not nativeMode then
            RefreshControlsFromOptions(GetOpts())
        end
    end)

    applyBtn:SetScript("OnClick", function()
        ApplySettings()
        SettingsMod.Hide()
    end)
    local cancelBtn = MakeButton(footer, CANCEL or "Cancel", 90)
    cancelBtn:SetPoint("RIGHT", applyBtn, "LEFT", -8, 0)
    cancelBtn:SetScript("OnClick", function() SettingsMod.Hide() end)

    -- Store reference so we can show/hide the apply button after registration attempt
    panel._applyBtn = applyBtn

    return panel
end

-- ===== Public API =====
function SettingsMod.Init()
    if wrapper then
        RegisterSettingsCategory()
        return
    end
    local p = BuildPanel()
    nativeMode = false
    category = nil
    categoryID = nil

    -- Use the standalone host consistently. Registering this anchored panel as
    -- a 12.1 canvas can show only its child navigation over the game world.
    if not nativeMode then
        wrapper = CreateFrame("Frame", GAM.RuntimeName("GAMSettingsWrapper"), UIParent, "BackdropTemplate")
        wrapper:SetSize(800, 640)
        wrapper:SetPoint("CENTER", UIParent, "CENTER")
        wrapper:SetMovable(true)
        wrapper:EnableMouse(true)
        wrapper:SetFrameStrata("DIALOG")
        wrapper:SetToplevel(true)
        wrapper:RegisterForDrag("LeftButton")
        wrapper:SetScript("OnDragStart", wrapper.StartMoving)
        wrapper:SetScript("OnDragStop",  wrapper.StopMovingOrSizing)
        wrapper:SetBackdrop((Common and Common.THIN_BACKDROP) or {
            bgFile = "Interface\\Buttons\\WHITE8X8",
            edgeFile = "Interface\\Buttons\\WHITE8X8",
            tile = true, tileSize = 8, edgeSize = 1,
            insets = { left = 1, right = 1, top = 1, bottom = 1 },
        })
        wrapper:SetBackdropColor(0.055, 0.055, 0.062, 1)
        wrapper:SetBackdropBorderColor(0.48, 0.40, 0.16, 0.95)
        local wbg = wrapper:CreateTexture(nil, "BACKGROUND")
        wbg:SetAllPoints()
        wbg:SetColorTexture(0.055, 0.055, 0.062, 1)
        wrapper._gamBackground = wbg
        wrapper:Hide()
        WindowManager.Register(wrapper, "dialog")

        local wTitle = wrapper:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
        wTitle:SetPoint("TOPLEFT", wrapper, "TOPLEFT", 18, -14)
        wTitle:SetText(GAM.L["SETTINGS_NAME"])
        wTitle:SetTextColor(GOLD_R, GOLD_G, GOLD_B)
        wrapper._gamTitle = wTitle

        local wClose = CreateFrame("Button", nil, wrapper, "UIPanelCloseButton")
        wClose:SetPoint("TOPRIGHT", wrapper, "TOPRIGHT", -4, -4)
        wClose:SetScript("OnClick", function() wrapper:Hide() end)

        -- Parent the content panel inside the wrapper
        p:SetParent(wrapper)
        p:ClearAllPoints()
        p:SetPoint("TOPLEFT", wrapper, "TOPLEFT", 14, -40)
        p:SetPoint("BOTTOMRIGHT", wrapper, "BOTTOMRIGHT", -14, 14)
        wrapper:HookScript("OnShow", function() p:Show() end)
        p:Show()

        if p._setStandalone then p._setStandalone() end
    end

    -- Register a separate, stable canvas so GAM remains discoverable in
    -- Blizzard's AddOns list. The complex settings panel stays in our host.
    RegisterSettingsCategory()
end

local function PresentStandaloneSettings()
    if not (wrapper and panel) then
        return false
    end

    -- The Blizzard settings canvas may retain or restore its former parent.
    -- Repair the standalone relationship whenever this window is presented.
    panel:SetParent(wrapper)
    panel:ClearAllPoints()
    panel:SetPoint("TOPLEFT", wrapper, "TOPLEFT", 14, -40)
    panel:SetPoint("BOTTOMRIGHT", wrapper, "BOTTOMRIGHT", -14, 14)
    wrapper:SetAlpha(1)
    wrapper:SetFrameStrata("DIALOG")
    wrapper:SetToplevel(true)
    if wrapper._gamBackground then wrapper._gamBackground:Show() end
    wrapper:Show()
    panel:Show()
    WindowManager.Present(wrapper, "dialog")
    return true
end

-- Toggle standalone panel — always works regardless of nativeMode.
function SettingsMod.Toggle()
    if nativeMode then
        SettingsMod.OpenPanel()
        return
    end
    if wrapper then
        if wrapper:IsShown() then
            wrapper:Hide()
        else
            PresentStandaloneSettings()
        end
    elseif panel then
        if panel:IsShown() then panel:Hide() else panel:Show() end
    end
end

function SettingsMod.Show()
    if nativeMode then
        SettingsMod.OpenPanel()
        return
    end
    if wrapper then
        PresentStandaloneSettings()
    elseif panel then
        panel:Show()
    end
end

function SettingsMod.Hide()
    if wrapper then wrapper:Hide() end
    if panel   then panel:Hide() end
end

function SettingsMod.Refresh()
    if panel and panel._refreshGlobalStartingCrafts then
        panel._refreshGlobalStartingCrafts()
    end
end

-- Opens Settings on one section ("posting", "pricing", ...).
function SettingsMod.ShowSection(key)
    SettingsMod.Show()
    if panel and panel._selectSection then GAM.Log.Try("Settings section", panel._selectSection, key) end
end

function SettingsMod.ShowStandalone()
    return PresentStandaloneSettings()
end

-- OpenPanel: open the Blizzard Interface > AddOns panel to our category.
-- Falls back to standalone wrapper/panel if the Blizzard API is unavailable or errors.
function SettingsMod.OpenPanel()
    if nativeMode then
        -- Retail's current Settings API expects the registered category ID.
        -- Prefer it over the older C_SettingsUtil path so right-clicking the
        -- minimap button lands on GAM's page instead of the generic AddOns list.
        if categoryID and BlizzardSettingsAPI and BlizzardSettingsAPI.OpenToCategory then
            local ok, err = pcall(BlizzardSettingsAPI.OpenToCategory, categoryID)
            if ok then return end
            LogWarn("Settings.OpenToCategory failed for categoryID=%s: %s",
                tostring(categoryID), tostring(err))
        end

        if categoryID and C_SettingsUtil and C_SettingsUtil.OpenSettingsPanel then
            local ok, err = pcall(C_SettingsUtil.OpenSettingsPanel, categoryID)
            if ok then return end
            LogWarn("C_SettingsUtil.OpenSettingsPanel failed for categoryID=%s: %s",
                tostring(categoryID), tostring(err))
        end

        -- Legacy compatibility: some clients accept the category object.
        if category and BlizzardSettingsAPI and BlizzardSettingsAPI.OpenToCategory then
            local ok, err = pcall(BlizzardSettingsAPI.OpenToCategory, category)
            if ok then return end
            LogWarn("Settings.OpenToCategory failed for category object: %s", tostring(err))
        end

        if panel and InterfaceOptionsFrame_OpenToCategory then
            local ok, err = pcall(InterfaceOptionsFrame_OpenToCategory, panel)
            if ok then return end
            LogWarn("InterfaceOptionsFrame_OpenToCategory failed: %s", tostring(err))
        end

        LogWarn("Unable to open native Blizzard settings for %s.", tostring(panel and panel.name))
        return
    end

    -- Fallback: show standalone directly (no Toggle call — avoids any recursion)
    if wrapper then
        PresentStandaloneSettings()
    elseif panel then
        panel:Show()
    end
end
