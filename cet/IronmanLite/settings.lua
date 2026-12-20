-- Ironman Lite: settings page (Native Settings UI, in the game's settings menu)
--
-- Native Settings UI has no text labels, so information is shown as the labels of rows
-- (buttons with no button text). Those rows are rebuilt whenever what they show changes.

local Config = require("config")
local Ledger = require("ledger")
local Hud = require("hud")
local Run = require("run")
local Difficulty = require("difficulty")
local GameHUD = require("lib/GameHUD")
local GameSession = require("lib/GameSession")
local Cron = require("lib/Cron")

local Settings = {}

local ns = nil
local RUN_PATH = "/ironmanlite/run"
local DIFF_PATH = "/ironmanlitediff/difficulty"

local function inGame()
    return GameSession.IsLoaded()
end

-- A plain text row: the settings list's own row widget with only its label showing, so it
-- matches the other labels. Native Settings UI recreates it each time the page opens.
-- The settings screen's controller, needed to spawn rows. Captured from the game directly.
local mainController = nil

-- Fallback: find the settings screen's controller by walking up from the options list.
local function findMainController(widget)
    local w = widget
    for _ = 1, 15 do
        if not w then return nil end
        local ok, c = pcall(function() return w:GetController() end)
        if ok and c and c:IsA("SettingsMainGameController") then return c end
        local okp, parent = pcall(function() return w:GetParentWidget() end)
        w = okp and parent or nil
    end
end

local loggedOnce = {}
local function debugOnce(key, msg)
    if loggedOnce[key] then return end
    loggedOnce[key] = true
    Ledger.debug(msg)
end

local function textRow(path)
    local row = { text = "", visible = true }
    row.option = ns.addCustom(path, function(parent, option)
        row.ctrl = nil
        local ok, err = pcall(function()
            local owner = mainController or findMainController(parent)
            debugOnce("owner", "Settings text rows: controller " .. (mainController and "captured" or (owner and "found by walking up" or "NOT found")))
            local widget = owner:SpawnFromLocal(parent, "settingsSelectorBool")
            widget:SetName(StringToName(option.widgetName))
            local ctrl = widget:GetController()
            ctrl.LabelText:SetText(row.text)
            ctrl:GetRootWidget():GetWidgetByPath(BuildWidgetPath({ "layout", "container" })):SetVisible(false)
            ctrl.offStateBody:UnregisterFromCallback("OnRelease", ctrl, "OnLeft")
            ctrl.onStateBody:UnregisterFromCallback("OnRelease", ctrl, "OnRight")
            widget:SetVisible(row.visible)
            row.widget, row.ctrl = widget, ctrl
        end)
        if not ok then spdlog.error("[IronmanLite] Text row: " .. tostring(err)) end
    end)
    return row
end

local function setRow(row, text, visible)
    row.text = text or ""
    row.visible = visible ~= false and text ~= nil
    if row.ctrl then
        pcall(function()
            if IsDefined(row.ctrl) then
                row.ctrl.LabelText:SetText(row.text)
                row.widget:SetVisible(row.visible)
            end
        end)
    end
end

-- Ordered choice: a Native Settings slider used as an index into a list of names. The slider's
-- number is replaced by the name, and its arrows (if the widget has them) step through the list.
local listOptions = {}
local function listText(o)
    if not o or not o.controller or not o.names then return end
    pcall(function()
        local c = o.controller
        local i = math.floor((c.newValue or o.currentValue or 1) + 0.5)
        c.ValueText:SetText(o.names[i] or "")
        if c.LeftArrow then inkWidgetRef.SetVisible(c.LeftArrow, true) end
        if c.RightArrow then inkWidgetRef.SetVisible(c.RightArrow, true) end
    end)
end

local setList
local function listSlider(path, label, desc, names, pos, callback, index)
    local o
    o = ns.addRangeInt(path, label, desc, 1, #names, 1, pos, pos, function(v)
        local p = math.floor(v + 0.5)
        -- Moving a slider from code can produce a late event carrying its old value: undo it.
        if o and o.staleUntil and os.clock() < o.staleUntil and p == o.stalePos then
            local want = o.wantPos
            o.staleUntil = nil
            Cron.After(0.05, function() setList(o, want) end)
            return
        end
        callback(p)
    end, index)
    o.names = names
    listOptions[o] = true
    listText(o)
    return o
end

setList = function(o, pos)
    if o.currentValue ~= pos then
        o.stalePos, o.wantPos, o.staleUntil = o.currentValue, pos, os.clock() + 0.5
    end
    o.currentValue = pos
    local c = o.controller
    if c then
        pcall(function()
            if IsDefined(c) then
                c.newValue = pos
                local slider = c.sliderWidget:GetControllerByType("inkSliderController")
                slider:Setup(o.min, o.max, pos, o.step)
            end
        end)
    end
    listText(o)
end

-- Redscript Configuration Framework's bridge copies every Native Settings UI tab into its
-- "Configure Mods" menu, where our live rows can't work. Hide our tabs while it collects them.
local OUR_TABS = { "ironmanlite", "ironmanlitediff", "ironmanlitedisplay" }
local hiddenTabs = nil
local function hideFromRcf()
    local cls = "RedscriptConfigFramework.DVRCF_CetCollector"
    pcall(Observe, cls, "EmitCollect", function()
        if hiddenTabs or not ns or type(ns.data) ~= "table" then return end
        hiddenTabs = {}
        for _, id in ipairs(OUR_TABS) do
            hiddenTabs[id] = ns.data[id]
            ns.data[id] = nil
        end
    end)
    pcall(ObserveAfter, cls, "EmitCollect", function()
        if not hiddenTabs then return end
        for id, tab in pairs(hiddenTabs) do ns.data[id] = tab end
        hiddenTabs = nil
    end)
end

local listHooked = false
local function hookLists()
    if listHooked then return end
    listHooked = true
    -- The settings screen's controller (Observe can only be registered during onInit).
    Observe("SettingsMainGameController", "OnInitialize", function(this)
        mainController = this
        debugOnce("init", "Settings: controller captured at OnInitialize")
    end)
    Observe("SettingsMainGameController", "PopulateCategorySettingsOptions", function(this)
        mainController = this
        debugOnce("populate", "Settings: controller captured at PopulateCategorySettingsOptions")
    end)
    Observe("SettingsMainGameController", "OnUninitialize", function() mainController = nil end)
    -- After Native Settings UI writes the number, put the name back.
    ObserveAfter("SettingsSelectorControllerInt", "Refresh", function(this)
        for o in pairs(listOptions) do
            if o.controller and ns.isSameInstance(o.controller, this) then listText(o) return end
        end
    end)
end

local function ordinal(n)
    return ({ "1st", "2nd", "3rd" })[n] or (n .. "th")
end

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
    if not e.canBuy then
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

    for i, row in ipairs(runText) do setRow(row, lines[i] and lines[i][1]) end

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
-- preview of the result, and Cancel / Apply.
---------------------------------------------------------------------------------------------

-- Each parameter's choices run from easiest (left) to hardest (right).
local function range(a, b, step) local t = {} for v = a, b, step do t[#t + 1] = v end return t end
local PARAM_UI = {
    { key = "lives", label = "Starting backups", desc = "Backups at the start of a run, and the base storage. Lives already held never change when difficulty changes.",
      values = range(10, 1, -1) },
    { key = "rate", label = "Backup price per level", desc = "In thousands of eddies, multiplied by 1 + levels gained since the run started.",
      values = range(1, 20, 1), fmt = function(v) return v .. "k" end },
    { key = "cap", label = "Purchase limit", desc = "How many backups can be bought as V levels up. Carried over: one for every level gained since the run started, saved up if unused. Use or lose: one per level, lost if not bought before the next level.",
      values = { 0, 1, 2 }, fmt = function(v) return ({ "None", "1/level, carried over", "1/level, use or lose" })[v + 1] end },
    { key = "buy", label = "Allow buying backups", desc = "Off: no backups can be bought at all.", switch = true, invert = true },
    { key = "storage", label = "Allow storage upgrades", desc = "Off: storage stays at the starting amount.", switch = true, invert = true },
    { key = "allowance", label = "Untracked-play allowance", desc = "Times per run that play without the plugin (or the mod) is forgiven.",
      values = range(5, 0, -1) },
    { key = "wanted", label = "Police stars prime the backup", desc = "On: leaving during a police chase costs a backup.", switch = true },
    { key = "boss", label = "Mandatory boss deaths exempt", desc = "On: dying to a story boss doesn't use a backup. Off only on Cyberpsycho.", switch = true, invert = true },
    { key = "success", label = "Run must reach the end credits", desc = "Off: the run counts as survived at the point of no return.", switch = true },
    { key = "ft", label = "Fast travel", desc = "Fast travel restrictions (take effect in a later build).",
      values = { 0, 1, 2 }, fmt = function(v) return ({ "Allowed", "Metro only", "Disabled" })[v + 1] end },
}

local base = { index = Difficulty.DEFAULT, values = {}, inRun = false }
local draft = { index = Difficulty.DEFAULT, values = {} }
local tierOption = nil
local tierChoices = {}       -- selector position -> { index = difficulty index, values = ... }
local selectorSig = nil
local paramOptions = {}      -- key -> option
local paramPos = {}          -- key -> current selector position (for the no-wrap check)
local tailRows = {}
local diffText = {}         -- the preview lines and the note
local updating = false

local function copy(v) local c = {} for k, x in pairs(v) do c[k] = x end return c end

-- Settings callbacks run inside Native Settings UI, whose errors are easy to miss: record them
-- in the ledger's debug table (written straight away, unlike the log file).
local function guarded(name, fn)
    return function(...)
        local args = { ... }
        local ok, err = xpcall(function() return fn(unpack(args)) end, function(e) return tostring(e) end)
        if not ok then
            Ledger.debug("Settings error in " .. name .. ": " .. tostring(err))
            print("[IronmanLite] Settings error in " .. name .. ": " .. tostring(err))
        end
    end
end

local function sameValues(a, b)
    for _, p in ipairs(Difficulty.PARAMS) do
        if (a[p.key] or 0) ~= (b[p.key] or 0) then return false end
    end
    return true
end

local function changed()
    return draft.index ~= base.index or not sameValues(draft.values, base.values)
end

local function allowCyberpsycho()
    return true
end

-- The tier these values exactly match, or Custom.
local function matchTier(values)
    for i, t in ipairs(Difficulty.TIERS) do
        if (i ~= Difficulty.CYBERPSYCHO or allowCyberpsycho()) and sameValues(values, t) then return i end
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

local buildTail, buildSelector, draftLabel

-- The custom entry in the selector: the one being edited, otherwise the applied one.
local function customEntry()
    if draft.index == Difficulty.CUSTOM then return draft.values end
    if base.index == Difficulty.CUSTOM then return base.values end
    return nil
end

-- While Cyberpsycho is selected its settings can't be edited: show them greyed out.
local function locked() return draft.index == Difficulty.CYBERPSYCHO end
local lockable = {}
local function applyLock(o)
    if not o or not o.controller then return end
    pcall(function()
        local root = o.controller:GetRootWidget()
        root:SetOpacity(locked() and 0.35 or 1.0)
        root:SetInteractive(not locked())
    end)
end

-- Show the draft's values on every control.
local function showDraft()
    updating = true
    for _, ui in ipairs(PARAM_UI) do
        local o = paramOptions[ui.key]
        local v = draft.values[ui.key] or 0
        if ui.switch then
            ns.setOption(o, v == 1)
        else
            setList(o, positionOf(ui, v))
        end
    end
    updating = false
    for _, o in pairs(paramOptions) do applyLock(o) end
    buildSelector()
    buildTail()
end

local function onTier(pos)
    if updating then return end
    Ledger.debug("Settings: difficulty selector -> position " .. tostring(pos))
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
    Ledger.debug(("Settings: %s -> %s (now %s)"):format(ui.key, tostring(value), draftLabel()))
    showDraft()
end

draftLabel = function()
    if draft.index == Difficulty.CUSTOM then return customName(draft.values) end
    return Difficulty.tierName(draft.index)
end

local function leaderboardPreview()
    local r = Difficulty.rankFor(draft.index, draft.values)
    if base.inRun then r = math.min(r, Run.lowestRank()) end
    return Difficulty.rankLabel(r)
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

buildTail = function()
    for _, o in ipairs(tailRows) do ns.removeOption(o) end
    tailRows = {}
    local function add(o) tailRows[#tailRows + 1] = o end
    if diffText[1] then
        setRow(diffText[1], "New difficulty: " .. draftLabel())
        setRow(diffText[2], "New leaderboard difficulty: " .. leaderboardPreview())
        setRow(diffText[3], "The leaderboard shows the lowest difficulty used in a run.")
    end
    if changed() then
        add(ns.addButton(DIFF_PATH, "Cancel", "Discard these changes.", "Cancel", 45, function()
            Cron.After(0.05, Settings.resetDifficulty)
        end))
        add(ns.addButton(DIFF_PATH, base.inRun and "Apply to this run" or "Apply to new runs",
            base.inRun and "Switches the loaded run to the new difficulty." or "New runs will start on this difficulty.",
            "Apply", 45, function() Cron.After(0.05, guarded("apply", apply)) end))
    end
end

-- Selector entries in order of difficulty: the tiers, plus a custom entry (when there is one)
-- placed by its rating.
buildSelector = function()
    local entries = {}
    for i, t in ipairs(Difficulty.TIERS) do
        if i ~= Difficulty.CYBERPSYCHO or allowCyberpsycho() then
            entries[#entries + 1] = { index = i, values = t, rank = Difficulty.rankFor(i, t), name = t.name }
        end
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
    if tierOption then ns.removeOption(tierOption) end
    if tierOption then listOptions[tierOption] = nil end
    tierOption = listSlider(DIFF_PATH, base.inRun and "Difficulty (this run)" or "Difficulty (new runs)",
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

-- Native Settings UI recreates widgets each time the page opens: grey them out as they appear.
local function hookSpawns()
    for _, name in ipairs({ "spawnStringList", "spawnSwitch", "spawnRangeInt" }) do
        local inner = ns[name]
        if type(inner) == "function" then
            ns[name] = function(this, option, idx)
                inner(this, option, idx)
                if listOptions[option] then listText(option) end
                if lockable[option] then applyLock(option) end
            end
        end
    end
end

local function addParamControls()
    for _, ui in ipairs(PARAM_UI) do
        if ui.switch then
            paramOptions[ui.key] = ns.addSwitch(DIFF_PATH, ui.label, ui.desc, false, false, guarded(ui.key, function(on)
                onParam(ui, on and 1 or 0)
            end))
        else
            local names = {}
            for i, v in ipairs(ui.values) do names[i] = ui.fmt and ui.fmt(v) or tostring(v) end
            paramOptions[ui.key] = listSlider(DIFF_PATH, ui.label, ui.desc .. " Left is easier, right is harder.",
                names, 1, guarded(ui.key, function(pos)
                    onParam(ui, ui.values[pos])
                end))
        end
        lockable[paramOptions[ui.key]] = true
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
    -- Safety net: never leave our tabs hidden after RCF has finished collecting.
    if hiddenTabs then
        for id, tab in pairs(hiddenTabs) do ns.data[id] = tab end
        hiddenTabs = nil
    end
    debugOnce("tick", "Settings: tick running")
    -- Keep list sliders showing names (Native Settings UI writes numbers when it builds them).
    do
        for o in pairs(listOptions) do
            if o.controller then
                local ok, err = pcall(function()
                    if IsDefined(o.controller) then
                        local want = o.names[math.floor((o.controller.newValue or 1) + 0.5)] or ""
                        local before = o.controller.ValueText:GetText()
                        if before ~= want then
                            listText(o)
                            debugOnce("name:" .. o.label, ("Settings: %s showed '%s', set '%s', now '%s'"):format(
                                o.label, tostring(before), want, tostring(o.controller.ValueText:GetText())))
                        end
                    else
                        debugOnce("undef:" .. o.label, "Settings: " .. o.label .. " controller not defined")
                    end
                end)
                if not ok then debugOnce("err:" .. o.label, "Settings: name check failed for " .. o.label .. ": " .. tostring(err)) end
            end
        end
    end
    tickTimer = tickTimer + delta
    if tickTimer < 2 then return end
    tickTimer = 0
    if forfeitArmedAt > 0 and os.time() - forfeitArmedAt > 5 then forfeitArmedAt = 0 end
    pcall(buildRunSection, false)
end

function Settings.init()
    ns = GetMod("nativeSettings")
    if not ns then
        spdlog.error("[IronmanLite] Native Settings UI not found; settings page unavailable.")
        return
    end

    ns.addTab("/ironmanlite", "Ironman Lite")
    ns.addSubcategory(RUN_PATH, "Current run")
    for i = 1, 5 do runText[i] = textRow(RUN_PATH) end
    ns.addTab("/ironmanlitediff", "Ironman Lite: Difficulty")
    ns.addSubcategory(DIFF_PATH, "Difficulty")
    hookSpawns()
    hookLists()
    hideFromRcf()
    addParamControls()
    for i = 1, 3 do diffText[i] = textRow(DIFF_PATH) end

    local NR = "/ironmanlite/newrun"
    ns.addSubcategory(NR, "Run rules")
    ns.addSwitch(NR, "Block saving during police chases",
        "Edgerunner and above. Vanilla already blocks this; some police mods (such as NCPDPPE) allow it, but their saves don't keep your stars. Leaving a chase costs a backup either way. On: saving waits until you've lost the police.",
        Ledger.getPref("block_chase_saves", 1) == 1, true, function(on)
            Ledger.setPref("block_chase_saves", on and 1 or 0)
        end)
    ns.addSwitch(NR, "Count Act 1 deaths",
        "Runs start at the beginning of a new game instead of after Viktor's visit, so deaths before the relic count too. (Takes effect in a later test build.)",
        Ledger.getPref("act1_deaths", 0) == 1, false, function(on)
            Ledger.setPref("act1_deaths", on and 1 or 0)
        end)

    -- Status display: the HUD indicator and the optional primed/stable messages.
    local SD = "/ironmanlitedisplay/status"
    ns.addTab("/ironmanlitedisplay", "Ironman Lite: Display")
    ns.addSubcategory(SD, "Status display")
    ns.addSwitch(SD, "Show backup indicator",
        "Shows engram backups on the HUD (for example 2 / 3): red while the backup is primed, blue otherwise.",
        Ledger.getPref("show_hud", 1) == 1, true, function(on)
            Ledger.setPref("show_hud", on and 1 or 0)
        end)
    listSlider(SD, "Indicator visibility",
        "In combat or weapon drawn: shows while in combat, primed or holding a weapon, and for a few seconds after loading; hides 3 seconds after. Kinder to OLED screens.",
        { "Always", "Combat or weapon drawn" }, Ledger.getPref("hud_visibility", 2), function(i)
            Ledger.setPref("hud_visibility", i)
        end)
    local posNames = {}
    for i, p in ipairs(Hud.POSITIONS) do posNames[i] = p.name end
    listSlider(SD, "Indicator position",
        "Where the indicator sits. Above phone: bottom left. Right of stamina bar: clear of the call panel. Fine-tune it with the offsets below.",
        posNames, Ledger.getPref("hud_position", 1), function(index)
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
            "Starts a hardcore run on the loaded save using the new-run difficulty, flagged as a Test run. Save afterwards to keep it.",
            "Start", 45, function()
                if not inGame() then return end
                local _, msg = Run.startTestRun(Ledger.getPref("new_difficulty", Difficulty.DEFAULT))
                spdlog.info("[IronmanLite] " .. msg)
                GameHUD.ShowMessage(msg)
            end)

        ns.addButton("/ironmanlite/test", "Restore one life",
            "Undoes one counted death for this run, including the one that ended it. Test build only.",
            "Restore", 45, function()
                if not inGame() then return end
                local _, msg = Run.restoreLife()
                spdlog.info("[IronmanLite] " .. msg)
                GameHUD.ShowMessage(msg)
            end)
    end

    Run.onChange(Settings.refresh)
    Settings.refresh()
end

return Settings
