--[[
Countdown to Ceremorphosis - code that runs on both the server and the client.

Everything here adjusts base-game stats when they load, by adding to whatever is there at that point, so other
mods that change the same stats keep their own changes. It runs on both sides so the server enforces the rules
and the client shows them (greyed-out powers, tooltips).

1. Tadpole powers and the mind shield. A full mind shield (see the MIND SHIELDS section of Ceremorphosis_Server.lua)
   gives its wearer the vanilla tag TADPOLE_POWERS_BLOCKED, which the game's tadpole powers check before they can
   be used. Of the 26 tadpole powers in the base game (the list in DB_TadpolePowers_DebugTags), every one checks
   that tag except the four tadpole reactions (Charm, Luck of the Far Realms, Psionic Backlash, Psionic
   Dominance; for a reaction, the character reacting is context.Observer) and Mind Blast, so it is added to those.

2. The githyanki items. The Psionic Ward Armour and the Silver Sword of the Astral Plane already give Psychic
   Resistance to a githyanki only (BoostConditions "Tagged('GITHYANKI', context.Source)"). The rest of the Ring of
   Mind Shielding's effects are added to the same passives, under that same githyanki-only condition.

3. Fiendish Resilience. While a warlock's Psychic Resistance is stripped (CERE_STATUS_SHIELD_BROKEN), they can't
   set their resilience to Psychic again. (Thought Shield's side of this is in CERE_Passives.txt.)

4. Tooltips. An extra line on the affected passives and statuses explains what they do to ceremorphosis.
--]]

-- Conditions to add: { stat, field, check, marker }. Skipped if the field already mentions the marker.
local CERE_CONDITION_PATCHES = {
    { stat = "Interrupt_TAD_Charm",                field = "Conditions",            check = "not Tagged('TADPOLE_POWERS_BLOCKED', context.Observer)", marker = "TADPOLE_POWERS_BLOCKED" },
    { stat = "Interrupt_TAD_LuckOfTheFarRealms",   field = "Conditions",            check = "not Tagged('TADPOLE_POWERS_BLOCKED', context.Observer)", marker = "TADPOLE_POWERS_BLOCKED" },
    { stat = "Interrupt_TAD_PsionicBacklash",      field = "Conditions",            check = "not Tagged('TADPOLE_POWERS_BLOCKED', context.Observer)", marker = "TADPOLE_POWERS_BLOCKED" },
    { stat = "Interrupt_TAD_PsionicDominance",     field = "Conditions",            check = "not Tagged('TADPOLE_POWERS_BLOCKED', context.Observer)", marker = "TADPOLE_POWERS_BLOCKED" },
    { stat = "Zone_TAD_MindBlast",                 field = "RequirementConditions", check = "not Tagged('TADPOLE_POWERS_BLOCKED')",                   marker = "TADPOLE_POWERS_BLOCKED" },
    { stat = "Target_Fiendish_Resilience_Psychic", field = "RequirementConditions", check = "not HasStatus('CERE_STATUS_SHIELD_BROKEN')",             marker = "CERE_STATUS_SHIELD_BROKEN" },
}

-- The Ring of Mind Shielding's effects other than Psychic Resistance, which these items already give.
local CERE_MIND_SHIELD_BOOSTS = {
    "StatusImmunity(SG_Charmed)",
    "StatusImmunity(SG_Frightened)",
    "Tag(TADPOLE_POWERS_BLOCKED)",
    "RollBonus(RawAbility,-99,Wisdom)",
    "IF(IsAbilityChecked(Ability.Wisdom)):MaximumRollResult(RawAbility,1)",
}
local CERE_GITHYANKI_SHIELD_PASSIVES = {
    "MAG_Githborn_MagicEating_HalfPlate_Passive", -- Psionic Ward Armour
    "MAG_Legendary_PsionicResistance_Passive",    -- Silver Sword of the Astral Plane
}

-- Extra tooltip lines: stat -> localisation handle (Ceremorphosis_English.loca.xml). Only set where there is none already.
local CERE_EXTRA_DESCRIPTIONS = {
    MAG_Githborn_MagicEating_HalfPlate_Passive = "hd05ef4ea49764b5786b274714fb335d26f7e",
    MAG_Legendary_PsionicResistance_Passive    = "hd05ef4ea49764b5786b274714fb335d26f7e",
    Thought_Shield_Psychic_Resistance          = "hbdac0e7b872241c9acee1e33457f463c106d",
    FIENDISH_RESILIENCE_PSYCHIC                = "hbdac0e7b872241c9acee1e33457f463c106d",
    POTION_OF_RESISTANCE_PSYCHIC               = "hb77d13ca125b426fad52b94711b52ea17bg4",
}

local function CERE_Try(what, fn)
    local ok, err = pcall(fn)
    if not ok then
        print("[Countdown to Ceremorphosis] Could not " .. what .. ": " .. tostring(err))
    end
end

local function CERE_Trim(text)
    if type(text) ~= "string" then return "" end
    local trimmed = text:gsub("^%s+", ""):gsub("[%s;]+$", "")
    return trimmed
end

Ext.Events.StatsLoaded:Subscribe(function()
    for _, patch in ipairs(CERE_CONDITION_PATCHES) do
        CERE_Try("add a condition to " .. patch.stat, function()
            local stat = Ext.Stats.Get(patch.stat)
            if stat == nil then return end
            local current = CERE_Trim(stat[patch.field])
            if string.find(current, patch.marker, 1, true) then return end
            if current == "" then
                stat[patch.field] = patch.check
            else
                stat[patch.field] = "(" .. current .. ") and " .. patch.check
            end
        end)
    end

    for _, name in ipairs(CERE_GITHYANKI_SHIELD_PASSIVES) do
        CERE_Try("add the mind shield to " .. name, function()
            local stat = Ext.Stats.Get(name)
            if stat == nil then return end
            -- Only where the passive is still limited to githyanki, as in the base game.
            local conditions = stat.BoostConditions
            if type(conditions) ~= "string" or not string.find(conditions, "GITHYANKI", 1, true) then
                print("[Countdown to Ceremorphosis] " .. name .. " is no longer githyanki-only; leaving it unchanged.")
                return
            end
            local boosts = CERE_Trim(stat.Boosts)
            for _, boost in ipairs(CERE_MIND_SHIELD_BOOSTS) do
                if not string.find(boosts, boost, 1, true) then
                    if boosts == "" then boosts = boost else boosts = boosts .. ";" .. boost end
                end
            end
            stat.Boosts = boosts
        end)
    end

    for name, handle in pairs(CERE_EXTRA_DESCRIPTIONS) do
        CERE_Try("add a tooltip line to " .. name, function()
            local stat = Ext.Stats.Get(name)
            if stat == nil then return end
            local current = stat.ExtraDescription
            if current == nil or current == "" then
                stat.ExtraDescription = handle
            end
        end)
    end
end)
