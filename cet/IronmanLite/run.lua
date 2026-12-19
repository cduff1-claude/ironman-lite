-- Ironman Lite: run logic
-- lives = starting lives + lives bought in this save - deaths in the ledger
-- Lives can go negative. A death while lives are 0 or below ends the run.

local Config = require("config")
local Ledger = require("ledger")
local Native = require("native")
local GameHUD = require("lib/GameHUD")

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
    lastArmWarning = -1000,
    lastLevel = 0,
    released = false,
    quietTime = 0,
}

-- Messages about something that happened while the run wasn't loaded (for example a death
-- from quitting while armed), shown the next time a save of that run loads.
local pendingMessages = {}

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
        return ("Relic engram backups: %d / %d"):format(lives, maxLives)
    elseif lives == 0 then
        return ("Relic engram backups: 0 / %d. Next flatline ends the run."):format(maxLives)
    else
        return ("Relic engram backups: %d (deficit). Next flatline ends the run."):format(lives)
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
        if showMessage then GameHUD.ShowMessage("Ironman Lite: run not found in ledger. Playing as a standard run.") end
        return
    end

    if run.status == "active" and not Ledger.verify(state.runId) then
        Ledger.setStatus(state.runId, "unverified")
        Ledger.addEvent(state.runId, "unverified", playerLevel())
        run.status = "unverified"
    end

    if run.status ~= "active" then
        state.statusText = ("Hardcore run ended (%s). Continuing as a standard run."):format(run.status)
        log(("Run %d is %s."):format(state.runId, run.status))
        if showMessage then GameHUD.ShowMessage("Ironman Lite: " .. state.statusText) end
        return
    end

    state.active = true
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
        GameHUD.ShowWarning("Engram stabilising. Death not counted.", 8)
        return
    end

    Run.disarm()
    local flatlined, livesAfter = Run.recordDeath(state.runId, getFact(Config.FACT.diff), getFact(Config.FACT.bought),
        playerLevel(), source)

    if flatlined then
        state.active = false
        state.statusText = "Hardcore run ended (flatlined). Continuing as a standard run."
        GameHUD.ShowWarning("FLATLINED. No engram backups left. Hardcore run over.", 12)
    else
        state.statusText = livesLine()
        GameHUD.ShowWarning(("Engram backup consumed. %d left."):format(livesAfter), 10)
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

-- Effective health: normal health plus any overshield (the yellow bar from Adrenaline Rush),
-- as a percentage of max health. Falls back to plain health if the overshield can't be read.
local function healthPercent(player)
    local pools = Game.GetStatPoolsSystem()
    local id = player:GetEntityID()
    local plain = pools:GetStatPoolValue(id, gamedataStatPoolType.Health, true) or 100
    local ok, effective, shield = pcall(function()
        local hp = pools:GetStatPoolValue(id, gamedataStatPoolType.Health, false)
        local max = pools:GetStatPoolMaxPointValue(id, gamedataStatPoolType.Health)
        local os_ = pools:GetStatPoolValue(id, gamedataStatPoolType.Overshield, false) or 0
        if not max or max <= 0 then return nil, 0 end
        return (hp + os_) / max * 100, os_
    end)
    if ok and effective then return effective, plain, shield end
    return plain, plain, 0
end

function Run.disarm()
    if state.armed then
        state.armed = false
        Ledger.clearArmed()
        log("Disarmed.")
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
    log("Armed: " .. reason)
    local now = os.time()
    if now - state.lastArmWarning >= Config.ARM_WARNING_COOLDOWN then
        state.lastArmWarning = now
        GameHUD.ShowWarning("In combat. Leaving now costs a backup.", 4)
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
    local ok, combat, effective, plain, shield = pcall(function()
        local c = inCombat(player)
        local e, p, sh = healthPercent(player)
        return c, e, p, sh
    end)
    if not ok then
        if Config.DEV and not state.armErrorLogged then
            state.armErrorLogged = true
            log("Arming check failed: " .. tostring(combat))
        end
        return
    end

    -- Track health loss for the stuck-combat release.
    state.quietTime = (state.quietTime or 0) + elapsed
    if state.lastEffective and effective < state.lastEffective - 0.5 then
        state.quietTime = 0
        if state.released then
            state.released = false
            log("Took damage after a release: combat counts again.")
        end
    end
    state.lastEffective = effective

    if Config.DEV and combat ~= state.lastCombat then
        state.lastCombat = combat
        log(("Combat state: %s (health %.0f%%, shield %.0f, effective %.0f%%)"):format(
            tostring(combat), plain or 0, shield or 0, effective or 0))
    end

    if not combat then
        state.released = false
        if state.armed then
            state.armHold = state.armHold - elapsed
            if state.armHold <= 0 then Run.disarm() end
        end
        return
    end

    if state.released then return end

    state.armHold = Config.ARM_HOLD_SECONDS
    if not state.armed then
        state.quietTime = 0
        arm("in combat.")
        return
    end

    -- Stuck-combat release.
    if state.quietTime >= Config.STALE_COMBAT_SECONDS and effective >= Config.STALE_MIN_HEALTH then
        local charges = healingChargesPercent(player)
        if charges == nil or charges >= 99.5 then
            state.released = true
            Run.disarm()
            log(("Released from quiet combat (no damage for %.0fs, effective health %.0f%%, charges %s)."):format(
                state.quietTime, effective, charges and ("%.0f%%"):format(charges) or "unreadable"))
            GameHUD.ShowWarning("Combat has gone quiet. Leaving won't cost a backup.", 5)
        end
    end
end

function Run.isArmed()
    return state.armed
end

-- The session is ending (loading a save, quitting to menu) or the game is closing.
function Run.onLeaveSession(reason)
    if state.active and state.armed and not state.deathHandled then
        state.deathHandled = true
        local flatlined, livesAfter = Run.recordDeath(state.runId, getFact(Config.FACT.diff), getFact(Config.FACT.bought),
            playerLevel(), "left session while armed: " .. reason)
        pendingMessages[state.runId] = flatlined
            and "You left a losing fight. FLATLINED. Hardcore run over."
            or ("You left a losing fight. Engram backup consumed. %d left."):format(livesAfter)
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

    if exit == "crash" or exit == "hang" then
        Ledger.addEvent(row.run_id, exit == "crash" and "forgiven_crash" or "forgiven_hang", row.level)
        pendingMessages[row.run_id] = exit == "crash"
            and "The game crashed during a fight. Death not counted."
            or "The game froze during a fight. Death not counted."
        return
    end

    if exit ~= "clean" then
        local used = Ledger.countKind(row.run_id, "forgiven_allowance")
        local allowance = preset(row.difficulty).crashAllowance or 0
        if used < allowance then
            Ledger.addEvent(row.run_id, "forgiven_allowance", row.level)
            pendingMessages[row.run_id] = ("The game closed during a fight without a crash record. Forgiven (%d of %d this run)."):format(used + 1, allowance)
            return
        end
    end

    local flatlined, livesAfter = Run.recordDeath(row.run_id, row.difficulty, row.bought, row.level, "game closed while armed (" .. tostring(exit) .. ")")
    pendingMessages[row.run_id] = flatlined
        and "The game closed during a losing fight. FLATLINED. Hardcore run over."
        or ("The game closed during a losing fight. Engram backup consumed. %d left."):format(livesAfter)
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
    state.statusText = "Hardcore run ended (forfeit). Continuing as a standard run."
    return true, "Run forfeited. Continuing as a standard run."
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

function Run.isActive()
    return state.active
end

return Run
