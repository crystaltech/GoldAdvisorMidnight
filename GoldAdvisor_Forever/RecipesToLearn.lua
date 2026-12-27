-- GoldAdvisor_Forever/RecipesToLearn.lua
-- Recipes this character has not learned that would make a profit: what each
-- costs to learn and how many crafts pay that back. It only reads.
-- Module: GAM.RecipesToLearn

local ADDON_NAME, GAM = ...
local function L(key, ...)
    local value = GAM.L[key]
    if select("#", ...) > 0 then return string.format(value, ...) end
    return value
end

local ToLearn = {}
GAM.RecipesToLearn = ToLearn

local function Money(copper) return GAM.Pricing.FormatPrice(math.floor(copper)) end

-- What the recipe item costs at the Auction House: { price }, or nil when it
-- can't be there, a vendor has it, or it was not seen for sale in the last day.
local function AuctionPrice(recipeItem, itemSource)
    if recipeItem == 0 or itemSource.b or GAM.VendorPrices.GetPrice(recipeItem) then return nil end
    local entry = GAM:GetRealmCache()[recipeItem]
    return entry and GAM.Today.IsFresh(entry) and GAM.ItemCost.Buy(recipeItem, 1) or nil
end

-- Adds how the recipe is learned and what that costs in gold. from is "have", "ah",
-- or the source of Leveling.HowToLearn; cost is nil when gold can't buy it or the
-- price is not known.
local function AddCost(recipe, way)
    local source = GAM.Leveling.RecipeSource(way.recipeItem) or {}
    recipe.itemSource, recipe.from = source, way.source
    if way.recipeItem ~= 0 and GAM.Stock.Owned(way.recipeItem).held > 0 then
        recipe.from = "have"
        return
    end
    if way.source == "trainer" or way.source == "npc" then recipe.cost = way.trainerCost
    elseif way.source == "vendor" then
        local offer = GAM.WorldCapture.VendorRecipe(way.recipeItem)
        recipe.cost, recipe.limited = offer.price, offer.limited
    elseif way.source == "listed" then recipe.cost = source.p end
    local auction = AuctionPrice(way.recipeItem, source)
    if auction and (not recipe.cost or auction < recipe.cost) then recipe.from, recipe.cost = "ah", auction end
end

-- Whether this character could learn it today, given the recipe.
local function CanLearnNow(profession, way)
    local skill = GAM.Leveling.LiveSkill(profession) or 0
    return not way.specialty and skill >= way.skill and (UnitLevel("player") or 0) >= (way.level or 0), skill
end

-- { strat, name, itemID (what it makes), perCraft, result, ready (at your skill), skill (yours),
-- way (Leveling.HowToLearn), from and cost (AddCost), crafts to pay the cost back, cooldown }
local function Describe(craft)
    local strat = craft.strat
    local way = GAM.Leveling.HowToLearn(strat.profession, strat.recipeID)
    if not way then return nil end
    local recipe = { strat = strat, name = strat.stratName, itemID = craft.itemID, perCraft = craft.perCraft,
        result = craft.result, way = way, cooldown = GAM.Leveling.HasLongCooldown(strat.profession, strat.recipeID) }
    recipe.ready, recipe.skill = CanLearnNow(strat.profession, way)
    AddCost(recipe, way)
    if recipe.cost then recipe.crafts = math.max(1, math.ceil(recipe.cost / recipe.perCraft)) end
    return recipe
end

local function Before(a, b)
    if a.ready ~= b.ready then return a.ready end
    if (a.from == "have") ~= (b.from == "have") then return a.from == "have" end
    if (a.crafts ~= nil) ~= (b.crafts ~= nil) then return a.crafts ~= nil end
    if a.crafts ~= b.crafts then return a.crafts < b.crafts end
    if a.perCraft ~= b.perCraft then return a.perCraft > b.perCraft end
    return tostring(a.strat.id) < tostring(b.strat.id)
end

local function NotLearned(strat)
    local knowledge = GAM.Leveling.GetRecipeKnowledge(strat)
    return knowledge ~= nil and knowledge.state == "not-learned", knowledge
end

