-- GoldAdvisor_Forever/Leveling.lua
-- Cheapest path to max profession skill, from live Auction House prices.
-- Module: GAM.Leveling
--
-- Skill-up chance (Classic rules, confirm in game): below the recipe's yellow
-- skill a craft always gives a point; from yellow to grey the chance is
-- (grey - skill) / (grey - yellow); at grey it is zero. Working Overtime
-- (Legacy) adds 4% per rank. Each level picks the recipe with the lowest
-- expected material cost per point, which is optimal while levels are
-- independent. Each step buys for a high-confidence craft count, not the
-- average, and the plan is rebuilt from live skill, so bad luck costs extra
-- crafts but never strands the player short of max.

local ADDON_NAME, GAM = ...
local Leveling = {}
GAM.Leveling = Leveling

local MAX_SKILL = 300
local OVERTIME_PER_RANK = 0.04
local DEFAULT_CONFIDENCE = 0.95  -- share of players the whole shopping list covers
local RANKS = {
    { name = "Apprentice", cap = 75, skill = 0, level = 0 },
    { name = "Journeyman", cap = 150, skill = 50, level = 10 },
    { name = "Expert", cap = 225, skill = 125, level = 20 },
    { name = "Artisan", cap = 300, skill = 200, level = 35 },
}
Leveling.RANKS = RANKS
Leveling.MAX_SKILL = MAX_SKILL

local function Data() return GAM.LevelingData or { recipes = {}, names = {}, trainers = {} } end

