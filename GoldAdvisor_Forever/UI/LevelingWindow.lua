-- GoldAdvisor_Forever/UI/LevelingWindow.lua
-- Cheapest path to max profession skill: steps, training and a shopping list.
-- Module: GAM.UI.LevelingWindow

local ADDON_NAME, GAM = ...
GAM.UI = GAM.UI or {}

local LevelingWindow = {}
GAM.UI.LevelingWindow = LevelingWindow

local Leveling = GAM.Leveling
local WindowManager = GAM.UI.WindowManager
local WINDOW_W, WINDOW_H = 760, 540
local ROW_H = 22
local MENU_ROW_H = 22
local MENU_W = 240
-- Cell positions inside a list row (the list is WINDOW_W - 70 wide).
local COLUMNS = {
    skill = { x = 8, w = 58, justify = "LEFT" },
    name = { x = 70, w = 250, justify = "LEFT" },
    crafts = { x = 324, w = 80, justify = "RIGHT" },
    cost = { x = 412, w = 100, justify = "RIGHT" },
    source = { x = 526, w = 158, justify = "LEFT" },
}
local COLUMN_ORDER = { "skill", "name", "crafts", "cost", "source" }
local FALLBACK_COLORS = {
    accent = { 0.96, 0.82, 0.36, 1 }, body = { 0.88, 0.88, 0.90, 1 }, muted = { 0.68, 0.68, 0.72, 1 },
    rowOdd = { 0.155, 0.155, 0.168, 1 }, rowEven = { 0.125, 0.125, 0.138, 1 },
    section = { 0.15, 0.15, 0.16, 1 },
}
-- Status colors stay fixed across appearance profiles, as elsewhere in the addon.
local WARN = { 1, 0.66, 0.3, 1 }
local BAD = { 1, 0.4, 0.4, 1 }

local window
local selected
local rows = {}
local menuRows = {}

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

local function Colors()
    local common = GAM.UI.MainWindowCommon
    local theme = common and common.GetThemeDef and common.GetThemeDef() or {}
    return {
        accent = theme.titleText or FALLBACK_COLORS.accent,
        body = theme.bodyText or FALLBACK_COLORS.body,
        muted = theme.mutedText or FALLBACK_COLORS.muted,
        rowOdd = theme.listRowOdd or FALLBACK_COLORS.rowOdd,
        rowEven = theme.listRowEven or FALLBACK_COLORS.rowEven,
        section = theme.sectionHeader or FALLBACK_COLORS.section,
    }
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

-- Plan options the window's controls set.
local function PlanExtra()
    local opts = GAM.db and GAM.db.options or {}
    return { allowItemRecipes = opts.levelingItemRecipes == true }
end

-- Where the recipe of a craft step comes from, and whether that needs the
-- player to fetch something first.
local function SourceText(step)
    local src = step.itemSource or {}
    local npc, zone = Leveling.SourcePlace(src)
    local where = zone and (", " .. zone) or ""
    local vendor = step.vendorRecipe
    local needsAction = step.needsItem ~= nil or step.source == "npc" or (vendor ~= nil and not vendor.seen)
    local text = step.source == "npc" and L("LVL_SOURCE_NPC", "taught only by %s, %s", step.teacher.n, step.teacher.z)
        or step.source == "currency" and L("LVL_SOURCE_CURRENCY",
            "%s, sold for a currency such as Merchant's Favor, not gold", Leveling.Name(step.needsItem))
        or step.source == "reputation" and L("LVL_SOURCE_REPUTATION",
            "%s from %s%s, needs reputation", Leveling.Name(step.needsItem),
            npc or L("LVL_A_VENDOR", "a vendor"), where)
        or step.source == "quest" and L("LVL_SOURCE_QUEST", "%s, quest reward (%s)",
            Leveling.Name(step.needsItem), src.q or "?")
        or step.source == "drop" and L("LVL_SOURCE_DROP", "%s drops from %s%s%s%s",
            Leveling.Name(step.needsItem), npc or L("LVL_SOURCE_DROP_ANY", "monsters"), where,
            src.c and string.format(" (%.1f%%)", src.c) or "",
            src.b and L("LVL_SOURCE_DROP_BINDS", "; it binds, so it is not on the AH")
                or L("LVL_SOURCE_DROP_AH", "; or buy it on the AH"))
        or step.needsItem and L("LVL_SOURCE_ITEM", "needs %s", Leveling.Name(step.needsItem))
        or vendor and vendor.seen and L("LVL_SOURCE_VENDOR_BUY", "buy %s from a vendor: %s%s",
            Leveling.Name(vendor.itemID), Money(vendor.price),
            vendor.limited and L("LVL_LIMITED", " (limited stock)") or "")
        or vendor and L("LVL_SOURCE_VENDOR_LISTED", "buy %s from %s%s: %s (stock may be limited)",
            Leveling.Name(vendor.itemID), vendor.npc or L("LVL_A_VENDOR", "a vendor"),
            vendor.zone and (", " .. vendor.zone) or "", vendor.price and Money(vendor.price) or "?")
        or step.source == "vendor" and L("LVL_SOURCE_VENDOR", "vendor recipe")
        or step.source == "known" and L("LVL_SOURCE_KNOWN", "known")
        or L("LVL_SOURCE_TRAINER", "trainer")
    return text, needsAction
