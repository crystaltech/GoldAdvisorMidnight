-- GoldAdvisor_Forever/UI/LevelingWindow.lua
-- Cheapest path to max profession skill: steps, training and a shopping list.
-- Module: GAM.UI.LevelingWindow

local ADDON_NAME, GAM = ...
GAM.UI = GAM.UI or {}

local LevelingWindow = {}
GAM.UI.LevelingWindow = LevelingWindow

local Leveling = GAM.Leveling
local WindowManager = GAM.UI.WindowManager
local WINDOW_W, WINDOW_H = 700, 520
local LINE_H = 18
local GOLD = { 0.96, 0.82, 0.36 }
local window
local selected
local lines = {}

local function L(key, fallback, ...)
    local value = (GAM.L and GAM.L[key]) or fallback
    if select("#", ...) > 0 then return string.format(value, ...) end
    return value
end

local function Money(copper)
    if not copper then return "?" end
    return GAM.Pricing and GAM.Pricing.FormatPrice and GAM.Pricing.FormatPrice(math.floor(copper + 0.5))
        or tostring(math.floor(copper + 0.5))
end

local function DefaultProfession()
    local list = Leveling.Professions()
    -- Prefer a profession this character has that is not yet at max.
    for _, name in ipairs(list) do
        local skill = Leveling.LiveSkill(name)
        if skill and skill < Leveling.MAX_SKILL then return name end
    end
    return list[1]
end

local function Line(index)
    local fs = lines[index]
    if not fs then
        fs = window.listHost:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        fs:SetJustifyH("LEFT")
        fs:SetWidth(WINDOW_W - 80)
        fs:SetWordWrap(true)
        lines[index] = fs
    end
    return fs
end

