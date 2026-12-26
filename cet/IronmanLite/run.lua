-- Ironman Lite: run logic
-- lives = starting lives + lives bought in this save - deaths in the ledger
-- Lives can go negative. A death while lives are 0 or below ends the run.

local Config = require("config")
local Ledger = require("ledger")
local Difficulty = require("difficulty")
local Native = require("native")
local GameHUD = require("lib/GameHUD")
local Cron = require("lib/Cron")

local Run = {}

local state = {
    runId = 0,
    active = false,
    loadTime = 0,
    deathHandled = false,
    statusText = "No game loaded.",
    armed = false,
    armHold = 0,
    armPollTimer = 0,
    armRefreshTimer = 0,
    checkFailures = 0,
    lastLevel = 0,
    released = false,
    quietTime = 0,
    chaseLocked = false,
}

-- Messages about something that happened while the run wasn't loaded (for example a death
-- from quitting while armed), shown the next time a save of that run loads.
local pendingMessages = {}

-- Test build only: plain diagnostic notices, shown for a minute at the next load of any save.
local pendingDiagnostics = {}

local function log(msg)
    spdlog.info("[IronmanLite] " .. msg)
    if Config.DEV then Ledger.debug(msg) end
end

local function quests()
    return Game.GetQuestsSystem()
end

local function getFact(name)
    return quests():GetFactStr(name) or 0
end

local function setFact(name, value)
    quests():SetFactStr(name, value)
end

-- While a session is ending the player may already be gone, so fall back to the last level seen.
local function playerLevel()
    local player = Game.GetPlayer()
    local level = 0
    if player then
        level = math.floor(Game.GetStatsSystem():GetStatValue(player:GetEntityID(), gamedataStatType.Level) or 0)
    end
    if level > 0 then
        state.lastLevel = level
        return level
    end
    return state.lastLevel
end

-- The loaded save's difficulty values (a tier, or the custom values stored in the save).
local function currentValues()
    local index = getFact(Config.FACT.diff)
    if index == 0 then index = Difficulty.DEFAULT end
    return Difficulty.runValues(index, getFact)
end

-- Starting backups are fixed for the run when it starts.
local function startLives(runId)
    local run = Ledger.getRun(runId)
    if run and run.start_lives then return run.start_lives end
    local tier = Difficulty.TIERS[run and run.difficulty or Difficulty.DEFAULT] or Difficulty.TIERS[Difficulty.DEFAULT]
    return tier.lives
end

local function newRunId()
    math.randomseed(os.time() + math.floor(os.clock() * 1000))
    return math.random(1, 2147483646)
end

-- Lives available right now, for the loaded save.
-- Returns lives, storage. Storage = the current difficulty's base plus upgrades bought.
function Run.computeLives()
    local bought = getFact(Config.FACT.bought)
    local deaths = Ledger.countDeaths(state.runId)
    local storage = currentValues().lives + getFact(Config.FACT.upgrades)
    return startLives(state.runId) + bought - deaths, storage
end

local function livesLine()
    local lives, maxLives = Run.computeLives()
    if lives > 0 then
        return ("Relic: %d of %d engram backups stored."):format(lives, maxLives)
    elseif lives == 0 then
        return "Relic: No engram backups stored. Next flatline is permanent."
    else
        return ("Relic: Backup store corrupted (%d). Next flatline is permanent."):format(lives)
    end
end

-- Called a few seconds after every load (and after CET reloads mid-game).
function Run.markLoaded()
    if Config.DEV then Ledger.debug("Session boundary (markLoaded)") end
    state.chaseLocked = false -- save locks don't survive a load
    if Run.clearBossHit then Run.clearBossHit() end
    state.active = false
    state.deathHandled = false
    if state.reloaded then
        state.reloaded = false   -- CET reload mid-game: no load grace (see resumeAfterReload)
    else
        state.loadTime = os.time()
    end
end

function Run.evaluate(showMessage)
    state.active = false
    state.deathHandled = false
    state.runId = getFact(Config.FACT.run)

    if showMessage and #pendingDiagnostics > 0 then
        -- Shown after the normal load messages, which share the same on-screen slot.
        local text = table.concat(pendingDiagnostics, "  |  ")
        pendingDiagnostics = {}
        Cron.After(12, function() GameHUD.ShowWarning(text, 60) end)
    end

    local pending = pendingMessages[state.runId]
    if pending then
        pendingMessages[state.runId] = nil
        if showMessage then GameHUD.ShowWarning(pending, 10) end
        log("Shown: " .. pending)
    end

    if state.runId == 0 then
        state.statusText = "No hardcore run on this save."
        log("Loaded save has no run.")
        return
    end

    local run = Ledger.getRun(state.runId)
    if not run then
        state.statusText = "This save's run isn't in the ledger. Playing as a standard run."
        log(("Run %d not found in ledger."):format(state.runId))
        if showMessage then GameHUD.ShowMessage("Ironman Lite: This save's run isn't in the ledger. Playing on as a standard run.") end
        return
    end

    if run.status == "active" and not Ledger.verify(state.runId) then
        Ledger.setStatus(state.runId, "unverified")
        Ledger.addEvent(state.runId, "unverified", playerLevel())
        run.status = "unverified"
    end

    if run.status ~= "active" then
        state.statusText = ("Hardcore run over (%s). Playing on as a standard run."):format(run.status)
        log(("Run %d is %s."):format(state.runId, run.status))
        if showMessage then GameHUD.ShowMessage("Ironman Lite: " .. state.statusText) end
        return
    end

    state.active = true
    Ledger.clearWantedExit(state.runId) -- leftover from older test builds
    state.statusText = livesLine()
    log(("Run %d active. %s"):format(state.runId, state.statusText))
    if showMessage then GameHUD.ShowMessage(state.statusText) end
