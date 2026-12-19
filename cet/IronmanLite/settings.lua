-- Ironman Lite: settings page (Native Settings UI, in the game's settings menu)
-- Stage 1 only has run controls. Difficulty and custom settings come in stage 3.
--
-- Native Settings UI has no text labels, and the HUD is hidden while the menu is open,
-- so status and button results are shown as the labels of two rows at the top of the page.
-- Those rows are rebuilt whenever something changes.

local Config = require("config")
local Ledger = require("ledger")
local Hud = require("hud")
local Run = require("run")
local GameHUD = require("lib/GameHUD")
local GameSession = require("lib/GameSession")

local Settings = {}

local ns = nil
local RUN_PATH = "/ironmanlite/run"

local selectedPreset = Config.DEFAULT_PRESET
local forfeitArmedAt = 0

local statusRow = nil
local actionRow = nil
local lastAction = nil   -- { short = "...", full = "..." }

local function inGame()
    return GameSession.IsLoaded()
end

local function firstSentence(msg)
    local s = msg:match("^(.-%.)%s") or msg
    if #s > 60 then s = s:sub(1, 57) .. "..." end
    return s
end

local function statusLabel()
    if not inGame() then return "Status: load a save first" end
    return "Status: " .. Run.shortStatus()
end

function Settings.refresh()
    if not ns then return end

    if statusRow then ns.removeOption(statusRow) end
    statusRow = ns.addButton(RUN_PATH, statusLabel(),
        "Engram backups for the loaded save. Refresh also shows the full status on screen once you close the menu.",
        "Refresh", 45, function()
            if inGame() then GameHUD.ShowMessage(Run.status()) end
            Settings.refresh()
        end, 1)

    if actionRow then ns.removeOption(actionRow) end
    if lastAction then
        actionRow = ns.addButton(RUN_PATH, "Last action: " .. lastAction.short, lastAction.full,
            "Clear", 45, function()
                lastAction = nil
                Settings.refresh()
            end, 2)
    else
        actionRow = nil
    end
end

local function report(msg)
    spdlog.info("[IronmanLite] " .. msg)
    lastAction = { short = firstSentence(msg), full = msg }
    Settings.refresh()
end

function Settings.init()
    ns = GetMod("nativeSettings")
    if not ns then
        spdlog.error("[IronmanLite] Native Settings UI not found; settings page unavailable.")
        return
    end

    ns.addTab("/ironmanlite", "Ironman Lite")
    ns.addSubcategory(RUN_PATH, "Current run")

    ns.addButton(RUN_PATH, "Forfeit run",
        "Ends the hardcore run for every save of it and logs it as Forfeit. The save carries on as a standard run. Press twice within 5 seconds to confirm.",
        "Forfeit", 45, function()
            if not inGame() then return report("Load a save first.") end
            if os.time() - forfeitArmedAt > 5 then
                forfeitArmedAt = os.time()
                return report("Press Forfeit again within 5 seconds to end this hardcore run.")
            end
            forfeitArmedAt = 0
            local _, msg = Run.forfeit()
            report(msg)
        end)

    -- Status display: the HUD indicator and the optional primed/stable messages.
    local SD = "/ironmanlite/status"
    ns.addSubcategory(SD, "Status display")
    ns.addSwitch(SD, "Show backup indicator",
        "Shows engram backups on the HUD (for example 2 / 3): red while the backup is primed, blue otherwise.",
        Ledger.getPref("show_hud", 1) == 1, true, function(on)
            Ledger.setPref("show_hud", on and 1 or 0)
        end)
    local posNames = {}
    for i, p in ipairs(Hud.POSITIONS) do posNames[i] = p.name end
    ns.addSelectorString(SD, "Indicator position",
        "Where the indicator sits. Fine-tune it with the offsets below.",
        posNames, Ledger.getPref("hud_position", 1), 1, function(index)
            Ledger.setPref("hud_position", index)
            Hud.relayout()
        end)
    ns.addRangeInt(SD, "Indicator horizontal offset",
        "Moves the indicator left (negative) or right (positive).",
        -400, 400, 5, Ledger.getPref("hud_nudge_x", 0), 0, function(v)
            Ledger.setPref("hud_nudge_x", v)
            Hud.relayout()
        end)
    ns.addRangeInt(SD, "Indicator vertical offset",
        "Moves the indicator away from its anchor edge (positive) or towards it (negative).",
        -400, 400, 5, Ledger.getPref("hud_nudge_y", 0), 0, function(v)
            Ledger.setPref("hud_nudge_y", v)
            Hud.relayout()
        end)
    ns.addSwitch(SD, "Indicator follows health bar",
        "Under stamina bar only: moves the indicator up while the health and stamina bars are hidden.",
        Ledger.getPref("hud_follow_bars", 1) == 1, true, function(on)
            Ledger.setPref("hud_follow_bars", on and 1 or 0)
            Hud.relayout()
        end)
    ns.addRangeInt(SD, "Indicator brightness",
        "Tones down the indicator and its glow.",
        30, 100, 5, Ledger.getPref("hud_brightness", 80), 80, function(v)
            Ledger.setPref("hud_brightness", v)
            Hud.relayout()
        end)
    ns.addSwitch(SD, "Message when backup is primed",
        "Shows 'Relic: Engram backup primed' when combat (or, on Medium and Hard, a police chase) starts. Off by default, as the indicator turns red.",
        Ledger.getPref("show_primed", 0) == 1, false, function(on)
            Ledger.setPref("show_primed", on and 1 or 0)
        end)
    ns.addSwitch(SD, "Message when backup is stable",
        "Shows 'Relic: Engram backup stable' when it's safe to leave again. Off by default, as the indicator turns blue.",
        Ledger.getPref("show_stable", 0) == 1, false, function(on)
            Ledger.setPref("show_stable", on and 1 or 0)
        end)

    if Config.DEV then
        ns.addSubcategory("/ironmanlite/test", "Test build")

        local names = {}
        for i, p in ipairs(Config.PRESETS) do names[i] = ("%s (%d lives)"):format(p.name, p.lives) end

        ns.addSelectorString("/ironmanlite/test", "Difficulty for test run",
            "Difficulty used when starting a test run on this save.",
            names, selectedPreset, Config.DEFAULT_PRESET, function(index)
                selectedPreset = index
            end)

        ns.addButton("/ironmanlite/test", "Start test run on this save",
            "Starts a hardcore run on the loaded save, flagged as a Test run. Save afterwards to keep it.",
            "Start", 45, function()
                if not inGame() then return report("Load a save first.") end
                local _, msg = Run.startTestRun(selectedPreset)
                report(msg)
            end)

        ns.addButton("/ironmanlite/test", "Restore one life",
            "Undoes one counted death for this run, including the one that ended it. Test build only.",
            "Restore", 45, function()
                if not inGame() then return report("Load a save first.") end
                local _, msg = Run.restoreLife()
                report(msg)
            end)
    end

    Run.onChange(Settings.refresh)
    Settings.refresh()
end

return Settings