function Leveling.Professions()
    local list = {}
    for name in pairs(Data().recipes) do
        if name ~= "Mining" then list[#list + 1] = name end
    end
    table.sort(list)
    return list
end

function Leveling.Name(id)
    local name = Data().names[id]
    if not name and C_Item and C_Item.GetItemNameByID then name = C_Item.GetItemNameByID(id) end
    return name or ("item:" .. tostring(id))
end

-- Chance that one craft at `skill` gives a point.
function Leveling.Chance(skill, yellow, grey, overtimeRank)
    local base
    if skill < yellow then base = 1
    elseif skill >= grey or grey <= yellow then base = 0
    else base = (grey - skill) / (grey - yellow) end
    -- Working Overtime raises a chance that exists; it is not assumed to make
    -- grey recipes give points.
    if base > 0 and overtimeRank and overtimeRank > 0 then
        base = math.min(1, base + overtimeRank * OVERTIME_PER_RANK)
    end
    return base
end

-- z for a standard normal probability p (Abramowitz & Stegun 26.2.23,
-- error under 0.00045).
function Leveling.NormalQuantile(p)
    if p <= 0.5 then return -Leveling.NormalQuantile(1 - p) end
    local q = math.max(1e-12, 1 - p)
    local t = math.sqrt(-2 * math.log(q))
    return t - (2.515517 + 0.802853 * t + 0.010328 * t * t)
        / (1 + 1.432788 * t + 0.189269 * t * t + 0.001308 * t * t * t)
end

-- Vendor price, then a manual price (when on), then the cheaper of the
-- scanned AH price and a vendor seen selling it with unlimited stock.
function Leveling.DefaultPrice(itemID)
    local vendor = GAM.C.VENDOR_PRICES and GAM.C.VENDOR_PRICES[itemID]
    if vendor then return vendor end
    local pricing = GAM.Pricing
    if pricing and pricing.ManualPricesEnabled and pricing.ManualPricesEnabled() and pricing.GetPriceOverride then
        local manual = pricing.GetPriceOverride(itemID)
        if manual then return manual end
    end
    local ah = pricing and pricing.GetUnitPrice and pricing.GetUnitPrice(itemID) or nil
    local seen = GAM.WorldCapture and GAM.WorldCapture.VendorPrice(itemID)
    if ah and seen then return math.min(ah, seen) end
    return ah or seen
end

local function Unpack(row)
    return { recipeID = row[1], yellow = row[2], grey = row[3], learnSkill = row[4], recipeItem = row[5],
        outputItem = row[6], outputQty = row[7], station = row[8] ~= "" and row[8] or nil, mats = row[9] }
end

local function CraftCost(recipe, priceOf)
    local total, missing = 0, nil
    local mats = recipe.mats
    for i = 1, #mats, 2 do
        local price = priceOf(mats[i])
        if price then total = total + price * mats[i + 1]
        else missing = missing or {}; missing[#missing + 1] = mats[i] end
    end
    return total, missing
end

-- opts: fromSkill, toSkill, known (recipeID -> true), allowItemRecipes,
-- overtimeRank, priceOf(itemID), maxSkill (trained cap), charLevel, confidenceZ
function Leveling.Plan(profession, opts)
    opts = opts or {}
    local priceOf = opts.priceOf or Leveling.DefaultPrice
    local known = opts.known or {}
    local z = opts.confidenceZ  -- fixed per-step z (tests); normally derived below
    local confidence = opts.confidence or DEFAULT_CONFIDENCE
    local from = math.max(1, math.floor(opts.fromSkill or 1))
    local to = math.min(MAX_SKILL, math.floor(opts.toSkill or MAX_SKILL))
    local recipes = {}
    for _, row in ipairs(Data().recipes[profession] or {}) do recipes[#recipes + 1] = Unpack(row) end

    local costCache, missingCache = {}, {}
    local function Cost(recipe)
        local id = recipe.recipeID
        if costCache[id] == nil then
            local total, missing = CraftCost(recipe, priceOf)
            costCache[id], missingCache[id] = total, missing or false
        end
        return costCache[id], missingCache[id] or nil
    end

    -- Recipe source for this player: known, trainer, vendor (a recipe item you have seen
    -- for sale), listed (sold by a vendor per the recipe source data, not seen yet),
    -- quest (a quest reward), drop, or item (a recipe item with no known source).
    local capture = opts.capture or GAM.WorldCapture
    local function Source(recipe)
        if known[recipe.recipeID] or recipe.learnSkill == -1 then return "known" end
        if recipe.recipeItem == 0 then return "trainer" end
        if capture and capture.VendorRecipe(recipe.recipeItem) then return "vendor" end
        local kinds = Leveling.RecipeSource(recipe.recipeItem)
        kinds = kinds and kinds.k or ""
        if kinds:find("v", 1, true) then return "listed" end
        if kinds:find("q", 1, true) then return "quest" end
        if kinds:find("d", 1, true) then return "drop" end
        return "item"
    end
    -- Without recipe items allowed, only known, trainer and seen-at-a-vendor recipes are
    -- planned; when none gives points, a recipe you can buy is named before any other.
    -- Quest recipes are not preferred: many sit behind a specialization or a long chain
    -- (Corruption, Sweet Serenity), so they are only named when nothing can be bought.
    local BASE = { known = true, trainer = true, vendor = true }
    local OBTAINABLE = { known = true, trainer = true, vendor = true, listed = true }
    local function LearnSkill(recipe)
        if known[recipe.recipeID] or recipe.learnSkill == -1 then return 0 end
        if recipe.learnSkill and recipe.learnSkill > 0 then return recipe.learnSkill end
        -- Trainer recipes carry no real learn skill in the client. Use the
        -- skill seen at a trainer; otherwise plan from yellow so nothing is
        -- planned before it can be learned.
        local seen = capture and capture.TrainerSkill(recipe.recipeID)
        if seen then return seen end
        return recipe.yellow
    end

    -- allowed: set of sources to consider, or nil for every source.
    local function Pick(skill, allowed)
        local best, bestScore, bestUnpriced, bestUnpricedMissing
        for _, recipe in ipairs(recipes) do
            local source = Source(recipe)
            if (not allowed or allowed[source]) and LearnSkill(recipe) <= skill then
                local p = Leveling.Chance(skill, recipe.yellow, recipe.grey, opts.overtimeRank)
                if p > 0 then
                    local cost, missing = Cost(recipe)
                    if not missing then
                        local score = cost / p
                        if not bestScore or score < bestScore then best, bestScore = recipe, score end
                    elseif not best and (not bestUnpriced or #missing < bestUnpricedMissing) then
                        bestUnpriced, bestUnpricedMissing = recipe, #missing
                    end
                end
            end
        end
        return best or bestUnpriced, best == nil and bestUnpriced ~= nil
    end

    local result = { profession = profession, from = from, to = to, steps = {}, materials = {},
        missing = {}, gaps = {}, itemRecipes = {}, vendorRecipes = {}, warnings = {}, expectedCost = 0, buyCost = 0 }
    local vendorSeen = {}
    local cap = opts.maxSkill or 75
    local trained = {}
    for _, rank in ipairs(RANKS) do if rank.cap <= cap then trained[rank.name] = true end end

    local current, skill = nil, from
    local function CloseStep()
        if not current then return end
        result.steps[#result.steps + 1] = current
        current = nil
    end

    while skill < to do
        -- Training: the next rank is needed before the current cap.
        for _, rank in ipairs(RANKS) do
            if not trained[rank.name] and skill >= rank.skill and rank.cap > cap then
                CloseStep()
                local levelOK = not opts.charLevel or opts.charLevel >= rank.level
                result.steps[#result.steps + 1] = { kind = "train", rank = rank.name, at = skill, cap = rank.cap,
                    skill = rank.skill, level = rank.level, levelOK = levelOK }
                if not levelOK then
                    result.warnings[#result.warnings + 1] = string.format(
                        "%s needs character level %d; skill stops at %d until then.", rank.name, rank.level, cap)
                end
                trained[rank.name] = true
                cap = rank.cap
                break
            end
        end
        if skill >= cap then
            CloseStep()
            result.warnings[#result.warnings + 1] = string.format("Skill is capped at %d: train the next rank.", cap)
            break
        end
        local recipe, unpriced = Pick(skill, not opts.allowItemRecipes and BASE or nil)
        if not recipe and not opts.allowItemRecipes then
            -- No trainer or known recipe gives points here: name the cheapest recipe
            -- item you can buy or earn, else any, so the plan still reaches max.
            recipe, unpriced = Pick(skill, OBTAINABLE)
            if not recipe then recipe, unpriced = Pick(skill, nil) end
        end
        if not recipe then
            CloseStep()
            result.gaps[#result.gaps + 1] = { from = skill }
            break
        end
        if not current or current.recipe ~= recipe then
            CloseStep()
            local source = Source(recipe)
            current = { kind = "craft", recipe = recipe, recipeID = recipe.recipeID, from = skill, to = skill,
                mean = 0, var = 0, third = 0, source = source, station = recipe.station,
                estimatedLearn = source == "trainer" and not (capture and capture.TrainerSkill(recipe.recipeID)),
                -- A recipe item still to get (quest, drop or unknown); its source, if known.
                needsItem = (source == "quest" or source == "drop" or source == "item") and recipe.recipeItem or nil,
                itemSource = recipe.recipeItem ~= 0 and Leveling.RecipeSource(recipe.recipeItem) or nil,
                unpriced = unpriced }
            if current.needsItem then result.itemRecipes[#result.itemRecipes + 1] = recipe.recipeItem end
            if (source == "vendor" or source == "listed") and not vendorSeen[recipe.recipeItem] then
                -- Buy the recipe once: a one-time cost on top of materials. A vendor seen
                -- in game gives the real price and stock; otherwise the client's buy price.
                vendorSeen[recipe.recipeItem] = true
                local offer = capture and capture.VendorRecipe(recipe.recipeItem)
                local static = current.itemSource or {}
                current.vendorRecipe = { itemID = recipe.recipeItem, seen = offer ~= nil,
                    price = offer and offer.price or static.p, limited = offer and offer.limited,
                    npc = static.n, zone = static.z }
                result.vendorRecipes[#result.vendorRecipes + 1] = current.vendorRecipe
            end
        end
        local p = Leveling.Chance(skill, recipe.yellow, recipe.grey, opts.overtimeRank)
        current.mean = current.mean + 1 / p
        current.var = current.var + (1 - p) / (p * p)
        -- Third cumulant of a geometric count: unlucky streaks make a long tail.
        current.third = current.third + (1 - p) * (2 - p) / (p * p * p)
        skill = skill + 1
        current.to = skill
    end
    CloseStep()
    result.reached = skill

    -- Craft counts to buy for: the whole shopping list should cover the
    -- target share of players, so each step gets an equal slice of the risk
    -- (one short step means another trip to the AH).
    local craftSteps = 0
    for _, step in ipairs(result.steps) do if step.kind == "craft" then craftSteps = craftSteps + 1 end end
    local stepZ = z or Leveling.NormalQuantile(1 - (1 - confidence) / math.max(1, craftSteps))
    result.confidence = confidence
    for _, step in ipairs(result.steps) do
        if step.kind == "craft" then
            step.expectedCrafts = step.mean
            -- Cornish-Fisher skew correction for the long tail, then +0.5
            -- continuity correction for whole crafts.
            local sd = math.sqrt(step.var)
            local skew = sd > 0 and step.third / (sd * sd * sd) or 0
            local stepZSkewed = stepZ + (stepZ * stepZ - 1) * skew / 6
            step.buyCrafts = math.max(1, math.ceil(step.mean + stepZSkewed * sd + 0.5 - 1e-9))
            local cost, missing = Cost(step.recipe)
            step.costPerCraft = not missing and cost or nil
            step.missing = missing
            if not missing then
                step.expectedCost = math.floor(cost * step.mean + 0.5)
                step.buyCost = cost * step.buyCrafts
                result.expectedCost = result.expectedCost + step.expectedCost
                result.buyCost = result.buyCost + step.buyCost
            end
        end
    end

    for _, offer in ipairs(result.vendorRecipes) do
        result.expectedCost = result.expectedCost + (offer.price or 0)
        result.buyCost = result.buyCost + (offer.price or 0)
    end

    -- Materials to buy, for the high-confidence craft counts.
    local totals, order = {}, {}
    for _, step in ipairs(result.steps) do
        if step.kind == "craft" then
            local mats = step.recipe.mats
            for i = 1, #mats, 2 do
                local id = mats[i]
                if not totals[id] then totals[id] = 0; order[#order + 1] = id end
                totals[id] = totals[id] + mats[i + 1] * step.buyCrafts
            end
            for _, id in ipairs(step.missing or {}) do result.missing[id] = true end
        end
    end
    for _, id in ipairs(order) do
        local unit = priceOf(id)
        result.materials[#result.materials + 1] = { itemID = id, quantity = totals[id], unitPrice = unit,
            cost = unit and unit * totals[id] or nil }
    end
    table.sort(result.materials, function(a, b) return (a.cost or math.huge) > (b.cost or math.huge) end)
    return result
end

-- ===== Live player data =====

local function CharacterKey()
    return (UnitGUID and UnitGUID("player")) or ((UnitName and UnitName("player") or "player")
        .. "-" .. (GetRealmName and GetRealmName() or "realm"))
end

local function Saved(profession)
    if not GAM.db then return nil end
    GAM.db.leveling = GAM.db.leveling or {}
    local key = CharacterKey()
    GAM.db.leveling[key] = GAM.db.leveling[key] or {}
    if profession then
        GAM.db.leveling[key][profession] = GAM.db.leveling[key][profession] or { known = {} }
        return GAM.db.leveling[key][profession]
    end
    return GAM.db.leveling[key]
end

-- Skill and cap for a profession this character has, from the client.
function Leveling.LiveSkill(profession)
    local line = GAM.C.PROFESSION_SKILL_LINES and GAM.C.PROFESSION_SKILL_LINES[profession]
    local t = C_TradeSkillUI
    if line and t and t.GetProfessionInfoBySkillLineID then
        -- A read that errors falls back to the skill saved the last time the window was open.
        local ok, info = pcall(t.GetProfessionInfoBySkillLineID, line)
        if ok and type(info) == "table" and (info.maxSkillLevel or 0) > 0 then
            return info.skillLevel or 0, info.maxSkillLevel
        end
    end
    local saved = Saved(profession)
    if saved and saved.skill then return saved.skill, saved.maxSkill end
    return nil
end

-- While a profession window is open, remember which recipes this character
-- knows and its skill, so planning works with the window closed.
function Leveling.CaptureOpenProfession()
    local t = C_TradeSkillUI
    if not (t and t.GetBaseProfessionInfo and t.GetRecipeInfo) then return end
    -- These read the open profession window; a read that errors is skipped.
    local okBase, base = pcall(t.GetBaseProfessionInfo)
    if not okBase or type(base) ~= "table" then return end
    local line = base.parentProfessionID or base.professionID
    local profession
    for name, id in pairs(GAM.C.PROFESSION_SKILL_LINES or {}) do if id == line then profession = name end end
    if not profession or not Data().recipes[profession] then return end
    local saved = Saved(profession)
    for _, row in ipairs(Data().recipes[profession]) do
        local ok, info = pcall(t.GetRecipeInfo, row[1])
        if ok and type(info) == "table" and info.learned then saved.known[row[1]] = true end
    end
    saved.skill, saved.maxSkill = base.skillLevel, base.maxSkillLevel
    -- Named here so other characters' strategy rows can say who knows a recipe.
    saved.characterName = UnitName and UnitName("player") or nil
    saved.updated = time and time() or nil
    if GAM.UI and GAM.UI.LevelingWindow and GAM.UI.LevelingWindow.Refresh then GAM.UI.LevelingWindow.Refresh() end
end

function Leveling.Known(profession)
    local saved = Saved(profession)
    return saved and saved.known or {}
end

-- Whether this character has a profession (nil when the client can't say).
-- Called for every visible list row, so it reads the skill lines directly.
local function HasProfession(profession)
    local line = GAM.C.PROFESSION_SKILL_LINES and GAM.C.PROFESSION_SKILL_LINES[profession]
    if not line or type(GetProfessions) ~= "function" or type(GetProfessionInfo) ~= "function" then return nil end
    -- GetProfessions() has nil holes for missing secondary professions; read every slot.
    -- Skill line first, then name, as MainWindowCommon's "My professions" resolves them.
    local indices = { GetProfessions() }
    for i = 1, 6 do
        if indices[i] then
            local name, _, _, _, _, _, skillLine = GetProfessionInfo(indices[i])
            if skillLine == line or name == profession then return true end
        end
    end
    return false
end

-- Whether this character can craft a strategy's recipe, for the strategy list.
-- state: "learned", "not-learned" (this profession's window has been opened on
-- this character), "no-profession", or nil while unknown: a profession never
-- opened here is not read as "not learned". learnedBy names other characters
-- whose saved recipes include it.
function Leveling.GetRecipeKnowledge(strat)
    local recipeID = strat and tonumber(strat.recipeID)
    if not recipeID then return nil end
    local currentKey = CharacterKey()
    local result = { learnedBy = {}, characterName = UnitName and UnitName("player") or nil }
    local all = GAM.db and GAM.db.leveling or {}
    local own = all[currentKey] and all[currentKey][strat.profession]
    if HasProfession(strat.profession) == false then
        result.state = "no-profession"
    elseif own and own.known and own.known[recipeID] then
        result.state = "learned"
    elseif own and own.updated then
        result.state = "not-learned"
    end
    for key, character in pairs(all) do
        local other = key ~= currentKey and character[strat.profession]
        if other and other.known and other.known[recipeID] and other.characterName then
            result.learnedBy[#result.learnedBy + 1] = other.characterName
        end
    end
    table.sort(result.learnedBy)
    return result
end

-- What the strategy list dims and price scans may skip, from GetRecipeKnowledge:
-- a recipe this character hasn't learned, or one from a profession it doesn't
-- have. Unknown counts as craftable.
function Leveling.CannotCraft(knowledge)
    return knowledge ~= nil and (knowledge.state == "not-learned" or knowledge.state == "no-profession")
end

-- Plan from this character's live state.
function Leveling.PlanForPlayer(profession, extra)
    local skill, maxSkill = Leveling.LiveSkill(profession)
    local opts = {
        fromSkill = skill and math.max(1, skill) or 1,
        maxSkill = maxSkill or 75,
        known = Leveling.Known(profession),
        overtimeRank = GAM.Legacy and GAM.Legacy.GetWorkingOvertimeRank and GAM.Legacy.GetWorkingOvertimeRank() or 0,
        charLevel = UnitLevel and UnitLevel("player") or nil,
    }
    for k, v in pairs(extra or {}) do opts[k] = v end
    local plan = Leveling.Plan(profession, opts)
    plan.hasProfession = skill ~= nil
    return plan
end

-- Every material any recipe of this profession uses, for a price scan.
function Leveling.MaterialIDs(profession)
    local seen, ids = {}, {}
    for _, row in ipairs(Data().recipes[profession] or {}) do
        local mats = row[9]
        for i = 1, #mats, 2 do
            if not seen[mats[i]] then seen[mats[i]] = true; ids[#ids + 1] = mats[i] end
        end
    end
    return ids
end

function Leveling.Trainers(profession) return Data().trainers[profession] or {} end

-- Where a recipe item comes from (from Wowhead, see LevelingData): { k = "vqd" kinds,
-- p = vendor price, n = NPC, z = zone, q = quest, c = drop chance }, or nil.
function Leveling.RecipeSource(itemID)
    local sources = Data().recipeSources
    return sources and itemID and sources[itemID] or nil
end

-- Full recipe capture when a profession opens or a recipe is learned; a skill
-- change (every craft) only refreshes the window, which re-reads live skill.
local captureQueued
local function QueueCapture()
    if captureQueued or not GAM.db then return end
    captureQueued = true
    C_Timer.After(0.5, function()
        captureQueued = false
        GAM.Log.Try("Leveling: profession capture", Leveling.CaptureOpenProfession)
    end)
end
local events = CreateFrame("Frame")
for _, event in ipairs({ "TRADE_SKILL_SHOW", "NEW_RECIPE_LEARNED", "SKILL_LINES_CHANGED" }) do
    events:RegisterEvent(event)
end
events:SetScript("OnEvent", function(_, event)
    if event == "SKILL_LINES_CHANGED" then
        local window = GAM.UI and GAM.UI.LevelingWindow
        if window and window.IsShown and window.IsShown() then window.Refresh() end
    else
        QueueCapture()
    end
end)