-- The profitable ones: those you can learn now first, then the quickest to pay back.
function ToLearn.List()
    local list = {}
    for _, craft in ipairs(GAM.Today.CraftsToLearn()) do
        -- It may have been learned since it was priced.
        local recipe = NotLearned(craft.strat) and Describe(craft)
        if recipe then list[#list + 1] = recipe end
    end
    table.sort(list, Before)
    return list
end

-- The one to suggest: you can learn it now and afford it, and the few crafts that
-- would be suggested of it pay it back. Nil without one.
function ToLearn.Best()
    local gold = GetMoney() or 0
    for _, recipe in ipairs(ToLearn.List()) do
        local wanted = GAM.Restock.WantedCrafts(recipe.itemID, recipe.result)
        local paysBack = recipe.from == "have" or (recipe.cost and recipe.cost <= gold and recipe.crafts <= wanted)
        if recipe.ready and paysBack and wanted > 0 and not recipe.cooldown
            and GAM.Demand.Level(GAM.Stock.Results(recipe.itemID)) ~= "poor" then return recipe end
    end
end

-- ===== Wording =====

-- "Kendor Kabonka (Stormwind City)", or nil when the NPC is not known.
local function Who(source)
    local npc, zone = GAM.Leveling.SourcePlace(source)
    return npc and zone and npc .. " (" .. zone .. ")" or npc
end

local function FavorText(source)
    local camp = GAM.L["RL_CAMP_" .. (UnitFactionGroup("player") == "Alliance" and "Alliance" or "Horde")]
    if source.s then return L("RL_FAVOR_STANDING", source.f, camp, source.s) end
    return L("RL_FAVOR", source.f, camp)
end

-- How to get the recipe and what it costs, in a sentence.
function ToLearn.HowText(recipe)
    local from, source = recipe.from, recipe.itemSource
    local who = Who(source)
    if from == "have" then return L("RL_HAVE") end
    if from == "ah" then return L("RL_AH", Money(recipe.cost)) end
    if from == "npc" then
        local teacher = GAM.Leveling.RecipeTeacher(recipe.strat.recipeID)
        return L("RL_NPC", teacher.n, teacher.z)
    end
    if from == "trainer" then return recipe.cost and L("RL_TRAINER", Money(recipe.cost)) or L("RL_TRAINER_UNSEEN") end
    if from == "vendor" or from == "listed" then
        who = who or L("RL_A_VENDOR")
        if not recipe.cost then return L("RL_VENDOR_NO_PRICE", who) end
        return L(recipe.limited and "RL_VENDOR_LIMITED" or "RL_VENDOR", who, Money(recipe.cost))
    end
    if from == "other-faction" then return L("RL_OTHER_FACTION", who) end
    if from == "quest" then return source.q and L("RL_QUEST", source.q) or L("RL_QUEST_UNKNOWN") end
    if from == "drop" then return who and L("RL_DROP", who) or L("RL_DROP_ANY") end
    if from == "currency" then return source.f and FavorText(source) or L("RL_CURRENCY") end
    if from == "reputation" then return L("RL_REPUTATION", who or L("RL_A_VENDOR")) end
    return L("RL_UNKNOWN")
end

-- Why it can't be learned yet, or nil.
function ToLearn.NeedsText(recipe)
    if recipe.ready then return nil end
    local way = recipe.way
    if way.specialty then return L("RL_NEEDS_SPECIALTY", GAM.Leveling.SpecialtyName(way.specialty)) end
    if recipe.skill < way.skill then
        return L(way.skillEstimated and "RL_NEEDS_SKILL_MOST" or "RL_NEEDS_SKILL", recipe.strat.profession, way.skill, recipe.skill)
    end
    return L("CR_NEEDS_LEVEL", way.level)
end

-- Lines for a tooltip: { left, right }; one without a right side is a sentence.
function ToLearn.TooltipLines(recipe)
    local lines = { { L("RL_TIP_PROFIT"), Money(recipe.perCraft) } }
    if recipe.cost then lines[2] = { L("RL_TIP_COST"), Money(recipe.cost) } end
    if recipe.crafts then lines[3] = { L("RL_TIP_PAYBACK"), tostring(recipe.crafts) } end
    lines[#lines + 1] = { ToLearn.HowText(recipe) }
    local needs, demand = ToLearn.NeedsText(recipe), GAM.Demand.Describe(recipe.itemID)
    if needs then lines[#lines + 1] = { needs } end
    if recipe.cooldown then lines[#lines + 1] = { L("RL_COOLDOWN") } end
    if demand then lines[#lines + 1] = { demand } end
    local _, knowledge = NotLearned(recipe.strat)
    if knowledge.learnedBy[1] then lines[#lines + 1] = { L("RL_TIP_KNOWN_BY", table.concat(knowledge.learnedBy, ", ")) } end
    return lines
end

-- ===== Scan =====

-- What this character could learn at its skill now: { strat, way }.
local function Learnable()
    local list = {}
    for _, strat in ipairs(GAM.Importer.GetAllStrats()) do
        local way = GAM.Today.OutputIDs(strat) and NotLearned(strat)
            and GAM.Leveling.HowToLearn(strat.profession, strat.recipeID)
        if way and CanLearnNow(strat.profession, way) then list[#list + 1] = { strat = strat, way = way } end
    end
    return list
end

-- Prices what this character could learn at its skill now: the items made, their
-- materials, and the recipes that can be sold. Returns false away from the Auction House.
function ToLearn.Scan()
    local strats, recipeItems = {}, {}
    for index, recipe in ipairs(Learnable()) do
        strats[index] = recipe.strat
        local recipeItem = recipe.way.recipeItem
        local source = GAM.Leveling.RecipeSource(recipeItem) or {}
        if recipeItem ~= 0 and not source.b then recipeItems[#recipeItems + 1] = recipeItem end
    end
    return GAM.ItemCost.Scan(recipeItems, "recipe", strats)
end

-- Why the list is empty and what to do about it.
function ToLearn.EmptyText()
    local opened, unopened = GAM.Leveling.OpenedProfessions()
    if #opened == 0 then return L("RL_EMPTY") end
    local judged = GAM.Today.JudgedStrategies()
    if not judged then return L("RL_EMPTY_CHECKING") end
    local learnable, priced = Learnable(), 0
    for _, recipe in ipairs(learnable) do
        if judged[recipe.strat.id] then priced = priced + 1 end
    end
    local text
    if #learnable == 0 then text = L("RL_EMPTY_NONE")
    elseif priced == 0 then text = L("RL_EMPTY_UNPRICED", #learnable)
    elseif priced < #learnable then text = L("RL_EMPTY_SOME_PRICED", #learnable, priced)
    else text = L("RL_EMPTY_NO_PROFIT", #learnable) end
    text = text .. " " .. L("RL_EMPTY_GEAR")
    if #unopened > 0 then text = text .. " " .. L("RL_EMPTY_UNOPENED", table.concat(unopened, ", ")) end
    return text
end
