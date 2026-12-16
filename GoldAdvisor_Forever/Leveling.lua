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

local function Data() return GAM.LevelingData or { recipes = {}, names = {}, recipeNames = {}, trainers = {} } end

function Leveling.Professions()
    local list = {}
    for name in pairs(Data().recipes) do
        if name ~= "Mining" then list[#list + 1] = name end
    end
    table.sort(list)
    return list
end

-- Item and recipe (spell) IDs overlap: name each from its own table.
function Leveling.Name(itemID)
    local name = Data().names[itemID]
    if not name and C_Item and C_Item.GetItemNameByID then name = C_Item.GetItemNameByID(itemID) end
    return name or ("item:" .. tostring(itemID))
end

function Leveling.RecipeName(recipeID)
    return Data().recipeNames[recipeID] or ("recipe:" .. tostring(recipeID))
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

local function Recipes(profession)
    local recipes = {}
    for _, row in ipairs(Data().recipes[profession] or {}) do recipes[#recipes + 1] = Unpack(row) end
    return recipes
end

local function SkillRange(opts)
    return math.max(1, math.floor(opts.fromSkill or 1)), math.min(MAX_SKILL, math.floor(opts.toSkill or MAX_SKILL))
end

-- Without recipe items allowed, only known, trainer and seen-at-a-vendor recipes are
-- planned; when none gives points, a recipe you can buy is named before any other.
-- Quest recipes are not preferred: many sit behind a specialization or a long chain
-- (Corruption, Sweet Serenity), so they are only named when nothing can be bought.
local BASE = { known = true, trainer = true, vendor = true }
local OBTAINABLE = { known = true, trainer = true, vendor = true, listed = true }
-- The source sets Plan tries in turn at each skill; false means every source.
local function SourceTiers(opts)
    if opts.allowItemRecipes then return { false } end
    return { BASE, OBTAINABLE, false }
end

-- How this player gets a recipe, and from what skill it can be learned.
-- Shared by Plan and ScanItemIDs so a scan covers what the plan can pick.
local function RecipeRules(opts)
    local known = opts.known or {}
    local capture = opts.capture or GAM.WorldCapture
    local rules = {}
    -- known, trainer, vendor (a recipe item you have seen for sale), listed (sold by a
    -- vendor per the recipe source data, not seen yet), quest (a quest reward), drop,
    -- or item (a recipe item with no known source).
    function rules.Source(recipe)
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
    function rules.LearnSkill(recipe)
        if known[recipe.recipeID] or recipe.learnSkill == -1 then return 0 end
        if recipe.learnSkill and recipe.learnSkill > 0 then return recipe.learnSkill end
        -- Trainer recipes carry no real learn skill in the client. Use the
        -- skill seen at a trainer; otherwise plan from yellow so nothing is
        -- planned before it can be learned.
        local seen = capture and capture.TrainerSkill(recipe.recipeID)
        if seen then return seen end
        return recipe.yellow
    end
    return rules
end

-- What to buy for a plan's craft steps at craftsOf(step) crafts each. Items an
-- earlier step makes are used before buying more of them; a step is only sure to
-- have made one craft per point it gives. Returns the quantity per item, the items
-- in plan order, and per step what it buys and what it takes from earlier steps
-- (both { { itemID, quantity } }).
local function Shopping(steps, craftsOf)
    local totals, order, perStep, made = {}, {}, {}, {}
    for _, step in ipairs(steps) do
        if step.kind == "craft" then
            local recipe, buy, selfMade = step.recipe, {}, {}
            for i = 1, #recipe.mats, 2 do
                local id, need = recipe.mats[i], recipe.mats[i + 1] * craftsOf(step)
                local own = math.min(need, made[id] or 0)
                if own > 0 then
                    made[id] = made[id] - own
                    selfMade[#selfMade + 1] = { itemID = id, quantity = own }
                end
                if need > own then
                    if not totals[id] then totals[id] = 0; order[#order + 1] = id end
                    totals[id] = totals[id] + need - own
                    buy[#buy + 1] = { itemID = id, quantity = need - own }
                end
            end
            perStep[step] = { buy = buy, selfMade = selfMade }
            made[recipe.outputItem] = (made[recipe.outputItem] or 0) + (step.to - step.from) * recipe.outputQty
        end
    end
    return totals, order, perStep
end

-- opts: fromSkill, toSkill, known (recipeID -> true), allowItemRecipes,
-- overtimeRank, priceOf(itemID), maxSkill (trained cap), charLevel, confidenceZ
function Leveling.Plan(profession, opts)
    opts = opts or {}
    local priceOf = opts.priceOf or Leveling.DefaultPrice
    local z = opts.confidenceZ  -- fixed per-step z (tests); normally derived below
    local confidence = opts.confidence or DEFAULT_CONFIDENCE
    local from, to = SkillRange(opts)
    local recipes = Recipes(profession)

    local costCache, missingCache = {}, {}
    local function Cost(recipe)
        local id = recipe.recipeID
        if costCache[id] == nil then
            local total, missing = CraftCost(recipe, priceOf)
            costCache[id], missingCache[id] = total, missing or false
        end
        return costCache[id], missingCache[id] or nil
    end

    local capture = opts.capture or GAM.WorldCapture
    local rules = RecipeRules(opts)
    local Source, LearnSkill = rules.Source, rules.LearnSkill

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
        -- When no trainer or known recipe gives points here, name the cheapest
        -- recipe item you can buy or earn, else any, so the plan still reaches max.
        local recipe, unpriced
        for _, allowed in ipairs(SourceTiers(opts)) do
            recipe, unpriced = Pick(skill, allowed or nil)
            if recipe then break end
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
            -- continuity correction for whole crafts. A step whose crafts all
            -- give a point needs neither.
            local crafts = step.mean
            if step.var > 0 then
                local sd = math.sqrt(step.var)
                local skew = step.third / (sd * sd * sd)
                crafts = crafts + (stepZ + (stepZ * stepZ - 1) * skew / 6) * sd + 0.5
            end
            step.buyCrafts = math.max(1, math.ceil(crafts - 1e-9))
            local cost, missing = Cost(step.recipe)
            step.costPerCraft = not missing and cost or nil
        end
    end

    -- Materials to buy, for the high-confidence craft counts.
    local totals, order, perStep = Shopping(result.steps, function(step) return step.buyCrafts end)
    for _, step in ipairs(result.steps) do
        if step.kind == "craft" then
            local shopping = perStep[step]
            step.selfMade = shopping.selfMade
            local cost, missing = 0, nil
            for _, mat in ipairs(shopping.buy) do
                local unit = priceOf(mat.itemID)
                if unit then cost = cost + unit * mat.quantity
                else
                    missing = missing or {}; missing[#missing + 1] = mat.itemID
                    result.missing[mat.itemID] = true
                end
            end
            step.missing, step.buyCost = missing, not missing and cost or nil
        end
    end
    for _, id in ipairs(order) do
        local unit = priceOf(id)
        result.materials[#result.materials + 1] = { itemID = id, quantity = totals[id], unitPrice = unit,
            cost = unit and unit * totals[id] or nil }
    end

    -- Totals: every known cost. `incomplete` marks them as a minimum.
    result.incomplete = next(result.missing) ~= nil
    for _, mat in ipairs(result.materials) do result.buyCost = result.buyCost + (mat.cost or 0) end
    for id, quantity in pairs((Shopping(result.steps, function(step) return step.mean end))) do
        result.expectedCost = result.expectedCost + (priceOf(id) or 0) * quantity
    end
    for _, offer in ipairs(result.vendorRecipes) do
        result.expectedCost = result.expectedCost + (offer.price or 0)
        result.buyCost = result.buyCost + (offer.price or 0)
        if not offer.price then result.incomplete = true end
    end
    result.expectedCost = math.floor(result.expectedCost + 0.5)
    table.sort(result.materials, function(a, b) return (a.cost or math.huge) > (b.cost or math.huge) end)
    result.farm = Leveling.FarmPlan(result, opts, priceOf)
    return result
end

-- ===== Farming =====
-- A character with a gathering profession can farm some materials instead of
-- buying them. The plan still picks recipes at market prices (farmed ore could
-- have been sold); farming only splits the shopping list and the gold to bring.

local function Gathered(itemID)
    local data = GAM.GatheringData
    local row = data and data.items[itemID]
    if not row then return nil end
    return { profession = row[1], skill = row[2], zones = row[3] }
end

-- Smelting recipes a character with Mining can use now, by output item: known or
-- from a trainer, and learnable at its Mining skill.
local function SmeltRecipes(opts, miningSkill)
    local byOutput = {}
    if not miningSkill then return byOutput end
    local rules = RecipeRules({ known = opts.miningKnown, capture = opts.capture })
    for _, recipe in ipairs(Recipes("Mining")) do
        local source = rules.Source(recipe)
        if recipe.outputItem ~= 0 and not byOutput[recipe.outputItem] and (source == "known" or source == "trainer")
            and rules.LearnSkill(recipe) <= miningSkill then
            byOutput[recipe.outputItem] = recipe
        end
    end
    return byOutput
end

-- opts.gathering: gathering profession -> this character's skill (absent when it
-- doesn't have it); opts.miningKnown: its known Mining recipes. Returns nil when
-- nothing on the plan's list can be farmed, else
--   gather = { { itemID, quantity, profession, skill, zones } } raw materials to gather,
--   smelt  = { { itemID, quantity, crafts, station } } bars to smelt from them,
--   buy    = the plan's materials still to buy, plus reagents smelting needs
--            (forSmelting: how many of an entry are for smelting),
--   buyCost = gold for `buy` and the plan's vendor recipes (missing prices excluded).
-- Materials of a gathering profession it has but not the skill for yet get
-- `gatherAt` on their plan.materials entry; they stay on the buy list.
function Leveling.FarmPlan(plan, opts, priceOf)
    local gathering = opts.gathering or {}
    if not next(gathering) then return nil end
    local vendor = GAM.C.VENDOR_PRICES or {}
    local smelt = SmeltRecipes(opts, gathering.Mining)

    local farmable = {}
    local function CanFarm(itemID)
        if farmable[itemID] ~= nil then return farmable[itemID] end
        farmable[itemID] = false  -- guards a recipe loop
        local ok = false
        local gathered = Gathered(itemID)
        if gathered then
            local have = gathering[gathered.profession]
            ok = have ~= nil and (gathered.skill == nil or have >= gathered.skill)
        elseif smelt[itemID] then
            ok = true
            local mats = smelt[itemID].mats
            for i = 1, #mats, 2 do
                if not (vendor[mats[i]] or CanFarm(mats[i])) then ok = false; break end
            end
        end
        farmable[itemID] = ok
        return ok
    end

    local gatherQty, smeltCrafts, extraQty = {}, {}, {}
    local function Add(map, itemID, quantity) map[itemID] = (map[itemID] or 0) + quantity end
    local function Expand(itemID, quantity)
        local recipe = not Gathered(itemID) and smelt[itemID]
        if not recipe then Add(gatherQty, itemID, quantity); return end
        local crafts = math.ceil(quantity / math.max(1, recipe.outputQty))
        Add(smeltCrafts, itemID, crafts)
        local mats = recipe.mats
        for i = 1, #mats, 2 do
            if CanFarm(mats[i]) then Expand(mats[i], mats[i + 1] * crafts)
            else Add(extraQty, mats[i], mats[i + 1] * crafts) end
        end
    end

    local result = { gather = {}, smelt = {}, buy = {}, buyCost = 0 }
    local buyIndex = {}
    for _, mat in ipairs(plan.materials) do
        if not vendor[mat.itemID] and CanFarm(mat.itemID) then
            Expand(mat.itemID, mat.quantity)
        else
            local gathered = Gathered(mat.itemID)
            if gathered and gathering[gathered.profession] then
                mat.gatherAt = { profession = gathered.profession, skill = gathered.skill }
            end
            result.buy[#result.buy + 1] = mat
            buyIndex[mat.itemID] = #result.buy
        end
    end
    if not next(gatherQty) then return nil end

    -- Reagents smelting needs that can't be farmed (Coal): add them to the buy
    -- list, as a new entry so plan.materials keeps the plan's own quantities.
    for itemID, quantity in pairs(extraQty) do
        local index = buyIndex[itemID]
        local planned = index and result.buy[index]
        local unit = planned and planned.unitPrice or priceOf(itemID)
        local entry = { itemID = itemID, quantity = (planned and planned.quantity or 0) + quantity, unitPrice = unit,
            gatherAt = planned and planned.gatherAt, forSmelting = quantity }
        entry.cost = unit and unit * entry.quantity or nil
        if index then result.buy[index] = entry else result.buy[#result.buy + 1] = entry end
    end
    table.sort(result.buy, function(a, b) return (a.cost or math.huge) > (b.cost or math.huge) end)
    for _, mat in ipairs(result.buy) do result.buyCost = result.buyCost + (mat.cost or 0) end
    for _, offer in ipairs(plan.vendorRecipes) do result.buyCost = result.buyCost + (offer.price or 0) end

    for itemID, quantity in pairs(gatherQty) do
        local gathered = Gathered(itemID)
        result.gather[#result.gather + 1] = { itemID = itemID, quantity = quantity,
            profession = gathered.profession, skill = gathered.skill, zones = gathered.zones }
    end
    table.sort(result.gather, function(a, b)
        if a.profession ~= b.profession then return a.profession < b.profession end
        if (a.skill or 0) ~= (b.skill or 0) then return (a.skill or 0) < (b.skill or 0) end
        return a.itemID < b.itemID
    end)
    for itemID, crafts in pairs(smeltCrafts) do
        local recipe = smelt[itemID]
        result.smelt[#result.smelt + 1] = { itemID = itemID, crafts = crafts,
            quantity = crafts * math.max(1, recipe.outputQty), station = recipe.station, skill = recipe.yellow }
    end
    table.sort(result.smelt, function(a, b)
        if a.skill ~= b.skill then return a.skill < b.skill end
        return a.itemID < b.itemID
    end)
    return result
end

-- Gathering skills of this character (profession -> skill), from its profession list.
function Leveling.GatheringSkills()
    local skills = {}
    local lines = GAM.GatheringData and GAM.GatheringData.skillLines or {}
    if type(GetProfessions) ~= "function" or type(GetProfessionInfo) ~= "function" then return skills end
    -- GetProfessions() has nil holes for missing secondary professions; read every slot.
    local indices = { GetProfessions() }
    for i = 1, 6 do
        if indices[i] then
            local name, _, skillLevel, _, _, _, skillLine = GetProfessionInfo(indices[i])
            for profession, line in pairs(lines) do
                if (skillLine == line or name == profession) and skillLevel then skills[profession] = skillLevel end
            end
        end
    end
    return skills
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

-- The open profession window shows another player's or the guild's recipes
-- (Blizzard's own check, Professions.InLocalCraftingMode, uses the same calls).
local function ViewingOthersProfession(t)
    for _, api in ipairs({ "IsTradeSkillLinked", "IsTradeSkillGuild", "IsTradeSkillGuildMember" }) do
        if t[api] and t[api]() then return true end
    end
    return false
end

-- Every recipe this addon ships for a profession: the leveling table and the
-- strategy catalogs, BoE gear included (it may be turned on later).
local function ShippedRecipeIDs(profession)
    local ids = {}
    for _, row in ipairs(Data().recipes[profession] or {}) do ids[row[1]] = true end
    for _, catalog in ipairs({ GAM.RecipesGenerated or {}, GAM.RecipesBoE or {} }) do
        for _, raw in ipairs(catalog) do
            if raw.profession == profession and raw.recipeID then ids[raw.recipeID] = true end
        end
    end
    return ids
end

-- While a profession window is open, remember which recipes this character
-- knows and its skill, so planning works with the window closed.
function Leveling.CaptureOpenProfession()
    local t = C_TradeSkillUI
    if not (t and t.GetBaseProfessionInfo and t.GetRecipeInfo) or ViewingOthersProfession(t) then return end
    -- These read the open profession window; a read that errors is skipped.
    local okBase, base = pcall(t.GetBaseProfessionInfo)
    if not okBase or type(base) ~= "table" then return end
    local line = base.parentProfessionID or base.professionID
    local profession
    for name, id in pairs(GAM.C.PROFESSION_SKILL_LINES or {}) do if id == line then profession = name end end
    if not profession or not Data().recipes[profession] then return end
    local saved = Saved(profession)
    local notLearned, anyLearned = {}, false
    for recipeID in pairs(ShippedRecipeIDs(profession)) do
        local ok, info = pcall(t.GetRecipeInfo, recipeID)
        if ok and type(info) == "table" then
            if info.learned then saved.known[recipeID], anyLearned = true, true
            else notLearned[#notLearned + 1] = recipeID end
        end
    end
    -- Forget recipes the character no longer has. Nothing learned at all means the
    -- window has not loaded its recipes yet: keep what is saved.
    if anyLearned then
        for _, recipeID in ipairs(notLearned) do saved.known[recipeID] = nil end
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

-- Plan options from this character's live state, plus `extra`.
function Leveling.PlayerOptions(profession, extra)
    local skill, maxSkill = Leveling.LiveSkill(profession)
    local opts = {
        fromSkill = skill and math.max(1, skill) or 1,
        maxSkill = maxSkill or 75,
        known = Leveling.Known(profession),
        overtimeRank = GAM.Legacy and GAM.Legacy.GetWorkingOvertimeRank and GAM.Legacy.GetWorkingOvertimeRank() or 0,
        charLevel = UnitLevel and UnitLevel("player") or nil,
        gathering = Leveling.GatheringSkills(),
    }
    -- Read only with Mining: Known() saves an empty entry for a profession it reads.
    if opts.gathering.Mining then opts.miningKnown = Leveling.Known("Mining") end
    for k, v in pairs(extra or {}) do opts[k] = v end
    return opts, skill ~= nil
end

-- Plan from this character's live state.
function Leveling.PlanForPlayer(profession, extra)
    local opts, hasProfession = Leveling.PlayerOptions(profession, extra)
    local plan = Leveling.Plan(profession, opts)
    plan.hasProfession = hasProfession
    return plan
end

-- Every material any recipe of this profession uses.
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

-- Materials a price scan needs for a plan with these opts (as Plan takes them):
-- those of every recipe Plan could pick at some skill from fromSkill on, under
-- the same source tiers. Recipes the player has passed, cannot learn yet, or
-- would only be named when cheaper ones exist are left out, which is most of a
-- profession's materials. Vendor-priced materials need no scan.
function Leveling.ScanItemIDs(profession, opts)
    opts = opts or {}
    local from, to = SkillRange(opts)
    local rules = RecipeRules(opts)
    local recipes = Recipes(profession)
    local sources, learnAt = {}, {}
    for index, recipe in ipairs(recipes) do
        sources[index], learnAt[index] = rules.Source(recipe), rules.LearnSkill(recipe)
    end
    local wanted = {}
    for skill = from, to - 1 do
        for _, allowed in ipairs(SourceTiers(opts)) do
            local found = false
            for index, recipe in ipairs(recipes) do
                if (not allowed or allowed[sources[index]]) and learnAt[index] <= skill
                    and Leveling.Chance(skill, recipe.yellow, recipe.grey, opts.overtimeRank) > 0 then
                    wanted[index], found = true, true
                end
            end
            if found then break end
        end
    end
    local vendor = GAM.C.VENDOR_PRICES or {}
    local seen, ids = {}, {}
    for index, recipe in ipairs(recipes) do
        if wanted[index] then
            local mats = recipe.mats
            for i = 1, #mats, 2 do
                local id = mats[i]
                if not seen[id] and not vendor[id] then seen[id] = true; ids[#ids + 1] = id end
            end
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
