-- Ironman Lite
-- Stage 1: core loop (run ID in quest facts, external ledger, death detection, lives on load).
-- Stage 2: native plugin bridge (signing, crash/freeze detection) and rage-quit protection.

local Config = require("config")
local Ledger = require("ledger")
local Native = require("native")
local Run = require("run")
local Settings = require("settings")
local Viktor = require("viktor")
local FastTravel = require("fasttravel")
local Autodrive = require("autodrive")
local ChaseTimer = require("chasetimer")
local Hud = require("hud")
local GameSession = require("lib/GameSession")
local Cron = require("lib/Cron")

local pendingEvaluate = nil

local function scheduleEvaluate()
    Run.markLoaded()
    Hud.reset()
    ChaseTimer.reset()
    if pendingEvaluate then Cron.Halt(pendingEvaluate) end
    pendingEvaluate = Cron.After(Config.LOAD_MESSAGE_DELAY, function()
        pendingEvaluate = nil
        if GameSession.IsLoaded() then
            Run.evaluate(true)
        end
    end)
end

registerForEvent("onInit", function()
    spdlog.info(("[IronmanLite] %s initialising (test build: %s)"):format(Config.VERSION, tostring(Config.DEV)))

    Ledger.init()
    Native.init()

    if GameSession.IsLoaded() then
        -- CET was reloaded mid-game: the armed state belongs to this process, not a previous one.
        Ledger.clearArmed()
    else
        Run.resolveLeftoverArm()
    end

    GameSession.OnStart(function() scheduleEvaluate() end)
    GameSession.OnEnd(function()
        Run.onLeaveSession("session ended")
        Run.markLoaded()
        Hud.reset()
        ChaseTimer.reset()
        FastTravel.reset()
        Settings.refresh()
    end)

    -- Two death signals; Run.onDeath counts only one per life.
    GameSession.OnDeath(function() Run.onDeath("GameSession") end)
    Observe("ScriptedPuppet", "OnHit", function(this, evt)
        if this:IsPlayer() then Run.noteHit(evt) end
    end)
    Observe("PlayerPuppet", "OnDeath", function(_, evt)
        Run.noteKiller(evt)
        Run.onDeath("PlayerPuppet.OnDeath")
    end)

    -- Fires for manual saves, quicksaves and autosaves.
    Observe("gameuiInGameMenuGameController", "OnSavingComplete", function(_, success)
        if type(success) ~= "boolean" then success = _ end
        if success then Run.onSaved() end
    end)

    Settings.init()
    Viktor.init()
    FastTravel.init()
    Autodrive.init()

    if GameSession.IsLoaded() then
        scheduleEvaluate()
    end
end)

registerForEvent("onUpdate", function(delta)
    Native.heartbeat()
    Cron.Update(delta)
    Run.pollArming(delta)
    -- Only touch the HUD while a game is actually running (not during loads or menus).
    if GameSession.IsLoaded() then
        Hud.update(delta, Run.hudState)
        ChaseTimer.update(delta)
    end
    if Settings then Settings.tick(delta) end
    Viktor.tick(delta)
    FastTravel.tick(delta)
end)

registerForEvent("onShutdown", function()
    Run.onLeaveSession("game closed")
end)
