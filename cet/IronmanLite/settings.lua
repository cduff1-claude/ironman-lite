-- Ironman Lite: settings page (Native Settings UI, in the game's settings menu)
--
-- Native Settings UI has no text labels, and the HUD is hidden while the menu is open,
-- so status and button results are shown as the labels of two rows at the top of the page.
-- Those rows are rebuilt whenever something changes.

local Config = require("config")
local Ledger = require("ledger")
local Hud = require("hud")
local Run = require("run")
local Difficulty = require("difficulty")
local GameHUD = require("lib/GameHUD")
local GameSession = require("lib/GameSession")

local Settings = {}

local ns = nil
local RUN_PATH = "/ironmanlite/run"

local forfeitArmedAt = 0
local changeArmedAt = 0
local selectedChange = Difficulty.DEFAULT

local statusRow = nil
local actionRow = nil
local recordRow = nil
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

    if recordRow then ns.removeOption(recordRow) end
    recordRow = nil
    if inGame() and Run.isActive() then
        recordRow = ns.addButton(RUN_PATH, "Leaderboard record: " .. Difficulty.rankLabel(Run.lowestRank()),
            "The lowest difficulty this run has been played on. Lowering difficulty lowers it; raising difficulty later doesn't raise it again.",
            "OK", 45, function() end, 2)
    end

    if actionRow then ns.removeOption(actionRow) end
    if lastAction then
        actionRow = ns.addButton(RUN_PATH, "Last action: " .. lastAction.short, lastAction.full,
            "Clear", 45, function()
                lastAction = nil
                Settings.refresh()
            end, recordRow and 3 or 2)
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

    -- Change the current run's difficulty (not to Cyberpsycho; that's start-only).
    local changeNames = { Difficulty.TIERS[1].name, Difficulty.TIERS[2].name, Difficulty.TIERS[3].name, "Custom" }
    local changeIndex = { 1, 2, 3, Difficulty.CUSTOM }
    ns.addSelectorString(RUN_PATH, "Change run difficulty to",
        "Pick a difficulty, then press Apply twice. Lives don't change; storage and prices follow the new difficulty. The leaderboard keeps the lowest difficulty played.",
        changeNames, 2, 2, function(i)
            selectedChange = changeIndex[i]
        end)
    ns.addButton(RUN_PATH, "Apply difficulty change",
        "Press twice within 5 seconds to confirm. Lowering difficulty lowers this run's leaderboard record for good.",
        "Apply", 45, function()
            if not inGame() then return report("Load a save first.") end
            if os.time() - changeArmedAt > 5 then
                changeArmedAt = os.time()
                return report(("Press Apply again within 5 seconds to switch to %s. A lower difficulty permanently lowers the leaderboard record."):format(Difficulty.tierName(selectedChange)))
            end
            changeArmedAt = 0
            local _, msg = Run.changeDifficulty(selectedChange)
            report(msg)
        end)

    -- New runs
    local NR = "/ironmanlite/newrun"
    ns.addSubcategory(NR, "Run setup and rules")
    local newNames = {}
    for i, t in ipairs(Difficulty.TIERS) do newNames[i] = ("%s (%d backup%s)"):format(t.name, t.lives, t.lives == 1 and "" or "s") end
    newNames[Difficulty.CUSTOM] = "Custom (set below)"
    ns.addSelectorString(NR, "Difficulty for new runs",
        "Used when a run starts. Change it freely until then. Raising difficulty after a run starts won't count for the leaderboard.",
        newNames, Ledger.getPref("new_difficulty", Difficulty.DEFAULT), Difficulty.DEFAULT, function(i)
            Ledger.setPref("new_difficulty", i)
        end)
    ns.addSwitch(NR, "Block saving during police chases",
        "Edgerunner and above. Vanilla already blocks this; some police mods (such as NCPDPPE) allow it, but their saves don't keep your stars, so loading one counts as escaping and costs a backup. On: saving waits until you've lost the police.",
        Ledger.getPref("block_chase_saves", 1) == 1, true, function(on)
            Ledger.setPref("block_chase_saves", on and 1 or 0)
        end)
    ns.addSwitch(NR, "Count Act 1 deaths",
        "Runs start at the beginning of a new game instead of after Viktor's visit, so deaths before the relic count too. (Takes effect in a later test build.)",
        Ledger.getPref("act1_deaths", 0) == 1, false, function(on)
            Ledger.setPref("act1_deaths", on and 1 or 0)
        end)

    -- Custom difficulty
    local CU = "/ironmanlite/custom"
    ns.addSubcategory(CU, "Custom difficulty")
    local base = Difficulty.TIERS[Difficulty.DEFAULT]
    local function getC(key) return Ledger.getPref("custom_" .. key, base[key]) end
    local function setC(key, v) Ledger.setPref("custom_" .. key, v) end
    ns.addRangeInt(CU, "Starting backups", "Also the base storage.", 1, 10, 1, getC("lives"), base.lives, function(v) setC("lives", v) end)
    ns.addRangeInt(CU, "Backup price (thousand eddies per level)", "Price per level gained since the run started.", 1, 20, 1, getC("rate"), base.rate, function(v) setC("rate", v) end)
    ns.addSelectorString(CU, "Purchase limit", "How many backups can be bought as V levels up.", Difficulty.CHOICES.cap, getC("cap") + 1, base.cap + 1, function(i) setC("cap", i - 1) end)
    ns.addSwitch(CU, "Allow buying backups", "Off: no backups can be bought at all.", getC("buy") == 1, base.buy == 1, function(on) setC("buy", on and 1 or 0) end)
    ns.addSwitch(CU, "Allow storage upgrades", "Off: storage stays at the starting amount.", getC("storage") == 1, base.storage == 1, function(on) setC("storage", on and 1 or 0) end)
    ns.addRangeInt(CU, "Untracked-play allowance", "Times a save played without the mod is forgiven per run.", 0, 5, 1, getC("allowance"), base.allowance, function(v) setC("allowance", v) end)
    ns.addSwitch(CU, "Police stars prime the backup", "On: leaving while wanted costs a backup unless the save you load has the same stars.", getC("wanted") == 1, base.wanted == 1, function(on) setC("wanted", on and 1 or 0) end)
    ns.addSwitch(CU, "Mandatory boss deaths exempt", "On: dying to a story boss doesn't use a backup.", getC("boss") == 1, base.boss == 1, function(on) setC("boss", on and 1 or 0) end)
    ns.addSelectorString(CU, "Run counts as survived at", "When the run is logged as Survived.", Difficulty.CHOICES.success, getC("success") + 1, base.success + 1, function(i) setC("success", i - 1) end)
    ns.addSelectorString(CU, "Fast travel", "Fast travel restrictions (take effect in a later build).", Difficulty.CHOICES.ft, getC("ft") + 1, base.ft + 1, function(i) setC("ft", i - 1) end)
    ns.addButton(CU, "Custom label", "Shows how these settings compare with the tiers.", "Check", 45, function()
        report("Custom settings rate as " .. Difficulty.rankLabel(Difficulty.rank(Difficulty.customFromPrefs(Ledger.getPref)))
            .. ". Each value is compared with the tiers; '+' means harder than that tier in at least one way.")
    end)

    -- Status display: the HUD indicator and the optional primed/stable messages.
    local SD = "/ironmanlite/status"
    ns.addSubcategory(SD, "Status display")
    ns.addSwitch(SD, "Show backup indicator",
        "Shows engram backups on the HUD (for example 2 / 3): red while the backup is primed, blue otherwise.",
        Ledger.getPref("show_hud", 1) == 1, true, function(on)
            Ledger.setPref("show_hud", on and 1 or 0)
        end)
    ns.addSelectorString(SD, "Indicator visibility",
        "In combat or weapon drawn: shows while in combat, primed or holding a weapon, and for a few seconds after loading; hides 3 seconds after. Kinder to OLED screens.",
        { "Always", "In combat or weapon drawn" }, Ledger.getPref("hud_visibility", 2), 2, function(i)
            Ledger.setPref("hud_visibility", i)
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
    ns.addSwitch(SD, "Hide indicator during calls",
        "Hides the indicator while the call panel is on screen.",
        Ledger.getPref("hud_hide_calls", 1) == 1, true, function(on)
            Ledger.setPref("hud_hide_calls", on and 1 or 0)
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

        ns.addButton("/ironmanlite/test", "Start test run on this save",
            "Starts a hardcore run on the loaded save using 'Difficulty for new runs', flagged as a Test run. Save afterwards to keep it.",
            "Start", 45, function()
                if not inGame() then return report("Load a save first.") end
                local _, msg = Run.startTestRun(Ledger.getPref("new_difficulty", Difficulty.DEFAULT))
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