local function Refresh()
    if not window then return end
    selected = selected or DefaultProfession()
    window.profBtn:SetText(selected .. "  v")
    local opts = GAM.db and GAM.db.options or {}
    local plan = Leveling.PlanForPlayer(selected, { allowItemRecipes = opts.levelingItemRecipes == true })
    window.lastPlan = plan

    local skill, maxSkill = Leveling.LiveSkill(selected)
    window.skillFS:SetText(skill
        and L("LVL_SKILL", "Your skill: %d / %d", skill, maxSkill or 0)
        or L("LVL_NO_PROFESSION", "Not learned on this character: planning from skill 1"))

    local out, n = {}, 0
    local function Add(text, r, g, b)
        n = n + 1
        out[n] = { text = text, r = r or 0.9, g = g or 0.9, b = b or 0.92 }
    end
    for _, warning in ipairs(plan.warnings) do Add("! " .. warning, 1, 0.66, 0.3) end
    local usedSources = false
    for _, step in ipairs(plan.steps) do
        if step.kind == "train" then
            -- Each rank adds 75 to the cap, so it is needed before the old cap.
            Add(L("LVL_TRAIN", "Train %s at a %s trainer (skill %d+, level %d+) before %d",
                step.rank, selected, step.skill, step.level, step.cap - 75),
                GOLD[1], GOLD[2], GOLD[3])
        else
            local src = step.itemSource or {}
            local where = src.z and (", " .. src.z) or ""
            local vendor = step.vendorRecipe
            local source = step.source == "quest" and L("LVL_SOURCE_QUEST", "recipe %s: quest reward (%s)",
                    Leveling.Name(step.needsItem), src.q or "?")
                or step.source == "drop" and L("LVL_SOURCE_DROP", "recipe %s drops from %s%s%s; or buy it on the AH",
                    Leveling.Name(step.needsItem), src.n or L("LVL_SOURCE_DROP_ANY", "monsters"), where,
                    src.c and string.format(" (%.1f%%)", src.c) or "")
                or step.needsItem and L("LVL_SOURCE_ITEM", "needs recipe: %s", Leveling.Name(step.needsItem))
                or vendor and vendor.seen and L("LVL_SOURCE_VENDOR_BUY", "buy recipe %s from a vendor: %s%s",
                    Leveling.Name(vendor.itemID), Money(vendor.price),
                    vendor.limited and L("LVL_LIMITED", " (limited stock)") or "")
                or vendor and L("LVL_SOURCE_VENDOR_LISTED", "buy recipe %s from %s%s: %s (stock may be limited)",
                    Leveling.Name(vendor.itemID), vendor.npc or L("LVL_A_VENDOR", "a vendor"),
                    vendor.zone and (", " .. vendor.zone) or "", vendor.price and Money(vendor.price) or "?")
                or step.source == "vendor" and L("LVL_SOURCE_VENDOR", "vendor recipe")
                or step.source == "known" and L("LVL_SOURCE_KNOWN", "known")
                or L("LVL_SOURCE_TRAINER", "trainer")
            if step.itemSource and (step.needsItem or (vendor and not vendor.seen)) then usedSources = true end
            local text = string.format("%3d-%3d  %s  x%d  (avg %.0f)  %s   [%s]%s",
                step.from, step.to, Leveling.Name(step.recipeID), step.buyCrafts, step.expectedCrafts,
                step.buyCost and Money(step.buyCost) or L("LVL_SCAN_NEEDED", "scan needed"), source,
                step.station and ("  " .. L("WF_STATION_LINE", "Needs: %s", step.station)) or "")
            if step.needsItem or (vendor and not vendor.seen) then Add(text, 1, 0.66, 0.3) else Add(text) end
        end
    end
    if usedSources then
        Add(L("LVL_SOURCES_CREDIT", "Recipe sources: Wowhead. Visit the vendor to confirm price and stock."),
            0.6, 0.6, 0.6)
    end
    for _, gap in ipairs(plan.gaps) do
        Add(L("LVL_GAP", "No recipe gives skill-ups from %d. Learn a recipe item, then refresh.", gap.from), 1, 0.4, 0.4)
    end
    if #plan.materials > 0 then
        Add(" ")
        Add(L("LVL_SHOPPING", "Materials to buy (enough for unlucky skill-ups):"), GOLD[1], GOLD[2], GOLD[3])
        for _, mat in ipairs(plan.materials) do
            Add(string.format("   %d x %s   %s", mat.quantity, Leveling.Name(mat.itemID),
                mat.cost and Money(mat.cost) or L("LVL_SCAN_NEEDED", "scan needed")))
        end
    end
    local visited = GAM.WorldCapture and GAM.WorldCapture.Trainers(selected) or {}
    if #visited > 0 then
        Add(" ")
        Add(L("LVL_TRAINERS_SEEN", "Trainers you have visited:"), GOLD[1], GOLD[2], GOLD[3])
        for _, t in ipairs(visited) do
            Add(string.format("   %s (%s), %s%s", tostring(t.name), tostring(t.faction),
                t.subZone and t.subZone ~= "" and (t.subZone .. ", ") or "", tostring(t.zone))
                .. (t.map and t.x and string.format("   /mappin %d %.1f %.1f", t.map, t.x, t.y or 0) or ""))
        end
    end
    local trainers = Leveling.Trainers(selected)
    if #trainers > 0 then
        Add(" ")
        Add(L("LVL_TRAINERS", "Apprentice trainers (Alliance, from Icy Veins):"), GOLD[1], GOLD[2], GOLD[3])
        for _, t in ipairs(trainers) do
            Add(string.format("   %s, %s   /mappin %d %.1f %.1f", t.name, t.location, t.map, t.x, t.y or 0))
        end
    end

    local y = 0
    for index, row in ipairs(out) do
        local fs = Line(index)
        fs:ClearAllPoints()
        fs:SetPoint("TOPLEFT", window.listHost, "TOPLEFT", 0, -y)
        fs:SetText(row.text)
        fs:SetTextColor(row.r, row.g, row.b, 1)
        fs:Show()
        y = y + math.max(LINE_H, (fs.GetStringHeight and fs:GetStringHeight() or LINE_H) + 4)
    end
    for index = #out + 1, #lines do lines[index]:Hide() end
    window.listHost:SetHeight(math.max(1, y))

    local missing = 0
    for _ in pairs(plan.missing) do missing = missing + 1 end
    window.totalFS:SetText(L("LVL_TOTAL", "To %d: about %s, buy %s to be safe%s", plan.reached,
        Money(plan.expectedCost), Money(plan.buyCost),
        missing > 0 and L("LVL_MISSING", "  ·  %d prices missing: scan at the Auction House", missing) or ""))
