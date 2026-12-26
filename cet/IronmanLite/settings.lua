-- Ironman Lite: settings pages, in the "Mods" menu (Native Settings UI)
--
-- Three tabs, so each gets its own page (and its own entry with the Side Menu Add-on):
--   Ironman Lite             Current run, run rules, test build
--   Ironman Lite: Difficulty the difficulty editor
--   Ironman Lite: Display    the HUD indicator and messages
-- Text rows and list sliders come from widgets.lua.

local Config = require("config")
local Ledger = require("ledger")
local Hud = require("hud")
local ChaseTimer = require("chasetimer")
local Run = require("run")
local Difficulty = require("difficulty")
local Widgets = require("widgets")
local GameHUD = require("lib/GameHUD")
local GameSession = require("lib/GameSession")
local Cron = require("lib/Cron")

local Settings = {}

local ns = nil
local TABS = { "ironmanlite", "ironmanlitediff", "ironmanlitedisplay" }
local RUN_PATH = "/ironmanlite/run"
local RULES_PATH = "/ironmanlite/newrun"
local TEST_PATH = "/ironmanlite/test"
local DIFF_PATH = "/ironmanlitediff/difficulty"
local DISPLAY_PATH = "/ironmanlitedisplay/status"

local guarded = Widgets.guarded

local function inGame()
    return GameSession.IsLoaded()
end

local function ordinal(n)
    return ({ "1st", "2nd", "3rd" })[n] or (n .. "th")
end

local function copy(v) local c = {} for k, x in pairs(v) do c[k] = x end return c end

---------------------------------------------------------------------------------------------
-- Current run
---------------------------------------------------------------------------------------------

local runSignature = nil
local forfeitArmedAt = 0

