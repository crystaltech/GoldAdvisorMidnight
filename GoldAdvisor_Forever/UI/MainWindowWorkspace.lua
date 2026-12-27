-- The main window's tabs: Today (the next steps), Strats (the list and its details),
-- Shopping, Queue, Posting and History. A wide window shows the list and details side by side; a
-- narrow one shows one at a time.
local ADDON_NAME, GAM = ...
GAM.UI = GAM.UI or {}
local Workspace = {}
GAM.UI.MainWindowWorkspace = Workspace

local TAB_KEYS = { "today", "strategies", "shopping", "queue", "posting", "history" }
-- Pages of the Strats tab, opened from the Tools menu.
local STRATS_PAGES = { learn = true, crates = true, writs = true, camp = true, sendmail = true, disenchant = true }
local TAB_MAX_WIDTH = 116
-- Tabs other than Strats stop growing here, so a row's name and numbers stay close.
local PAGE_MAX_WIDTH = 860
local BACK_ROW_HEIGHT = 26
local GAP = 10
local DETAIL_RATIO, DETAIL_MIN_WIDTH = 0.47, 400

function Workspace.Create(panel, deps)
    local self = { buttons = {}, narrow = false }
    local common = GAM.UI.MainWindowCommon
    local pages = {}
    local function Options() return deps.getOptions() end

    -- "details" and "strategies" are both the Strats tab; they only differ in a
    -- narrow window, where one hides the other.
    function self:GetTab()
        local tab = Options().workspaceTab
        if pages[tab] then return tab end
        return self.narrow and tab == "strategies" and tab or "details"
    end

    local bar = CreateFrame("Frame", nil, panel)
    bar:SetHeight(32)
    bar:SetPoint("TOPLEFT", panel, "TOPLEFT", 0, 0)
    bar:SetPoint("TOPRIGHT", panel, "TOPRIGHT", 0, 0)
    local rule = bar:CreateTexture(nil, "ARTWORK")
    rule:SetHeight(1); rule:SetPoint("BOTTOMLEFT", 4, 0); rule:SetPoint("BOTTOMRIGHT", -4, 0)
    rule:SetColorTexture(0.7, 0.57, 0, 0.4)

    self.strategiesHost = CreateFrame("Frame", nil, panel)
    self.strategiesHost:SetPoint("TOPLEFT", bar, "BOTTOMLEFT", 0, -6)
    self.strategiesHost:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", 0, 0)
    self.detailHost = CreateFrame("Frame", nil, self.strategiesHost)
    local function Page()
        local page = CreateFrame("Frame", nil, panel)
        page:SetPoint("TOP", bar, "BOTTOM", 0, -6)
        page:SetPoint("BOTTOM", panel, "BOTTOM", 0, 0)
        return page
    end
    pages.today = Page()
    -- One page draws both the queue and its shopping list.
    pages.queue = Page()
    pages.shopping = pages.queue
    pages.posting = Page()
    pages.history = Page()
    for page in pairs(STRATS_PAGES) do pages[page] = Page() end
    GAM.UI.TodayWindow.Embed(pages.today)
    GAM.UI.CraftPlanWindow.Embed(pages.queue)
    GAM.UI.RecipesToLearnWindow.Embed(pages.learn)
    GAM.UI.CrateWindow.Embed(pages.crates)
    GAM.UI.WritWindow.Embed(pages.writs)
    GAM.UI.CampWindow.Embed(pages.camp)
    GAM.UI.AltMailWindow.Embed(pages.sendmail)
    GAM.UI.DisenchantWindow.Embed(pages.disenchant)
    if GAM.UI.PostingWindow then GAM.UI.PostingWindow.Embed(pages.posting) end
    if GAM.UI.HistoryWindow then GAM.UI.HistoryWindow.Embed(pages.history) end

    -- toolbar: the filters and price settings above the list (wide window only);
    -- a narrow window moves its filters into the list's own header.
    function self:AttachList(list, scrollBar, title, toolbarShell, toolbar)
        self.list, self.title = list, title
        self.toolbarShell, self.toolbar = toolbarShell, toolbar
        scrollBar:SetParent(list)
    end

    function self:Layout(narrow)
        self.narrow = narrow
        local host, list, detail, toolbar = self.strategiesHost, self.list, self.detailHost, self.toolbarShell
        toolbar:SetShown(not narrow)
        self.title:SetShown(not narrow)
        list:ClearAllPoints()
        detail:ClearAllPoints()
        if narrow then
            list:SetAllPoints(host)
            detail:SetPoint("TOPLEFT", host, "TOPLEFT", 0, -BACK_ROW_HEIGHT)
        else
            toolbar:ClearAllPoints()
            toolbar:SetPoint("TOPLEFT", host, "TOPLEFT", 0, 0)
            toolbar:SetPoint("TOPRIGHT", host, "TOPRIGHT", 0, 0)
            toolbar:SetHeight(self.toolbar.getPreferredHeight())
            local width = host:GetWidth() - GAP
            local detailWidth = math.max(DETAIL_MIN_WIDTH, math.floor(width * DETAIL_RATIO))
            list:SetPoint("TOPLEFT", toolbar, "BOTTOMLEFT", 0, -GAP)
            list:SetPoint("BOTTOMLEFT", host, "BOTTOMLEFT", 0, 0)
            list:SetWidth(math.max(1, width - detailWidth))
            detail:SetPoint("TOPLEFT", list, "TOPRIGHT", GAP, 0)
        end
        detail:SetPoint("BOTTOMRIGHT", host, "BOTTOMRIGHT", 0, 0)
        self.toolbar.setMiniFilters(narrow and self.title:GetParent() or nil)
        self:Refresh()
    end

    function self:Refresh()
        local tab = self:GetTab()
        local onStrats = pages[tab] == nil
        self.strategiesHost:SetShown(onStrats)
        self.detailHost:SetShown(tab == "details")
        if self.list then self.list:SetShown(not self.narrow or tab == "strategies") end
        self.backButton:SetShown(self.narrow and tab == "details")
        local pageWidth = math.min(PAGE_MAX_WIDTH, math.max(1, panel:GetWidth()))
        for _, page in pairs(pages) do
            page:SetWidth(pageWidth)
            page:SetShown(page == pages[tab])
        end
        local step = math.min(TAB_MAX_WIDTH, math.floor((math.max(300, bar:GetWidth()) - 8) / #TAB_KEYS))
        for index, key in ipairs(TAB_KEYS) do
            local button = self.buttons[key]
            local selected = key == tab or (key == "strategies" and (onStrats or STRATS_PAGES[tab] == true))
            button:SetWidth(step - 4)
            button:ClearAllPoints()
            button:SetPoint("TOPLEFT", bar, "TOPLEFT", 4 + (index - 1) * step, -2)
            -- From one of its pages, or the details in a narrow window, Strats leads back to the list.
            button:SetEnabled(not selected or STRATS_PAGES[tab] or self.backButton:IsShown())
            button.selected:SetShown(selected)
        end
        if tab == "queue" or tab == "shopping" then GAM.UI.CraftPlanWindow.SetEmbeddedTab(tab) end
        if GAM.QuickBuy and GAM.QuickBuy.RefreshPresentation then GAM.QuickBuy.RefreshPresentation() end
    end

    function self.OnScanFinished()
        GAM.UI.TodayWindow.Refresh()
        GAM.UI.RecipesToLearnWindow.Refresh()
        GAM.UI.CrateWindow.Refresh()
        GAM.UI.WritWindow.Refresh()
        GAM.UI.CampWindow.Refresh()
        GAM.UI.DisenchantWindow.Refresh()
        -- What to buy here, and on Shopping, can change with the prices.
        GAM.QuickBuy.RefreshPresentation()
    end

    function self:Select(tab)
        if not GAM.UI.CraftPlanWindow.FinishEditing() then return false end
        Options().workspaceTab = tab
        self:Refresh()
        deps.onChange()
        return true
    end

    local function Button(parent, text, width, tab)
        local button = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
        button:SetSize(width, 24)
        button:SetText(text)
        button:SetScript("OnClick", function() self:Select(tab) end)
        common.StyleComfortableButton(button, false)
        local font = button.GetFontString and button:GetFontString()
        if font then deps.applyFontSize(font, 11) end
        return button
    end
    self.backButton = Button(self.strategiesHost, GAM.L["WF_BACK_TO_LIST"], 110, "strategies")
    self.backButton:SetPoint("TOPLEFT", self.strategiesHost, "TOPLEFT", 4, 0)
    for page in pairs(STRATS_PAGES) do
        Button(pages[page], GAM.L["WF_BACK_TO_LIST"], 110, "strategies"):SetPoint("TOPLEFT", 4, 0)
    end

    local labels = { today = GAM.L["TD_TAB"], strategies = GAM.L["WF_STRATS"], shopping = GAM.L["WF_SHOPPING"], queue = GAM.L["WF_QUEUE"],
        posting = GAM.L["WF_POSTING"], history = GAM.L["WF_HISTORY_TAB"] }
    for _, key in ipairs(TAB_KEYS) do
        local button = Button(bar, labels[key], TAB_MAX_WIDTH, key)
        button.selected = button:CreateTexture(nil, "OVERLAY")
        button.selected:SetHeight(2); button.selected:SetPoint("BOTTOMLEFT", 2, 0)
        button.selected:SetPoint("BOTTOMRIGHT", -2, 0); button.selected:SetColorTexture(1, 0.82, 0, 1)
        self.buttons[key] = button
    end
    -- Shopping, the Quick Buy panel and the Auctionator List are easy to
    -- mix up: say which list this is and what else buys it.
    common.AttachButtonTooltip(self.buttons.shopping, labels.shopping, GAM.L["WF_SHOPPING_TAB_TIP"])
    bar:SetScript("OnSizeChanged", function() self:Refresh() end)
    self:Refresh()
    return self
end
