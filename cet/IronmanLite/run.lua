-- Ironman Lite: run logic
-- lives = starting lives + lives bought in this save - deaths in the ledger
-- Lives can go negative. A death while lives are 0 or below ends the run.

local Config = require("config")
local Ledger = require("ledger")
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

local function preset(index)
    return Config.PRESETS[index] or Config.PRESETS[Config.DEFAULT_PRESET]
end

local function newRunId()
    math.randomseed(os.time() + math.floor(os.clock() * 1000))
    return math.random(1, 2147483646)
end

-- Lives available right now, for the loaded save.
function Run.computeLives()
    local p = preset(getFact(Config.FACT.diff))
    local bought = getFact(Config.FACT.bought)
    local deaths = Ledger.countDeaths(state.runId)
    return p.lives + bought - deaths, p.lives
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
    state.active = false
    state.deathHandled = false
    state.loadTime = os.time()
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
    local we = Ledger.getWantedExit(state.runId)
    if we then
        state.pendingWanted = { stars = we.stars, difficulty = we.difficulty, bought = we.bought, level = we.level,
            deadline = math.max(state.loadTime + Config.DEATH_GRACE_SECONDS, os.time() + 3) }
        log(("Checking the loaded save against a police chase left with %d star(s)."):format(we.stars))
    else
        state.pendingWanted = nil
    end
    state.statusText = livesLine()
    log(("Run %d active. %s"):format(state.runId, state.statusText))
    if showMessage then GameHUD.ShowMessage(state.statusText) end
end

function Run.onDeath(source)
    if not state.active or state.deathHandled then return end

    local player = Game.GetPlayer()
    if player and player:IsReplacer() then
        log("Death while playing as Johnny: not counted.")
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
    local livesBefore = preset(diffIndex).lives + bought - Ledger.countDeaths(runId)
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

-- Police wanted level (number of stars). Tries the HUD's wanted-bar data first, then the
-- police system. Returns the level and which source worked, or nil if neither could be read.
local function wantedLevel(player)
    local ok, level = pcall(function()
        local defs = Game.GetAllBlackboardDefs()
        return Game.GetBlackboardSystem():Get(defs.UI_WantedBar):GetInt(defs.UI_WantedBar.CurrentWantedLevel)
    end)
    if ok and type(level) == "number" then return level, "hud" end
    ok, level = pcall(function()
        local prevention = Game.GetScriptableSystemsContainer():Get(CName.new("PreventionSystem"))
        return EnumInt(prevention:GetHeatStage())
    end)
    if ok and type(level) == "number" then return level, "prevention" end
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
    if not state.active or state.deathHandled or not player or player:IsReplacer() then
        Run.disarm()
        state.released = false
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

    -- Settle a wanted exit: the loaded save must have at least as many stars as when V left.
    if state.pendingWanted and state.active then
        local level = wantedLevel(player)
        local pw = state.pendingWanted
        if level == nil then
            log("Wanted exit: level unreadable, settled without a death.")
            Ledger.clearWantedExit(state.runId)
            state.pendingWanted = nil
        elseif level >= pw.stars then
            log(("Wanted exit settled: chase resumed with %d star(s) (left with %d)."):format(level, pw.stars))
            Ledger.clearWantedExit(state.runId)
            state.pendingWanted = nil
        elseif os.time() >= pw.deadline then
            Ledger.clearWantedExit(state.runId)
            state.pendingWanted = nil
            local flatlined, livesAfter = Run.recordDeath(state.runId, pw.difficulty, pw.bought, pw.level,
                ("left a police chase with %d star(s), loaded a save with %d"):format(pw.stars, level))
            if flatlined then
                state.active = false
                state.statusText = "Hardcore run over (flatlined). Playing on as a standard run."
                GameHUD.ShowWarning("Relic: NCPD severed the primed engram. FLATLINED. Hardcore run over.", 12)
                Run.disarm(false)
                return
            end
            GameHUD.ShowWarning(("Relic: NCPD severed the primed engram. Backup used. %d remaining."):format(livesAfter), 10)
        end
    end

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
    if preset(getFact(Config.FACT.diff)).wantedPrimes then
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

-- The session is ending (loading a save, quitting to menu) or the game is closing.
function Run.onLeaveSession(reason)
    if state.active and state.armed and not state.deathHandled
        and state.wantedNow and not state.inCombatNow and (state.wantedStars or 0) > 0 then
        -- Primed only by police stars: settled by the stars on the next save of this run that loads.
        state.deathHandled = true
        Ledger.setWantedExit(state.runId, state.wantedStars, getFact(Config.FACT.diff), getFact(Config.FACT.bought), playerLevel())
        log(("Left a police chase with %d star(s) (%s): settled at the next load of this run."):format(state.wantedStars, reason))
    elseif state.active and state.armed and not state.deathHandled then
        state.deathHandled = true
        local flatlined, livesAfter = Run.recordDeath(state.runId, getFact(Config.FACT.diff), getFact(Config.FACT.bought),
            playerLevel(), "left session while armed: " .. reason)
        pendingMessages[state.runId] = flatlined
            and "Relic: Connection to primed engram lost. FLATLINED. Hardcore run over."
            or ("Relic: Connection to primed engram lost. Backup used. %d remaining."):format(livesAfter)
    end
    Run.disarm()