end

-- The last story boss to hit V, so a death can be put down to them. Deaths are signalled
-- before the killer is known, so this is tracked from hits as they land.
local lastBossHit = nil -- { record, at }

-- The tracked mission and objective ids, or nil.
local function trackedStep()
    local ok, q, o = pcall(function()
        local jm = Game.GetJournalManager()
        local entry = jm:GetTrackedEntry()
        local quest = jm:GetParentEntry(jm:GetParentEntry(entry))
        return quest:GetId(), entry:GetId()
    end)
    if ok and q and o then return q, o end
    return nil
end

local function recordOf(obj)
    local ok, r = pcall(function() return TDBID.ToStringDEBUG(obj:GetRecordID()) end)
    return ok and r or nil
end

local seenAttackers = {}
function Run.noteHit(evt)
    pcall(function()
        local attacker = evt.attackData:GetInstigator()
        if not attacker or not IsDefined(attacker) then return end
        local r = recordOf(attacker)
        if r and Config.STORY_BOSSES[r] then lastBossHit = { record = r, at = os.time() } end
        -- Test builds: note each kind of attacker once per session, to find story boss records.
        if Config.DEV and r and not seenAttackers[r] then
            seenAttackers[r] = true
            local rarity, name = "?", "?"
            pcall(function() rarity = tostring(EnumValueToString("gamedataNPCRarity", EnumInt(attacker:GetNPCRarity()))) end)
            pcall(function() name = GetLocalizedTextByKey(attacker:GetDisplayName()) end)
            Ledger.debug(("Hit by %s (%s, %s)%s"):format(r, rarity, tostring(name),
                Config.STORY_BOSSES[r] and " [story boss]" or ""))
        end
    end)
end

function Run.clearBossHit() lastBossHit = nil end

-- Boss sequences (Config.BOSS_SEQUENCES): started when their start step is tracked, ended when
-- their end quest is. Kept as a quest fact so it's saved with the game.
local function seqFact(seq) return "ironmanlite_seq_" .. seq.id end

local function activeSequence()
    for _, seq in ipairs(Config.BOSS_SEQUENCES) do
        if getFact(seqFact(seq)) == 1 then return seq end
    end
    return nil
end

-- Set once a second from the tracked step: playing as someone other than V (Config.NOT_V_STEPS).
local otherCharacterStep = nil

-- True while V isn't the one playing: Johnny, or another character's flashback.
local function notV(player)
    if otherCharacterStep then return true end
    local ok, yes = pcall(function() return player:IsReplacer() end)
    return ok and yes
end

local seqTimer = 0
function Run.pollSequences(delta)
    seqTimer = seqTimer + delta
    if seqTimer < 1 then return end
    seqTimer = 0
    pcall(function()
        local q, o = trackedStep()
        local other = q and Config.NOT_V_STEPS[q .. "/" .. o] or nil
        if other ~= otherCharacterStep then
            otherCharacterStep = other
            local msg = other and ("Playing as another character (" .. q .. "/" .. o .. ")") or "Playing as V again"
            log(msg)
            Ledger.debug(msg)
        end
        if not q then return end
        for _, seq in ipairs(Config.BOSS_SEQUENCES) do
            local on = getFact(seqFact(seq)) == 1
            if not on and q == seq.quest and o == seq.start then
                setFact(seqFact(seq), 1)
                log("Boss sequence started: " .. seq.id)
                Ledger.debug("Boss sequence started: " .. seq.id)
            elseif on and q == seq.endQuest then
                setFact(seqFact(seq), 0)
                log("Boss sequence ended: " .. seq.id)
                Ledger.debug("Boss sequence ended: " .. seq.id)
            end
        end
    end)
end

-- Test builds: writes the tracked mission step to the log on request.
function Run.noteStep()
    local q, o = trackedStep()
    local msg
    if q then
        msg = ("Mission step: %s / %s%s"):format(q, o,
            (Config.STORY_BOSS_STEPS[q .. "/" .. o] and " [story boss step]" or "")
            .. (Config.SETPIECE_STEPS[q .. "/" .. o] and " [set piece]" or "")
            .. (activeSequence() and (" [in boss sequence " .. activeSequence().id .. "]") or "")
            .. (Config.NOT_V_STEPS[q .. "/" .. o] and " [not V]" or ""))
    else
        msg = "Mission step: no tracked objective"
    end
    pcall(function()
        local p = Game.GetPlayer()
        msg = msg .. (" | player %s%s"):format(TDBID.ToStringDEBUG(p:GetRecordID()), p:IsReplacer() and " (replacer)" or "")
    end)
    log(msg)
    Ledger.debug(msg)
    return msg
end

-- Records who killed V and the job being tracked, to check the list of story boss fights
-- (story bosses, whose deaths are exempt). Diagnostic only for now.
local lastKillerNote = 0
function Run.noteKiller(evt)
    if os.time() - lastKillerNote < 3 then return end
    lastKillerNote = os.time()
    local ok, err = pcall(function()
        local killer = evt and evt.instigator
        local record, rarity, name = "none", "?", "?"
        if killer and IsDefined(killer) then
            pcall(function() record = TDBID.ToStringDEBUG(killer:GetRecordID()) end)
            pcall(function() rarity = tostring(EnumValueToString("gamedataNPCRarity", EnumInt(killer:GetNPCRarity()))) end)
            pcall(function() name = GetLocalizedTextByKey(killer:GetDisplayName()) end)
            if name == "" or name == "?" then pcall(function() name = killer:GetDisplayName() end) end
        end
        local q, o = trackedStep()
        local job = q and (q .. " / " .. o) or "?"
        local msg = ("Killed by %s [%s, rarity %s] during %s"):format(tostring(name), record, rarity, job)
        log(msg)
        Ledger.debug(msg)
    end)
    if not ok then log("Couldn't record the killer: " .. tostring(err)) end
