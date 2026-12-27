-- GoldAdvisor_Forever/Leveling.lua
-- Cheapest path to max profession skill, from live Auction House prices.
-- Module: GAM.Leveling
--
-- Skill-up chance (Classic rules, confirm in game): below the recipe's yellow
-- skill a craft always gives a point; from yellow to grey the chance is
-- (grey - skill) / (grey - yellow); at grey it is zero. Working Overtime
-- (Legacy) adds 4% per rank. Each level picks the recipe with the lowest
-- expected cost per point, materials less what a vendor pays for the item, which
-- is optimal while levels are independent. Each step buys for a high-confidence craft count, not the
-- average, and the plan is rebuilt from live skill, so bad luck costs extra
-- crafts but never strands the player short of max.

local ADDON_NAME, GAM = ...
local Leveling = {}
GAM.Leveling = Leveling

local MAX_SKILL = 300
local OVERTIME_PER_RANK = 0.04
local DEFAULT_CONFIDENCE = 0.95  -- share of players the whole shopping list covers
-- Picking a recipe counts at most this share of its materials as sold back. With
-- more, one that earns would look free however many crafts a point takes.
local MAX_SALE_CREDIT = 0.9
-- Recipes from drops and quests are only suggested for a saving of this share of
-- the plan's cost and this many copper: they have to be found or bought first.
local HINT_SAVING_SHARE, HINT_SAVING_COPPER = 0.25, 50000
-- A recipe that can be used once an hour or less cannot be crafted for points.
local LONG_COOLDOWN_SECONDS = 3600
local RANKS = {
    { name = "Apprentice", cap = 75, skill = 0, level = 0 },
    { name = "Journeyman", cap = 150, skill = 50, level = 10 },
    { name = "Expert", cap = 225, skill = 125, level = 20 },
    { name = "Artisan", cap = 300, skill = 200, level = 35 },
}
Leveling.RANKS = RANKS
Leveling.MAX_SKILL = MAX_SKILL

local function Data() return GAM.LevelingData end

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

-- A specialty (Armorsmith) by the spell it is known as.
function Leveling.SpecialtyName(spellID) return Data().specialties[spellID] end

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

-- What a vendor pays for one; 0 when vendors refuse it. The Auction House may
-- pay more, but not for the dozens of one item a plan makes.
local function VendorPays(itemID) return GAM.ForeverVendorSell[itemID] or 0 end

local function Unpack(row)
    return { recipeID = row[1], yellow = row[2], grey = row[3], learnSkill = row[4], recipeItem = row[5],
        outputItem = row[6], outputQty = row[7], station = row[8] ~= "" and row[8] or nil, mats = row[9],
        specialty = row[10] ~= 0 and row[10] or nil }
end