end

-- ===== Rows =====

local function ShowCraftTooltip(row)
    local step = row.step
    GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
    GameTooltip:SetText(Leveling.RecipeName(step.recipeID), 1, 1, 1)
    GameTooltip:AddLine(L("LVL_TIP_SKILL", "Skill %d to %d", step.from, step.to), 0.82, 0.82, 0.82)
    GameTooltip:AddLine(L("LVL_TIP_CRAFTS", "Buy for %d crafts (about %.0f on average)",
        step.buyCrafts, step.expectedCrafts), 0.82, 0.82, 0.82)
    if step.costPerCraft then
        GameTooltip:AddLine(L("LVL_TIP_PER_CRAFT", "Materials per craft: %s", Money(step.costPerCraft)), 0.82, 0.82, 0.82)
    end
    if step.sellEach > 0 then
        GameTooltip:AddLine(L("LVL_TIP_VENDOR_PAYS", "A vendor pays %s for each one made", Money(step.sellEach)), 0.82, 0.82, 0.82)
    end
    local entry = GAM:GetRealmCache()[step.recipe.outputItem]
    local net = GAM.Market.NetSale(step.recipe.outputItem)
    if net and net > step.sellEach then
        GameTooltip:AddLine(L("LVL_TIP_AH_PAYS", "Auction House: %s each after the cut, %s listed. Not in the total: it may not hold for many.",
            Money(net), entry.curve and entry.curve.listed or "?"), 0.82, 0.82, 0.82, true)
    end
    for _, own in ipairs(step.selfMade or {}) do
        GameTooltip:AddLine(L("LVL_TIP_SELF_MADE", "Uses %d %s you made in earlier steps", own.quantity,
            Leveling.Name(own.itemID)), 0.82, 0.82, 0.82, true)
    end
    local source, needsAction = SourceText(step)
    local sourceColor = needsAction and WARN or { 1, 0.82, 0 }
    GameTooltip:AddLine(source, sourceColor[1], sourceColor[2], sourceColor[3], true)
    if step.recipe.specialty then
        GameTooltip:AddLine(L("LVL_TIP_SPECIALTY", "Specialty: %s", Leveling.SpecialtyName(step.recipe.specialty)), 0.82, 0.82, 0.82)
    end
    if step.station then
        GameTooltip:AddLine(L("WF_STATION_LINE", "Needs: %s", step.station), 0.82, 0.82, 0.82)
        local help = GAM.Camp.StationHelp(step.station)
        if help then GameTooltip:AddLine(help, 0.82, 0.82, 0.82, true) end
    end
    if step.missing and #step.missing > 0 then
        local names = {}
        for _, itemID in ipairs(step.missing) do names[#names + 1] = Leveling.Name(itemID) end
        GameTooltip:AddLine(L("LVL_TIP_MISSING", "No price yet: %s", table.concat(names, ", ")),
            WARN[1], WARN[2], WARN[3], true)
    end
    GameTooltip:Show()
end

-- Where to farm a cloth or leather, or catch a fish, for this character.
local function AddFarmSpotLines(itemID)
    local farm = Leveling.FarmSpots(itemID)
    if not farm or (#farm.spots == 0 and not farm.cloth) then return end
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine(farm.fishing and L("LVL_TIP_FISH_SPOTS", "Where to catch it") or L("LVL_TIP_SPOTS", "Where to farm it"), 1, 0.82, 0)
    if farm.cloth then
        GameTooltip:AddLine(L("LVL_TIP_CLOTH_LEVELS", "Humanoids of level %d-%d: about %d%% drop it",
            farm.cloth[1], farm.cloth[2], farm.cloth[3]), 0.82, 0.82, 0.82, true)
    end
    for _, spot in ipairs(farm.spots) do
        local color = spot.tooHigh and WARN or { 0.82, 0.82, 0.82 }
        local range = farm.fishing and L("LVL_TIP_FISH_RANGE", "Fishing %d-%d", spot.min, spot.max)
            or string.format("%d-%d", spot.min, spot.max)
        GameTooltip:AddLine(string.format("%s%s (%s)%s%s", spot.zone, spot.place and (", " .. spot.place) or "",
            range, spot.creatures and (": " .. spot.creatures) or "",
            spot.tooHigh and L("LVL_TIP_SPOT_HIGH", " - too high for you now") or ""), color[1], color[2], color[3], true)
    end
end

local function ShowMaterialTooltip(row)
    local mat = row.material
    GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
    GameTooltip:SetItemByID(mat.itemID)
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine(L("LVL_TIP_BUY", "Buy %d for the plan", mat.quantity), 1, 0.82, 0)
    if mat.forSmelting then
        GameTooltip:AddLine(L("LVL_TIP_FOR_SMELTING", "%d of them are for smelting", mat.forSmelting), 0.82, 0.82, 0.82)
    end
    if mat.gatherAt then
        GameTooltip:AddLine(L("LVL_TIP_GATHER_LATER", "You can gather it yourself at %s %d", mat.gatherAt.profession,
            mat.gatherAt.skill or 0), WARN[1], WARN[2], WARN[3], true)
    end
    AddFarmSpotLines(mat.itemID)
    GameTooltip:Show()
end

local function GatherSkillText(item)
    if item.skill then return string.format("%s %d", item.profession, item.skill) end
    return item.profession
end

local function ShowFarmTooltip(row)
    local item = row.farm
    GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
    GameTooltip:SetItemByID(item.itemID)
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine(L("LVL_TIP_GATHER", "Gather %d for the plan", item.quantity), 1, 0.82, 0)
    if item.skill then
        GameTooltip:AddLine(L("LVL_TIP_GATHER_SKILL", "Needs %s %d", item.profession, item.skill), 0.82, 0.82, 0.82)
    else
        GameTooltip:AddLine(L("LVL_TIP_SKINNING_SKILL",
            "Skinning a creature needs 5 x its level (from level 20; less below)."), 0.82, 0.82, 0.82, true)
    end
    GameTooltip:AddLine(L("LVL_TIP_ZONES", "Main zones: %s", table.concat(item.zones, ", ")), 0.82, 0.82, 0.82, true)
    AddFarmSpotLines(item.itemID)
    GameTooltip:Show()
end

local function ShowMakeTooltip(row)
    local part = row.make
    GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
    GameTooltip:SetItemByID(part.itemID)
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine(part.buyPrice
        and L("LVL_TIP_MAKE", "Making one costs %s; buying one costs %s", Money(part.unitCost), Money(part.buyPrice))
        or L("LVL_TIP_MAKE_ONLY", "Making one costs %s; it has no price to buy", Money(part.unitCost)), 1, 0.82, 0, true)
    GameTooltip:AddLine(part.source == "trainer" and L("LVL_TIP_MAKE_TRAINER", "Recipe from a trainer")
        or L("LVL_TIP_MAKE_KNOWN", "You know the recipe"), 0.82, 0.82, 0.82)
    GameTooltip:Show()
end

local function RowOnEnter(row)
    if row.make then ShowMakeTooltip(row)
    elseif row.step then ShowCraftTooltip(row)
    elseif row.material then ShowMaterialTooltip(row)
    elseif row.farm then ShowFarmTooltip(row) end
end

local function CreateRow(index)
    local row = CreateFrame("Button", nil, window.listHost, "BackdropTemplate")
    row:SetHeight(ROW_H)
    row:SetPoint("TOPLEFT", window.listHost, "TOPLEFT", 0, -((index - 1) * ROW_H))
    row:SetPoint("TOPRIGHT", window.listHost, "TOPRIGHT", 0, -((index - 1) * ROW_H))
    row:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8" })
    row.cells = {}
    for _, key in ipairs(COLUMN_ORDER) do
        local column = COLUMNS[key]
        local fs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        fs:SetPoint("LEFT", row, "LEFT", column.x, 0)
        fs:SetWidth(column.w)
        fs:SetJustifyH(column.justify)
        fs:SetWordWrap(false)
        row.cells[key] = fs
    end
    -- Rows that are one sentence (training, warnings, trainers) span the row.
    row.fullFS = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.fullFS:SetPoint("LEFT", row, "LEFT", COLUMNS.skill.x, 0)
    row.fullFS:SetPoint("RIGHT", row, "RIGHT", -8, 0)
    row.fullFS:SetJustifyH("LEFT")
    row.fullFS:SetWordWrap(false)
    row:SetScript("OnEnter", RowOnEnter)
    row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return row
end

local function SetCell(fs, text, color)
    fs:SetText(text or "")
    fs:SetTextColor(color[1], color[2], color[3], 1)
    fs:Show()
end

-- spec.kind: "text" (one sentence; spec.make: a part to make), "section" (a heading band, optional
-- column labels), "craft" (a plan step), "material" (a shopping line) or
-- "farm" (a material to gather).
local function DrawRow(row, spec, stripe, colors)
    row.step, row.material, row.farm, row.make = nil, nil, nil, spec.make
    for _, fs in pairs(row.cells) do fs:Hide() end
    row.fullFS:Hide()
    local bg = spec.kind == "section" and colors.section or (stripe % 2 == 0 and colors.rowEven or colors.rowOdd)
    row:SetBackdropColor(bg[1], bg[2], bg[3], bg[4] or 1)

    if spec.kind == "text" then
        SetCell(row.fullFS, spec.text, spec.color or colors.body)
    elseif spec.kind == "section" then
        SetCell(row.cells.skill, spec.text, colors.accent)
        row.cells.skill:SetWidth(COLUMNS.crafts.x - COLUMNS.skill.x)
        for key, label in pairs(spec.labels or {}) do SetCell(row.cells[key], label, colors.accent) end
    elseif spec.kind == "craft" then
        local step = spec.step
        row.step = step
        row.cells.skill:SetWidth(COLUMNS.skill.w)
        SetCell(row.cells.skill, string.format("%d-%d", step.from, step.to), colors.muted)
        local name = Leveling.RecipeName(step.recipeID)
        if step.station then name = name .. "  |cff9a9a9a[" .. step.station .. "]|r" end
        SetCell(row.cells.name, name, colors.body)
        SetCell(row.cells.crafts, string.format("%d  (%.0f)", step.buyCrafts, step.expectedCrafts), colors.body)
        if step.buyCost then
            SetCell(row.cells.cost, Money(step.buyCost), colors.body)
        else
            SetCell(row.cells.cost, L("LVL_SCAN_NEEDED", "scan needed"), WARN)
        end
        local source, needsAction = SourceText(step)
        SetCell(row.cells.source, source, needsAction and WARN or colors.muted)
    elseif spec.kind == "material" then
        local mat = spec.material
        row.material = mat
        row.cells.skill:SetWidth(COLUMNS.skill.w)
        SetCell(row.cells.name, Leveling.Name(mat.itemID), colors.body)
        SetCell(row.cells.crafts, tostring(mat.quantity), colors.body)
        if mat.cost then
            SetCell(row.cells.cost, Money(mat.cost), colors.body)
            SetCell(row.cells.source, Money(mat.unitPrice), colors.muted)
        else
            SetCell(row.cells.cost, L("LVL_SCAN_NEEDED", "scan needed"), WARN)
        end
    elseif spec.kind == "farm" then
        local item = spec.item
        row.farm = item
        row.cells.skill:SetWidth(COLUMNS.skill.w)
        SetCell(row.cells.name, Leveling.Name(item.itemID), colors.body)
        SetCell(row.cells.crafts, tostring(item.quantity), colors.body)
        SetCell(row.cells.cost, GatherSkillText(item), colors.body)
        SetCell(row.cells.source, table.concat(item.zones, ", "), colors.muted)
    end
    row:Show()
end

local function HasFarmSpots(materials)
    for _, mat in ipairs(materials) do if Leveling.FarmSpots(mat.itemID) then return true end end
    return false
end

-- The "Farm yourself" block: what to gather, then what to smelt from it.
local function AddFarmRows(farm, colors, Add)
    Add({ kind = "section", text = L("LVL_FARM", "Farm yourself"),
        labels = { crafts = L("LVL_COL_QUANTITY", "Quantity"), cost = L("LVL_COL_GATHER_SKILL", "Skill"),
            source = L("LVL_COL_ZONES", "Main zones") } })
    for _, item in ipairs(farm.gather) do Add({ kind = "farm", item = item }) end
    for _, bar in ipairs(farm.smelt) do
        Add({ kind = "text", color = colors.muted, text = L("LVL_SMELT", "Smelt %d %s (%s)", bar.quantity,
            Leveling.Name(bar.itemID), bar.station or L("LVL_SMELT_ANYWHERE", "no forge needed")) })
    end
    Add({ kind = "text", color = colors.muted,
        text = L("LVL_FARM_CREDIT", "Gathering skills and zones: Icy Veins WoW Forever guides.") })
end

-- How to get the next rank: the only trainer by name, any of several, a book or a quest.
local function TrainText(step)
    local needs = L("LVL_NEEDS_SKILL", "skill %d+", step.skill)
        .. (step.level > 0 and L("LVL_NEEDS_LEVEL", ", level %d+", step.level) or "")
    local how = step.how
    if how and how.item then
        return L("LVL_RANK_BOOK", "%s: read %s, sold by %s (%s)", step.rank, how.itemName, how.from or "?", needs)
    elseif how then
        return L("LVL_RANK_QUEST", "%s: quest %s, %s (%s)", step.rank, how.quest, how.from or "?", needs)
    end
    local only, count = nil, 0
    for _, trainer in ipairs(Leveling.Trainers(selected, 0)) do
        if trainer.rank == step.rank then only, count = trainer, count + 1 end
    end
    -- Each rank adds 75 to the cap, so it is needed before the old cap.
    if count == 1 then
        return L("LVL_TRAIN_WITH", "Train %s with %s, %s (%s) before %d", step.rank, only.name, only.location, needs, step.cap - 75)
    end
    return L("LVL_TRAIN", "Train %s at a %s trainer (%s) before %d", step.rank, selected, needs, step.cap - 75)
end

local function MapPin(place)
    return place.map and place.x and string.format("   /mappin %d %.1f %.1f", place.map, place.x, place.y or 0) or ""
end

-- Trainers from the guides, then any others you have visited. A visit also gives a
-- listed trainer its map pin.
local function AddTrainerRows(colors, Add)
    local visited, listed = {}, {}
    for _, t in ipairs(GAM.WorldCapture.Trainers(selected)) do visited[t.name or ""] = t end
    local _, trainedCap = Leveling.LiveSkill(selected)
    local trainers = Leveling.Trainers(selected, trainedCap or 0)
    if #trainers > 0 then
        Add({ kind = "section", text = L("LVL_TRAINERS", "Trainers (from guides)") })
        for _, t in ipairs(trainers) do
            listed[t.name] = true
            Add({ kind = "text", color = colors.body, text = string.format("%s: %s, %s", t.rank, t.name, t.location)
                .. MapPin(visited[t.name] or t) })
        end
        Add({ kind = "text", color = colors.muted,
            text = L("LVL_TRAINERS_CREDIT", "Trainers: WoW-Professions.com and Icy Veins. Recipe skills: WoW-Professions.com. Visiting a trainer adds its map pin.") })
    end
    local others = {}
    for _, t in ipairs(GAM.WorldCapture.Trainers(selected)) do
        if not listed[t.name or ""] then others[#others + 1] = t end
    end
    if #others == 0 then return end
    Add({ kind = "section", text = L("LVL_TRAINERS_SEEN", "Trainers you have visited") })
    for _, t in ipairs(others) do
        Add({ kind = "text", color = colors.body,
            text = string.format("%s (%s), %s%s", tostring(t.name), tostring(t.faction),
                t.subZone and t.subZone ~= "" and (t.subZone .. ", ") or "", tostring(t.zone)) .. MapPin(t) })
    end
end

-- Everything the list shows for a plan, top to bottom.
local function BuildRows(plan, cheaper, colors)
    local out = {}
    local function Add(spec) out[#out + 1] = spec end
    for _, warning in ipairs(plan.warnings) do Add({ kind = "text", text = warning, color = WARN }) end
    if cheaper then
        Add({ kind = "text", color = colors.accent, text = L("LVL_CHEAPER", "Much cheaper with \"%s\" ticked: about %s%s",
            L("LVL_USE_ITEMS", "Also use recipes from drops and quests"), Money(cheaper.expectedCost),
            cheaper.recipesToFind > 0 and L("LVL_CHEAPER_FIND", ", recipes to find: %d", cheaper.recipesToFind) or "") })
    end
    local usedSources = false
    for _, step in ipairs(plan.steps) do
        if step.kind == "train" then
            Add({ kind = "text", color = step.levelOK and colors.accent or WARN, text = TrainText(step) })
        else
            local vendor = step.vendorRecipe
            if step.itemSource and (step.needsItem or (vendor and not vendor.seen)) then usedSources = true end
            for _, part in ipairs(step.make) do
                Add({ kind = "text", color = colors.muted, make = part, text = L("LVL_MAKE",
                    "First make %d %s for the next step%s", part.quantity, Leveling.Name(part.itemID),
                    part.station and (" [" .. part.station .. "]") or "") })
            end
            Add({ kind = "craft", step = step })
        end
    end
    for _, gap in ipairs(plan.gaps) do
        Add({ kind = "text", color = BAD,
            text = L("LVL_GAP", "No recipe gives skill-ups from %d. Learn a recipe item, then refresh.", gap.from)
                .. (gap.specialties and " " .. L("LVL_GAP_SPECIALTY", "Recipes for %s would.", gap.specialties) or "") })
    end
    if usedSources then
        Add({ kind = "text", color = colors.muted,
            text = L("LVL_SOURCES_CREDIT", "Recipe sources: Wowhead and WoW-Professions.com. Visit the vendor to confirm price and stock.") })
    end
    -- With a gathering profession, farmed materials leave the buy list.
    if plan.farm then AddFarmRows(plan.farm, colors, Add) end
    local toBuy = plan.farm and plan.farm.buy or plan.materials
    if #toBuy > 0 then
        Add({ kind = "section", text = L("LVL_SHOPPING", "Materials to buy (enough for unlucky skill-ups)"),
            labels = { crafts = L("LVL_COL_QUANTITY", "Quantity"), cost = L("LVL_COL_COST", "Cost"),
                source = L("LVL_COL_EACH", "Each") } })
        for _, mat in ipairs(toBuy) do Add({ kind = "material", material = mat }) end
    end
    if HasFarmSpots(toBuy) or (plan.farm and HasFarmSpots(plan.farm.gather)) then
        Add({ kind = "text", color = colors.muted,
            text = L("LVL_SPOTS_CREDIT", "Hover cloth, leather or raw fish to see where to get it. Farming spots: WoW-Professions.com.") })
    end
    AddTrainerRows(colors, Add)
    return out
end

-- ===== Profession menu =====

local function ProfessionLabel(name)
    local skill, maxSkill = Leveling.LiveSkill(name)
    if skill then return string.format("%s  |cff9a9a9a%d / %d|r", name, skill, maxSkill or 0) end
    return name
end

local function RefreshMenu()
    local list = Leveling.Professions()
    for index = #menuRows + 1, #list do
        local row = CreateFrame("Button", nil, window.profMenu)
        row:SetHeight(MENU_ROW_H)
        row:SetPoint("TOPLEFT", window.profMenu, "TOPLEFT", 2, -2 - ((index - 1) * MENU_ROW_H))
        row:SetPoint("TOPRIGHT", window.profMenu, "TOPRIGHT", -2, -2 - ((index - 1) * MENU_ROW_H))
        local highlight = row:CreateTexture(nil, "HIGHLIGHT")
        highlight:SetAllPoints()
        highlight:SetColorTexture(0.96, 0.82, 0.36, 0.18)
        row.text = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.text:SetPoint("LEFT", row, "LEFT", 7, 0)
        row.text:SetPoint("RIGHT", row, "RIGHT", -5, 0)
        row.text:SetJustifyH("LEFT")
        row.text:SetWordWrap(false)
        row:SetScript("OnClick", function(self)
            selected = self.profession
            window.profMenu:Hide()
            LevelingWindow.Refresh()
        end)
        menuRows[index] = row
    end
    for index, row in ipairs(menuRows) do
        local name = list[index]
        row.profession = name
        if name then
            row.text:SetText((name == selected and "|cffffd100> |r" or "  ") .. ProfessionLabel(name))
            row:Show()
        else
            row:Hide()
        end
    end
    window.profMenu:SetHeight(4 + #list * MENU_ROW_H)
end

-- ===== Window =====

local function UpdateScanButton()
    local scan = GAM.AHScan
    if scan and scan.IsScanning() then
        local done, total = scan.GetProgress()
        window.scanBtn:SetText(L("LVL_SCAN_STOP", "Stop scan (%d/%d)", done, total))
    else
        window.scanBtn:SetText(L("LVL_SCAN", "Scan prices"))
    end
end

local function Refresh()
    if not window then return end
    selected = selected or DefaultProfession()
    window.profBtn:SetText(selected .. "  v")
    if window.profMenu:IsShown() then RefreshMenu() end
    local plan = Leveling.PlanForPlayer(selected, PlanExtra())
    window.lastPlan = plan
    local cheaper = Leveling.CheaperWithItemRecipes(plan, Leveling.PlayerOptions(selected, PlanExtra()))

    local skill, maxSkill = Leveling.LiveSkill(selected)
    window.skillFS:SetText(skill
        and L("LVL_SKILL", "Your skill: %d / %d", skill, maxSkill or 0)
        or L("LVL_NO_PROFESSION", "Not learned on this character: planning from skill 1"))

    local colors = Colors()
    local specs = BuildRows(plan, cheaper, colors)
    local stripe = 0
    for index, spec in ipairs(specs) do
        rows[index] = rows[index] or CreateRow(index)
        -- Stripes restart under each heading so a section reads as one block.
        stripe = spec.kind == "section" and 0 or stripe + 1
        DrawRow(rows[index], spec, stripe, colors)
    end
    for index = #specs + 1, #rows do rows[index]:Hide() end
    window.listHost:SetHeight(math.max(1, #specs * ROW_H))

    local missing = 0
    for _ in pairs(plan.missing) do missing = missing + 1 end
    -- With prices missing the totals are the known costs: a minimum.
    local key, text = "LVL_TOTAL", "To %d: about %s%s, bring %s to be safe%s"
    if plan.incomplete then key, text = "LVL_TOTAL_PARTIAL", "To %d: at least %s%s, bring at least %s to be safe%s" end
    -- With prices missing, cost after selling would be too low to show.
    local afterSelling = not plan.incomplete and plan.sellBack > 0
        and L("LVL_TOTAL_SOLD", " (%s after selling to a vendor)", Money(math.max(0, plan.expectedCost - plan.sellBack))) or ""
    window.totalFS:SetText(L(key, text, plan.reached, Money(plan.expectedCost), afterSelling, Money(plan.buyCost),
        missing == 1 and L("LVL_MISSING_ONE", "  ·  1 price missing: scan at the Auction House")
            or missing > 0 and L("LVL_MISSING", "  ·  %d prices missing: scan at the Auction House", missing) or "")
        .. (plan.farm and L("LVL_TOTAL_FARM", "  ·  %s if you farm", Money(plan.farm.buyCost)) or ""))
    UpdateScanButton()
end

local function ScanPrices()
    local scan = GAM.AHScan
    if scan.IsScanning() then
        scan.StopScan()
        UpdateScanButton()
        return
    end
    if not GAM.ahOpen then
        print("|cffff8800[GAF]|r " .. L("LVL_OPEN_AH", "Open the Auction House to scan leveling materials."))
        return
    end
    local itemIDs = Leveling.ScanItemIDs(selected, Leveling.PlayerOptions(selected, PlanExtra()))
    scan.ResetQueue()
    for _, itemID in ipairs(itemIDs) do scan.QueueItemScan(itemID, nil, "leveling") end
    -- What the plan makes, for the Auction House price in each step's tooltip.
    for _, step in ipairs(window.lastPlan.steps) do
        if step.kind == "craft" and step.recipe.outputItem ~= 0 then
            scan.QueueItemScan(step.recipe.outputItem, nil, "leveling")
        end
    end
    scan.StartScan()
    print("|cffff8800[GAF]|r " .. L("LVL_SCANNING", "Scanning %d %s materials.", #itemIDs, selected))
    UpdateScanButton()
end

local function AttachTooltip(frame, title, body)
    frame:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(title, 1, 1, 1)
        GameTooltip:AddLine(body, 1, 0.82, 0, true)
        GameTooltip:Show()
    end)
    frame:SetScript("OnLeave", function() GameTooltip:Hide() end)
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
    local accent = FALLBACK_COLORS.accent

    local title = window:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", window, "TOPLEFT", 18, -14)
    title:SetText(L("LVL_TITLE", "Profession Leveling"))
    title:SetTextColor(accent[1], accent[2], accent[3], 1)
    window._gamTitle = title
    local closeBtn = CreateFrame("Button", nil, window, "UIPanelCloseButton")
    closeBtn:SetPoint("TOPRIGHT", window, "TOPRIGHT", -4, -4)

    local profLabel = window:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    profLabel:SetPoint("TOPLEFT", window, "TOPLEFT", 18, -50)
    profLabel:SetText(L("LVL_PROFESSION", "Profession"))
    profLabel:SetTextColor(accent[1], accent[2], accent[3], 1)

    local helpBtn = CreateFrame("Button", nil, window)
    helpBtn:SetSize(22, 22)
    helpBtn:SetPoint("LEFT", profLabel, "RIGHT", 5, 0)
    helpBtn:SetNormalTexture("Interface\\Common\\help-i")
    helpBtn:SetPushedTexture("Interface\\Common\\help-i")
    helpBtn:SetHighlightTexture("Interface\\Common\\help-i", "ADD")
    AttachTooltip(helpBtn, L("LVL_HELP_TITLE", "How the plan works"), L("LVL_HELP",
        "Cheapest recipe at each skill, from live prices, less what a vendor pays for what you make. Counts cover unlucky skill-ups, and the plan updates as you craft. Visit trainers and vendors to make it exact: until a trainer is seen, its recipes are planned from their yellow skill."))

    window.profBtn = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
    window.profBtn:SetSize(MENU_W, 24)
    window.profBtn:SetPoint("TOPLEFT", window, "TOPLEFT", 18, -68)
    window.profBtn:SetScript("OnClick", function()
        RefreshMenu()
        window.profMenu:SetShown(not window.profMenu:IsShown())
    end)

    window.skillFS = window:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    window.skillFS:SetPoint("LEFT", window.profBtn, "RIGHT", 12, 0)
    window.skillFS:SetWidth(320)
    window.skillFS:SetJustifyH("LEFT")
    window.skillFS:SetWordWrap(false)

    window.scanBtn = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
    window.scanBtn:SetSize(150, 24)
    window.scanBtn:SetPoint("TOPRIGHT", window, "TOPRIGHT", -18, -68)
    window.scanBtn:SetText(L("LVL_SCAN", "Scan prices"))
    window.scanBtn:SetScript("OnClick", ScanPrices)
    AttachTooltip(window.scanBtn, L("LVL_SCAN", "Scan prices"), L("LVL_SCAN_TIP",
        "Scans the materials of the recipes this plan can use from your current skill, and what the plan makes. Open the Auction House first. While scanning: click to stop."))

    window.itemCheck = CreateFrame("CheckButton", nil, window, "UICheckButtonTemplate")
    window.itemCheck:SetSize(24, 24)
    window.itemCheck:SetPoint("TOPLEFT", window, "TOPLEFT", 14, -98)
    local itemLabel = window:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    itemLabel:SetPoint("LEFT", window.itemCheck, "RIGHT", 2, 0)
    itemLabel:SetText(L("LVL_USE_ITEMS", "Also use recipes from drops and quests"))
    window.itemCheck:SetScript("OnClick", function(self)
        if GAM.db and GAM.db.options then GAM.db.options.levelingItemRecipes = self:GetChecked() and true or false end
        Refresh()
    end)
    AttachTooltip(window.itemCheck, L("LVL_USE_ITEMS", "Also use recipes from drops and quests"),
        L("LVL_USE_ITEMS_TIP",
            "Off: the plan uses recipes you know, trainer recipes and recipes vendors sell for gold, and names any other only where nothing else gives skill-ups. On: drops, quest rewards and recipes that need reputation, another currency or a certain NPC can be picked too if they are cheaper."))

    window.profMenu = CreateFrame("Frame", nil, window, "BackdropTemplate")
    window.profMenu:SetPoint("TOPLEFT", window.profBtn, "BOTTOMLEFT", 0, -2)
    window.profMenu:SetWidth(MENU_W)
    window.profMenu:SetFrameStrata("FULLSCREEN_DIALOG")
    window.profMenu:SetFrameLevel(window:GetFrameLevel() + 30)
    window.profMenu:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Buttons\\WHITE8X8",
        edgeSize = 1,
        insets = { left = 1, right = 1, top = 1, bottom = 1 },
    })
    window.profMenu:SetBackdropColor(0.035, 0.035, 0.035, 0.99)
    window.profMenu:SetBackdropBorderColor(0.7, 0.57, 0, 0.9)
    if GAM.UI.MainWindowCommon then GAM.UI.MainWindowCommon.StyleMenu(window.profMenu) end
    window.profMenu:Hide()

    local rule = window:CreateTexture(nil, "ARTWORK")
    rule:SetHeight(1)
    rule:SetPoint("TOPLEFT", window, "TOPLEFT", 18, -130)
    rule:SetPoint("TOPRIGHT", window, "TOPRIGHT", -18, -130)
    rule:SetColorTexture(0.38, 0.32, 0.14, 0.65)

    local headers = {
        skill = L("LVL_COL_SKILL", "Skill"), name = L("LVL_COL_RECIPE", "Recipe"),
        crafts = L("LVL_COL_CRAFTS", "Crafts (avg)"), cost = L("LVL_COL_BUY", "Buy for"),
        source = L("LVL_COL_SOURCE", "Learn from"),
    }
    for _, key in ipairs(COLUMN_ORDER) do
        local column = COLUMNS[key]
        local header = window:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        header:SetPoint("TOPLEFT", window, "TOPLEFT", 18 + column.x, -140)
        header:SetWidth(column.w)
        header:SetJustifyH(column.justify)
        header:SetText(headers[key])
    end

    local scroll = CreateFrame("ScrollFrame", nil, window, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", window, "TOPLEFT", 18, -158)
    scroll:SetPoint("BOTTOMRIGHT", window, "BOTTOMRIGHT", -34, 40)
    window.listHost = CreateFrame("Frame", nil, scroll)
    window.listHost:SetPoint("TOPLEFT", scroll, "TOPLEFT", 0, 0)
    window.listHost:SetWidth(WINDOW_W - 70)
    window.listHost:SetHeight(1)
    scroll:SetScrollChild(window.listHost)
    window.listHost:EnableMouseWheel(true)
    window.listHost:SetScript("OnMouseWheel", function(_, delta)
        scroll:SetVerticalScroll(math.max(0, math.min(scroll:GetVerticalScrollRange(),
            scroll:GetVerticalScroll() - delta * ROW_H * 3)))
    end)

    window.totalFS = window:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    window.totalFS:SetPoint("BOTTOMLEFT", window, "BOTTOMLEFT", 18, 14)
    window.totalFS:SetWidth(WINDOW_W - 36)
    window.totalFS:SetJustifyH("LEFT")

    local common = GAM.UI.MainWindowCommon
    if common and common.StyleComfortableButton then
        common.StyleComfortableButton(window.profBtn, false)
        common.StyleComfortableButton(window.scanBtn, true)   -- the window's one main action
    end
    window:SetScript("OnShow", function()
        window.itemCheck:SetChecked(GAM.db and GAM.db.options and GAM.db.options.levelingItemRecipes == true)
        Refresh()
    end)
    window:HookScript("OnHide", function() window.profMenu:Hide() end)
    -- Reprice when scanned prices change and show scan progress (checked
    -- twice a second while shown).
    window:SetScript("OnUpdate", function(self, elapsed)
        self._sinceCheck = (self._sinceCheck or 0) + elapsed
        if self._sinceCheck < 0.5 then return end
        self._sinceCheck = 0
        local revision = GAM.State and GAM.State.GetPriceRevision and GAM.State.GetPriceRevision()
        if revision and revision ~= self._priceRevision then
            self._priceRevision = revision
            Refresh()
        else
            UpdateScanButton()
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