end

function Run.onDeath(source)
    if not state.active or state.deathHandled then return end

    local player = Game.GetPlayer()
    if player and notV(player) then
        log("Death while playing as Johnny or another character: not counted.")
        state.deathHandled = true
        return
    end

    state.deathHandled = true
    local elapsed = os.time() - state.loadTime
    if elapsed < Config.DEATH_GRACE_SECONDS then
        log(("Death %ds after load: within grace period, not counted."):format(elapsed))
        GameHUD.ShowWarning("Relic: Engram still syncing. No backup used.", 8)
        return
    end

    -- Story boss fights don't use a backup (unless the difficulty says they count): recognised
    -- by the boss having hit V just now, or by the mission step.
    local q, o = trackedStep()
    local key = q and (q .. "/" .. o)
    local seq = activeSequence()
    local step = key and Config.STORY_BOSS_STEPS[key] or (seq and seq.label)
    local bossHit = lastBossHit and os.time() - lastBossHit.at <= Config.BOSS_HIT_WINDOW
    if (bossHit or step) and currentValues().boss == 1 then
        local who = bossHit and Config.STORY_BOSSES[lastBossHit.record] or step
        lastBossHit = nil
        Run.disarm()
        Ledger.addEvent(state.runId, "boss_exempt", playerLevel())
        log("Death to a story boss (" .. who .. "): not counted.")
        GameHUD.ShowWarning("Relic: Engram held through the fight. No backup used.", 10)
        return
    end

    -- Set pieces don't use a backup when the difficulty says so.
    local setpiece = key and Config.SETPIECE_STEPS[key]
    if setpiece and currentValues().sp == 1 then
        Run.disarm()
        Ledger.addEvent(state.runId, "setpiece_exempt", playerLevel())
        log("Death in a set piece (" .. setpiece .. ", " .. key .. "): not counted.")
        GameHUD.ShowWarning("Relic: Engram held through the set piece. No backup used.", 10)
        return
    end

    Run.disarm()
    local flatlined, livesAfter = Run.recordDeath(state.runId, getFact(Config.FACT.diff), getFact(Config.FACT.bought),
        playerLevel(), source)

    if flatlined then
        state.active = false
        state.statusText = "Hardcore run over (flatlined). Playing on as a standard run."
        GameHUD.ShowWarning("FLATLINED. No backup to restore. Hardcore run over.", 12)
    else
        state.statusText = livesLine()
        GameHUD.ShowWarning(("Relic: Engram restored from backup. %d remaining."):format(livesAfter), 10)
    end
end

-- Records a death for a run, using the given save values (difficulty, lives bought).
-- Returns flatlined, livesAfter.
function Run.recordDeath(runId, diffIndex, bought, level, source)
    local livesBefore = startLives(runId) + bought - Ledger.countDeaths(runId)
    Ledger.addEvent(runId, "death", level)
    log(("Death recorded for run %d (%s). Lives before: %d."):format(runId, source, livesBefore))
    if livesBefore <= 0 then
        Ledger.addEvent(runId, "flatline", level)
        Ledger.setStatus(runId, "flatlined")
        return true, livesBefore - 1
    end
    return false, livesBefore - 1
end

-- ---------------------------------------------------------------------------
-- Rage-quit protection
-- ---------------------------------------------------------------------------

local function inCombat(player)
    local defs = Game.GetAllBlackboardDefs()
    local bb = Game.GetBlackboardSystem():GetLocalInstanced(player:GetEntityID(), defs.PlayerStateMachine)
    if not bb then return false end
    return bb:GetInt(defs.PlayerStateMachine.Combat) == EnumInt(gamePSMCombat.InCombat)
end

-- Save lock during police chases. Vanilla already locks saving while wanted (PreventionSystem);
-- mods such as NCPDPPE lift that. This adds Ironman Lite's own lock through the game's
-- SaveLocksManager, independent of the police system, so it applies either way. Locks aren't
-- saved, so a load always starts unlocked.
local CHASE_LOCK = "IronmanLiteChase"
local function setChaseLock(on)
    if on == state.chaseLocked then return end
    local ok, err = pcall(function()
        -- CET supplies the GameInstance argument of static script functions itself.
        if on then
            SaveLocksManager.RequestSaveLockAdd(CName.new(CHASE_LOCK))
        else
            SaveLocksManager.RequestSaveLockRemove(CName.new(CHASE_LOCK))
        end
    end)
    if ok then
        state.chaseLocked = on
        log(on and "Saving locked during police chase." or "Chase save lock removed.")
    elseif not state.chaseLockErrorLogged then
        state.chaseLockErrorLogged = true
        log("Couldn't set the chase save lock: " .. tostring(err))
    end
end
Run._setChaseLock = setChaseLock

-- Police wanted level (number of stars). Tries the HUD's wanted-bar data first, then the
-- police system. Returns the level and which source worked, or nil if neither could be read.
-- In a braindance V isn't really there: nothing primes, and the indicator shows grey.
local function inBraindance()
    local ok, yes = pcall(function()
        return Game.GetScriptableSystemsContainer():Get(CName.new("BraindanceSystem")):GetIsInBraindance()
    end)
    return ok and yes == true
end
Run.inBraindance = inBraindance