end

local function ScanPrices()
    if not GAM.ahOpen then
        print("|cffff8800[GAF]|r " .. L("LVL_OPEN_AH", "Open the Auction House to scan leveling materials."))
        return
    end
    local scan = GAM.AHScan
    scan.ResetQueue()
    local queued = 0
    for _, itemID in ipairs(Leveling.MaterialIDs(selected)) do
        if not (GAM.C.VENDOR_PRICES and GAM.C.VENDOR_PRICES[itemID]) then
            scan.QueueItemScan(itemID, nil, "leveling")
            queued = queued + 1
        end
    end
    scan.StartScan()
    print("|cffff8800[GAF]|r " .. L("LVL_SCANNING", "Scanning %d %s materials.", queued, selected))
end

local function EnsureWindow()
    if window then return window end
    window = CreateFrame("Frame", GAM.RuntimeName("GAMLevelingWindow"), UIParent, "BackdropTemplate")
    window:SetSize(WINDOW_W, WINDOW_H)
    window:SetScale((GAM.GetOption and GAM:GetOption("uiScale", 1.0)) or 1.0)
    window:SetPoint("CENTER", UIParent, "CENTER", 40, 10)
    window:SetMovable(true)
    window:EnableMouse(true)
    window:RegisterForDrag("LeftButton")
    window:SetScript("OnDragStart", window.StartMoving)
    window:SetScript("OnDragStop", window.StopMovingOrSizing)
    window:SetClampedToScreen(true)
    window:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Buttons\\WHITE8X8",
        edgeSize = 2,
        insets = { left = 2, right = 2, top = 2, bottom = 2 },
    })
    window:SetBackdropColor(0.055, 0.055, 0.062, 1)
    window:SetBackdropBorderColor(0.48, 0.40, 0.16, 0.9)
    window:Hide()
    WindowManager.Register(window, "dialog")

    local title = window:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", window, "TOPLEFT", 18, -14)
    title:SetText(L("LVL_TITLE", "Profession Leveling"))
    title:SetTextColor(GOLD[1], GOLD[2], GOLD[3], 1)
    window._gamTitle = title
    local closeBtn = CreateFrame("Button", nil, window, "UIPanelCloseButton")
    closeBtn:SetPoint("TOPRIGHT", window, "TOPRIGHT", -4, -4)

    window.profBtn = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
    window.profBtn:SetSize(170, 24)
    window.profBtn:SetPoint("TOPLEFT", window, "TOPLEFT", 18, -46)
    window.profBtn:SetScript("OnClick", function()
        local list = Leveling.Professions()
        for index, name in ipairs(list) do
            if name == selected then selected = list[index % #list + 1]; break end
        end
        Refresh()
    end)

    window.skillFS = window:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    window.skillFS:SetPoint("LEFT", window.profBtn, "RIGHT", 12, 0)

    window.itemCheck = CreateFrame("CheckButton", nil, window, "UICheckButtonTemplate")
    window.itemCheck:SetSize(24, 24)
    window.itemCheck:SetPoint("TOPLEFT", window, "TOPLEFT", 14, -74)
    local itemLabel = window:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    itemLabel:SetPoint("LEFT", window.itemCheck, "RIGHT", 2, 0)
    itemLabel:SetText(L("LVL_USE_ITEMS", "Also use recipes from vendors and drops"))
    window.itemCheck:SetScript("OnClick", function(self)
        if GAM.db and GAM.db.options then GAM.db.options.levelingItemRecipes = self:GetChecked() and true or false end
        Refresh()
    end)
    window.itemCheck:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(L("LVL_USE_ITEMS", "Also use recipes from vendors and drops"), 1, 1, 1)
        GameTooltip:AddLine(L("LVL_USE_ITEMS_TIP",
            "Off: the plan uses recipes you know and trainer recipes, and names a recipe item only where nothing else gives skill-ups. On: any recipe item can be picked if it is cheaper."),
            1, 0.82, 0, true)
        GameTooltip:Show()
    end)
    window.itemCheck:SetScript("OnLeave", function() GameTooltip:Hide() end)

    window.scanBtn = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
    window.scanBtn:SetSize(120, 24)
    window.scanBtn:SetPoint("TOPRIGHT", window, "TOPRIGHT", -18, -46)
    window.scanBtn:SetText(L("LVL_SCAN", "Scan prices"))
    window.scanBtn:SetScript("OnClick", ScanPrices)

    local help = window:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    help:SetPoint("TOPLEFT", window, "TOPLEFT", 18, -104)
    help:SetWidth(WINDOW_W - 36)
    help:SetJustifyH("LEFT")
    help:SetTextColor(0.68, 0.68, 0.72, 1)
    help:SetText(L("LVL_HELP",
        "Cheapest recipe at each skill, from live prices. Counts cover unlucky skill-ups, and the plan updates as you craft. Visit trainers and vendors to make it exact: until a trainer is seen, its recipes are planned from their yellow skill."))

    local scroll = CreateFrame("ScrollFrame", nil, window, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", window, "TOPLEFT", 18, -138)
    scroll:SetPoint("BOTTOMRIGHT", window, "BOTTOMRIGHT", -34, 40)
    window.listHost = CreateFrame("Frame", nil, scroll)
    window.listHost:SetPoint("TOPLEFT", scroll, "TOPLEFT", 0, 0)
    window.listHost:SetWidth(WINDOW_W - 70)
    window.listHost:SetHeight(1)
    scroll:SetScrollChild(window.listHost)
    window.listHost:EnableMouseWheel(true)
    window.listHost:SetScript("OnMouseWheel", function(_, delta)
        scroll:SetVerticalScroll(math.max(0, math.min(scroll:GetVerticalScrollRange(),
            scroll:GetVerticalScroll() - delta * LINE_H * 3)))
    end)

    window.totalFS = window:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    window.totalFS:SetPoint("BOTTOMLEFT", window, "BOTTOMLEFT", 18, 14)
    window.totalFS:SetWidth(WINDOW_W - 36)
    window.totalFS:SetJustifyH("LEFT")

    local common = GAM.UI.MainWindowCommon
    if common and common.StyleComfortableButton then
        common.StyleComfortableButton(window.profBtn, false)
        common.StyleComfortableButton(window.scanBtn, false)
    end
    window:SetScript("OnShow", function()
        window.itemCheck:SetChecked(GAM.db and GAM.db.options and GAM.db.options.levelingItemRecipes == true)
        Refresh()
    end)
    -- Reprice when scanned prices change (checked twice a second while shown).
    window:SetScript("OnUpdate", function(self, elapsed)
        self._sinceCheck = (self._sinceCheck or 0) + elapsed
        if self._sinceCheck < 0.5 then return end
        self._sinceCheck = 0
        local revision = GAM.State and GAM.State.GetPriceRevision and GAM.State.GetPriceRevision()
        if revision and revision ~= self._priceRevision then
            self._priceRevision = revision
            Refresh()
        end
    end)
    return window
end

function LevelingWindow.Show(profession)
    if profession then selected = profession end
    local win = EnsureWindow()
    win:Show()
    Refresh()
    WindowManager.Present(win)
end

function LevelingWindow.Hide() if window then window:Hide() end end
function LevelingWindow.IsShown() return window and window:IsShown() or false end
function LevelingWindow.Toggle(profession)
    if window and window:IsShown() then window:Hide() else LevelingWindow.Show(profession) end
end
LevelingWindow.Refresh = Refresh