end

-- On startup: an armed state left over from the last session means the game closed mid-fight
-- without a clean exit. The native plugin says whether that was a crash or freeze.
function Run.resolveLeftoverArm()
    local row = Ledger.getArmed()
    if not row then return end
    Ledger.clearArmed()

    local run = Ledger.getRun(row.run_id)
    if not run or run.status ~= "active" then return end

    local exit = Native.lastExit()
    log(("Leftover armed state for run %d. Previous session ended: %s."):format(row.run_id, tostring(exit)))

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
        pendingMessages[row.run_id] = "Relic: Sync interrupted by system fault. No backup used."
        return
    end

    -- Primed only by police stars: same as leaving the chase normally.
    if (row.combat or 1) == 0 and (row.stars or 0) > 0 then
        Ledger.setWantedExit(row.run_id, row.stars, row.difficulty, row.bought, row.level)
        log(("Game closed during a police chase (%d star(s)): settled at the next load of this run."):format(row.stars))
        return
    end

    -- Without the native plugin (exit == nil) a crash can't be told from a killed process,
    -- so a small allowance applies. With it, an unclassified exit means the process was
    -- killed while responsive, which counts.
    if exit == nil then
        local used = Ledger.countKind(row.run_id, "forgiven_allowance")
        local allowance = preset(row.difficulty).crashAllowance or 0
        if used < allowance then
            Ledger.addEvent(row.run_id, "forgiven_allowance", row.level)
            pendingMessages[row.run_id] = ("Relic: Sync interrupted. No backup used (%d of %d forgiven this run)."):format(used + 1, allowance)
            return
        end
    end

    local flatlined, livesAfter = Run.recordDeath(row.run_id, row.difficulty, row.bought, row.level, "game closed while armed (" .. tostring(exit) .. ")")
    pendingMessages[row.run_id] = flatlined
        and "Relic: Connection to primed engram lost. FLATLINED. Hardcore run over."
        or ("Relic: Connection to primed engram lost. Backup used. %d remaining."):format(livesAfter)
end

-- Test build: start a run on the current save.
function Run.startTestRun(presetIndex)
    if not Config.DEV then return false, "Only available in the test build." end
    if getFact(Config.FACT.run) ~= 0 then
        return false, "This save already belongs to a run."
    end
    local runId = newRunId()
    local level = playerLevel()
    if not Ledger.createRun(runId, true, presetIndex, level) then
        return false, "Couldn't write to the ledger. Check the log."
    end
    setFact(Config.FACT.run, runId)
    setFact(Config.FACT.diff, presetIndex)
    setFact(Config.FACT.bought, 0)
    setFact(Config.FACT.test, 1)
    log(("Test run %d started at level %d on %s."):format(runId, level, preset(presetIndex).name))
    Run.evaluate(false)
    -- A fresh run isn't in grace.
    state.loadTime = 0
    return true, ("Test run started on %s. Save now to keep it. %s"):format(preset(presetIndex).name, livesLine())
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
        if lives < 0 then return ("Backups: %d (deficit)"):format(lives) end
        return ("Backups: %d / %d"):format(lives, maxLives)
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
for _, name in ipairs({ "evaluate", "onDeath", "forfeit", "startTestRun", "restoreLife" }) do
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
    if not state.active or not player then
        return { visible = false }
    end
    local lives, maxLives = Run.computeLives()
    local text = lives >= 0 and ("%d / %d"):format(lives, maxLives) or ("%d"):format(lives)
    local mode = player:IsReplacer() and "johnny" or (state.armed and "primed" or "stable")
    -- The game shows the health and stamina bars when V is hurt, tired or in combat.
    local barsHidden = false
    pcall(function()
        local pools = Game.GetStatPoolsSystem()
        local id = player:GetEntityID()
        local health = pools:GetStatPoolValue(id, gamedataStatPoolType.Health, true) or 0
        local stamina = pools:GetStatPoolValue(id, gamedataStatPoolType.Stamina, true) or 0
        barsHidden = health >= 99.5 and stamina >= 99.5 and not state.inCombatNow
    end)
    return { visible = true, text = text, mode = mode, barsHidden = barsHidden }
end

function Run.isActive()
    return state.active
end

return Run
