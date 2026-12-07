--------------------------------------------------------------------------------
-- What each priority keybind uses, and in what order.
--
-- The keys are pressed mid-pull or between pulls without looking, so the cases
-- that matter are the ones where the wrong item is easy to pick: a Fleeting
-- potion that is conjured like a Healthstone, a bought water at a higher level
-- than the mage's, a potion the character is too low to drink.
--------------------------------------------------------------------------------

local harness = dofile((debug.getinfo(1, "S").source:sub(2)
    :match("^(.*)[/\\][^/\\]+$") or ".") .. "/harness.lua")

local PCBar = harness.load()
local Priority = PCBar.Priority
local F = Priority.FLAGS

local CLASS, SUB = harness.CLASS, harness.SUB

local function pack(level, ...)
    local flags = 0
    for _, flag in ipairs({ ... }) do flags = flags + flag end
    return level * F.BITS + flags
end

local HEALTHSTONE = 5512
local DEMONIC_STONE = 224464
local POTION_OLD = 211880
local POTION_NEW = 241304
local FLEETING = 245918
local MANA_GEM = 36799
local MANA_POTION = 212241
local MAGE_BUN = 113509
local SPRING_WATER = 159
local HIGH_WATER = 260258
local BREAD = 4540
local FEAST = 222728
local FLASK = 9000

local RESTORES = {
    [HEALTHSTONE] = pack(5, F.HEALS, F.CONJURED),
    [DEMONIC_STONE] = pack(5, F.HEALS, F.CONJURED),
    [POTION_OLD] = pack(285, F.HEALS, F.POTION),
    [POTION_NEW] = pack(295, F.HEALS, F.POTION),
    [FLEETING] = pack(295, F.HEALS, F.POTION, F.CONJURED),
    [MANA_GEM] = pack(1, F.MANA, F.CONJURED),
    [MANA_POTION] = pack(85, F.MANA, F.POTION),
    [MAGE_BUN] = pack(40, F.FOOD, F.DRINK, F.CONJURED),
    [SPRING_WATER] = pack(1, F.DRINK),
    [HIGH_WATER] = pack(80, F.DRINK),
    [BREAD] = pack(1, F.FOOD),
}

local function setup(bag)
    harness.reset()
    PCBar.Restores = RESTORES
    for _, itemID in ipairs(bag) do
        harness.defineItem(itemID, { classID = CLASS.consumable, subclassID = SUB.potion })
    end
    -- Buff food and a flask are consumables the list does not know about.
    harness.defineItem(FEAST, { classID = CLASS.consumable, subclassID = SUB.food })
    harness.defineItem(FLASK, { classID = CLASS.consumable, subclassID = SUB.flask })
    harness.fillBag(0, bag)
end

local function macro(key)
    local slot = Priority.BY_KEY[key]
    return Priority.MacroText(Priority.Choose(slot, Priority:Collect()))
end

--------------------------------------------------------------------------------
-- Packing
--------------------------------------------------------------------------------

do
    local flags, level = Priority.Unpack(pack(295, F.HEALS, F.POTION, F.CONJURED))
    harness.equal("unpack: level", level, 295)
    harness.equal("unpack: flags", flags, F.HEALS + F.POTION + F.CONJURED)
end

--------------------------------------------------------------------------------
-- Healing
--------------------------------------------------------------------------------

setup({ POTION_OLD, HEALTHSTONE, POTION_NEW, FEAST })
harness.equal("heal: stone, then the higher-level potion",
    macro("heal"), "/castsequence reset=combat item:5512, item:241304")

setup({ POTION_OLD, POTION_NEW })
harness.equal("heal: no stone is a single use of the best potion",
    macro("heal"), "/use item:241304")

setup({ HEALTHSTONE })
harness.equal("heal: a stone alone", macro("heal"), "/use item:5512")

-- Fleeting potions carry the conjured flag. They are potions, not stones, and at
-- the same level they go before the potion they were made from.
setup({ FLEETING, POTION_NEW })
harness.equal("heal: a Fleeting potion is not a Healthstone",
    macro("heal"), "/use item:245918")

setup({ FLEETING, POTION_NEW, DEMONIC_STONE })
harness.equal("heal: Demonic Healthstone first, Fleeting next",
    macro("heal"), "/castsequence reset=combat item:224464, item:245918")

setup({ POTION_NEW, POTION_OLD })
harness.items[POTION_NEW].minLevel = 90
harness.equal("heal: a potion above the character's level is passed over",
    macro("heal"), "/use item:211880")

setup({ POTION_NEW, POTION_OLD })
harness.items[POTION_NEW].minLevel = 80
harness.equal("heal: a potion at exactly the character's level is used",
    macro("heal"), "/use item:" .. POTION_NEW)

-- Straight after a reload IsUsableItem can say no to everything. The harness's
-- stub always does, so every choice in this file is also the regression test
-- for the Drink button coming back empty after /reload.
setup({ HIGH_WATER })
harness.equal("drink: chosen even while IsUsableItem says no",
    macro("drink"), "/use item:" .. HIGH_WATER)