local function wantedLevel(player)
    local ok, level = pcall(function()
        local defs = Game.GetAllBlackboardDefs()
        return Game.GetBlackboardSystem():Get(defs.UI_WantedBar):GetInt(defs.UI_WantedBar.CurrentWantedLevel)
    end)
    local okP, heat = pcall(function()
        local prevention = Game.GetScriptableSystemsContainer():Get(CName.new("PreventionSystem"))
        return EnumInt(prevention:GetHeatStage())
    end)
    if okP and type(heat) ~= "number" then okP = false end
    if ok and type(level) == "number" then
        -- The HUD's value can go stale while the HUD isn't showing (braindances, scenes):
        -- if the police system says the chase is over, believe it.
        if level > 0 and okP and heat == 0 then return 0, "prevention" end
        return level, "hud"
    end
    if okP then return heat, "prevention" end
    return nil, nil
end

-- Regular health bar as a percentage. Overshield (the yellow bar) is ignored.
local function healthPercent(player)
    return Game.GetStatPoolsSystem():GetStatPoolValue(player:GetEntityID(), gamedataStatPoolType.Health, true) or 100
end

-- Primed/stable messages default to off: the HUD indicator shows the same thing.
local function showPref(key)
    return Ledger.getPref(key, 0) == 1
end

-- announce: show the "stable" message (combat over, saved, or released). Silent otherwise.
function Run.disarm(announce)
    if state.armed then
        state.armed = false
        Ledger.clearArmed()
        log("Disarmed.")
        if announce and showPref("show_stable") then
            GameHUD.ShowMessage("Relic: Engram backup stable", 4)
        end
    end
end

-- Healing item charges as a percentage (100 = full), or nil if it can't be read.
local function healingChargesPercent(player)
    local ok, value = pcall(function()
        return Game.GetStatPoolsSystem():GetStatPoolValue(player:GetEntityID(), gamedataStatPoolType.HealingItemsCharges, true)
    end)
    if ok then return value end
    return nil
end

local function arm(reason)
    if state.armed then return end
    state.armed = true
    Ledger.setArmed(state.runId, getFact(Config.FACT.diff), getFact(Config.FACT.bought), playerLevel())
    Ledger.setArmedAllowance(Config.ALLOWED_OUTAGES)
    state.armRefreshTimer = 0
    log("Armed: " .. reason)
    if showPref("show_primed") then
        GameHUD.ShowMessage("Relic: Engram backup primed", 4)
    end
end

function Run.pollArming(delta)
    state.armPollTimer = state.armPollTimer + delta
    if state.armPollTimer < Config.ARM_POLL_SECONDS then return end
    local elapsed = state.armPollTimer
    state.armPollTimer = 0

    local player = Game.GetPlayer()
    if state.resume then
        if not state.active then return end -- wait for the run to be read after the reload
        local row = state.resume
        state.resume = nil
        if row.run_id == state.runId then
            state.armed = true
            state.armHold = Config.ARM_HOLD_SECONDS
            state.armRefreshTimer = 0
            state.armReason = nil
        else
            Ledger.clearArmed()
        end
    end
    if not state.active or state.deathHandled or not player or notV(player) or inBraindance() then
        if state.armed and inBraindance() then log("Braindance: backup stood down.") end
        Run.disarm()
        state.released = false
        if state.chaseLocked and player then setChaseLock(false) end
        return
    end

    playerLevel() -- keeps the cached level current
    local ok, combat, health = pcall(function()
        return inCombat(player), healthPercent(player)
    end)
    if not ok then
        state.checkFailures = state.checkFailures + 1
        if state.checkFailures == 1 or state.checkFailures == Config.ARM_MAX_CHECK_FAILURES then
            log("Arming check failed: " .. tostring(combat))
        end
        -- Fail safe: if the checks keep failing, stand down rather than risk a false death.
        if state.checkFailures >= Config.ARM_MAX_CHECK_FAILURES and state.armed then
            log("Standing down after repeated check failures.")
            Run.disarm(false)
        end
        return
    end
    state.checkFailures = 0

    -- Keep the primed state's timestamp fresh, so a stale one can be recognised later.
    if state.armed then
        state.armRefreshTimer = state.armRefreshTimer + elapsed
        if state.armRefreshTimer >= Config.ARM_REFRESH_SECONDS then
            state.armRefreshTimer = 0
            Ledger.touchArmed()
        end
    end

    -- Track health loss for the stuck-combat release.
    state.quietTime = (state.quietTime or 0) + elapsed
    if state.lastHealth and health < state.lastHealth - 0.5 then
        state.quietTime = 0
        if state.released then
            state.released = false
            log("Took damage after a release: combat counts again.")
        end
    end
    state.lastHealth = health
    state.inCombatNow = combat

    if Config.DEV and combat ~= state.lastCombat then
        state.lastCombat = combat
        log(("Combat state: %s (health %.0f%%)"):format(tostring(combat), health or 0))
    end

    -- Nothing primes during the grace period after a load, so a player can try several saves
    -- (for example after a death mid-chase) without leaving one counting against them.
    if os.time() - state.loadTime < Config.DEATH_GRACE_SECONDS then
        if state.armed then Run.disarm(false) end
        return
    end

    -- Medium and Hard: police stars keep the backup primed until they're lost.
    local wanted = false
    if currentValues().wanted == 1 then
        local level, source = wantedLevel(player)
        if level == nil then
            if not state.wantedUnreadableLogged then
                state.wantedUnreadableLogged = true
                log("Wanted level can't be read: police stars won't prime the backup.")
            end
        else
            wanted = level > 0
            state.wantedNow = wanted
            state.wantedStars = level
            if Config.DEV and (level ~= state.lastWanted or source ~= state.lastWantedSource) then
                state.lastWanted, state.lastWantedSource = level, source
                log(("Wanted level: %d (read via %s)"):format(level, source))
            end
        end
    end

    setChaseLock(wanted and Ledger.getPref("block_chase_saves", 1) == 1)

    if not combat and not wanted then
        state.released = false
        if state.armed then
            state.armHold = state.armHold - elapsed
            if state.armHold <= 0 then Run.disarm(true) end
        end
        return
    end

    -- The stuck-combat release never applies while the police are after V.
    if state.released and not wanted then return end
    if wanted then state.released = false end

    state.armHold = Config.ARM_HOLD_SECONDS
    if not state.armed then
        state.quietTime = 0
        arm(wanted and not combat and "wanted by the police." or "in combat.")
        state.armReason = nil
    end
    local reason = (combat and "c" or "") .. (wanted and ("w" .. (state.wantedStars or 0)) or "")
    if reason ~= state.armReason then
        state.armReason = reason
        Ledger.setArmedReason(combat, wanted and state.wantedStars or 0)
    end

    -- Stuck-combat release.
    if not wanted and state.quietTime >= Config.STALE_COMBAT_SECONDS and health >= 99.5 then
        local charges = healingChargesPercent(player)
        if charges == nil or charges >= 99.5 then
            state.released = true
            Run.disarm(true)
            log(("Released from quiet combat (no damage for %.0fs, health %.0f%%, charges %s)."):format(
                state.quietTime, health, charges and ("%.0f%%"):format(charges) or "unreadable"))
        end
    end