local function runLines()
    if not inGame() then return { { "Backups: load a save first" } } end
    if not Run.isActive() then return { { "Backups: " .. Run.shortStatus() } } end
    local e = Run.economy()
    local lines = {}
    if e.lives < 0 then
        lines[#lines + 1] = { ("Backups: %d (deficit) of %d"):format(e.lives, e.storage) }
    else
        lines[#lines + 1] = { ("Backups: %d of %d"):format(e.lives, e.storage),
            "Engram backups stored, and storage. Each one is an allowed death." }
    end

    local cost
    if e.act1Owed then
        cost = ("Act 1 debt first - %dk (%d death%s)"):format(e.act1Fee, e.act1Deaths, e.act1Deaths == 1 and "" or "s")
    elseif not e.canBuy then
        cost = "not available on this difficulty"
    elseif e.available == 0 then
        cost = ("next at level %d - %dk eddies"):format(e.level + 1, e.nextPrice)
    elseif e.available and e.available > 1 then
        cost = ("%dk eddies - %d available"):format(e.price, e.available)
    else
        cost = ("%dk eddies"):format(e.price)
    end
    lines[#lines + 1] = { "Backup cost: " .. cost,
        "Price of a backup from Viktor at V's current level. Rises with every level V gains during the run." }

    local storage
    local total = #Run.STORAGE_UPGRADES
    if not e.storageAllowed then
        storage = "not available on this difficulty"
    elseif not e.nextUpgrade then
        storage = ("all %d upgrades bought"):format(total)
    elseif e.level >= e.nextUpgrade.level then
        storage = ("%dk - %s of %d"):format(e.nextUpgrade.cost, ordinal(e.upgrades + 1), total)
    else
        storage = ("%dk - available level %d - %s of %d"):format(e.nextUpgrade.cost, e.nextUpgrade.level, ordinal(e.upgrades + 1), total)
    end
    lines[#lines + 1] = { "Storage cost: " .. storage, "Next +1 storage upgrade from Viktor." }

    lines[#lines + 1] = { ("Allowed outages: %d of %d used"):format(e.outagesUsed, e.outagesTotal),
        ("Times per run the mod lets V off for a gap in tracking: a session played with the mod disabled, or the game closing while the backup is primed when the native plugin isn't installed to tell a crash from a quit. With the plugin, real crashes and freezes are always forgiven and don't use these. Once all %d are used, each further outage costs a backup."):format(e.outagesTotal) }
    lines[#lines + 1] = { "Current difficulty: " .. Difficulty.rankLabel(Run.currentRank()) }
    lines[#lines + 1] = { "Leaderboard difficulty: " .. Difficulty.rankLabel(Run.lowestRank()),
        "The lowest difficulty this run has been played on. Raising difficulty later doesn't raise it again." }
    return lines
end

local runText = {}          -- fixed text rows, filled by buildRunSection
local forfeitButton = nil

local function buildRunSection(force)
    local lines = runLines()
    local sig = {}
    for _, l in ipairs(lines) do sig[#sig + 1] = l[1] end
    local active = inGame() and Run.isActive()
    sig = table.concat(sig, "|") .. (forfeitArmedAt > 0 and "|F" or "") .. (active and "|A" or "")
    if not force and sig == runSignature then return end
    runSignature = sig

    for i, row in ipairs(runText) do Widgets.setText(row, lines[i] and lines[i][1], lines[i] and lines[i][2]) end

    if forfeitButton then ns.removeOption(forfeitButton) end
    forfeitButton = nil
    if active then
        local confirming = forfeitArmedAt > 0 and os.time() - forfeitArmedAt <= 5
        forfeitButton = ns.addButton(RUN_PATH,
            confirming and "Forfeit run: press again to confirm" or "Forfeit run",
            "Ends the hardcore run for every save of it and logs it as Forfeit. The save carries on as a standard run. Press twice within 5 seconds to confirm.",
            "Forfeit", 45, function()
                if os.time() - forfeitArmedAt > 5 then
                    forfeitArmedAt = os.time()
                    Cron.After(0.05, function() buildRunSection(true) end)
                    return
                end
                forfeitArmedAt = 0
                local _, msg = Run.forfeit()
                spdlog.info("[IronmanLite] " .. msg)
            end)
    end
end

---------------------------------------------------------------------------------------------
-- Difficulty: tier selector, the parameters it implies (editable, making it Custom), a
-- preview of the leaderboard result, and Apply.
---------------------------------------------------------------------------------------------

-- Each parameter's choices run from easiest (left) to hardest (right).
local function range(a, b, step) local t = {} for v = a, b, step do t[#t + 1] = v end return t end
local PARAM_UI = {
    { key = "lives", label = "Starting backups",
      desc = "Backups at the start of a run, and the base storage. Changing difficulty mid-run never changes the backups already held.",
      values = range(10, 1, -1) },
    { key = "cap", label = "Buying backups",
      desc = "Whether Viktor sells backups, and how many. Carried over: one for every level gained since the run started, saved up if unused. Use or lose: one per level, lost if not bought before the next level.",
      values = { 0, 1, 2, 3 }, names = { "Unrestricted", "1/level, carried over", "1/level, use or lose", "No" } },
    { key = "rate", label = "Backup price per level",
      desc = "In thousands of eddies, multiplied by 1 + levels gained since the run started.",
      values = range(1, 20, 1), fmt = function(v) return v .. "k" end },
    { key = "storage", label = "Backup storage upgrades",
      desc = "How many +1 storage upgrades Viktor can fit to the relic.",
      values = { 1, 0 }, names = { "3", "0" } },
    { key = "wanted", label = "NCPD wanted stars",
      desc = "Whether police stars prime the backup, so loading, quitting or closing the game during a chase costs a backup.",
      values = { 0, 1 }, names = { "Leaving allowed", "Leaving counts as death" } },
    { key = "ft", label = "Fast travel",
      desc = "Metro only: no fast travel from DataTerms (their map icons are hidden) or NCART stations, but you can ride the metro. Disabled: no fast travel and no metro rides.",
      values = { 0, 1, 2 }, names = { "Allowed", "Metro only", "Disabled" } },
    { key = "ad", label = "Autodrive",
      desc = "Delamain cabs only: V's own vehicles won't drive themselves, but Delamain cabs still run. Disabled: no autodrive and no cab rides. Autodrive also stops random combat events on the road.",
      values = { 0, 1, 2 }, names = { "Allowed", "Delamain cabs only", "Disabled" } },
    { key = "boss", label = "Story bosses",
      desc = "Whether dying to a main-story boss (such as Sasquatch, Oda or Adam Smasher) uses a backup.",
      values = { 1, 0 }, names = { "Deaths don't count", "Deaths count" } },
    { key = "sp", label = "Set pieces",
      desc = "Whether dying in certain scripted fights and set pieces uses a backup.",
      values = { 1, 0 }, names = { "Deaths don't count", "Deaths count" } },
    { key = "act1", label = "Act 1",
      desc = "Deaths before Viktor's visit in Playing for Time, when the run would otherwise start. Deaths cost eddies: before buying any backups, V pays Viktor a one-off fee of (Act 1 deaths x the backup price at the time). Deaths count: the run starts with the new game and Act 1 deaths use backups. Takes effect in a later build.",
      values = { 0, 1, 2 }, names = { "Deaths don't count", "Deaths cost eddies", "Deaths count" } },
    { key = "success", label = "Run completion",
      desc = "When the run is logged as survived.",
      values = { 0, 1 }, names = { "Point of no return", "End credits" } },
}

local base = { index = Difficulty.DEFAULT, values = {}, inRun = false }
local draft = { index = Difficulty.DEFAULT, values = {} }
local tierOption = nil
local tierChoices = {}       -- selector position -> { index = difficulty index, values = ... }
local selectorSig = nil
local paramOptions = {}      -- key -> option
local tailRows = {}
local updating = false

local function sameValues(a, b)
    for _, p in ipairs(Difficulty.PARAMS) do
        if (a[p.key] or 0) ~= (b[p.key] or 0) then return false end
    end
    return true
end

local function changed()
    return draft.index ~= base.index or not sameValues(draft.values, base.values)
end

-- The tier these values exactly match, or Custom.
local function matchTier(values)
    for i, t in ipairs(Difficulty.TIERS) do
        if sameValues(values, t) then return i end
    end
    return Difficulty.CUSTOM
end

local function customName(values)
    return "Custom (" .. Difficulty.rankLabel(Difficulty.rankFor(Difficulty.CUSTOM, values)) .. ")"
end

local function positionOf(ui, v)
    for i, x in ipairs(ui.values) do if x == v then return i end end
    -- Out of range (older custom values): nearest end.
    return (v > ui.values[1]) == (ui.values[#ui.values] > ui.values[1]) and #ui.values or 1
end

local buildTail, buildSelector

-- The custom entry in the selector: the one being edited, otherwise the applied one.
local function customEntry()
    if draft.index == Difficulty.CUSTOM then return draft.values end
    if base.index == Difficulty.CUSTOM then return base.values end
    return nil
end

-- While Cyberpsycho is selected its settings can't be edited (shown greyed out).
local function locked() return draft.index == Difficulty.CYBERPSYCHO end

-- Show the draft's values on every control.
local function showDraft()
    updating = true
    for _, ui in ipairs(PARAM_UI) do
        local o = paramOptions[ui.key]
        local v = draft.values[ui.key] or 0
        Widgets.setList(o, positionOf(ui, v))
    end
    updating = false
    buildSelector()
    buildTail()
end

local function onTier(pos)
    if updating then return end
    local choice = tierChoices[pos]
    if not choice then return end
    draft.index = choice.index
    draft.values = copy(choice.values)
    -- The selector may need rebuilding (an unsaved custom entry goes away), which can't be
    -- done from inside its own change handler.
    Cron.After(0.05, showDraft)
end

local function onParam(ui, value)
    if updating then return end
    if draft.index == Difficulty.CYBERPSYCHO then
        -- Cyberpsycho can't be customised: put the value back.
        Cron.After(0.05, showDraft)
        return
    end
    draft.values[ui.key] = value
    draft.index = matchTier(draft.values)
    showDraft()
end


local function saveCustom()
    Ledger.clearPrefs("custom_")
    if draft.index == Difficulty.CUSTOM then
        for k, v in pairs(draft.values) do Ledger.setPref("custom_" .. k, v) end
    end
end

local function apply()
    if base.inRun then
        local ok, msg = Run.changeDifficulty(draft.index, copy(draft.values))
        spdlog.info("[IronmanLite] " .. msg)
        if ok then saveCustom() end
    else
        Ledger.setPref("new_difficulty", draft.index)
        saveCustom()
    end
    Settings.resetDifficulty()
end

-- Apply needs a second press when it would lower the run's leaderboard difficulty for good.
local applyArmedAt = 0

local function lowersLeaderboard()
    return base.inRun and Difficulty.rankFor(draft.index, draft.values) < Run.lowestRank()
end

buildTail = function()
    for _, o in ipairs(tailRows) do ns.removeOption(o) end
    tailRows = {}
    local function add(o) tailRows[#tailRows + 1] = o end
    if not changed() then
        applyArmedAt = 0
        return
    end
    local confirming = applyArmedAt > 0 and os.time() - applyArmedAt <= 5
    local label
    if not base.inRun then
        label = "Apply to new runs"
    elseif confirming then
        label = "Lowers leaderboard difficulty for good: press again"
    else
        label = "Apply to this run"
    end
    add(ns.addButton(DIFF_PATH, label,
        base.inRun and "Switches the loaded run to this difficulty. The leaderboard shows the lowest difficulty used in a run, so if this lowers it, press twice within 5 seconds to confirm. Backups held don't change; storage and prices follow the new difficulty. Unapplied changes are discarded when you leave this page."
            or "New runs will start on this difficulty. Unapplied changes are discarded when you leave this page.",
        "Apply", 45, function()
            if lowersLeaderboard() and not (applyArmedAt > 0 and os.time() - applyArmedAt <= 5) then
                applyArmedAt = os.time()
                Cron.After(0.05, buildTail)
                return
            end
            applyArmedAt = 0
            Cron.After(0.05, guarded("apply", apply))
        end))
end

-- Selector entries in order of difficulty: the tiers, plus a custom entry (when there is one)
-- placed by its rating.
buildSelector = function()
    local entries = {}
    for i, t in ipairs(Difficulty.TIERS) do
        entries[#entries + 1] = { index = i, values = t, rank = Difficulty.rankFor(i, t), name = t.name }
    end
    local cv = customEntry()
    if cv then
        entries[#entries + 1] = { index = Difficulty.CUSTOM, values = cv,
            rank = Difficulty.rankFor(Difficulty.CUSTOM, cv), name = customName(cv) }
    end
    table.sort(entries, function(a, b) return a.rank < b.rank end)

    local names, current = {}, 1
    for pos, e in ipairs(entries) do
        names[pos] = e.name
        if e.index == draft.index then current = pos end
    end
    local sig = table.concat(names, "|") .. "#" .. current .. (base.inRun and "R" or "N")
    if sig == selectorSig then return end
    selectorSig = sig
    tierChoices = entries
    if tierOption then Widgets.removeList(tierOption) end
    tierOption = Widgets.listSlider(DIFF_PATH, base.inRun and "Difficulty (this run)" or "Difficulty (new runs)",
        (base.inRun and "Cycle through to preview a change below, then Apply. "
            or "Used when a run starts. Raising difficulty after a run starts won't count for the leaderboard. ")
            .. "Change any setting below to make a custom difficulty; once applied it's kept here until you apply a standard one.",
        names, current, guarded("selector", onTier), 1)
end

function Settings.resetDifficulty()
    if not ns then return end
    local idx, values, inRun = Run.difficultyBase()
    base = { index = idx, values = values, inRun = inRun }
    draft = { index = idx, values = copy(values) }
    showDraft()
end

local function addParamControls()
    for _, ui in ipairs(PARAM_UI) do
        do
            local names = {}
            for i, v in ipairs(ui.values) do names[i] = ui.names and ui.names[i] or (ui.fmt and ui.fmt(v) or tostring(v)) end
            paramOptions[ui.key] = Widgets.listSlider(DIFF_PATH, ui.label, ui.desc .. " Left is easier, right is harder.",
                names, 1, guarded(ui.key, function(pos)
                    onParam(ui, ui.values[pos])
                end))
        end
        Widgets.setLockable(paramOptions[ui.key], locked)
    end
end

---------------------------------------------------------------------------------------------

function Settings.refresh()
    if not ns then return end
    buildRunSection(false)
    Settings.resetDifficulty()
end

-- Keeps the Current run rows up to date (level, lives) without rebuilding the page needlessly.
local tickTimer = 0
function Settings.tick(delta)
    if not ns then return end
    Widgets.tick()
    tickTimer = tickTimer + delta
    if tickTimer < 2 then return end
    tickTimer = 0
    if forfeitArmedAt > 0 and os.time() - forfeitArmedAt > 5 then forfeitArmedAt = 0 end
    if applyArmedAt > 0 and os.time() - applyArmedAt > 5 then
        applyArmedAt = 0
        pcall(buildTail)
    end
    pcall(buildRunSection, false)
end

function Settings.init()
    ns = GetMod("nativeSettings")
    if not ns then
        spdlog.error("[IronmanLite] Native Settings UI not found; settings page unavailable.")
        return
    end

    Widgets.init(ns, TABS)

    ns.addTab("/ironmanlite", "Ironman Lite")
    ns.addSubcategory(RUN_PATH, "Current run")
    for i = 1, 6 do runText[i] = Widgets.textRow(RUN_PATH) end

    -- Leaving the page (or the menu) discards unapplied changes, and says so once back in game.
    ns.addTab("/ironmanlitediff", "Ironman Lite: Difficulty", function()
        if changed() then
            GameHUD.ShowMessage("Ironman Lite: difficulty changes not applied.", 8)
            spdlog.info("[IronmanLite] Unapplied difficulty changes discarded on leaving the page.")
        end
        Cron.After(0.05, Settings.resetDifficulty)
    end)
    ns.addSubcategory(DIFF_PATH, "Difficulty")
    addParamControls()

    local NR = RULES_PATH
    ns.addSubcategory(NR, "Run rules")
    ns.addSwitch(NR, "Block saving during police chases",
        "Edgerunner and above. Vanilla already blocks this; some police mods (such as NCPDPPE) allow it, but their saves don't keep your stars. Leaving a chase costs a backup either way. On: saving waits until you've lost the police.",
        Ledger.getPref("block_chase_saves", 1) == 1, true, function(on)
            Ledger.setPref("block_chase_saves", on and 1 or 0)
        end)
    -- Status display: the HUD indicator and the optional primed/stable messages.
    local SD = DISPLAY_PATH
    ns.addTab("/ironmanlitedisplay", "Ironman Lite: Display")
    ns.addSubcategory(SD, "Status display")
    ns.addSwitch(SD, "Show backup indicator",
        "Shows engram backups on the HUD (for example 2 / 3): red while the backup is primed, blue otherwise.",
        Ledger.getPref("show_hud", 1) == 1, true, function(on)
            Ledger.setPref("show_hud", on and 1 or 0)
        end)
    Widgets.listSlider(SD, "Indicator visibility",
        "In combat or weapon drawn: shows while in combat, primed or holding a weapon, and for a few seconds after loading; hides 3 seconds after. Kinder to OLED screens.",
        { "Always", "Combat or weapon drawn" }, Ledger.getPref("hud_visibility", 2), function(i)
            Ledger.setPref("hud_visibility", i)
        end, nil, 2)
    local posNames = {}
    for i, p in ipairs(Hud.POSITIONS) do posNames[i] = p.name end
    local offsetX, offsetY
    Widgets.listSlider(SD, "Indicator position",
        "Where the indicator sits. Above phone: bottom left. Right of stamina bar: clear of the call panel. Each position keeps its own offsets.",
        posNames, Ledger.getPref("hud_position", 1), function(index)
            -- Pin both offsets to the old position before switching, then show the new one's.
            Hud.setOffset("x", Hud.offset("x"))
            Hud.setOffset("y", Hud.offset("y"))
            Ledger.setPref("hud_position", index)
            if offsetX then ns.setOption(offsetX, Hud.offset("x", index)) end
            if offsetY then ns.setOption(offsetY, Hud.offset("y", index)) end
            Hud.relayout()
        end, nil, 1)
    offsetX = ns.addRangeInt(SD, "Indicator horizontal offset",
        "Moves the indicator left (negative) or right (positive). Kept separately for each position.",
        -400, 400, 5, Hud.offset("x"), 0, function(v)
            Hud.setOffset("x", v)
            Hud.relayout()
        end)
    offsetY = ns.addRangeInt(SD, "Indicator vertical offset",
        "Moves the indicator away from its anchor edge (positive) or towards it (negative). Kept separately for each position.",
        -400, 400, 5, Hud.offset("y"), 0, function(v)
            Hud.setOffset("y", v)
            Hud.relayout()
        end)
    ns.addSwitch(SD, "Chase countdown",
        "Shows the seconds until a police chase ends, under the wanted stars, once the police have lost sight of V. Shown in any chase, on any difficulty.",
        Ledger.getPref("chase_timer", 1) == 1, true, function(on)
            Ledger.setPref("chase_timer", on and 1 or 0)
        end)
    ns.addRangeInt(SD, "Chase countdown horizontal offset", "Moves the countdown left (negative) or right (positive).",
        -400, 400, 5, Ledger.getPref("chase_timer_x", 0), 0, function(v)
            Ledger.setPref("chase_timer_x", v)
            ChaseTimer.relayout()
        end)
    ns.addRangeInt(SD, "Chase countdown vertical offset", "Moves the countdown up (negative) or down (positive).",
        -400, 400, 5, Ledger.getPref("chase_timer_y", 0), 0, function(v)
            Ledger.setPref("chase_timer_y", v)
            ChaseTimer.relayout()
        end)
    ns.addSwitch(SD, "Hide indicator while a call rings",
        "Hides the indicator while the incoming call panel is on screen. During a call in progress it moves down below the call line instead.",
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
        ns.addSubcategory(TEST_PATH, "Test build")

        ns.addButton(TEST_PATH, "Start test run on this save",
            "Starts a hardcore run on the loaded save using the new-run difficulty, flagged as a Test run. Save afterwards to keep it.",
            "Start", 45, function()
                if not inGame() then return end
                local _, msg = Run.startTestRun(Ledger.getPref("new_difficulty", Difficulty.DEFAULT))
                spdlog.info("[IronmanLite] " .. msg)
                GameHUD.ShowMessage(msg)
            end)

        ns.addButton(TEST_PATH, "Restore one life",
            "Undoes one counted death for this run, including the one that ended it. Test build only.",
            "Restore", 45, function()
                if not inGame() then return end
                local _, msg = Run.restoreLife()
                spdlog.info("[IronmanLite] " .. msg)
                GameHUD.ShowMessage(msg)
            end)

        ns.addButton(TEST_PATH, "Note mission step",
            "Writes the tracked mission and objective IDs to the log, for adding story boss fights. Test build only.",
            "Note", 45, function()
                if not inGame() then return end
                GameHUD.ShowMessage(Run.noteStep())
            end)
    end

    -- The menu's Defaults button: on the difficulty page it discards unapplied changes (back to
    -- the difficulty in use); elsewhere it restores each setting's default as normal.
    ns.registerRestoreDefaultsCallback("/ironmanlitediff", true, function()
        Cron.After(0.05, Settings.resetDifficulty)
    end)

    Run.onChange(Settings.refresh)
    Settings.refresh()
end

return Settings
