--[[
Countdown to Ceremorphosis - server script.

Original mod issues that were fixed in an earlier pass (kept here for history):
  1. Origin characters who are in the party appear in both the player and origin databases, causing their disease to progress twice per long rest.
  2. Characters outside the active party were not always progressed because the script relied on a global day counter and did not track per-character progression.
  3. The cure stasis status (CERE_STATUS_CURE_STASIS) was never removed and thus characters would never resume progression after a long rest.
  4. Several functions referenced an undefined variable `character` instead of the function arguments.
  5. The script incremented the `CERE_DAY` variable using a non-namespaced `GetVarInteger` which could cause errors.

How the disease works in this version:
  * Every infected character has their OWN day counter (PersistentVars.CERE_CHAR_DAY). It only advances
    on long rests taken while that character is travelling with you (in DB_Players or DB_PartOfTheTeam).
    A character who has never been with you (e.g. an unrecruited Minthara) is not infected by this mod
    at all; when they join they start at Day 1. A companion who leaves keeps their day, frozen, and
    resumes from it if they come back. Dead characters are frozen too until revived.
  * The "Ceremorphosis Progression" status (CERE_STATUS_STACKS) shows how many days the character has
    been infected (PersistentVars.CERE_CHAR_INFECTED + 1, so a fresh infection shows 1). That count is
    separate from the day of progression above and has no effect on the disease: it rises by exactly
    one every long rest they spend with you alive, even while "Progression Start" is still waiting for
    the Dream Visitor, and isn't slowed by mind shields or sped up by Symptoms Worsened. The status is
    set to exactly that number every time their state is checked: on every long rest, on every level
    load, and whenever someone joins or leaves the team. If it ever drifts, the next check puts it right.
  * Stage 1 (infection) grants disadvantage on Intelligence and Wisdom saving throws. Stages 2-7 use an
    escalating standard penalty plus, for stages 2-5, a randomised "wildcard" penalty to one additional
    ability score that is never one already hit by that stage's standard penalty. The wildcard is
    rerolled only when a character reaches a new stage. See CERE_Status.txt for the exact numbers.
  * Using tadpole powers (in combat, as reactions, or via illithid dialogue options) gives stacks of
    Symptoms Worsened (CERE_STATUS_TEMP_STACKS), as before. The script also counts how many of those
    stacks each character gains between long rests. At the long rest, every full set of
    "Worsened Symptoms Per Extra Day" (MCM) costs that character one extra day of progression on top
    of the normal one, and the count goes back to zero. This replaces both the old "Penalty to Abilities"
    setting and the "Overuse Punishment" system.
  * Dialogue use of tadpole powers is detected through two vanilla flags - see the comment above
    CERE_TADPOLE_DIALOG_FLAGS.
  * "Progression Start" (MCM) can hold the disease back until the Dream Visitor has visited once or
    twice. Until then, long rests don't add the normal day (everyone stays on Day 1 / Infection),
    but extra days from Symptoms Worsened still apply. The days-infected count keeps rising either
    way. See the DREAM VISITOR section below.
  * Psychic Resistance from certain sources shields the mind and slows the disease - the Ring of Mind
    Shielding, the two githyanki items, the warlocks' Thought Shield and Fiendish Resilience, and the
    Elixir of Psychic Resistance, plus Minsc's own protection from Boo. See the MIND SHIELDS section
    below. Because of the slowed progression, a character's day counter can be a fraction (e.g. 4.5 or
    4.25); everything shown to the player uses the whole part.
  * Suppressing symptoms (eating a tadpole, the Astral Prism, an Absorb Intellect kill) cancels or halves
    the penalties of the character's current stage and wildcard, and nothing more. See the SYMPTOM
    SUPPRESSION section below.
--]]

pcall(function() math.randomseed(Ext.Utils.MonotonicTime()) end)

local CERE_TADPOLE_TAG = "1eec74e8-3673-4500-abec-57b7ed8469ed"
local CERE_ELDER_BRAIN = "f0747a7b-1ed8-479a-bf44-a809de84364e"
local CERE_SECONDS_PER_TURN = 6.0 -- Osi.ApplyStatus durations are in seconds; one turn is 6 seconds.

-- Osiris hands the same character to Lua in different spellings depending on where it
-- comes from (e.g. "S_Player_ShadowHeart_3ed74f06-..." from a database row, or just the
-- bare GUID). Everything this script stores is keyed by the bare 36-character GUID so the
-- same character always lands in the same slot.
local function guid(value)
    if type(value) ~= "string" then return value end
    if #value > 36 then
        return string.sub(value, -36)
    end
    return value
end

-- ################################################################################
-- ################################ PERSISTENT STATE #############################
-- ################################################################################
-- PersistentVars is replaced with the save's own copy when a save loads, which can be
-- missing tables an older version of the mod didn't have. Every listener calls this
-- first so those tables always exist.

local function CERE_EnsureState()
    if PersistentVars == nil then PersistentVars = {} end
    local pv = PersistentVars
    pv.CERE_CHAR_DAY = pv.CERE_CHAR_DAY or {}             -- key -> days of progression (0 = Day 1)
    pv.CERE_CHAR_INFECTED = pv.CERE_CHAR_INFECTED or {}   -- key -> long rests spent infected (0 = first day); display only
    pv.CERE_WORSENED_COUNT = pv.CERE_WORSENED_COUNT or {} -- key -> Symptoms Worsened stacks gained since the last long rest
    pv.CERE_ACTIVE_RANDOM = pv.CERE_ACTIVE_RANDOM or {}   -- key -> wildcard penalty status currently assigned
    pv.CERE_SCHEMA = pv.CERE_SCHEMA or 1
    pv.CERE_REST_COUNT = pv.CERE_REST_COUNT or 0          -- long rests taken since this version was installed
    pv.CERE_DREAM_VISITS = pv.CERE_DREAM_VISITS or {}     -- visit id -> long rest number it belongs to
    pv.CERE_USED_TODAY = pv.CERE_USED_TODAY or {}         -- key -> true once they've drawn on the tadpole since the last long rest
    pv.CERE_SHIELD_BROKEN = pv.CERE_SHIELD_BROKEN or {}   -- key -> true while their Psychic Resistance is stripped (until long rest)
    pv.CERE_RESTORE_FIEND = pv.CERE_RESTORE_FIEND or {}   -- key -> true if Fiendish Resilience: Psychic must be given back at long rest
    pv.CERE_ELIXIR_AT_REST = pv.CERE_ELIXIR_AT_REST or {} -- key -> true if the Elixir of Psychic Resistance was active when the rest began
    pv.CERE_ELIXIR_CREDITS = pv.CERE_ELIXIR_CREDITS or {} -- key -> long rests the elixirs they've drunk will still skip
    pv.CERE_ELIXIR_SKIPPED = pv.CERE_ELIXIR_SKIPPED or {} -- key -> true if their last long rest was one of those skipped rests
    pv.CERE_ABSORB_OWNER = pv.CERE_ABSORB_OWNER or {}     -- key of a creature under Absorb Intellect -> who cast it on them
    -- Legacy (version 1) data, only read once by CERE_MigrateIfNeeded below.
    pv.CERE_GLOBAL_DAY = pv.CERE_GLOBAL_DAY or 0
    pv.CERE_OFFSET_DAYS = pv.CERE_OFFSET_DAYS or {}
end
CERE_EnsureState()

-- ################################################################################
-- ################################### DEBUG TOGGLE ###############################
-- ################################################################################
-- Flip to true to print "[CERE_DEBUG]" lines to the Script Extender console/log.
local CERE_DEBUG = false
local function CERE_Debug(msg)
    if CERE_DEBUG then
        print("[CERE_DEBUG] " .. msg)
    end
end

-- Dialogue use of tadpole powers is detected through TWO vanilla flags, because each has a
-- different weakness. The game's own decompiled Osiris rules (GLO_Tadpole.txt) show why:
--
-- 1) GLO_Tadpoled_UsedToday1 / GLO_Tadpoled_UsedToday2 are set directly ON the character who
--    used the option, with a real speaker and dialog instance. They identify WHO used the power,
--    but each only fires once per long rest per character (Osiris doesn't refire FlagSet on a flag
--    that's already set, and the game clears both on a full rest). We don't force-clear them -
--    they're vanilla state also used for corruption tracking and NPC reflection dialogue.
--
-- 2) GLO_Tadpoled_PartyUsed is set as a side effect of #1, always with a NULL speaker, so on its
--    own it can't identify anyone. As a fallback, we check which party member the game reports as
--    currently in a dialog (ServerCharacter.InDialog) and credit them. This is how a much older
--    version of the mod worked; on its own it only ever fired once per save, because vanilla
--    never clears this flag.
--
-- Both flags usually fire for the very same use the first time, so a dialogue credit within two
-- seconds of the previous one for the same character is ignored (CERE_CreditDialogUse).
local CERE_TADPOLE_DIALOG_FLAGS = {
    ["GLO_Tadpoled_UsedToday1_36d218ea-3eab-481f-fdaa-4ee185e76c25"] = true,
    ["GLO_Tadpoled_UsedToday2_b9d51e70-8963-e27f-a1fe-db5b9cfb3b1d"] = true,
}
local CERE_TADPOLED_PARTY_USED_FLAG = "GLO_Tadpoled_PartyUsed_1f4048fa-8793-4a61-9f18-cc660b68601b"

-- ################################################################################
-- ############################### SAFE OSIRIS HELPERS ############################
-- ################################################################################
-- Wrapped in pcall so a character who is not currently loaded/streamed in never
-- throws an error and interrupts the rest of a listener.

local function safe_hasPassive(uuid, passive)
    local ok, res = pcall(Osi.HasPassive, uuid, passive)
    return ok and res == 1
end
local function safe_hasTag(uuid, tag)
    local ok, res = pcall(Osi.IsTagged, uuid, tag)
    return ok and res == 1
end
local function safe_hasStatus(uuid, status)
    local ok, res = pcall(Osi.HasActiveStatus, uuid, status)
    return ok and res == 1
end
local function safe_removeStatus(uuid, status)
    pcall(Osi.RemoveStatus, uuid, status)
end
local function safe_applyStatus(uuid, status, duration)
    pcall(Osi.ApplyStatus, uuid, status, duration or -1, 1)
end
local function safe_setVarInt(uuid, varName, value)
    pcall(Osi.SetVarInteger, uuid, varName, value)
end
local function safe_isDead(uuid)
    local ok, res = pcall(Osi.IsDead, uuid)
    return ok and res == 1