end

-- A save after combat has ended (including a quicksave during the hold) ends arming at once.
function Run.onSaved()
    if state.armed and not state.inCombatNow and not state.wantedNow then
        log("Saved after combat: disarmed.")
        Run.disarm(true)
    end
end

function Run.isArmed()
    return state.armed
end

function Run.lossMessage(chase, flatlined, livesAfter)
    local cause = chase and "NCPD severed the primed engram." or "Connection to primed engram lost."
    if flatlined then return "Relic: " .. cause .. " FLATLINED. Hardcore run over." end
    return ("Relic: %s Backup used. %d remaining."):format(cause, livesAfter)
end

-- CET is shutting down with a game in progress. This is either "Reload all mods" or the game
-- closing, and they can't be told apart here. A primed state is left in place, marked as a
-- clean shutdown: a reload picks it up again (Run.resumeAfterReload), and a real exit is
-- counted at the next start (Run.resolveLeftoverArm) exactly as leaving would have been.
function Run.onShutdown()
    if state.active and state.armed and not state.deathHandled then
        Ledger.setArmedReason(state.inCombatNow, state.wantedNow and state.wantedStars or 0)
        Ledger.setArmedClosed(1)
        log("Shutting down while primed: kept for a reload, counted at next start if the game closed.")
        return
    end
    Run.onLeaveSession("game closed")
end

-- After "Reload all mods" mid-game: the primed state from before the reload carries on.
-- No load grace either, since nothing was loaded: a reload can't clear priming or buy time.
function Run.resumeAfterReload()
    state.loadTime = 0
    state.reloaded = true
    local row = Ledger.getArmed()
    if not row then return end
    if (row.closed or 0) == 1 and os.time() - row.ts <= 120 then
        state.resume = row
        Ledger.setArmedClosed(0)
        log("Mods reloaded while primed: still primed.")
    else
        Ledger.clearArmed()
    end
end

-- The session is ending (loading a save, quitting to menu) or the game is closing.
function Run.onLeaveSession(reason)
    if state.active and state.armed and not state.deathHandled then
        state.deathHandled = true
        local chase = state.wantedNow and not state.inCombatNow
        local flatlined, livesAfter = Run.recordDeath(state.runId, getFact(Config.FACT.diff), getFact(Config.FACT.bought),
            playerLevel(), (chase and "left a police chase: " or "left session while armed: ") .. reason)
        pendingMessages[state.runId] = Run.lossMessage(chase, flatlined, livesAfter)
    end
    Run.disarm()
end