do
    setup({ HIGH_WATER, SPRING_WATER })
    harness.items[HIGH_WATER].cached = false
    harness.equal("drink: an item whose data has not arrived is not left out",
        macro("drink"), "/use item:" .. HIGH_WATER)
    harness.equal("and its data is asked for", harness.loadRequests[1], HIGH_WATER)
    harness.equal("and the update says to run again", Priority:Update(), true)

    harness.items[HIGH_WATER].cached = true
    harness.equal("once it lands, nothing is pending", Priority:Update(), false)
end

setup({ FEAST, FLASK })
harness.equal("heal: nothing is no macro", macro("heal"), nil)

--------------------------------------------------------------------------------
-- Mana
--------------------------------------------------------------------------------

setup({ MANA_POTION, MANA_GEM, POTION_NEW })
harness.equal("mana: gem, then mana potion, never a healing potion",
    macro("mana"), "/castsequence reset=combat item:36799, item:212241")

--------------------------------------------------------------------------------
-- Drink and food
--------------------------------------------------------------------------------

setup({ HIGH_WATER, SPRING_WATER, MAGE_BUN })
harness.equal("drink: mage water beats a higher-level bought water",
    macro("drink"), "/use item:113509")

setup({ SPRING_WATER, HIGH_WATER })
harness.equal("drink: without mage water, the highest level",
    macro("drink"), "/use item:260258")

setup({ SPRING_WATER, BREAD, FEAST })
harness.equal("food: never the buff food", macro("food"), "/use item:4540")
harness.equal("drink: never the food", macro("drink"), "/use item:159")

setup({ BREAD, MAGE_BUN })
harness.equal("food: a mana bun counts as food too", macro("food"), "/use item:113509")

-- Six stacks of one water is one candidate.
setup({ SPRING_WATER, SPRING_WATER, SPRING_WATER })
harness.equal("collect: one entry per item", #Priority:Collect(), 1)

--------------------------------------------------------------------------------
-- Which slots are on the bar
--------------------------------------------------------------------------------

local function activeKeys(config)
    local keys = {}
    for index, slot in ipairs(Priority.ActiveSlots(config)) do keys[index] = slot.key end
    return table.concat(keys, ",")
end

harness.equal("active: none until switched on", activeKeys({}), "")
harness.equal("active: all four, in bar order", activeKeys({ priorityButtons = true }),
    "heal,mana,drink,food")
harness.equal("active: one dropped", activeKeys({ priorityButtons = true, priorityMana = false }),
    "heal,drink,food")

--------------------------------------------------------------------------------
-- The slots and their bindings
--------------------------------------------------------------------------------

for _, slot in ipairs(Priority.SLOTS) do
    harness.check("slot " .. slot.key .. ": a binding name",
        _G["BINDING_NAME_" .. slot.command] ~= nil)
end
harness.equal("slot mana: its setting", Priority.BY_KEY.mana.configKey, "priorityMana")
harness.equal("slot heal: the command Bindings.xml lists",
    Priority.BY_KEY.heal.command, "CLICK PeaversConsumableBarHealing:LeftButton")

do
    local file = assert(io.open(harness.root() .. "/Bindings.xml"))
    local xml = file:read("*a")
    file:close()
    for _, slot in ipairs(Priority.SLOTS) do
        harness.check("Bindings.xml lists " .. slot.key,
            xml:find('name="' .. slot.command .. '"', 1, true) ~= nil)
    end
end

--------------------------------------------------------------------------------
-- The generated data, as each game loads it
--------------------------------------------------------------------------------

local function loadRestores(client)
    harness.installCommons(client)
    local addon = {}
    local chunk = assert(loadfile(harness.root() .. "/src/Data/Restores.lua"))
    chunk("PeaversConsumableBar", addon)
    return addon.Restores
end

local function has(restores, itemID, ...)
    local value = restores[itemID]
    if not value then return false end
    local flags = Priority.Unpack(value)
    for _, flag in ipairs({ ... }) do
        if flags % (flag * 2) < flag then return false end
    end
    return true
end

do
    local retail = loadRestores("retail")
    harness.check("retail: Healthstone heals, conjured", has(retail, 5512, F.HEALS, F.CONJURED))
    harness.check("retail: Healthstone is not a potion", not has(retail, 5512, F.POTION))
    harness.check("retail: Algari Healing Potion", has(retail, 211880, F.HEALS, F.POTION))
    harness.check("retail: Conjured Mana Bun is food and drink",
        has(retail, 113509, F.FOOD, F.DRINK, F.CONJURED))
    harness.check("retail: Refreshing Spring Water", has(retail, 159, F.DRINK))
    harness.check("retail: Beledar's Bounty (buff food) is left out", retail[222728] == nil)
    harness.check("retail: Algari Mana Potion", has(retail, 212241, F.MANA, F.POTION))

    local forever = loadRestores("forever")
    harness.check("forever: Major Healthstone", has(forever, 9421, F.HEALS, F.CONJURED))
    harness.check("forever: Major Healing Potion", has(forever, 13446, F.HEALS, F.POTION))
    harness.check("forever: the zone-locked Major Healing Potion is left out", forever[223913] == nil)
    harness.check("forever: the battleground draught is left out", forever[17348] == nil)
    harness.check("forever: Conjured Crystal Water", has(forever, 8079, F.DRINK, F.CONJURED))
    harness.check("forever: Nutritious (buff) food is left out", forever[20452] == nil)
end

os.exit(harness.report("priority"))