end
local function safe_getStatusTurns(uuid, status)
    local ok, res = pcall(Osi.GetStatusTurns, uuid, status)
    if ok and type(res) == "number" then return res end
    return nil
end
local function db_rows(dbName)
    local ok, rows = pcall(function() return Osi[dbName]:Get(nil) end)
    if ok and type(rows) == "table" then return rows end
    return {}
end
local function now_ms()
    local ok, t = pcall(Ext.Utils.MonotonicTime)
    if ok and type(t) == "number" then return t end
    return 0
end

-- ################################################################################
-- ################################ DREAM VISITOR ##################################
-- ################################################################################
-- The game calls the Dream Visitor "Daisy". Each of their visits is a camp-night dream with
-- its own global NIGHT_ flag, set the morning after the dream (decompiled Osiris:
-- GLO_DaisyDreams_PostEA.txt, Act1a_Camp.txt, Shared GLO_CampNights.txt):
--   NIGHT_DaisyDream1            - first dream, the introduction (Act 1)
--   NIGHT_DaisyMissionStatement  - urges you to use the tadpole (Act 1). The game cancels this
--                                  dream if you enter the Astral Prism first, where you meet the
--                                  Dream Visitor in person instead - so that counts as a visit too.
--   NIGHT_DaisyCourseCorrection, NIGHT_DaisyStelmane, NIGHT_DaisyAcknowledgement - later acts.
-- Rather than tie "first" and "second" to particular dreams, we count visits: the first visit
-- recorded is visit 1, the next is visit 2, whichever dreams they turn out to be.
--
-- Each visit is stored with the number of the long rest it belongs to (CERE_REST_COUNT is
-- raised by one at the start of every long rest we process):
--   * The dream dialogue itself plays during the sleep, before that rest's LongRestFinished
--     (GLO_Camp.txt: sleep moments -> PROC_Camp_SleepUntilMorning -> RequestLongRestFinish), so
--     catching it with DialogStarted ties the visit to the rest in progress (count + 1).
--   * As a fallback (and for saves where the visits happened before this version was installed)
--     the NIGHT_ flags are checked on every level load and long rest. A flag that is already set
--     belongs to an earlier rest (the current count).
-- A long rest only adds the normal day once the required visit belongs to an EARLIER rest, so
-- the night of the dream itself doesn't count and the following long rest is the first one that
-- advances the disease.
local CERE_DREAM_VISITS = {
    { id = "Dream1",
      flags = { "NIGHT_DaisyDream1_52669b07-9584-4c9d-8219-49679811fd4f" },
      dialogs = { "ec38f422-7e38-142d-d342-f703619d0cf8" } },          -- CAMP_DaisyIntro_AvD
    { id = "MissionStatement",
      flags = { "NIGHT_DaisyMissionStatement_287c7434-5031-46f2-9b7b-4999a2349081" },
      dialogs = { "5a65da2b-7a95-7c52-df19-eba5b4946f72" } },          -- CAMP_DaisyMissionStatement_AvD
    { id = "AstralPrism",
      flags = { "CRE_PartyProgress_EnteredAstralPlane_9eadff68-8e63-49a6-83ea-418816503a8f" },
      dialogs = {} },
    { id = "CourseCorrection",
      flags = { "NIGHT_DaisyCourseCorrection_6c56a05e-ad97-4100-9969-e10cd35c8860" },
      dialogs = { "ab34160d-e291-d961-9488-811fa68f2101" } },          -- CAMP_DaisyCourseCorrection_AvD
    { id = "Stelmane",
      flags = { "NIGHT_DaisyStelmane_7d379735-d643-40a3-aabb-7a180f792817" },
      dialogs = { "01ac98d2-b839-61ba-1d4c-f40cde0bc6f4" } },          -- CAMP_DaisyStelmane_AvD
    { id = "Acknowledgement",
      flags = { "NIGHT_DaisyAcknowledgement_4965d83f-4b23-4ddf-8dfb-b7df21b2b8f6" },
      dialogs = { "58e20a32-e432-1c93-9c75-97bebafc8b1b" } },          -- CAMP_DaisyAcknowledgement_AvD_ROM
}

-- dialog GUID -> visit id, for the DialogStarted listener
local CERE_DREAM_VISIT_BY_DIALOG = {}
for _, visit in ipairs(CERE_DREAM_VISITS) do
    for _, dialogGuid in ipairs(visit.dialogs) do
        CERE_DREAM_VISIT_BY_DIALOG[dialogGuid] = visit.id
    end
end

local CERE_NULL_GUID = "NULL_00000000-0000-0000-0000-000000000000"

-- True if a global flag is set, checked both directly and through the story's own
-- DB_GlobalFlag cache (camp nights are set with PROC_GlobalSetFlagAndCache).
local function CERE_GlobalFlagIsSet(flag)
    local ok, res = pcall(Osi.GetFlag, flag, CERE_NULL_GUID)
    if ok and res == 1 then return true end
    local ok2, rows = pcall(function() return Osi.DB_GlobalFlag:Get(flag) end)
    return ok2 and type(rows) == "table" and #rows > 0
end

local function CERE_RecordDreamVisit(visitId, restNumber, how)
    if PersistentVars.CERE_DREAM_VISITS[visitId] ~= nil then return end
    PersistentVars.CERE_DREAM_VISITS[visitId] = restNumber
    CERE_Debug("Dream Visitor visit '" .. visitId .. "' recorded for long rest #" .. tostring(restNumber) .. " (" .. how .. ")")
end

-- Records any visit whose flag is already set but that we haven't seen yet.
local function CERE_PollDreamVisits()
    for _, visit in ipairs(CERE_DREAM_VISITS) do
        if PersistentVars.CERE_DREAM_VISITS[visit.id] == nil then
            for _, flag in ipairs(visit.flags) do
                if CERE_GlobalFlagIsSet(flag) then
                    CERE_RecordDreamVisit(visit.id, PersistentVars.CERE_REST_COUNT, "flag already set")
                    break
                end
            end
        end
    end
end

-- How many Dream Visitor visits the "Progression Start" setting waits for (0 = none).
local function CERE_RequiredDreamVisits()
    local mode = MCM.Get("progression_start")
    if mode == "After the First Dream Visit" then return 1 end
    if mode == "After the Second Dream Visit" then return 2 end
    return 0
end