-- On startup: an armed state left over from the last session means the game closed mid-fight
-- without a clean exit. The native plugin says whether that was a crash or freeze.
function Run.resolveLeftoverArm()
    -- The plugin's report is about the previous launch of the game, and stays the same for this
    -- whole launch. A mods reload outside a game (menu or loading screen) runs this again, so
    -- remember which report has been handled: the previous launch's last heartbeat identifies it.
    local beat = Native.lastBeat()
    local sameLaunch = false
    if beat ~= nil then
        beat = math.floor(beat)
        sameLaunch = Ledger.getPref("startup_checked_beat", -1) == beat
        Ledger.setPref("startup_checked_beat", beat)
    end

    local row = Ledger.getArmed()
    if not row then
        local exit = Native.lastExit()
        if sameLaunch then return end
        if exit == "crash" or exit == "hang" then
            log(("Previous session ended in a %s while the backup wasn't primed: nothing to forgive."):format(exit))
        end
        return
    end
    Ledger.clearArmed()

    local run = Ledger.getRun(row.run_id)
    if not run or run.status ~= "active" then return end

    -- In the same launch the plugin's report is stale: nothing crashed, so nothing to forgive.
    local exit = sameLaunch and "clean" or Native.lastExit()
    log(("Leftover armed state for run %d. Previous session ended: %s."):format(row.run_id, tostring(exit)))

    -- The game was closed normally while primed (seen at shutdown): counts like leaving.
    if (row.closed or 0) == 1 then
        local chase = (row.combat or 1) == 0 and (row.stars or 0) > 0
        local flatlined, livesAfter = Run.recordDeath(row.run_id, row.difficulty, row.bought, row.level,
            chase and "left a police chase: game closed" or "left session while armed: game closed")
        pendingMessages[row.run_id] = Run.lossMessage(chase, flatlined, livesAfter)
        return
    end

    -- Only a primed state that was still being refreshed when the game stopped counts.
    -- One that lagged the game's last heartbeat was left behind by a bug: ignore it.
    local beat = Native.lastBeat()
    if beat and row.ts < beat - Config.ARM_STALE_SECONDS then
        local msg = ("Leftover primed state is stale (%ds older than the last heartbeat): ignored."):format(beat - row.ts)
        log(msg)
        if Config.DEV then
            table.insert(pendingDiagnostics, ("[Ironman Lite test build] Last session ended with a stale primed state for run %d (%ds out of date). Not counted. Likely a missed disarm: please report it."):format(row.run_id, beat - row.ts))
        end
        return
    end

    if exit == "crash" or exit == "hang" then
        Ledger.addEvent(row.run_id, exit == "crash" and "forgiven_crash" or "forgiven_hang", row.level)
        pendingMessages[row.run_id] = exit == "crash"
            and "Relic: Primed link dropped by a system fault. Engram intact. No backup used."
            or "Relic: Primed link froze and dropped. Engram intact. No backup used."
        return
    end

    -- Without the native plugin (exit == nil) a crash can't be told from a killed process,
    -- so a small allowance applies. With it, an unclassified exit means the process was
    -- killed while responsive, which counts.
    if exit == nil then
        local used = Ledger.countKind(row.run_id, "forgiven_allowance")
        local allowance = Config.ALLOWED_OUTAGES
        if used < allowance then
            Ledger.addEvent(row.run_id, "forgiven_allowance", row.level)
            pendingMessages[row.run_id] = ("Relic: Sync interrupted. No backup used (allowed outage %d of %d)."):format(used + 1, allowance)
            return
        end
    end

    local chase = (row.combat or 1) == 0 and (row.stars or 0) > 0
    local flatlined, livesAfter = Run.recordDeath(row.run_id, row.difficulty, row.bought, row.level,
        (chase and "game closed during a police chase (" or "game closed while armed (") .. tostring(exit) .. ")")
    pendingMessages[row.run_id] = Run.lossMessage(chase, flatlined, livesAfter)
end

-- Difficulty values for starting or switching to a tier (custom comes from the settings).
local function valuesFor(index)
    if index == Difficulty.CUSTOM then return Difficulty.customFromPrefs(Ledger.getPref) end
    return Difficulty.TIERS[index]
end

local function applyDifficulty(index, values)
    setFact(Config.FACT.diff, index)
    if index == Difficulty.CUSTOM then Difficulty.writeCustom(values, setFact) end
end

-- Test build: start a run on the current save.
function Run.startTestRun(index)
    if not Config.DEV then return false, "Only available in the test build." end
    if getFact(Config.FACT.run) ~= 0 then
        return false, "This save already belongs to a run."
    end
    local values = valuesFor(index)
    if not values then return false, "Unknown difficulty." end
    local runId = newRunId()
    local level = playerLevel()
    if not Ledger.createRun(runId, true, index, level, values.lives) then
        return false, "Couldn't write to the ledger. Check the log."
    end
    setFact(Config.FACT.run, runId)
    applyDifficulty(index, values)
    setFact(Config.FACT.lowest, Difficulty.rankFor(index, values))
    setFact(Config.FACT.bought, 0)
    setFact(Config.FACT.upgrades, 0)
    setFact(Config.FACT.test, 1)
    setFact(Config.FACT.announced, 1)
    log(("Test run %d started at level %d on %s."):format(runId, level, Difficulty.rankLabel(Difficulty.rankFor(index, values))))
    Run.evaluate(false)
    -- A fresh run isn't in grace.
    state.loadTime = 0
    return true, ("Test run started on %s. Save now to keep it. %s"):format(Difficulty.rankLabel(Difficulty.rankFor(index, values)), livesLine())
end

-- Change the loaded run's difficulty. Lives don't change; storage and prices follow the new
-- difficulty. The lowest difficulty ever played is kept for the leaderboard.
function Run.changeDifficulty(index, values)
    if not state.active then return false, "No active run on this save." end
    values = values or valuesFor(index)
    if not values then return false, "Unknown difficulty." end
    local oldRank = Run.currentRank()
    local newRank = Difficulty.rankFor(index, values)
    applyDifficulty(index, values)
    local lowest = getFact(Config.FACT.lowest)
    -- A run from before this record existed: start it from the difficulty it was on.
    if lowest == 0 then lowest = oldRank end
    if newRank < lowest or getFact(Config.FACT.lowest) == 0 then
        lowest = math.min(lowest, newRank)
        setFact(Config.FACT.lowest, lowest)
    end
    Ledger.addEvent(state.runId, "difficulty", newRank)
    log(("Difficulty changed from %s to %s (lowest played: %s)."):format(
        Difficulty.rankLabel(oldRank), Difficulty.rankLabel(newRank), Difficulty.rankLabel(lowest)))
    local note = newRank > oldRank and " Raising difficulty doesn't change the leaderboard record." or ""
    return true, ("Difficulty is now %s. Leaderboard record: %s.%s"):format(
        Difficulty.rankLabel(newRank), Difficulty.rankLabel(lowest), note)
end

-- The difficulty the settings page edits: the loaded run's, or the one new runs will use.
-- Returns index, values (a copy), and whether it's an active run's.
function Run.difficultyBase()
    local index, values
    if state.active then
        index = getFact(Config.FACT.diff)
        if index == 0 then index = Difficulty.DEFAULT end
        values = currentValues()
    else
        index = Ledger.getPref("new_difficulty", Difficulty.DEFAULT)
        values = valuesFor(index) or Difficulty.TIERS[Difficulty.DEFAULT]
    end
    local copy = {}
    for _, p in ipairs(Difficulty.PARAMS) do copy[p.key] = values[p.key] or 0 end
    return index, copy, state.active
end