-- parts: from Parts. A material costs what buying or making it costs at `skill`.
local function CraftCost(recipe, parts, skill)
    local total, missing = 0, nil
    local mats = recipe.mats
    for i = 1, #mats, 2 do
        local price = parts.Unit(mats[i], skill)
        if price then total = total + price * mats[i + 1]
        else missing = missing or {}; missing[#missing + 1] = mats[i] end
    end
    return total, missing
end

local function Recipes(profession)
    local recipes = {}
    for _, row in ipairs(Data().recipes[profession] or {}) do
        if (row[11] or 0) < LONG_COOLDOWN_SECONDS then recipes[#recipes + 1] = Unpack(row) end
    end
    return recipes
end

-- One craft an hour or slower, such as a transmute.
function Leveling.HasLongCooldown(profession, recipeID)
    for _, row in ipairs(Data().recipes[profession] or {}) do
        if row[1] == recipeID then return (row[11] or 0) >= LONG_COOLDOWN_SECONDS end
    end
    return false
end

local function SkillRange(opts)
    return math.max(1, math.floor(opts.fromSkill or 1)), math.min(MAX_SKILL, math.floor(opts.toSkill or MAX_SKILL))
end

-- Without recipe items allowed, only recipes anyone can get are planned: known, from a
-- trainer, or sold by a vendor for gold. When none gives points, any other is named.
-- Quest recipes are not preferred: many sit behind a specialization or a long chain
-- (Corruption, Sweet Serenity).
local BASE = { known = true, trainer = true, vendor = true, listed = true }
-- The source sets Plan tries in turn at each skill; false means every source.
local function SourceTiers(opts)
    if opts.allowItemRecipes then return { false } end
    return { BASE, false }
end

-- Zones whose vendors serve one faction only. Zones not listed serve both, or it is not known.
local ZONE_FACTION = {
    ["Stormwind City"] = "Alliance", ["Ironforge"] = "Alliance", ["Darnassus"] = "Alliance",
    ["Elwynn Forest"] = "Alliance", ["Dun Morogh"] = "Alliance", ["Teldrassil"] = "Alliance",
    ["Westfall"] = "Alliance", ["Loch Modan"] = "Alliance", ["Darkshore"] = "Alliance",
    ["Redridge Mountains"] = "Alliance", ["Duskwood"] = "Alliance", ["Wetlands"] = "Alliance",
    ["Orgrimmar"] = "Horde", ["Thunder Bluff"] = "Horde", ["Undercity"] = "Horde", ["Durotar"] = "Horde",
    ["Mulgore"] = "Horde", ["Tirisfal Glades"] = "Horde", ["Silverpine Forest"] = "Horde", ["The Barrens"] = "Horde",
}

-- Whether the only vendor known for a recipe item serves the other faction.
local function OtherFactionSells(itemSource)
    local own = UnitFactionGroup("player")
    local seller = not itemSource[own] and ZONE_FACTION[itemSource.z]
    return seller ~= nil and seller ~= false and seller ~= own
end

-- How this player gets a recipe, and from what skill it can be learned.
-- Shared by Plan and ScanItemIDs so a scan covers what the plan can pick.
local function RecipeRules(opts)
    local known = opts.known or {}
    local capture = opts.capture or GAM.WorldCapture
    local rules = {}
    -- known, trainer, vendor (a recipe item you have seen for sale), listed (sold by a
    -- vendor for gold per the recipe source data, not seen yet), other-faction (the
    -- same, but the only vendor known serves the other faction), quest (a quest reward),
    -- drop, currency or reputation (a vendor wants more than gold), npc (one NPC teaches
    -- it, not the trainers), or item (a recipe item with no known source).
    function rules.Source(recipe)
        if known[recipe.recipeID] or recipe.learnSkill == -1 then return "known" end
        if Leveling.RecipeTeacher(recipe.recipeID) then return "npc" end
        if recipe.recipeItem == 0 then return "trainer" end
        if capture and capture.VendorRecipe(recipe.recipeItem) then return "vendor" end
        local itemSource = Leveling.RecipeSource(recipe.recipeItem) or { k = "" }
        local kinds = itemSource.k
        if kinds:find("v", 1, true) then return OtherFactionSells(itemSource) and "other-faction" or "listed" end
        if kinds:find("q", 1, true) then return "quest" end
        if kinds:find("d", 1, true) then return "drop" end
        if kinds:find("c", 1, true) then return "currency" end
        if kinds:find("r", 1, true) then return "reputation" end
        return "item"
    end
    -- Whether it needs a specialty this character does not have.
    function rules.LacksSpecialty(recipe)
        return recipe.specialty ~= nil and not known[recipe.recipeID] and not C_SpellBook.IsSpellKnown(recipe.specialty)
    end
    function rules.LearnSkill(recipe)
        if known[recipe.recipeID] or recipe.learnSkill == -1 then return 0 end
        if rules.LacksSpecialty(recipe) then return math.huge end
        -- Trainer recipes carry no real learn skill in the client. Use the skill seen
        -- at a trainer, else the one from the guides; otherwise plan from yellow so
        -- nothing is planned before it can be learned.
        local seen = recipe.recipeItem == 0 and capture and capture.TrainerSkill(recipe.recipeID)
        if seen then return seen end
        if recipe.learnSkill and recipe.learnSkill > 0 then return recipe.learnSkill end
        return recipe.yellow
    end
    return rules
end

-- The profession's recipes for its own materials (bolts, bars), by item made.
-- Only ones you know or a trainer teaches: { { recipe, learnSkill } }.
local function PartMakers(recipes, rules)
    local isMaterial, makers = {}, {}
    for _, recipe in ipairs(recipes) do
        for i = 1, #recipe.mats, 2 do isMaterial[recipe.mats[i]] = true end
    end
    for _, recipe in ipairs(recipes) do
        local item, source = recipe.outputItem, rules.Source(recipe)
        if isMaterial[item] and (source == "known" or source == "trainer") then
            makers[item] = makers[item] or {}
            table.insert(makers[item], { recipe = recipe, learnSkill = rules.LearnSkill(recipe) })
        end
    end
    return makers
end

-- Prices materials as the cheaper of buying and making them.
-- parts.Unit(itemID, skill) returns the price of one (nil when unknown) and, when
-- making it is cheaper, the recipe. parts.Stage(skill) only changes when another
-- part can be learned, so costs can be kept per stage.
local function Parts(recipes, rules, priceOf)
    local makers, stages, unitByStage = PartMakers(recipes, rules), {}, {}
    local function Stage(skill)
        if not stages[skill] then
            local count = 0
            for _, list in pairs(makers) do
                for _, maker in ipairs(list) do if maker.learnSkill <= skill then count = count + 1 end end
            end
            stages[skill] = count
        end
        return stages[skill]
    end
    local function Unit(itemID, skill)
        local stage = Stage(skill)
        unitByStage[stage] = unitByStage[stage] or {}
        local units = unitByStage[stage]
        if not units[itemID] then
            -- Bought, while its own recipes are priced: ends a loop of recipes.
            local unit = { price = priceOf(itemID) }
            units[itemID] = unit
            local best, bestRecipe = unit.price, nil
            for _, maker in ipairs(makers[itemID] or {}) do
                if maker.learnSkill <= skill then
                    local mats, total = maker.recipe.mats, 0
                    for i = 1, #mats, 2 do
                        local price = Unit(mats[i], skill)
                        total = total and price and total + price * mats[i + 1] or nil
                    end
                    local each = total and total / maker.recipe.outputQty
                    if each and (not best or each < best) then best, bestRecipe = each, maker.recipe end
                end
            end
            unit.price, unit.recipe = best, bestRecipe
        end
        return units[itemID].price, units[itemID].recipe
    end
    return { Stage = Stage, Unit = Unit }
end

-- What to buy for a plan's craft steps at craftsOf(step) crafts each. Items an
-- earlier step makes are used first; a step is only sure to have made one craft
-- per point it gives. Then parts are made where that is cheaper (parts: from
-- Parts), else bought. Returns the quantity per item, the items in plan order, and
-- per step what it buys, what it takes from earlier steps (both { { itemID,
-- quantity } }) and what to make for it, in crafting order ({ { itemID, recipe,
-- crafts } }).
local function Shopping(steps, craftsOf, parts)
    local totals, order, perStep, made = {}, {}, {}, {}
    for _, step in ipairs(steps) do
        if step.kind == "craft" then
            local recipe, buy, selfMade, make = step.recipe, {}, {}, {}
            local making, makeIndex = {}, {}
            local function Need(id, need)
                local own = math.min(need, made[id] or 0)
                if own > 0 then
                    made[id] = made[id] - own
                    selfMade[#selfMade + 1] = { itemID = id, quantity = own }
                end
                need = need - own
                if need <= 0 then return end
                local _, maker = parts.Unit(id, step.from)
                if maker and not making[id] then
                    local crafts = math.ceil(need / maker.outputQty - 1e-9)
                    making[id] = true
                    for i = 1, #maker.mats, 2 do Need(maker.mats[i], maker.mats[i + 1] * crafts) end
                    making[id] = nil
                    if not makeIndex[id] then
                        makeIndex[id] = { itemID = id, recipe = maker, crafts = 0 }
                        make[#make + 1] = makeIndex[id]
                    end
                    makeIndex[id].crafts = makeIndex[id].crafts + crafts
                    made[id] = (made[id] or 0) + crafts * maker.outputQty - need
                    return
                end
                if not totals[id] then totals[id] = 0; order[#order + 1] = id end
                totals[id] = totals[id] + need
                buy[#buy + 1] = { itemID = id, quantity = need }
            end
            for i = 1, #recipe.mats, 2 do Need(recipe.mats[i], recipe.mats[i + 1] * craftsOf(step)) end
            perStep[step] = { buy = buy, selfMade = selfMade, make = make }
            made[recipe.outputItem] = (made[recipe.outputItem] or 0) + (step.to - step.from) * recipe.outputQty
        end
    end
    return totals, order, perStep
end

-- opts: fromSkill, toSkill, known (recipeID -> true), allowItemRecipes,
-- overtimeRank, priceOf(itemID), sellOf(itemID), maxSkill (trained cap), charLevel, confidenceZ
function Leveling.Plan(profession, opts)
    opts = opts or {}
    local priceOf = opts.priceOf or Leveling.DefaultPrice
    local sellOf = opts.sellOf or VendorPays
    local z = opts.confidenceZ  -- fixed per-step z (tests); normally derived below
    local confidence = opts.confidence or DEFAULT_CONFIDENCE
    local from, to = SkillRange(opts)
    local recipes = Recipes(profession)

    local capture = opts.capture or GAM.WorldCapture
    local rules = RecipeRules(opts)
    local Source = rules.Source
    -- Read for every skill below, so looked up once per recipe.
    local sourceOf, learnSkillOf = {}, {}
    for _, recipe in ipairs(recipes) do
        sourceOf[recipe], learnSkillOf[recipe] = Source(recipe), rules.LearnSkill(recipe)
    end
    local parts = Parts(recipes, rules, priceOf)

    local costByStage = {}
    local function Cost(recipe, skill)
        local stage = parts.Stage(skill)
        costByStage[stage] = costByStage[stage] or {}
        local costs = costByStage[stage]
        if not costs[recipe] then
            local total, missing = CraftCost(recipe, parts, skill)
            costs[recipe] = { total = total, missing = missing }
        end
        return costs[recipe].total, costs[recipe].missing
    end

    -- The recipe to craft at `skill`: { recipe, unpriced = it lacks a price, runnerUp = the
    -- next best recipe, saving = how much more this point would cost with that one (huge
    -- when there is none) }, or nil.
    -- allowed: set of sources to consider, or nil for every source.
    local function PickFrom(skill, allowed)
        local best, bestScore, runnerUp, runnerUpScore, bestUnpriced, bestUnpricedMissing
        for _, recipe in ipairs(recipes) do
            if learnSkillOf[recipe] <= skill and (not allowed or allowed[sourceOf[recipe]]) then
                local p = Leveling.Chance(skill, recipe.yellow, recipe.grey, opts.overtimeRank)
                if p > 0 then
                    local cost, missing = Cost(recipe, skill)
                    if not missing then
                        local credit = math.min(sellOf(recipe.outputItem) * recipe.outputQty, cost * MAX_SALE_CREDIT)
                        local score = (cost - credit) / p
                        if not bestScore or score < bestScore then
                            runnerUp, runnerUpScore = best, bestScore
                            best, bestScore = recipe, score
                        elseif not runnerUpScore or score < runnerUpScore then
                            runnerUp, runnerUpScore = recipe, score
                        end
                    elseif not best and (not bestUnpriced or #missing < bestUnpricedMissing) then
                        bestUnpriced, bestUnpricedMissing = recipe, #missing
                    end
                end
            end
        end
        if best then
            return { recipe = best, runnerUp = runnerUp, saving = runnerUp and runnerUpScore - bestScore or math.huge }
        end
        return bestUnpriced and { recipe = bestUnpriced, unpriced = true, saving = math.huge } or nil
    end

    -- When no recipe anyone can get gives points, this names the cheapest other one, so
    -- the plan still reaches max.
    local function Pick(skill)
        for _, allowed in ipairs(SourceTiers(opts)) do
            local pick = PickFrom(skill, allowed or nil)
            if pick then return pick end
        end
    end

    -- A vendor seen in game gives the real price and stock; otherwise the client's buy price.
    local function VendorOffer(recipe)
        if sourceOf[recipe] ~= "vendor" and sourceOf[recipe] ~= "listed" then return nil end
        local offer = capture and capture.VendorRecipe(recipe.recipeItem)
        local static = Leveling.RecipeSource(recipe.recipeItem) or {}
        local npc, zone = Leveling.SourcePlace(static)
        return { itemID = recipe.recipeItem, seen = offer ~= nil, price = offer and offer.price or static.p,
            limited = offer and offer.limited, npc = npc, zone = zone }
    end

    -- The pick at every skill. Recipes are picked by their materials, so one to buy may not
    -- save its own price: leave out the worst such recipe and look again, as the others may
    -- then save more. Only the skills where it was the best or next best need a new pick.
    local function PickAll()
        local picks, offers = {}, {}
        for skill = from, to - 1 do picks[skill] = Pick(skill) end
        for _, recipe in ipairs(recipes) do offers[recipe] = VendorOffer(recipe) end
        while true do
            local saved = {}
            for _, pick in pairs(picks) do saved[pick.recipe] = (saved[pick.recipe] or 0) + pick.saving end
            local worst, worstLoss = nil, 0
            for _, recipe in ipairs(recipes) do
                local loss = offers[recipe] and saved[recipe] and (offers[recipe].price or 0) - saved[recipe] or 0
                if loss > worstLoss then worst, worstLoss = recipe, loss end
            end
            if not worst then return picks end
            learnSkillOf[worst] = math.huge
            for skill = from, to - 1 do
                local pick = picks[skill]
                if pick and (pick.recipe == worst or pick.runnerUp == worst) then picks[skill] = Pick(skill) end
            end
        end
    end
    local picks = PickAll()

    -- The specialties whose recipes would give points at `skill`, as text; nil for none.
    local function SpecialtiesFor(skill)
        local seen, names = {}, {}
        for _, recipe in ipairs(recipes) do
            if rules.LacksSpecialty(recipe) and not seen[recipe.specialty] and (recipe.learnSkill or 0) <= skill
                and Leveling.Chance(skill, recipe.yellow, recipe.grey, opts.overtimeRank) > 0 then
                seen[recipe.specialty] = true
                names[#names + 1] = Leveling.SpecialtyName(recipe.specialty)
            end
        end
        table.sort(names)
        return #names > 0 and table.concat(names, ", ") or nil
    end

    local result = { profession = profession, from = from, to = to, steps = {}, materials = {},
        missing = {}, gaps = {}, itemRecipes = {}, vendorRecipes = {}, warnings = {}, expectedCost = 0, buyCost = 0 }
    local vendorSeen = {}
    local cap = opts.maxSkill or 75
    local trained = {}
    local rankSource = {}
    for _, rank in ipairs(RANKS) do
        if rank.cap <= cap then trained[rank.name] = true end
        rankSource[rank.name] = Leveling.RankSource(profession, rank.name)
    end

    local current, skill = nil, from
    local function CloseStep()
        if not current then return end
        result.steps[#result.steps + 1] = current
        current = nil
    end

    while skill < to do
        -- Training: the next rank is needed before the current cap.
        for _, rank in ipairs(RANKS) do
            local how = rankSource[rank.name]
            local needs = how or rank
            if not trained[rank.name] and skill >= needs.skill and rank.cap > cap then
                CloseStep()
                local levelOK = not opts.charLevel or opts.charLevel >= needs.level
                result.steps[#result.steps + 1] = { kind = "train", rank = rank.name, at = skill, cap = rank.cap,
                    skill = needs.skill, level = needs.level, levelOK = levelOK, how = how }
                if not levelOK then
                    result.warnings[#result.warnings + 1] = string.format(
                        "%s needs character level %d; skill stops at %d until then.", rank.name, needs.level, cap)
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
        local pick = picks[skill]
        if not pick then
            CloseStep()
            result.gaps[#result.gaps + 1] = { from = skill, specialties = SpecialtiesFor(skill) }
            break
        end
        local recipe = pick.recipe
        if not current or current.recipe ~= recipe then
            CloseStep()
            local source = Source(recipe)
            current = { kind = "craft", recipe = recipe, recipeID = recipe.recipeID, from = skill, to = skill,
                mean = 0, var = 0, third = 0, source = source, station = recipe.station,
                estimatedLearn = source == "trainer" and not (capture and capture.TrainerSkill(recipe.recipeID)),
                -- A recipe item to get other than with gold; its source, if known.
                needsItem = not BASE[source] and recipe.recipeItem ~= 0 and recipe.recipeItem or nil,
                teacher = Leveling.RecipeTeacher(recipe.recipeID),
                itemSource = recipe.recipeItem ~= 0 and Leveling.RecipeSource(recipe.recipeItem) or nil,
                unpriced = pick.unpriced }
            if current.needsItem then result.itemRecipes[#result.itemRecipes + 1] = recipe.recipeItem end
            local offer = not vendorSeen[recipe.recipeItem] and VendorOffer(recipe)
            if offer then
                -- Buy the recipe once: a one-time cost on top of materials.
                vendorSeen[recipe.recipeItem] = true
                current.vendorRecipe = offer
                result.vendorRecipes[#result.vendorRecipes + 1] = offer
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
            local cost, missing = Cost(step.recipe, step.from)
            step.costPerCraft = not missing and cost or nil
        end
    end

    -- Materials to buy, for the high-confidence craft counts.
    local totals, order, perStep = Shopping(result.steps, function(step) return step.buyCrafts end, parts)
    for _, step in ipairs(result.steps) do
        if step.kind == "craft" then
            local shopping = perStep[step]
            step.selfMade = shopping.selfMade
            step.make = {}
            for _, part in ipairs(shopping.make) do
                step.make[#step.make + 1] = { itemID = part.itemID, recipeID = part.recipe.recipeID,
                    recipe = part.recipe, crafts = part.crafts, quantity = part.crafts * part.recipe.outputQty, station = part.recipe.station,
                    source = Source(part.recipe), unitCost = parts.Unit(part.itemID, step.from),
                    buyPrice = priceOf(part.itemID) }
            end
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
    local meanTotals, _, meanSteps = Shopping(result.steps, function(step) return step.mean end, parts)
    for id, quantity in pairs(meanTotals) do
        result.expectedCost = result.expectedCost + (priceOf(id) or 0) * quantity
    end
    -- What a vendor pays for the average crafts, less the items later steps use.
    -- Not taken off buyCost: the materials are paid for before anything is sold.
    result.sellBack = 0
    for _, step in ipairs(result.steps) do
        if step.kind == "craft" then
            step.sellEach = sellOf(step.recipe.outputItem)
            result.sellBack = result.sellBack + step.sellEach * step.mean * step.recipe.outputQty
            for _, own in ipairs(meanSteps[step].selfMade) do
                result.sellBack = result.sellBack - sellOf(own.itemID) * own.quantity
            end
        end
    end
    result.sellBack = math.floor(result.sellBack + 0.5)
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

-- How many of a plan's recipes are neither known, from a trainer, nor sold for gold.
local function RecipesToFind(plan)
    local seen, count = {}, 0
    for _, step in ipairs(plan.steps) do
        if step.kind == "craft" and not BASE[step.source] and not seen[step.recipeID] then
            seen[step.recipeID] = true
            count = count + 1
        end
    end
    return count
end

local function CostAfterSales(plan) return math.max(0, plan.expectedCost - plan.sellBack) end

-- When allowing recipes from drops and quests would make `plan` (from Plan with
-- these opts) much cheaper: { expectedCost, recipesToFind }, else nil. Dropped
-- recipes have no price here, so recipesToFind counts them. The other plan must be
-- fully priced; `plan` may not be, as its cost is then a minimum.
function Leveling.CheaperWithItemRecipes(plan, opts)
    if opts.allowItemRecipes then return nil end
    local withItems = {}
    for key, value in pairs(opts) do withItems[key] = value end
    withItems.allowItemRecipes = true
    local other = Leveling.Plan(plan.profession, withItems)
    if other.incomplete or other.reached < plan.reached or other.expectedCost >= plan.expectedCost then return nil end
    local cost = CostAfterSales(plan)
    local saving = cost - CostAfterSales(other)
    if saving < math.max(HINT_SAVING_COPPER, cost * HINT_SAVING_SHARE) then return nil end
    return { expectedCost = other.expectedCost, recipesToFind = RecipesToFind(other) }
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

-- This character's professions, from its profession list: { name, line (skill line ID), skill }.
local function OwnProfessions()
    local own = {}
    if type(GetProfessions) ~= "function" or type(GetProfessionInfo) ~= "function" then return own end
    -- GetProfessions() has nil holes for missing secondary professions; read every slot.
    local indices = { GetProfessions() }
    for i = 1, 6 do
        if indices[i] then
            local name, _, skill, _, _, _, line = GetProfessionInfo(indices[i])
            own[#own + 1] = { name = name, line = line, skill = skill }
        end
    end
    return own
end

-- Gathering skills of this character (profession -> skill), Fishing included.
function Leveling.GatheringSkills()
    local skills = {}
    local lines = GAM.GatheringData and GAM.GatheringData.skillLines or {}
    for _, own in ipairs(OwnProfessions()) do
        for profession, line in pairs(lines) do
            if own.line == line or own.name == profession then skills[profession] = own.skill end
        end
    end
    return skills
end

-- This character's skill in each profession: { [skill line ID] = skill }.
function Leveling.SkillLevels()
    local skills = {}
    for _, own in ipairs(OwnProfessions()) do if own.line then skills[own.line] = own.skill end end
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

-- The open window has not listed its recipes yet: read them when the list arrives.
local awaitingRecipes = false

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
    local notLearned, anyLearned, changed = {}, false, not saved.updated
    for recipeID in pairs(ShippedRecipeIDs(profession)) do
        local ok, info = pcall(t.GetRecipeInfo, recipeID)
        if ok and type(info) == "table" then
            if info.learned then
                changed = changed or not saved.known[recipeID]
                saved.known[recipeID], anyLearned = true, true
            else notLearned[#notLearned + 1] = recipeID end
        end
    end
    -- Forget recipes the character no longer has. Nothing learned at all means the
    -- window has not loaded its recipes yet: keep what is saved.
    if anyLearned then
        for _, recipeID in ipairs(notLearned) do
            changed = changed or saved.known[recipeID] == true
            saved.known[recipeID] = nil
        end
    end
    awaitingRecipes = not anyLearned
    saved.skill, saved.maxSkill = base.skillLevel, base.maxSkillLevel
    -- Named here so other characters' strategy rows can say who knows a recipe.
    saved.characterName = UnitName and UnitName("player") or nil
    if anyLearned then
        saved.updated = time and time() or nil
        if changed then
            GAM.Today.Invalidate(); GAM.UI.TodayWindow.Refresh()
            local toLearn = GAM.UI.RecipesToLearnWindow
            if toLearn.Refresh then toLearn.Refresh() end   -- set once the window is built
        end
    end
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

-- This character's crafting professions by name, in two lists: those whose window
-- was opened with GAF running, so its recipes are known, and those still to open.
function Leveling.OpenedProfessions()
    local saved, opened, unopened = Saved() or {}, {}, {}
    for profession in pairs(Data().recipes) do
        local has = HasProfession(profession)
        if saved[profession] and saved[profession].updated then
            if has ~= false then opened[#opened + 1] = profession end
        elseif has then unopened[#unopened + 1] = profession end
    end
    table.sort(opened); table.sort(unopened)
    return opened, unopened
end

-- Whether this character can craft a strategy's recipe, for the strategy list.
-- state: "learned", "not-learned" (this profession's window has been opened on
-- this character), "no-profession", or nil while unknown: a profession never
-- opened here is not read as "not learned". learnedBy names other characters
-- that can send this one items and whose saved recipes include it.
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
        local other = key ~= currentKey and GAM.OtherCharacters.CanTradeWith(key) and character[strat.profession]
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
-- profession's materials. What parts are made of is included. Vendor-priced
-- materials need no scan.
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
    local makers = PartMakers(recipes, rules)
    local function AddMaterials(recipe)
        for i = 1, #recipe.mats, 2 do
            local id = recipe.mats[i]
            if not seen[id] then
                seen[id] = true
                if not vendor[id] then ids[#ids + 1] = id end
                for _, maker in ipairs(makers[id] or {}) do
                    if maker.learnSkill < to then AddMaterials(maker.recipe) end
                end
            end
        end
    end
    for index, recipe in ipairs(recipes) do
        if wanted[index] then AddMaterials(recipe) end
    end
    return ids
end

-- Trainers this character can use, lowest rank first, leaving out ranks below the
-- one it has (trainedCap, 0 for none): { name, location, rank, faction, map, x, y },
-- where the map pin is often missing.
function Leveling.Trainers(profession, trainedCap)
    local capOf, side, list = {}, UnitFactionGroup("player"), {}
    for _, rank in ipairs(RANKS) do capOf[rank.name] = rank.cap end
    for _, trainer in ipairs(Data().trainers[profession] or {}) do
        if capOf[trainer.rank] >= trainedCap and (trainer.faction == "Both" or trainer.faction == side) then
            list[#list + 1] = trainer
        end
    end
    return list
end

-- How a rank is learned when no trainer teaches it (Cooking and First Aid): { skill,
-- level, item + itemName (a book) or quest, from (who, where, for your faction) }, else nil.
function Leveling.RankSource(profession, rankName)
    local source = Data().rankSources[profession .. " " .. rankName]
    if not source then return nil end
    return { skill = source.skill, level = source.level, item = source.item, itemName = source.itemName,
        quest = source.quest, from = source.from.Both or source.from[UnitFactionGroup("player")] }
end

-- The one NPC who teaches a recipe the trainers don't: { n = NPC, z = place }, or nil.
function Leveling.RecipeTeacher(recipeID) return Data().recipeTeachers[recipeID] end

-- Where a recipe item comes from (see LevelingData): { k = kinds ("v" vendor for gold,
-- "c" currency, "r" reputation, "q" quest, "d" drop; empty when not known), p = vendor
-- price, q = quest, c = drop chance, b = it binds when picked up, f = price in Merchant's
-- Favor, s = the standing that needs }, or nil. SourcePlace says where.
function Leveling.RecipeSource(itemID)
    local sources = Data().recipeSources
    return sources and itemID and sources[itemID] or nil
end

-- How this character would learn a recipe: { source (see RecipeRules), recipeItem (0 for
-- none), skill it needs, skillEstimated (the real one may be lower), specialty it lacks,
-- level and trainerCost (both only from a trainer you have visited) }, or nil.
function Leveling.HowToLearn(profession, recipeID)
    for _, row in ipairs(Data().recipes[profession] or {}) do
        if row[1] == recipeID then
            local recipe = Unpack(row)
            local rules = RecipeRules({ known = Leveling.Known(profession) })
            local lacks = rules.LacksSpecialty(recipe)
            local _, seen = GAM.WorldCapture.TrainerSkill(recipeID)
            return { source = rules.Source(recipe), recipeItem = recipe.recipeItem,
                skill = lacks and 0 or rules.LearnSkill(recipe), specialty = lacks and recipe.specialty or nil,
                skillEstimated = recipe.learnSkill <= 0 and not (seen and seen.skill),
                level = seen and seen.level, trainerCost = seen and seen.cost }
        end
    end
end

-- The NPC and zone of a recipe source for this player's faction; either may be nil.
function Leveling.SourcePlace(source)
    local own = source[UnitFactionGroup("player")]
    if own then return own[1], own[2] end
    return source.n, source.z
end

-- ===== Farming spots =====
local MAX_FARM_SPOTS = 3
local FARM_LEVELS_ABOVE = 1  -- a creature this far above the player is still worth farming

-- The best few: those in reach in the guides' order, then the easiest others.
local function PickSpots(spots)
    table.sort(spots, function(a, b)
        if a.tooHigh ~= b.tooHigh then return b.tooHigh end
        if a.tooHigh and a.min ~= b.min then return a.min < b.min end
        return a.order < b.order
    end)
    for index = #spots, MAX_FARM_SPOTS + 1, -1 do spots[index] = nil end
    return spots
end

-- The Skinning skill a creature of this level needs (WoW-Professions, WoW Forever).
local function SkinningNeeded(level)
    if level >= 20 then return level * 5 end
    return math.max(1, (level - 10) * 10)
end

-- Where this character can catch a fish: spots as below, with Fishing skills for
-- min and max. Those it can fish now come first. Nil without Fishing.
local function FishingSpots(rows)
    local skill, faction, spots = Leveling.GatheringSkills().Fishing, UnitFactionGroup("player"), {}
    if not skill then return nil end
    for order, row in ipairs(rows) do
        if not row[5] or row[5] == faction then
            spots[#spots + 1] = { zone = row[1], place = row[2], min = row[3], max = row[4], tooHigh = row[3] > skill, order = order }
        end
    end
    return { spots = PickSpots(spots), fishing = true }
end

-- Where this character can farm a cloth or leather, best first:
--   spots = up to three { zone, place, creatures, min, max, tooHigh }, any out of reach last,
--   cloth = the humanoid levels that drop it best, { lowest, highest, percent }, or nil.
-- Nil when no spot is known, or for leather without Skinning. For raw fish see FishingSpots.
function Leveling.FarmSpots(itemID)
    local data = GAM.FarmSpots
    if data.fish[itemID] then return FishingSpots(data.fish[itemID]) end
    local rows, cloth = data.spots[data.hideOf[itemID] or itemID], data.clothLevels[itemID]
    if not rows and not cloth then return nil end
    local skinning = Leveling.GatheringSkills().Skinning
    if not cloth and not skinning then return nil end
    local level, faction, spots = UnitLevel("player"), UnitFactionGroup("player"), {}
    for order, row in ipairs(rows or {}) do
        local lowest, highest, onlyFaction = row[4], row[5], row[6]
        if not onlyFaction or onlyFaction == faction then
            local tooHigh = highest > level + FARM_LEVELS_ABOVE or (not cloth and skinning < SkinningNeeded(highest))
            spots[#spots + 1] = { zone = row[1], place = row[2], creatures = row[3], min = lowest, max = highest,
                tooHigh = tooHigh, order = order }
        end
    end
    return { spots = PickSpots(spots), cloth = cloth }
end

-- Full recipe capture when a profession opens, the open window changes to another
-- one, or a recipe is learned; a skill change (every craft) only refreshes the
-- windows, which re-read live skills and professions. The
-- recipe list also updates with every craft, so it counts only while awaited.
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
for _, event in ipairs({ "TRADE_SKILL_SHOW", "TRADE_SKILL_DATA_SOURCE_CHANGED", "TRADE_SKILL_LIST_UPDATE",
    "NEW_RECIPE_LEARNED", "SKILL_LINES_CHANGED" }) do
    events:RegisterEvent(event)
end
events:SetScript("OnEvent", function(_, event)
    if event == "SKILL_LINES_CHANGED" then
        local window = GAM.UI and GAM.UI.LevelingWindow
        if window and window.IsShown and window.IsShown() then window.Refresh() end
        GAM.UI.TodayWindow.Refresh()
    elseif event ~= "TRADE_SKILL_LIST_UPDATE" or awaitingRecipes then
        QueueCapture()
    end
end)