-- Should long rest number restNumber add the normal day of progression?
local function CERE_ProgressionHasStarted(restNumber)
    local required = CERE_RequiredDreamVisits()
    if required == 0 then return true end
    local rests = {}
    for _, r in pairs(PersistentVars.CERE_DREAM_VISITS) do
        rests[#rests + 1] = r
    end
    if #rests < required then return false end
    table.sort(rests)
    return rests[required] < restNumber
end

-- ################################################################################
-- ######################## CURE ATTEMPTS / SYMPTOM SUPPRESSION ###################
-- ################################################################################

local function CERE_LUA_CureAttempted(character, status)
    -- When a cure is attempted, apply either a stasis or cure-attempted status depending on the origin of the attempt.
    if Osi.HasActiveStatus(character, "CERE_STATUS_CURE_ATTEMPTED") == 0 then
        if status == "CRE_ASTRALPRISON_GRAVITY" then
            if MCM.Get("cures_enable") == true then
                Osi.ApplyStatus(character, "CERE_STATUS_CURE_STASIS", -1, 1)
            end
        else
            if MCM.Get("cures_enable") == true then
                Osi.ApplyStatus(character, "CERE_STATUS_CURE_ATTEMPTED", -1, 1)
            end
        end
    end
end

-- ################################################################################
-- ######################## RANDOM "WILDCARD" STAGE PENALTY #######################
-- ################################################################################
-- Pools of eligible abilities for the random wildcard penalty at each stage,
-- keyed by the magnitude applied at that stage. Each pool already excludes the
-- abilities that stage's standard Boosts hit directly (see CERE_Status.txt).
local CERE_RANDOM_POOLS = {
    [2] = {"STR", "DEX", "CON", "CHA"},        -- Stage 2 (Day_2): standard hits INT/WIS
    [3] = {"STR", "DEX", "INT", "WIS", "CHA"}, -- Stage 3 (Day_3): standard hits CON
    [4] = {"STR", "DEX", "CHA"},               -- Stage 4 (Day_4): standard hits INT/WIS/CON
    [6] = {"STR", "DEX", "CHA"},               -- Stage 5 (Day_5): standard hits CON/INT/WIS
}

-- Which magnitude (if any) applies a random wildcard penalty at each stage number (1-7).
-- Every stage that has one uses a different magnitude, so the magnitude at the end of a
-- stored status name also tells us which stage it was rolled for.
local CERE_RANDOM_MAGNITUDE_BY_STAGE = {
    [2] = 2,
    [3] = 3,
    [4] = 4,
    [5] = 6,
    -- Stages 1, 6 and 7 have no wildcard component.
}

-- Makes sure the character carries the right wildcard penalty for their stage. If they
-- already have one rolled for this same stage, it is kept (and re-applied if missing);
-- a new one is only rolled when they have reached a different stage.
local function CERE_ApplyRandomPenalty(uuid, stageNum)
    local key = guid(uuid)
    local previous = PersistentVars.CERE_ACTIVE_RANDOM[key]
    local magnitude = CERE_RANDOM_MAGNITUDE_BY_STAGE[stageNum]

    if magnitude == nil then
        if previous ~= nil then
            safe_removeStatus(uuid, previous)
            PersistentVars.CERE_ACTIVE_RANDOM[key] = nil
        end
        return
    end

    local suffix = "_" .. magnitude
    if previous ~= nil and string.sub(previous, -#suffix) == suffix then
        if not safe_hasStatus(uuid, previous) then
            safe_applyStatus(uuid, previous, -1)
        end
        return
    end

    if previous ~= nil then
        safe_removeStatus(uuid, previous)
    end
    local pool = CERE_RANDOM_POOLS[magnitude]
    local pick = pool[math.random(#pool)]
    local newStatus = "CERE_RANDOM_" .. pick .. "_" .. magnitude
    safe_applyStatus(uuid, newStatus, -1)
    PersistentVars.CERE_ACTIVE_RANDOM[key] = newStatus
end

-- ################################################################################
-- ############################# STAGE / PROGRESSION CORE ##########################
-- ################################################################################

local CERE_DAY_STATUSES = {
    "CERE_STATUS_DAY_1", "CERE_STATUS_DAY_2", "CERE_STATUS_DAY_3", "CERE_STATUS_DAY_4",
    "CERE_STATUS_DAY_5", "CERE_STATUS_DAY_6", "CERE_STATUS_DAY_7",
}

local function CERE_ComputeStage(effectiveDay, stage1, stage2, stage3, stage4, stage5, stage6)
    if effectiveDay >= stage6 then return 7
    elseif effectiveDay >= stage5 then return 6
    elseif effectiveDay >= stage4 then return 5
    elseif effectiveDay >= stage3 then return 4
    elseif effectiveDay >= stage2 then return 3
    elseif effectiveDay >= stage1 then return 2
    else return 1 end
end

-- Ensures exactly one Day_X status is active on the character, removing every
-- other Day_X status.
local function CERE_SetStage(uuid, stageNum)
    for i, statusName in ipairs(CERE_DAY_STATUSES) do
        if i == stageNum then
            if not safe_hasStatus(uuid, statusName) then
                safe_applyStatus(uuid, statusName, -1)
            end
        else
            if safe_hasStatus(uuid, statusName) then
                safe_removeStatus(uuid, statusName)
            end
        end
    end
end

-- How many long rests a character has spent infected while with you (0 = their first day).
-- This is only shown to the player; it never affects the disease. Unlike their day of
-- progression it isn't held back by "Progression Start", slowed by mind shields or sped up
-- by Symptoms Worsened. Saves from before this count existed start it from what the old
-- count showed - for a main character, at least the long rests the mod has seen.
local function CERE_InfectedDays(key, isAvatar)
    local days = PersistentVars.CERE_CHAR_INFECTED[key]
    if days == nil then
        days = math.max(0, math.floor(PersistentVars.CERE_CHAR_DAY[key] or 0))
        if isAvatar then
            days = math.max(days, PersistentVars.CERE_REST_COUNT or 0)
        end
        PersistentVars.CERE_CHAR_INFECTED[key] = days
    end
    return days
end

-- Sets the "Ceremorphosis Progression" count (CERE_STATUS_STACKS) to exactly the number
-- of days the character has been infected. The status stacks by adding duration (StackType
-- "Additive"), so its remaining turns ARE the number shown. If it's too low we add the
-- difference; if it's too high (or can't be read) we remove it and re-apply it with the
-- exact value.
local function CERE_SyncStacks(uuid, infectedDays)
    local target = math.max(1, math.floor(infectedDays) + 1)

    if not safe_hasStatus(uuid, "CERE_STATUS_STACKS") then
        safe_applyStatus(uuid, "CERE_STATUS_STACKS", target * CERE_SECONDS_PER_TURN)
        return
    end

    local current = safe_getStatusTurns(uuid, "CERE_STATUS_STACKS")
    if current ~= nil and (current == target or current == target * CERE_SECONDS_PER_TURN) then
        return
    end
    if current ~= nil and current >= 0 and current < target then
        safe_applyStatus(uuid, "CERE_STATUS_STACKS", (target - current) * CERE_SECONDS_PER_TURN)
        return
    end

    CERE_Debug("Rebuilding Ceremorphosis Progression for " .. tostring(uuid) .. ": shows " .. tostring(current) .. ", should be " .. tostring(target))
    safe_removeStatus(uuid, "CERE_STATUS_STACKS")
    Ext.Timer.WaitFor(100, function()
        if not safe_hasStatus(uuid, "CERE_STATUS_STACKS") then
            safe_applyStatus(uuid, "CERE_STATUS_STACKS", target * CERE_SECONDS_PER_TURN)
        end
    end)
end

-- Stack syncs are deferred slightly and merged per character, so two checks in the same
-- moment (e.g. a level load and a party change) can't both add the same difference.
local CERE_PendingStackSync = {}
local function CERE_RequestStackSync(uuid)
    local key = guid(uuid)
    if CERE_PendingStackSync[key] then return end
    CERE_PendingStackSync[key] = true
    Ext.Timer.WaitFor(250, function()
        CERE_PendingStackSync[key] = nil
        CERE_EnsureState()
        local days = PersistentVars.CERE_CHAR_INFECTED[key]
        if days ~= nil then
            CERE_SyncStacks(uuid, days)
        end
    end)
end

-- ################################################################################
-- ############################## SYMPTOM SUPPRESSION #############################
-- ################################################################################
-- Eating a tadpole (if "Tadpoles Suppress Symptoms" is on), the Astral Prism's protection and
-- killing an Absorb Intellect victim suppress the disease's symptoms until the next long rest
-- (or short rest, per "How long are symptoms suppressed?"). One of three visible statuses marks
-- it, per "How well are symptoms suppressed?":
--   CERE_STATUS_SYMPTOMS_SUPPRESSED           - Full: the current stage's ability penalties are
--                                               cancelled, and so is Infection's disadvantage on
--                                               Intelligence and Wisdom saving throws.
--   CERE_STATUS_SYMPTOMS_SUPPRESSED_HALF_UP   - Partial Up: each ability penalty is halved, rounded up.
--   CERE_STATUS_SYMPTOMS_SUPPRESSED_HALF_DOWN - Partial Down: each ability penalty is halved, rounded down.
-- The bonus that offsets the penalties is worked out here from the stage and wildcard penalty the
-- character actually has, one status per ability (CERE_SUPPRESS_STR ... CERE_SUPPRESS_CHA, whose
-- bonus is their duration in turns), plus CERE_SUPPRESS_SAVES for Infection. It never gives more
-- than the penalty it offsets. Symptoms Worsened are not suppressed.
local CERE_SUPPRESSION_FULL = "CERE_STATUS_SYMPTOMS_SUPPRESSED"
local CERE_SUPPRESSION_HALF_UP = "CERE_STATUS_SYMPTOMS_SUPPRESSED_HALF_UP"
local CERE_SUPPRESSION_HALF_DOWN = "CERE_STATUS_SYMPTOMS_SUPPRESSED_HALF_DOWN"
local CERE_SUPPRESSION_STATUSES = { CERE_SUPPRESSION_FULL, CERE_SUPPRESSION_HALF_UP, CERE_SUPPRESSION_HALF_DOWN }
local CERE_IS_SUPPRESSION_STATUS = {
    [CERE_SUPPRESSION_FULL] = true, [CERE_SUPPRESSION_HALF_UP] = true, [CERE_SUPPRESSION_HALF_DOWN] = true,
}
-- Versions before this one gave +1 to every ability per point of Ceremorphosis Progression instead.
local CERE_LEGACY_SUPPRESSION_BUFF = "CERE_STATUS_SYMPTOMS_SUPPRESSED_BUFF"
local CERE_SUPPRESS_SAVES = "CERE_SUPPRESS_SAVES"
local CERE_ABILITIES = { "STR", "DEX", "CON", "INT", "WIS", "CHA" }

-- Each stage's standard ability penalties (must match the Day_X statuses in CERE_Status.txt).
local CERE_STAGE_PENALTIES = {
    [1] = {},
    [2] = { INT = 1, WIS = 1 },
    [3] = { CON = 2 },
    [4] = { INT = 3, WIS = 3, CON = 3 },
    [5] = { CON = 5, INT = 5, WIS = 5 },
    [6] = { INT = 6, WIS = 6, CHA = 6 },
    [7] = { INT = 7, WIS = 7, CON = 7 },
}

-- The character's current stage (nil if none) and their total penalty per ability.
local function CERE_CurrentPenalties(uuid)
    local stage = nil
    for i, statusName in ipairs(CERE_DAY_STATUSES) do
        if safe_hasStatus(uuid, statusName) then
            stage = i
            break
        end
    end
    local totals = {}
    if stage ~= nil then
        for ability, amount in pairs(CERE_STAGE_PENALTIES[stage]) do
            totals[ability] = (totals[ability] or 0) + amount
        end
    end
    local wildcard = PersistentVars.CERE_ACTIVE_RANDOM[guid(uuid)]
    if wildcard ~= nil and safe_hasStatus(uuid, wildcard) then
        local ability, amount = string.match(wildcard, "^CERE_RANDOM_(%u+)_(%d+)$")
        if ability ~= nil then
            totals[ability] = (totals[ability] or 0) + tonumber(amount)
        end
    end
    return stage, totals
end

local function CERE_ActiveSuppression(uuid)
    for _, statusName in ipairs(CERE_SUPPRESSION_STATUSES) do
        if safe_hasStatus(uuid, statusName) then return statusName end
    end
    return nil
end

-- Gives the character a status whose duration is exactly the given number of turns (0 removes it).
-- A different existing duration is removed first and the new one applied a moment later.
local function CERE_SetTurnsStatus(uuid, statusName, turns)
    local has = safe_hasStatus(uuid, statusName)
    if turns <= 0 then
        if has then safe_removeStatus(uuid, statusName) end
        return
    end
    if not has then
        safe_applyStatus(uuid, statusName, turns * CERE_SECONDS_PER_TURN)
        return
    end
    local current = safe_getStatusTurns(uuid, statusName)
    if current == turns then return end
    safe_removeStatus(uuid, statusName)
    Ext.Timer.WaitFor(100, function()
        if not safe_hasStatus(uuid, statusName) then
            safe_applyStatus(uuid, statusName, turns * CERE_SECONDS_PER_TURN)
        end
    end)
end

local function CERE_RemoveSuppressionBuffs(uuid)
    for _, ability in ipairs(CERE_ABILITIES) do
        if safe_hasStatus(uuid, "CERE_SUPPRESS_" .. ability) then
            safe_removeStatus(uuid, "CERE_SUPPRESS_" .. ability)
        end
    end
    if safe_hasStatus(uuid, CERE_SUPPRESS_SAVES) then
        safe_removeStatus(uuid, CERE_SUPPRESS_SAVES)
    end
    if safe_hasStatus(uuid, CERE_LEGACY_SUPPRESSION_BUFF) then
        safe_removeStatus(uuid, CERE_LEGACY_SUPPRESSION_BUFF)
    end
end

-- Brings the offsetting bonuses in line with the character's suppression and current penalties.
local function CERE_RefreshSuppressionBuffs(uuid)
    local suppression = CERE_ActiveSuppression(uuid)
    if suppression == nil then
        CERE_RemoveSuppressionBuffs(uuid)
        return
    end
    if safe_hasStatus(uuid, CERE_LEGACY_SUPPRESSION_BUFF) then
        safe_removeStatus(uuid, CERE_LEGACY_SUPPRESSION_BUFF)
    end
    local stage, totals = CERE_CurrentPenalties(uuid)
    for _, ability in ipairs(CERE_ABILITIES) do
        local penalty = totals[ability] or 0
        local bonus = penalty
        if suppression == CERE_SUPPRESSION_HALF_UP then
            bonus = math.ceil(penalty / 2)
        elseif suppression == CERE_SUPPRESSION_HALF_DOWN then
            bonus = math.floor(penalty / 2)
        end
        CERE_SetTurnsStatus(uuid, "CERE_SUPPRESS_" .. ability, bonus)
    end
    if suppression == CERE_SUPPRESSION_FULL and stage == 1 then
        if not safe_hasStatus(uuid, CERE_SUPPRESS_SAVES) then
            safe_applyStatus(uuid, CERE_SUPPRESS_SAVES, -1)
        end
    elseif safe_hasStatus(uuid, CERE_SUPPRESS_SAVES) then
        safe_removeStatus(uuid, CERE_SUPPRESS_SAVES)
    end
end

-- Refreshes are deferred slightly and merged per character, so the statuses they read have settled.
local CERE_PendingSuppressionRefresh = {}
local function CERE_RequestSuppressionRefresh(uuid)
    local key = guid(uuid)
    if CERE_PendingSuppressionRefresh[key] then return end
    CERE_PendingSuppressionRefresh[key] = true
    Ext.Timer.WaitFor(300, function()
        CERE_PendingSuppressionRefresh[key] = nil
        CERE_EnsureState()
        CERE_RefreshSuppressionBuffs(uuid)
    end)
end

-- Suppresses the character's symptoms with the strength chosen in the MCM. With refresh false, a
-- character who is already suppressed is left as they are.
local function CERE_SuppressSymptoms(uuid, refresh)
    if not refresh and CERE_ActiveSuppression(uuid) ~= nil then return end
    local mode = MCM.Get("suppression_amount")
    local wanted = CERE_SUPPRESSION_FULL
    if mode == "Partial Down" then
        wanted = CERE_SUPPRESSION_HALF_DOWN
    elseif mode == "Partial Up" then
        wanted = CERE_SUPPRESSION_HALF_UP
    end
    for _, statusName in ipairs(CERE_SUPPRESSION_STATUSES) do
        if statusName ~= wanted and safe_hasStatus(uuid, statusName) then
            safe_removeStatus(uuid, statusName)
        end
    end
    safe_applyStatus(uuid, wanted, -1)
    CERE_RequestSuppressionRefresh(uuid)
end

-- Ends any suppression and its bonuses.
local function CERE_EndSuppression(uuid)
    for _, statusName in ipairs(CERE_SUPPRESSION_STATUSES) do
        if safe_hasStatus(uuid, statusName) then
            safe_removeStatus(uuid, statusName)
        end
    end
    CERE_RemoveSuppressionBuffs(uuid)
end

-- Removes every disease status from a character the disease shouldn't currently be
-- running on (not with the party, companions switched off, etc.). Their stored day and
-- wildcard roll are kept, so everything comes back the same if they rejoin.
local function CERE_StripDiseaseStatuses(uuid)
    for _, statusName in ipairs(CERE_DAY_STATUSES) do
        if safe_hasStatus(uuid, statusName) then
            safe_removeStatus(uuid, statusName)
        end
    end
    if safe_hasStatus(uuid, "CERE_STATUS_STACKS") then
        safe_removeStatus(uuid, "CERE_STATUS_STACKS")
    end
    if safe_hasStatus(uuid, "CERE_STATUS_TEMP_STACKS") then
        safe_removeStatus(uuid, "CERE_STATUS_TEMP_STACKS")
    end
    local activeRandom = PersistentVars.CERE_ACTIVE_RANDOM[guid(uuid)]
    if activeRandom ~= nil and safe_hasStatus(uuid, activeRandom) then
        safe_removeStatus(uuid, activeRandom)
    end
    if safe_hasStatus(uuid, "CERE_STATUS_ELIXIR_DELAY") then
        safe_removeStatus(uuid, "CERE_STATUS_ELIXIR_DELAY")
    end
    if safe_hasStatus(uuid, "CERE_STATUS_SHIELD_BROKEN") then
        safe_removeStatus(uuid, "CERE_STATUS_SHIELD_BROKEN")
    end
    CERE_EndSuppression(uuid)
    PersistentVars.CERE_SHIELD_BROKEN[guid(uuid)] = nil
    PersistentVars.CERE_ELIXIR_CREDITS[guid(uuid)] = nil
    PersistentVars.CERE_ELIXIR_SKIPPED[guid(uuid)] = nil
end

-- Applies the correct stage for the given day, or triggers death/transformation if the
-- character has run out of time and allowEnding is true. The player's own character
-- (an avatar) gets the game over; companions die or transform per the MCM setting.
-- Returns true if the character reached the end of the disease this call.
local function CERE_UpdateDiseaseProgression(uuid, isAvatar, effectiveDay, dayLimit, allowEnding)
    local dayRange = 0
    if dayLimit ~= nil and dayLimit > 0 then
        dayRange = dayLimit / 7
    end
    local stage1, stage2, stage3 = dayRange * 1, dayRange * 2, dayRange * 3
    local stage4, stage5, stage6 = dayRange * 4, dayRange * 5, dayRange * 6
    local lastDay = (dayLimit or 0) + 1

    if effectiveDay >= lastDay and allowEnding then
        if isAvatar then
            Ext.Timer.WaitFor(4000, function()
                -- Change the game over text first, so the screen attributes death to running out of time
                pcall(function()
                    Ext.Loca.UpdateTranslatedString("h4e6a31bega809g426cg8a8agabf2cf5991d1", Ext.Loca.GetTranslatedString("h14aa8bf40d7e4a3c8ecb82d3767e5fcfg354"))
                end)
                pcall(Osi.PROC_GLO_ThrallOfTheAbsolute_GameOverDialog, uuid)
            end)
        else
            -- Remove lingering statuses (suppression included) before death or transformation
            CERE_StripDiseaseStatuses(uuid)
            PersistentVars.CERE_ACTIVE_RANDOM[guid(uuid)] = nil
            if MCM.Get("gameover_companions_options") == "Death" then
                safe_applyStatus(uuid, "CERE_PERMADEATH", -1)
            else
                safe_applyStatus(uuid, "MIND_FLAYER_FORM", -1)
                safe_applyStatus(uuid, "CERE_BECOME_HOSTILE", -1)
            end
        end
        return true
    end

    local stageNum = CERE_ComputeStage(effectiveDay, stage1, stage2, stage3, stage4, stage5, stage6)
    CERE_SetStage(uuid, stageNum)
    CERE_ApplyRandomPenalty(uuid, stageNum)
    return false
end

-- ################################################################################
-- ################################ WHO IS AFFECTED ###############################
-- ################################################################################

-- Works out who the disease should currently be running on.
--   tracked   : with you (DB_Players or DB_PartOfTheTeam), carrying a tadpole, not already a
--               mind flayer, and either your own character or companions are switched on.
--   untracked : every other character this mod might have touched (all origin characters,
--               anyone with stored disease data, and team members who don't qualify).
--   avatars   : the players' own characters, who get the game over instead of transforming.
-- All three tables are keyed by bare GUID; tracked/untracked map to the UUID to call Osi with.
local function CERE_BuildRoster()
    local members = {}
    for _, dbName in ipairs({"DB_Players", "DB_PartOfTheTeam"}) do
        for _, row in pairs(db_rows(dbName)) do
            members[guid(row[1])] = row[1]
        end
    end

    local avatars = {}
    for _, row in pairs(db_rows("DB_Avatars")) do
        avatars[guid(row[1])] = true
    end

    local companionsOn = MCM.Get("toggle_companion_infection") == true
    local tracked, untracked = {}, {}

    for key, uuid in pairs(members) do
        local eligible = safe_hasTag(uuid, CERE_TADPOLE_TAG)
            and not safe_hasStatus(uuid, "MIND_FLAYER_FORM")
            and not safe_hasStatus(uuid, "CERE_PERMADEATH")
            and (avatars[key] == true or companionsOn)
        if eligible then
            tracked[key] = uuid
        else
            untracked[key] = uuid
        end
    end

    for _, row in pairs(db_rows("DB_Origins")) do
        local key = guid(row[1])
        if not tracked[key] and untracked[key] == nil then
            untracked[key] = row[1]
        end
    end
    for key, _ in pairs(PersistentVars.CERE_CHAR_DAY) do
        if not tracked[key] and untracked[key] == nil then
            untracked[key] = key
        end
    end
    for key, _ in pairs(PersistentVars.CERE_ACTIVE_RANDOM) do
        if not tracked[key] and untracked[key] == nil then
            untracked[key] = key
        end
    end

    return { tracked = tracked, untracked = untracked, avatars = avatars }
end

-- Brings one tracked character's visible state in line with their stored day: exactly
-- one correct Day_X status, the right wildcard penalty, the CERE_DAY variable and an
-- accurate Ceremorphosis Progression count. A character with no stored day yet (just
-- joined) starts at Day 1. Never advances the day by itself.
local function CERE_Reconcile(uuid, isAvatar, allowEnding)
    local key = guid(uuid)
    local day = PersistentVars.CERE_CHAR_DAY[key]
    if day == nil then
        day = 0
        PersistentVars.CERE_CHAR_DAY[key] = 0
        CERE_Debug("Starting ceremorphosis at Day 1 for " .. tostring(uuid))
    end
    CERE_InfectedDays(key, isAvatar)
    safe_setVarInt(uuid, "CERE_DAY", math.floor(day))
    local finished = CERE_UpdateDiseaseProgression(uuid, isAvatar, day, MCM.Get("limit_day_amount") or 0, allowEnding)
    if not finished then
        CERE_RequestStackSync(uuid)
        -- Keeps suppression bonuses matched to the stage, and swaps the old all-abilities bonus of
        -- earlier versions for the new one.
        if CERE_ActiveSuppression(uuid) ~= nil or safe_hasStatus(uuid, CERE_LEGACY_SUPPRESSION_BUFF) then
            CERE_RequestSuppressionRefresh(uuid)
        end
        -- Earlier versions gave Symptoms Worsened an endless duration, which can't be counted in stacks.
        local worsenedTurns = safe_getStatusTurns(uuid, "CERE_STATUS_TEMP_STACKS")
        if worsenedTurns ~= nil and worsenedTurns < 0 and safe_hasStatus(uuid, "CERE_STATUS_TEMP_STACKS") then
            safe_removeStatus(uuid, "CERE_STATUS_TEMP_STACKS")
        end
    end
    return finished
end

-- One-time conversion of saves made with the previous version, which used one shared
-- party clock (CERE_GLOBAL_DAY) plus a per-character offset. Characters who are with you
-- keep exactly the day they were on. Characters who aren't (e.g. companions the old
-- version wrongly infected without them ever being recruited) are not carried over, so
-- they start at Day 1 if they join later. The old overuse counter is discarded.
local function CERE_MigrateIfNeeded()
    if (PersistentVars.CERE_SCHEMA or 1) >= 2 then return end

    local globalDay = PersistentVars.CERE_GLOBAL_DAY or 0
    local offsets = {}
    for k, v in pairs(PersistentVars.CERE_OFFSET_DAYS or {}) do
        offsets[guid(k)] = v
    end
    local randoms = {}
    for k, v in pairs(PersistentVars.CERE_ACTIVE_RANDOM or {}) do
        randoms[guid(k)] = v
    end
    PersistentVars.CERE_ACTIVE_RANDOM = randoms

    local roster = CERE_BuildRoster()
    for key, _ in pairs(roster.tracked) do
        if PersistentVars.CERE_CHAR_DAY[key] == nil then
            PersistentVars.CERE_CHAR_DAY[key] = math.max(0, globalDay + (offsets[key] or 0))
        end
    end

    PersistentVars.CERE_OVERUSE_COUNT = nil
    PersistentVars.CERE_SCHEMA = 2
    CERE_Debug("Migrated save data to schema 2 (per-character day counters)")
end

-- Checks everyone: tracked characters are brought up to date, untracked ones are cleaned.
local function CERE_ReconcileAll()
    if PersistentVars.CERE_CURED then return end
    local roster = CERE_BuildRoster()
    for key, uuid in pairs(roster.tracked) do
        CERE_Reconcile(uuid, roster.avatars[key] == true, false)
    end
    for _, uuid in pairs(roster.untracked) do
        CERE_StripDiseaseStatuses(uuid)
    end
end

-- Re-checks one character a moment after something about them changed (joined or left
-- the team, gained the tadpole tag). Requests for the same character are merged.
local CERE_PendingReconcile = {}
local function CERE_RequestReconcile(uuid)
    if uuid == nil then return end
    local key = guid(uuid)
    if CERE_PendingReconcile[key] then return end
    CERE_PendingReconcile[key] = true
    Ext.Timer.WaitFor(500, function()
        CERE_PendingReconcile[key] = nil
        CERE_EnsureState()
        CERE_MigrateIfNeeded()
        if PersistentVars.CERE_CURED then return end
        local roster = CERE_BuildRoster()
        if roster.tracked[key] then
            CERE_Reconcile(roster.tracked[key], roster.avatars[key] == true, false)
        else
            CERE_StripDiseaseStatuses(roster.untracked[key] or uuid)
        end
    end)
end

-- ################################################################################
-- ################################ MIND SHIELDS ###################################
-- ################################################################################
-- Psychic Resistance from these sources shields the mind against the tadpole:
--
--   FULL SHIELDS - the Ring of Mind Shielding on anyone; the Psionic Ward Armour and the Silver
--   Sword of the Astral Plane on a githyanki (the game only gives their Psychic Resistance to
--   githyanki). The wearer can't be Charmed or Frightened and can't draw on the tadpole at all
--   (powers blocked, illithid dialogue fails - see CERE_Passives.txt and Ceremorphosis_Shared.lua),
--   and each one slows their ceremorphosis.
--
--   STRIPPABLE SHIELDS - the warlocks' Thought Shield (Great Old One) and Fiendish Resilience set to
--   Psychic (Fiend), and Minsc's own Boo's Protection (CERE_Passive_BooProtection, which the script
--   gives him). Each slows ceremorphosis too, but the tadpole isn't blocked. The first time the
--   character draws on it, they get no Symptoms Worsened; instead the Psychic Resistance is stripped
--   until their next long rest (status CERE_STATUS_SHIELD_BROKEN) and that night progresses at normal
--   speed. Further uses that day give Symptoms Worsened as usual.
--
--   SLOWING STACKS BY DOUBLING - every slowing effect a character has at a long rest doubles how long
--   the disease takes: one effect adds half a day per rest, two a quarter, three an eighth
--   (CERE_CountSlowingEffects). It only applies on a night when the character hasn't drawn on the
--   tadpole since their last long rest (CERE_USED_TODAY), so a shield can't be put on just for the
--   night after a day of using powers.
--
--   ELIXIR OF PSYCHIC RESISTANCE - no slowing on the night it's drunk, but if it is still intact
--   when that long rest starts, it banks one skipped long rest (CERE_ELIXIR_CREDITS, shown as
--   CERE_STATUS_ELIXIR_DELAY). Banked rests are spent every other night: a rest skipped by an elixir
--   is always followed by one that progresses. So three elixirs spread three days of progress over
--   six rests, however quickly they were drunk. Drawing on the tadpole ends an active elixir (free of
--   Symptoms Worsened if nothing else was stripped that day) and throws away every banked rest.
--   A cure attempt on a night an elixir was going to skip anyway uses both up for the one night.
--
--   MINSC AND THE ELIXIR - for Minsc the elixir works differently: while it lasts he is Immune to
--   Psychic damage and has a full shield (CERE_STATUS_BOO_ELIXIR), which counts as one more slowing
--   effect that night on top of Boo's Protection. It banks no skipped rest for him.
--
--   ASTRAL PRISM - whenever the Prism protects the party (the Voice of the Absolute scene, entering
--   the Prism itself) each party member gets Psychic Resistance until their next long rest
--   (CERE_STATUS_PRISM_WARD). It can't be stripped, and it neither blocks the tadpole nor slows the disease.
local CERE_GITHYANKI_TAG = "677ffa76-2562-4217-873e-2253d4720ba4"
local CERE_TADPOLE_POWERS_BLOCKED_TAG = "dbbb5a43-a45f-4d6e-b6dd-eba372e8f294" -- vanilla tag; the full shields grant it
local CERE_ELIXIR_STATUS = "POTION_OF_RESISTANCE_PSYCHIC"
local CERE_THOUGHT_SHIELD_PASSIVE = "Thought_Shield_Psychic_Resistance"
local CERE_FIEND_PSYCHIC_STATUS = "FIENDISH_RESILIENCE_PSYCHIC"
local CERE_MINSC = "0de603c5-42e2-4811-9dad-f652de080eba"
local CERE_BOO_PASSIVE = "CERE_Passive_BooProtection"
local CERE_BOO_ELIXIR_STATUS = "CERE_STATUS_BOO_ELIXIR"
local CERE_FIEND_STATUSES = {
    "FIENDISH_RESILIENCE_SLASHING", "FIENDISH_RESILIENCE_BLUDGEONING", "FIENDISH_RESILIENCE_PIERCING",
    "FIENDISH_RESILIENCE_ACID", "FIENDISH_RESILIENCE_THUNDER", "FIENDISH_RESILIENCE_NECROTIC",
    "FIENDISH_RESILIENCE_FIRE", "FIENDISH_RESILIENCE_LIGHTNING", "FIENDISH_RESILIENCE_COLD",
    "FIENDISH_RESILIENCE_POISON", "FIENDISH_RESILIENCE_RADIANT", "FIENDISH_RESILIENCE_FORCE",
    "FIENDISH_RESILIENCE_PSYCHIC",
}

-- The gear that gives a full shield. Each is recognised either by the passive it grants or by
-- the item itself (root template) sitting in one of its equipment slots.
local CERE_SHIELD_GEAR = {
    { name = "Ring of Mind Shielding", passive = "UNI_UND_RingOfMindShielding_Passive",
      template = "c8f05ff8-58f9-49f9-8ea7-abda1fea27d6", slots = { "Ring", "Ring2" }, githOnly = false },
    { name = "Psionic Ward Armour", passive = "MAG_Githborn_MagicEating_HalfPlate_Passive",
      template = "f601bac2-16a7-4da0-854a-ae4132ca448f", slots = { "Breast" }, githOnly = true },
    { name = "Silver Sword of the Astral Plane", passive = "MAG_Legendary_PsionicResistance_Passive",
      template = "f01c3f5d-c542-420f-86c5-bdddf7819e29", slots = { "Melee Main Weapon" }, githOnly = true },
}

local function CERE_HasEquipped(uuid, gear)
    if safe_hasPassive(uuid, gear.passive) then return true end
    for _, slot in ipairs(gear.slots) do
        local ok, item = pcall(Osi.GetEquippedItem, uuid, slot)
        if ok and item ~= nil then
            local ok2, template = pcall(Osi.GetTemplate, item)
            if ok2 and type(template) == "string" and guid(template) == gear.template then
                return true
            end
        end
    end
    return false
end

local function CERE_HasFullMindShield(uuid)
    if safe_hasStatus(uuid, CERE_BOO_ELIXIR_STATUS) then return true end
    local isGith = nil
    for _, gear in ipairs(CERE_SHIELD_GEAR) do
        if CERE_HasEquipped(uuid, gear) then
            if not gear.githOnly then return true end
            if isGith == nil then isGith = safe_hasTag(uuid, CERE_GITHYANKI_TAG) end
            if isGith then return true end
        end
    end
    return false
end

-- Can this character not draw on the tadpole at all? The game marks an illithid dialogue option
-- as used the moment it's picked, before the roll, so without this a shielded character's
-- automatically failed attempt would still count as a use.
local function CERE_TadpoleBlocked(uuid)
    return safe_hasTag(uuid, CERE_TADPOLE_POWERS_BLOCKED_TAG) or CERE_HasFullMindShield(uuid)
end

-- Psychic Resistance that drawing on the tadpole strips away: the two warlock features and Boo's Protection.
local function CERE_HasStrippableShield(uuid)
    return safe_hasPassive(uuid, CERE_THOUGHT_SHIELD_PASSIVE)
        or safe_hasStatus(uuid, CERE_FIEND_PSYCHIC_STATUS)
        or safe_hasPassive(uuid, CERE_BOO_PASSIVE)
end

-- How many effects are slowing this character's ceremorphosis? Each one doubles its length.
-- hadElixirAtRest: the Elixir of Psychic Resistance was active when the long rest began (it has
-- usually worn off by the time the rest finishes), which matters for Minsc.
local function CERE_CountSlowingEffects(uuid, hadElixirAtRest)
    local count = 0
    local isGith = nil
    for _, gear in ipairs(CERE_SHIELD_GEAR) do
        if CERE_HasEquipped(uuid, gear) then
            if gear.githOnly and isGith == nil then isGith = safe_hasTag(uuid, CERE_GITHYANKI_TAG) end
            if not gear.githOnly or isGith then count = count + 1 end
        end
    end
    local hasBoo = safe_hasPassive(uuid, CERE_BOO_PASSIVE)
    if PersistentVars.CERE_SHIELD_BROKEN[guid(uuid)] ~= true then
        if safe_hasPassive(uuid, CERE_THOUGHT_SHIELD_PASSIVE) then count = count + 1 end
        if safe_hasStatus(uuid, CERE_FIEND_PSYCHIC_STATUS) then count = count + 1 end
        if hasBoo then count = count + 1 end
    end
    if hasBoo and (hadElixirAtRest or safe_hasStatus(uuid, CERE_BOO_ELIXIR_STATUS)) then
        count = count + 1
    end
    return count
end

-- Minsc is protected by Boo: give him the passive if he doesn't have it yet. If he is already under
-- an Elixir of Psychic Resistance (a save made before this was added), that becomes his full shield.
local function CERE_EnsureBooProtection()
    local ok, exists = pcall(Osi.Exists, CERE_MINSC)
    if not ok or exists ~= 1 then return end
    if not safe_hasPassive(CERE_MINSC, CERE_BOO_PASSIVE) then
        pcall(Osi.AddPassive, CERE_MINSC, CERE_BOO_PASSIVE)
        CERE_Debug("Gave Minsc Boo's Protection")
    end
    if safe_hasStatus(CERE_MINSC, CERE_ELIXIR_STATUS) and not safe_hasStatus(CERE_MINSC, CERE_BOO_ELIXIR_STATUS) then
        safe_applyStatus(CERE_MINSC, CERE_BOO_ELIXIR_STATUS, -1)
    end
end

-- The elixir bank is shown to the player as the Ceremorphosis Delayed status.
local function CERE_ShowElixirBank(uuid, key)
    local credits = PersistentVars.CERE_ELIXIR_CREDITS[key] or 0
    local shown = safe_hasStatus(uuid, "CERE_STATUS_ELIXIR_DELAY")
    if credits > 0 and not shown then
        safe_applyStatus(uuid, "CERE_STATUS_ELIXIR_DELAY", -1)
    elseif credits <= 0 and shown then
        safe_removeStatus(uuid, "CERE_STATUS_ELIXIR_DELAY")
    end
end

-- Drawing on the tadpole strips the character's Psychic Resistance until their next long rest.
local function CERE_BreakPsychicShield(uuid)
    local key = guid(uuid)
    PersistentVars.CERE_SHIELD_BROKEN[key] = true
    safe_applyStatus(uuid, "CERE_STATUS_SHIELD_BROKEN", -1)
    if safe_hasStatus(uuid, CERE_FIEND_PSYCHIC_STATUS) then
        PersistentVars.CERE_RESTORE_FIEND[key] = true
        safe_removeStatus(uuid, CERE_FIEND_PSYCHIC_STATUS)
    end
    if safe_hasStatus(uuid, CERE_ELIXIR_STATUS) then
        safe_removeStatus(uuid, CERE_ELIXIR_STATUS)
    end
    CERE_Debug("Psychic Resistance stripped from " .. tostring(uuid) .. " until long rest")
end

-- A long rest resets the day: the "used the tadpole" mark is cleared, stripped Psychic Resistance
-- returns, a Fiendish Resilience: Psychic that was taken away is restored (unless the warlock has
-- picked a different resilience in the meantime), and the Astral Prism's ward and Minsc's elixir
-- shield, which both last until a long rest, end.
local function CERE_ResetDailyShieldState(uuid, key)
    PersistentVars.CERE_USED_TODAY[key] = nil
    if safe_hasStatus(uuid, "CERE_STATUS_PRISM_WARD") then
        safe_removeStatus(uuid, "CERE_STATUS_PRISM_WARD")
    end
    if safe_hasStatus(uuid, CERE_BOO_ELIXIR_STATUS) then
        safe_removeStatus(uuid, CERE_BOO_ELIXIR_STATUS)
    end
    if PersistentVars.CERE_SHIELD_BROKEN[key] or safe_hasStatus(uuid, "CERE_STATUS_SHIELD_BROKEN") then
        PersistentVars.CERE_SHIELD_BROKEN[key] = nil
        safe_removeStatus(uuid, "CERE_STATUS_SHIELD_BROKEN")
    end
    if PersistentVars.CERE_RESTORE_FIEND[key] then
        PersistentVars.CERE_RESTORE_FIEND[key] = nil
        if safe_hasPassive(uuid, "FiendishResilience") then
            local hasOne = false
            for _, status in ipairs(CERE_FIEND_STATUSES) do
                if safe_hasStatus(uuid, status) then hasOne = true end
            end
            if not hasOne then
                safe_applyStatus(uuid, CERE_FIEND_PSYCHIC_STATUS, -1)
            end
        end
    end
end

-- ################################################################################
-- ############################ SYMPTOMS WORSENED #################################
-- ################################################################################

-- Called whenever a character uses a tadpole power. Applies the Symptoms Worsened
-- stacks set by "Severity of Worsened Symptoms" and adds them to that character's
-- count for the day, which the long rest handler turns into extra days.
local function CERE_ApplyTempTadpoleStacks(uuid)
    CERE_EnsureState()
    local stackAmount = MCM.Get("ceremorph_punishment_severity") or 1
    if stackAmount > 0 then
        -- Like Ceremorphosis Progression, the status stacks by adding duration: each stack is one turn.
        safe_applyStatus(uuid, "CERE_STATUS_TEMP_STACKS", stackAmount * CERE_SECONDS_PER_TURN)
        local key = guid(uuid)
        PersistentVars.CERE_WORSENED_COUNT[key] = (PersistentVars.CERE_WORSENED_COUNT[key] or 0) + stackAmount
        CERE_Debug("Symptoms Worsened for " .. tostring(uuid) .. ": " .. tostring(PersistentVars.CERE_WORSENED_COUNT[key]) .. " today")
    end
end

-- Every detected use of the tadpole comes through here. A character whose Psychic Resistance
-- is still intact (warlock shield, Boo's Protection or elixir) loses that resistance instead of gaining Symptoms
-- Worsened; otherwise the use worsens their symptoms as normal. See the MIND SHIELDS section.
local function CERE_OnTadpoleUse(uuid)
    CERE_EnsureState()
    local key = guid(uuid)
    PersistentVars.CERE_USED_TODAY[key] = true

    -- Banked elixir rests only hold if the tadpole is left alone.
    if (PersistentVars.CERE_ELIXIR_CREDITS[key] or 0) > 0 or safe_hasStatus(uuid, "CERE_STATUS_ELIXIR_DELAY") then
        PersistentVars.CERE_ELIXIR_CREDITS[key] = nil
        PersistentVars.CERE_ELIXIR_SKIPPED[key] = nil
        safe_removeStatus(uuid, "CERE_STATUS_ELIXIR_DELAY")
        CERE_Debug("Elixir delay lost for " .. tostring(uuid))
    end

    local hasElixir = safe_hasStatus(uuid, CERE_ELIXIR_STATUS)
    if PersistentVars.CERE_SHIELD_BROKEN[key] ~= true and (hasElixir or CERE_HasStrippableShield(uuid)) then
        CERE_BreakPsychicShield(uuid)
        return
    end

    -- Already stripped once today: an elixir drunk since then is lost as well, and the use counts.
    if hasElixir then
        safe_removeStatus(uuid, CERE_ELIXIR_STATUS)
    end
    CERE_ApplyTempTadpoleStacks(uuid)
end

-- Both dialogue flags can fire for the same single use; only credit it once.
local CERE_LastDialogCredit = {}
local function CERE_CreditDialogUse(uuid)
    local key = guid(uuid)
    local now = now_ms()
    local last = CERE_LastDialogCredit[key]
    if last ~= nil and (now - last) < 2000 then
        CERE_Debug("Ignoring duplicate dialogue credit for " .. tostring(uuid))
        return
    end
    CERE_LastDialogCredit[key] = now
    CERE_OnTadpoleUse(uuid)
end

local function CERE_CanWorsen(uuid)
    if type(uuid) ~= "string" or uuid == "" or guid(uuid) == guid(CERE_NULL_GUID) then return false end
    local ok, result = pcall(function()
        return (Osi.IsPartyMember(uuid, 1) == 1 or Osi.IsPlayer(uuid) == 1)
            and Osi.HasPassive(uuid, "CERE_Passive_Ceremorphosis") == 1
            and Osi.HasPassive(uuid, "TAD_PartialCeremorph") == 0
            and not CERE_TadpoleBlocked(uuid)
    end)
    return ok and result == true
end

-- ################################################################################
-- ################################# LISTENERS #####################################
-- ################################################################################

Ext.Osiris.RegisterListener("LevelGameplayStarted", 2, "after", function(levelName, isEditorMode)
    CERE_EnsureState()
    CERE_MigrateIfNeeded()
    CERE_PollDreamVisits()
    CERE_EnsureBooProtection()
    CERE_ReconcileAll()
end)

-- A Dream Visitor dream is starting. Dreams play during the sleep, before this rest's
-- LongRestFinished, so the visit belongs to the rest in progress.
Ext.Osiris.RegisterListener("DialogStarted", 2, "after", function(dialog, instanceID)
    local visitId = CERE_DREAM_VISIT_BY_DIALOG[guid(tostring(dialog))]
    if visitId ~= nil then
        CERE_EnsureState()
        CERE_RecordDreamVisit(visitId, PersistentVars.CERE_REST_COUNT + 1, "dream dialogue started")
    end
end)

-- Someone joined or left your team: start, resume or pause their disease.
Ext.Osiris.RegisterListener("DB_PartOfTheTeam", 1, "after", function(character)
    if guid(character) == CERE_MINSC then
        CERE_EnsureBooProtection()
    end
    CERE_RequestReconcile(character)
end)
Ext.Osiris.RegisterListener("DB_PartOfTheTeam", 1, "afterDelete", function(character)
    CERE_RequestReconcile(character)
end)

-- The tadpole tag can be given after a level has already started (e.g. at the very
-- start of the game), so pick that up too.
Ext.Osiris.RegisterListener("TagSet", 2, "after", function(entity, tag)
    if guid(tag) == CERE_TADPOLE_TAG then
        CERE_RequestReconcile(entity)
    end
end)

-- Listener for illithid persuasion (tadpole dialogue options). See the comment above
-- CERE_TADPOLE_DIALOG_FLAGS for why two flags are used.
Ext.Osiris.RegisterListener("FlagSet", 3, "after", function(flag, speaker, dialogInstance)
    if CERE_DEBUG then
        local flagStr = tostring(flag)
        local ok, isTadpoleFlag = pcall(function() return flagStr:lower():find("tadpole") ~= nil end)
        if ok and isTadpoleFlag then
            CERE_Debug("FlagSet(3): flag=" .. flagStr .. " speaker=" .. tostring(speaker) .. " dialogInstance=" .. tostring(dialogInstance))
        end
    end

    if CERE_TADPOLE_DIALOG_FLAGS[flag] then
        if CERE_CanWorsen(speaker) then
            CERE_CreditDialogUse(speaker)
        end
    end

    if flag == CERE_TADPOLED_PARTY_USED_FLAG then
        for _, row in pairs(db_rows("DB_PartyMembers")) do
            local uuid = row[1]
            local entityOk, entity = pcall(Ext.Entity.Get, uuid)
            if entityOk and entity and entity.ServerCharacter and entity.ServerCharacter.InDialog == true then
                if CERE_CanWorsen(uuid) then
                    CERE_CreditDialogUse(uuid)
                end
            end
        end
    end
end)

local function CERE_LUA_STATUSAPPLIED_TadpolePower_Source(object, status, causee)
    -- This status means a tadpole power was used. The user is normally whoever caused it (the
    -- status may land on the victim); if that isn't someone the disease runs on, the creature
    -- it landed on is checked instead, as earlier versions did.
    if CERE_CanWorsen(causee) then
        CERE_OnTadpoleUse(causee)
    elseif CERE_CanWorsen(object) then
        CERE_OnTadpoleUse(object)
    end
end

local function CERE_LUA_CastSpell_TadpolePower(caster)
    -- A creature cast a tadpole power.
    if CERE_CanWorsen(caster) then
        CERE_OnTadpoleUse(caster)
    end
end

local function CERE_LUA_ReactionInterruptUsed_TadpolePower(object)
    -- A creature used a tadpole power reaction.
    if CERE_CanWorsen(object) then
        CERE_OnTadpoleUse(object)
    end
end

Ext.Osiris.RegisterListener("ShortRested", 1, "after", function(character)
    -- After short resting, remove any Symptoms Worsened stacks. (They still count
    -- toward that day's total for extra days - only the penalty itself wears off.)
    if Osi.HasActiveStatus(character, "CERE_STATUS_TEMP_STACKS") == 1 then
        Osi.RemoveStatus(character, "CERE_STATUS_TEMP_STACKS")
    end
end)

local function CERE_LUA_STATUSAPPLIED_MIND_FLAYER_FORM(object)
    -- Once becoming full illithid, remove the ceremorphosis disease stuff (suppression included).
    CERE_EnsureState()
    CERE_StripDiseaseStatuses(object)
    PersistentVars.CERE_ACTIVE_RANDOM[guid(object)] = nil
end

Ext.Osiris.RegisterListener("TadpolePowerAssigned", 2, "after", function(character, power)
    -- When a tadpole power is assigned (i.e. when a tadpole is consumed), suppress symptoms or apply a cure attempt.
    if Osi.HasPassive(character, "TAD_PartialCeremorph") == 0 then
        if power ~= "Target_SurvivalInstinct" then
            if MCM.Get("suppression_enable") ~= false then
                Ext.Timer.WaitFor(100, function()
                    CERE_EnsureState()
                    CERE_SuppressSymptoms(character, true)
                end)
            end
        else
            -- Survival instinct from Omeleuum grants a cure attempt
            CERE_LUA_CureAttempted(character)
        end
    end
end)

Ext.Osiris.RegisterListener("ShortRested", 1, "after", function(character)
    -- End suppression on short rest if configured
    if MCM.Get("suppression_length") == "Until Short Rest" then
        CERE_EnsureState()
        CERE_EndSuppression(character)
    end
end)

-- The Elixir of Psychic Resistance wears off during the rest, so note who still has it when the rest begins.
Ext.Osiris.RegisterListener("LongRestStarted", 0, "after", function()
    CERE_EnsureState()
    local snapshot = {}
    local roster = CERE_BuildRoster()
    for key, uuid in pairs(roster.tracked) do
        if safe_hasStatus(uuid, CERE_ELIXIR_STATUS) then
            snapshot[key] = true
        end
    end
    PersistentVars.CERE_ELIXIR_AT_REST = snapshot
end)

-- Long rest progression. For each character the disease is running on:
--   * normally their day goes up by 1 - but only once progression has started (see
--     "Progression Start" and the DREAM VISITOR section); before that it stays where it is;
--   * a cure attempt, stasis effect or banked elixir rest skips that 1 (and is used up);
--   * every slowing effect halves it (0.5, 0.25, ...), if they haven't drawn on the tadpole that day;
--   * dead characters don't advance until they're revived;
--   * on top of that, every full set of "Worsened Symptoms Per Extra Day" Symptoms Worsened
--     stacks they gained since the last long rest adds 1 extra day, and that count resets.
-- Separately, their days-infected count (shown as Ceremorphosis Progression) goes up by
-- exactly 1 unless they're dead, whether or not the disease itself moved.
-- Then their stage, wildcard penalty and Ceremorphosis Progression count are brought up to
-- date. Characters the disease isn't running on are left frozen and cleaned of its statuses.
Ext.Osiris.RegisterListener("LongRestFinished", 0, "after", function()
    CERE_EnsureState()
    CERE_MigrateIfNeeded()
    if PersistentVars.CERE_CURED then return end

    -- Any visit whose flag is already set happened on an earlier rest; then this rest gets its number.
    CERE_PollDreamVisits()
    CERE_EnsureBooProtection()
    -- Start the days-infected count for anyone who doesn't have one yet (older saves) before
    -- this rest is counted, so it isn't counted twice.
    local roster = CERE_BuildRoster()
    for key, _ in pairs(roster.tracked) do
        CERE_InfectedDays(key, roster.avatars[key] == true)
    end
    PersistentVars.CERE_REST_COUNT = (PersistentVars.CERE_REST_COUNT or 0) + 1
    local restNumber = PersistentVars.CERE_REST_COUNT
    local started = CERE_ProgressionHasStarted(restNumber)
    CERE_Debug("Long rest #" .. tostring(restNumber) .. ": progression " .. (started and "running" or "waiting for the Dream Visitor"))

    local perExtraDay = MCM.Get("worsened_per_extra_day") or 0
    local elixirAtRest = PersistentVars.CERE_ELIXIR_AT_REST or {}
    PersistentVars.CERE_ELIXIR_AT_REST = {}

    for key, uuid in pairs(roster.tracked) do
        local day = PersistentVars.CERE_CHAR_DAY[key]
        if day == nil then
            day = 0
        end

        local worsened = PersistentVars.CERE_WORSENED_COUNT[key] or 0
        PersistentVars.CERE_WORSENED_COUNT[key] = 0
        local extraDays = 0
        if perExtraDay > 0 then
            extraDays = math.floor(worsened / perExtraDay)
        end

        local isDead = safe_isDead(uuid)
        local usedToday = PersistentVars.CERE_USED_TODAY[key] == true
        local elixirIntact = elixirAtRest[key] == true or safe_hasStatus(uuid, CERE_ELIXIR_STATUS)
        local isBooProtected = safe_hasPassive(uuid, CERE_BOO_PASSIVE)
        local slowing = 0
        if not usedToday then
            slowing = CERE_CountSlowingEffects(uuid, elixirIntact)
        end

        local credits = PersistentVars.CERE_ELIXIR_CREDITS[key] or 0
        if credits == 0 and safe_hasStatus(uuid, "CERE_STATUS_ELIXIR_DELAY") then
            credits = 1
        end
        local elixirSkip = false
        local normalDay = 1
        if not started then
            normalDay = 0
            -- Nothing to pause yet; a cure attempt still wears off overnight as its text says.
            safe_removeStatus(uuid, "CERE_STATUS_CURE_ATTEMPTED")
            safe_removeStatus(uuid, "CERE_STATUS_CURE_STASIS")
        elseif isDead then
            normalDay = 0
        else
            local cure = safe_hasStatus(uuid, "CERE_STATUS_CURE_ATTEMPTED") or safe_hasStatus(uuid, "CERE_STATUS_CURE_STASIS")
            if cure then
                safe_removeStatus(uuid, "CERE_STATUS_CURE_ATTEMPTED")
                safe_removeStatus(uuid, "CERE_STATUS_CURE_STASIS")
            end
            -- A banked elixir rest is spent tonight unless last night was one too.
            elixirSkip = credits > 0 and PersistentVars.CERE_ELIXIR_SKIPPED[key] ~= true
            if elixirSkip then
                credits = credits - 1
            end
            if cure or elixirSkip then
                normalDay = 0
            elseif slowing > 0 then
                normalDay = 0.5 ^ slowing
            end
            PersistentVars.CERE_ELIXIR_SKIPPED[key] = elixirSkip or nil
            -- An elixir that lasted the day banks one more skipped rest (for Minsc it was a shield instead).
            if elixirIntact and not isBooProtected then
                credits = credits + 1
            end
            PersistentVars.CERE_ELIXIR_CREDITS[key] = credits > 0 and credits or nil
        end

        PersistentVars.CERE_CHAR_DAY[key] = day + normalDay + extraDays
        -- Another day infected - whatever the disease itself did tonight.
        if not isDead then
            PersistentVars.CERE_CHAR_INFECTED[key] = CERE_InfectedDays(key, false) + 1
        end
        CERE_Debug("Long rest: " .. tostring(uuid) .. " day " .. tostring(day) .. " -> " .. tostring(PersistentVars.CERE_CHAR_DAY[key]) ..
            " (normal " .. tostring(normalDay) .. ", worsened " .. tostring(worsened) .. ", extra " .. tostring(extraDays) ..
            ", slowing effects " .. tostring(slowing) .. ", used tadpole " .. tostring(usedToday) .. ", elixir " .. tostring(elixirIntact) ..
            ", elixir skip " .. tostring(elixirSkip) .. ", elixir rests banked " .. tostring(credits) .. ")")

        safe_removeStatus(uuid, "CERE_STATUS_TEMP_STACKS")
        CERE_EndSuppression(uuid)
        CERE_ResetDailyShieldState(uuid, key)
        local finished = CERE_Reconcile(uuid, roster.avatars[key] == true, not isDead)
        if not finished then
            CERE_ShowElixirBank(uuid, key)
        end
    end

    for key, uuid in pairs(roster.untracked) do
        PersistentVars.CERE_WORSENED_COUNT[key] = nil
        if safe_hasStatus(uuid, "CERE_STATUS_CURE_ATTEMPTED") or safe_hasStatus(uuid, "CERE_STATUS_CURE_STASIS") then
            safe_removeStatus(uuid, "CERE_STATUS_CURE_ATTEMPTED")
            safe_removeStatus(uuid, "CERE_STATUS_CURE_STASIS")
        end
        CERE_StripDiseaseStatuses(uuid)
        CERE_ResetDailyShieldState(uuid, key)
    end
end)

Ext.Osiris.RegisterListener("Died", 1, "after", function(character)
    -- When the elder brain dies, the disease is gone for good: remove it from the whole
    -- team and stop the script from ever re-applying it.
    if guid(character) == CERE_ELDER_BRAIN then
        CERE_EnsureState()
        PersistentVars.CERE_CURED = true
        for _, row in pairs(db_rows("DB_PartOfTheTeam")) do
            local uuid = row[1]
            CERE_StripDiseaseStatuses(uuid)
            PersistentVars.CERE_ACTIVE_RANDOM[guid(uuid)] = nil
            PersistentVars.CERE_WORSENED_COUNT[guid(uuid)] = nil
        end
    end

    -- When a creature afflicted by Absorb Intellect dies, suppress symptoms on the caster.
    CERE_EnsureState()
    local victimKey = guid(character)
    local owner = PersistentVars.CERE_ABSORB_OWNER[victimKey]
    if owner ~= nil then
        PersistentVars.CERE_ABSORB_OWNER[victimKey] = nil
        if not PersistentVars.CERE_CURED and safe_hasStatus(owner, "CERE_STATUS_STACKS") then
            CERE_SuppressSymptoms(owner, false)
        end
    end
end)

local function CERE_LUA_BECOME_HOSTILE(object)
    Osi.SetFaction(object, "Evil_NPC_64321d50-d516-b1b2-cfac-2eb773de1ff6")
end

local CERE_ABSORB_INTELLECT_STATUS = "TAD_ABSORB_INTELLECT_TECHNICAL"
local function CERE_LUA_StatusApplied_TAD_ABSORB_INTELLECT_TECHNICAL(object, status, causee)
    -- When absorb intellect is applied, remember who cast it so that killing the victim suppresses symptoms for the caster.
    if type(causee) ~= "string" or causee == "" or guid(causee) == guid(CERE_NULL_GUID) then return end
    CERE_EnsureState()
    PersistentVars.CERE_ABSORB_OWNER[guid(object)] = causee
end

local function CERE_LUA_StatusApplied_Suppression(object)
    -- However suppression was applied, give the bonuses that offset the current penalties.
    CERE_RequestSuppressionRefresh(object)
end

local function CERE_LUA_StatusApplied_FIENDISH_RESILIENCE_PSYCHIC(object)
    -- While the Psychic Resistance is stripped, the warlock can't simply pick it again.
    CERE_EnsureState()
    if PersistentVars.CERE_SHIELD_BROKEN[guid(object)] == true then
        PersistentVars.CERE_RESTORE_FIEND[guid(object)] = true
        Osi.RemoveStatus(object, CERE_FIEND_PSYCHIC_STATUS)
    end
end

-- Whenever the Astral Prism protects a party member, they get Psychic Resistance until their next long rest.
local function CERE_ApplyPrismWard(character)
    local ok, inParty = pcall(function()
        return Osi.IsPartyMember(character, 1) == 1 or Osi.IsPlayer(character) == 1
    end)
    if ok and inParty then
        safe_applyStatus(character, "CERE_STATUS_PRISM_WARD", -1)
    end
end

local function CERE_LUA_StatusApplied_GLO_ORPHEUS_PROTECTED(character, status)
    -- The Voice of the Absolute scene: the Prism shields the party.
    CERE_EnsureState()
    CERE_SuppressSymptoms(character, false)
    CERE_ApplyPrismWard(character)
end

local function CERE_LUA_StatusApplied_CRE_ASTRALPRISON_GRAVITY(character, status)
    -- Entering the Astral Prism itself.
    CERE_LUA_CureAttempted(character, status)
    CERE_ApplyPrismWard(character)
end

local function CERE_LUA_StatusApplied_POTION_OF_RESISTANCE_PSYCHIC(character)
    -- For Minsc, the elixir is a full mind shield and Psychic Immunity for as long as it lasts.
    if safe_hasPassive(character, CERE_BOO_PASSIVE) then
        safe_applyStatus(character, CERE_BOO_ELIXIR_STATUS, -1)
    end
end

Ext.Osiris.RegisterListener("StatusRemoved", 4, "after", function(object, status, causee, storyActionID)
    if status == CERE_ELIXIR_STATUS and safe_hasStatus(object, CERE_BOO_ELIXIR_STATUS) then
        safe_removeStatus(object, CERE_BOO_ELIXIR_STATUS)
    end
    -- Suppression ended (rest, or anything else): its bonuses go with it.
    if CERE_IS_SUPPRESSION_STATUS[status] then
        CERE_RequestSuppressionRefresh(object)
    end
    -- Absorb Intellect ended. If it ended because the victim died, the Died listener has already
    -- (or will in a moment) used the record; otherwise forget who cast it.
    if status == CERE_ABSORB_INTELLECT_STATUS then
        Ext.Timer.WaitFor(2000, function()
            CERE_EnsureState()
            if not safe_hasStatus(object, CERE_ABSORB_INTELLECT_STATUS) then
                PersistentVars.CERE_ABSORB_OWNER[guid(object)] = nil
            end
        end)
    end
end)

-- ############## TABLES ##################
local CERE_LUA_StatusApplied_Table = {
    TAD_PEACE_BREAKER                      = CERE_LUA_STATUSAPPLIED_TadpolePower_Source,
    PASSIVE_CULL_THE_WEAK                  = CERE_LUA_STATUSAPPLIED_TadpolePower_Source,
    MIND_FLAYER_FORM                       = CERE_LUA_STATUSAPPLIED_MIND_FLAYER_FORM,
    CRE_GITHINFIRMARY_AWAKENED             = CERE_LUA_CureAttempted,
    HAG_HAGEYED                             = CERE_LUA_CureAttempted,
    CAMP_VOLO_ERSATZEYE                    = CERE_LUA_CureAttempted,
    COL_GITHZERAI_MIND_TECHNIQUE           = CERE_LUA_CureAttempted,
    DEN_APPRENTICE_THORN_1                 = CERE_LUA_CureAttempted,
    CRE_ASTRALPRISON_GRAVITY               = CERE_LUA_StatusApplied_CRE_ASTRALPRISON_GRAVITY,
    WYR_WINDMILL_EATINGBRAIN               = CERE_LUA_CureAttempted,
    GLO_ORPHEUS_PROTECTED                  = CERE_LUA_StatusApplied_GLO_ORPHEUS_PROTECTED,
    CERE_BECOME_HOSTILE                    = CERE_LUA_BECOME_HOSTILE,
    CERE_STATUS_SYMPTOMS_SUPPRESSED           = CERE_LUA_StatusApplied_Suppression,
    CERE_STATUS_SYMPTOMS_SUPPRESSED_HALF_UP   = CERE_LUA_StatusApplied_Suppression,
    CERE_STATUS_SYMPTOMS_SUPPRESSED_HALF_DOWN = CERE_LUA_StatusApplied_Suppression,
    TAD_ABSORB_INTELLECT_TECHNICAL         = CERE_LUA_StatusApplied_TAD_ABSORB_INTELLECT_TECHNICAL,
    FIENDISH_RESILIENCE_PSYCHIC            = CERE_LUA_StatusApplied_FIENDISH_RESILIENCE_PSYCHIC,
    POTION_OF_RESISTANCE_PSYCHIC           = CERE_LUA_StatusApplied_POTION_OF_RESISTANCE_PSYCHIC,
}

local CERE_LUA_CastSpell_Table = {
    Shout_TAD_PsionicOverload             = CERE_LUA_CastSpell_TadpolePower,
    Rush_ForceTunnel                      = CERE_LUA_CastSpell_TadpolePower,
    Target_TAD_ConcentratedBlast          = CERE_LUA_CastSpell_TadpolePower,
    Target_TAD_TransfuseHealth            = CERE_LUA_CastSpell_TadpolePower,
    Target_StageFright                    = CERE_LUA_CastSpell_TadpolePower,
    Shout_Repulsor                        = CERE_LUA_CastSpell_TadpolePower,
    Target_TAD_ShieldOfThralls            = CERE_LUA_CastSpell_TadpolePower,
    Target_TAD_PerilousStakes             = CERE_LUA_CastSpell_TadpolePower,
    DUO_Target_Imprint                    = CERE_LUA_CastSpell_TadpolePower,
    Zone_TAD_MindBlast                    = CERE_LUA_CastSpell_TadpolePower,
}

local CERE_LUA_ReactionInterruptUsed_Table = {
    Interrupt_TAD_LuckOfTheFarRealms      = CERE_LUA_ReactionInterruptUsed_TadpolePower,
    Interrupt_TAD_Charm                   = CERE_LUA_ReactionInterruptUsed_TadpolePower,
    Interrupt_TAD_PsionicBacklash         = CERE_LUA_ReactionInterruptUsed_TadpolePower,
    Interrupt_TAD_PsionicDominance        = CERE_LUA_ReactionInterruptUsed_TadpolePower,
}

local function CERE_LUA_StatusApplied(object, status, causee, storyActionID)
    local handler = CERE_LUA_StatusApplied_Table[status]
    if handler then
        handler(object, status, causee, storyActionID)
    end
end

local function CERE_LUA_CastSpell(caster, spell, spellType, spellElement, storyActionID)
    local handler = CERE_LUA_CastSpell_Table[spell]
    if handler then
        handler(caster, spell, spellType, spellElement, storyActionID)
    end
end

local function CERE_LUA_ReactionInterruptUsed(object, reactionInterruptPrototypeId, isAutoTriggered)
    local handler = CERE_LUA_ReactionInterruptUsed_Table[reactionInterruptPrototypeId]
    if handler then
        handler(object, reactionInterruptPrototypeId, isAutoTriggered)
    end
end

-- ############################ LISTENERS WITH TABLES #####################################
Ext.Osiris.RegisterListener("StatusApplied", 4, "after", CERE_LUA_StatusApplied)
Ext.Osiris.RegisterListener("CastSpell", 5, "after", CERE_LUA_CastSpell)
Ext.Osiris.RegisterListener("ReactionInterruptUsed", 3, "after", CERE_LUA_ReactionInterruptUsed)

-- ########################################################################################