-- Prices and limits for the Current run rows. Purchases themselves come in stage 4.
Run.STORAGE_UPGRADES = { { cost = 100, level = 1 }, { cost = 200, level = 20 }, { cost = 300, level = 30 } }
function Run.economy()
    if not state.active then return nil end
    local values = currentValues()
    local run = Ledger.getRun(state.runId)
    local level = playerLevel()
    local gained = math.max(0, level - ((run and run.start_level) or level))
    if getFact(Config.FACT.dogtown) == 1 then gained = gained + Config.DOGTOWN_LEVEL_OFFSET end
    local lives, storage = Run.computeLives()
    local e = { level = level, gained = gained, lives = lives, storage = storage,
        bought = getFact(Config.FACT.bought), upgrades = getFact(Config.FACT.upgrades), values = values }
    e.canBuy = values.cap ~= 3
    e.outagesUsed = Ledger.countKind(state.runId, "forgiven_allowance")
    e.outagesTotal = Config.ALLOWED_OUTAGES
    e.price = values.rate * (1 + gained)
    e.storageFull = lives >= storage
    -- Backups the purchase limit allows right now (nil: no limit), and the next level's price.
    if values.cap == 1 then
        e.available = math.max(0, gained - e.bought)
    elseif values.cap == 2 then
        e.available = getFact(Config.FACT.lastbuy) >= level and 0 or 1
    end
    e.nextPrice = values.rate * (2 + gained)
    e.storageAllowed = values.storage == 1
    e.nextUpgrade = Run.STORAGE_UPGRADES[e.upgrades + 1]
    -- Test builds can buy every storage upgrade regardless of level.
    e.upgradeUnlocked = e.nextUpgrade ~= nil and (Config.DEV or level >= e.nextUpgrade.level)
    e.money = Run.money()
    -- Act 1 set to "deaths cost eddies": a one-off fee of (Act 1 deaths x backup price at the
    -- time of paying) must be paid to Viktor before any backup can be bought.
    e.act1Deaths = getFact(Config.FACT.act1deaths)
    e.act1Owed = values.act1 == 1 and e.act1Deaths > 0 and getFact(Config.FACT.act1paid) == 0
    e.act1Fee = e.act1Owed and e.act1Deaths * e.price or 0
    return e
end

---------------------------------------------------------------------------------------------
-- Buying from Viktor (backups and relic storage upgrades). Prices are in thousands.
---------------------------------------------------------------------------------------------

local MONEY = "Items.money"

function Run.money()
    local ok, n = pcall(function()
        return Game.GetTransactionSystem():GetItemQuantity(Game.GetPlayer(), ItemID.FromTDBID(TweakDBID.new(MONEY)))
    end)
    return ok and n or 0
end

local function takeMoney(amount)
    return pcall(function()
        Game.GetTransactionSystem():RemoveItem(Game.GetPlayer(), ItemID.FromTDBID(TweakDBID.new(MONEY)), amount)
    end)
end

-- Whether a backup can be bought now: ok, price (k), and a short reason when it can't.
function Run.backupOffer()
    local e = Run.economy()
    if not e then return false, 0, "no hardcore run" end
    if not e.canBuy then return false, e.price, "not sold on this difficulty" end
    if e.act1Owed then
        if e.money < e.act1Fee * 1000 then return false, e.act1Fee, "Act 1 debt unpaid, not enough eddies", true end
        return true, e.act1Fee, nil, true
    end
    if e.storageFull then return false, e.price, "relic storage full" end
    if e.available == 0 then return false, e.price, ("next at level %d"):format(e.level + 1) end
    if e.money < e.price * 1000 then return false, e.price, "not enough eddies" end
    return true, e.price
end

function Run.storageOffer()
    local e = Run.economy()
    if not e then return false, 0, "no hardcore run" end
    if not e.storageAllowed then return false, 0, "not available on this difficulty" end
    if not e.nextUpgrade then return false, 0, "fully upgraded" end
    local price = e.nextUpgrade.cost
    if not e.upgradeUnlocked then return false, price, ("from level %d"):format(e.nextUpgrade.level) end
    if e.money < price * 1000 then return false, price, "not enough eddies" end
    return true, price
end

function Run.buyBackup()
    local ok, price, why, isDebt = Run.backupOffer()
    if not ok then return false, "Can't buy a backup: " .. why .. "." end
    if not takeMoney(price * 1000) then return false, "Couldn't take payment." end
    if isDebt then
        setFact(Config.FACT.act1paid, 1)
        Ledger.addEvent(state.runId, "paid_act1", playerLevel())
        log(("Paid the Act 1 debt: %dk."):format(price))
        return true, "Act 1 debt settled. Backups available."
    end
    setFact(Config.FACT.bought, getFact(Config.FACT.bought) + 1)
    setFact(Config.FACT.lastbuy, playerLevel())
    Ledger.addEvent(state.runId, "bought_backup", playerLevel())
    local lives, storage = Run.computeLives()
    log(("Bought a backup for %dk. %d of %d stored."):format(price, lives, storage))
    return true, ("Engram backed up. %d of %d stored."):format(lives, storage)
end

function Run.buyStorage()
    local ok, price, why = Run.storageOffer()
    if not ok then return false, "Can't upgrade storage: " .. why .. "." end
    if not takeMoney(price * 1000) then return false, "Couldn't take payment." end
    setFact(Config.FACT.upgrades, getFact(Config.FACT.upgrades) + 1)
    Ledger.addEvent(state.runId, "bought_storage", playerLevel())
    local lives, storage = Run.computeLives()
    log(("Bought a storage upgrade for %dk. Storage now %d."):format(price, storage))
    return true, ("Relic storage expanded to %d."):format(storage)
end

function Run.currentRank()
    local index = getFact(Config.FACT.diff)
    if index == 0 then index = Difficulty.DEFAULT end
    return Difficulty.rankFor(index, currentValues())
end

function Run.lowestRank()
    local lowest = getFact(Config.FACT.lowest)
    if lowest == 0 then lowest = Run.currentRank() end
    return lowest
end

-- Test build: undo one counted death. Also revives a run that flatlined.
function Run.restoreLife()
    if not Config.DEV then return false, "Only available in the test build." end
    if state.runId == 0 then return false, "No run on this save." end
    local run = Ledger.getRun(state.runId)
    if not run then return false, "This save's run isn't in the ledger." end
    if run.status ~= "active" and run.status ~= "flatlined" then
        return false, ("Run is %s; it can't be restored."):format(run.status)
    end
    if Ledger.countDeaths(state.runId) == 0 then return false, "No deaths to undo." end
    Ledger.addEvent(state.runId, "restore", playerLevel())
    if run.status == "flatlined" then
        Ledger.setStatus(state.runId, "active")
    end
    Run.evaluate(false)
    return true, "Life restored. " .. Run.shortStatus()
end

function Run.forfeit()
    if not state.active then return false, "No active run on this save." end
    Ledger.addEvent(state.runId, "forfeit", playerLevel())
    Ledger.setStatus(state.runId, "forfeit")
    state.active = false
    state.statusText = "Hardcore run over (forfeit). Playing on as a standard run."
    return true, "Run forfeited. Playing on as a standard run."
end

-- Short form for the settings menu rows.
function Run.shortStatus()
    if state.active then
        local lives, maxLives = Run.computeLives()
        local diff = Difficulty.rankLabel(Run.currentRank())
        if lives < 0 then return ("%s, backups %d (deficit)"):format(diff, lives) end
        return ("%s, backups %d / %d"):format(diff, lives, maxLives)
    end
    if state.runId == 0 then return "No run on this save" end
    local run = Ledger.getRun(state.runId)
    if not run then return "Run not in ledger" end
    return ("Run ended (%s)"):format(run.status)
end

-- Lets the settings page redraw its status rows when something changes.
local changeListener = nil
function Run.onChange(fn) changeListener = fn end
local function notifyChange() if changeListener then pcall(changeListener) end end

-- Every state change redraws the settings rows.
for _, name in ipairs({ "evaluate", "onDeath", "forfeit", "startTestRun", "restoreLife", "changeDifficulty", "buyBackup", "buyStorage" }) do
    local inner = Run[name]
    Run[name] = function(...)
        local a, b = inner(...)
        notifyChange()
        return a, b
    end
end

function Run.status()
    if state.active then state.statusText = livesLine() end
    return state.statusText
end

-- For the HUD indicator.
function Run.hudState()
    local player = Game.GetPlayer()
    -- Hidden until Viktor has told V about the backups (test runs count as told).
    if not state.active or not player
        or (getFact(Config.FACT.announced) == 0 and getFact(Config.FACT.test) == 0) then
        return { visible = false }
    end
    local lives, maxLives = Run.computeLives()
    local text = lives >= 0 and ("%d / %d"):format(lives, maxLives) or ("%d"):format(lives)
    -- Hidden while playing as Johnny and during braindances: V's backups don't apply there.
    if notV(player) or inBraindance() then return { visible = false } end
    local mode = state.armed and "primed" or "stable"
    -- "Active" for the indicator's auto-hide: in combat, primed, or a weapon in hand.
    local weaponOut = false
    pcall(function()
        weaponOut = Game.GetTransactionSystem():GetItemInSlot(player, TweakDBID.new("AttachmentSlots.WeaponRight")) ~= nil
    end)
    -- The game shows the health and stamina bars when V is hurt, tired, in combat or holding a
    -- weapon.
    local barsHidden = false
    pcall(function()
        local pools = Game.GetStatPoolsSystem()
        local id = player:GetEntityID()
        local health = pools:GetStatPoolValue(id, gamedataStatPoolType.Health, true) or 0
        local stamina = pools:GetStatPoolValue(id, gamedataStatPoolType.Stamina, true) or 0
        barsHidden = health >= 99.5 and stamina >= 99.5 and not state.inCombatNow and not weaponOut
    end)

    local engaged = state.inCombatNow or state.armed or weaponOut

    -- Calls: the ringing panel is large and opens where the indicator sits, so hide for that.
    -- An active call only leaves a slim line (some missions keep one open throughout), so the
    -- indicator moves down below it instead.
    local ringing, onCall = false, false
    pcall(function()
        local defs = Game.GetAllBlackboardDefs()
        local v = Game.GetBlackboardSystem():Get(defs.UI_ComDevice):GetVariant(defs.UI_ComDevice.PhoneCallInformation)
        if v then
            local info = FromVariant(v)
            local phase = EnumInt(info.callPhase)
            ringing = phase == 1 -- IncomingCall
            onCall = phase == 2  -- StartCall (in progress)
        end
    end)
    if ringing and Ledger.getPref("hud_hide_calls", 1) == 1 then
        return { visible = false }
    end
    return { visible = true, text = text, mode = mode, barsHidden = barsHidden, engaged = engaged, onCall = onCall }
end

-- Whether Ironman Lite's own chase save lock is on right now.
function Run.chaseSaveLocked() return state.chaseLocked == true end

-- Fast travel rule for the loaded run: 0 allowed, 1 metro only, 2 disabled (no run: allowed).
function Run.fastTravelMode()
    if not state.active then return 0 end
    return currentValues().ft or 0
end

function Run.autodriveMode()
    if not state.active then return 0 end
    return currentValues().ad or 0
end

function Run.isActive()
    return state.active
end

return Run
