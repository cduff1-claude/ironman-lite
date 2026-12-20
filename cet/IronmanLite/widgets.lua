-- Ironman Lite: extra widgets on top of Native Settings UI (the "Mods" menu)
--
-- Native Settings UI offers switches, sliders, dropdowns and buttons. Two more are built here:
--   * text rows: plain labels whose text can change while the page is open;
--   * list sliders: a slider used as an index into a list of names, so ordered choices step
--     left/right with the slider's - and + buttons instead of opening a dropdown.
-- Native Settings UI recreates its widgets every time a page opens, so names and the greyed-out
-- state are reapplied by Widgets.tick() whenever they've been lost.
--
-- These only work in Native Settings UI's own menu. Menus that copy its pages (such as RCF's
-- "Configure Mods") draw their own widgets, so our tabs are hidden from RCF (see hideFromRcf).

local Ledger = require("ledger")
local Cron = require("lib/Cron")

local Widgets = {}

local ns = nil
local mainController = nil   -- the settings screen's controller, needed to spawn rows
local lists = {}             -- list-slider option -> true
local lockable = {}          -- option -> function returning whether it's locked

local function logError(what, err)
    local msg = ("Settings %s: %s"):format(what, tostring(err))
    spdlog.error("[IronmanLite] " .. msg)
    Ledger.debug(msg)
end

-- Wraps a callback that Native Settings UI will call, so errors are recorded, not swallowed.
function Widgets.guarded(name, fn)
    return function(...)
        local args = { ... }
        local ok, err = xpcall(function() return fn(unpack(args)) end, function(e) return tostring(e) end)
        if not ok then logError("error in " .. name, err) end
    end
end

local function valid(c)
    if not c then return false end
    local ok, defined = pcall(IsDefined, c)
    return ok and defined
end

---------------------------------------------------------------------------------------------
-- Text rows
---------------------------------------------------------------------------------------------

-- Fallback when the controller wasn't captured: walk up from the options list to it.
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

-- A row showing only a label, built from the settings list's own row widget so it matches.
function Widgets.textRow(path)
    local row = { text = "", visible = true }
    row.option = ns.addCustom(path, function(parent, option)
        -- Native Settings UI also calls this with a bool if the row is clicked: ignore that.
        if type(parent) == "boolean" or parent == nil then return end
        row.ctrl = nil
        local ok, err = pcall(function()
            local owner = mainController or findMainController(parent)
            if not owner then error("settings screen controller not found") end
            local widget = owner:SpawnFromLocal(parent, "settingsSelectorBool")
            widget:SetName(StringToName(option.widgetName))
            local ctrl = widget:GetController()
            ctrl.LabelText:SetText(row.text)
            ctrl:GetRootWidget():GetWidgetByPath(BuildWidgetPath({ "layout", "container" })):SetVisible(false)
            ctrl.offStateBody:UnregisterFromCallback("OnRelease", ctrl, "OnLeft")
            ctrl.onStateBody:UnregisterFromCallback("OnRelease", ctrl, "OnRight")
            widget:SetVisible(row.visible)
            -- Hovering shows the row's description, like any other setting.
            ctrl:RegisterToCallback("OnHoverOver", owner, "OnSettingHoverOver")
            ctrl:RegisterToCallback("OnHoverOut", owner, "OnSettingHoverOut")
            option.controller = ctrl
            row.widget, row.ctrl = widget, ctrl
        end)
        if not ok then logError("text row", err) end
    end)
    return row
end

-- Sets a text row's text (nil hides the row) and its hover description.
function Widgets.setText(row, text, desc)
    row.option.desc = desc or ""
    row.text = text or ""
    row.visible = text ~= nil
    if valid(row.ctrl) then
        pcall(function()
            row.ctrl.LabelText:SetText(row.text)
            row.widget:SetVisible(row.visible)
        end)
    end
end

---------------------------------------------------------------------------------------------
-- List sliders
---------------------------------------------------------------------------------------------

-- The slider draws its value on the moving handle, so long names run into the arrows at
-- either end. Move the text off the handle and centre it on the slider instead (once per widget).
local function centreText(o, c)
    if o.centredCtrl == c then return end
    o.centredCtrl = c
    local ok, err = pcall(function()
        local text = inkWidgetRef.Get(c.ValueText)
        local holder = inkWidgetRef.Get(c.sliderWidget)
        text:Reparent(holder, -1)
        text:SetAnchor(inkEAnchor.Centered)
        text:SetAnchorPoint(Vector2.new({ X = 0.5, Y = 0.5 }))
        text:SetMargin(inkMargin.new({ left = 0.0, top = 0.0, right = 0.0, bottom = 0.0 }))
        text:SetHorizontalAlignment(textHorizontalAlignment.Center)
    end)
    if not ok then logError("centring slider text", err) end
end

local function showName(o)
    local c = o.controller
    if not valid(c) then return end
    centreText(o, c)
    pcall(function()
        local want = o.names[math.floor((c.newValue or o.currentValue or 1) + 0.5)] or ""
        if c.ValueText:GetText() ~= want then c.ValueText:SetText(want) end
    end)
end

-- callback(position) gets the 1-based position in names. default: position restored by the
-- menu's Defaults button (defaults to pos).
function Widgets.listSlider(path, label, desc, names, pos, callback, index, default)
    local o
    o = ns.addRangeInt(path, label, desc, 1, #names, 1, pos, default or pos, function(v)
        local p = math.floor(v + 0.5)
        -- Moving a slider from code (Widgets.setList) can produce a late event carrying its old
        -- position. That isn't the player's choice: put the slider back instead.
        if o.staleUntil and os.clock() < o.staleUntil and p == o.stalePos then
            local want = o.wantPos
            o.staleUntil = nil
            Cron.After(0.05, function() Widgets.setList(o, want) end)
            return
        end
        callback(p)
    end, index)
    o.names = names
    lists[o] = true
    return o
end

-- Moves a list slider from code, without telling its callback.
function Widgets.setList(o, pos)
    if o.currentValue ~= pos then
        o.stalePos, o.wantPos, o.staleUntil = o.currentValue, pos, os.clock() + 0.5
    end
    o.currentValue = pos
    local c = o.controller
    if valid(c) then
        pcall(function()
            c.newValue = pos
            c.sliderWidget:GetControllerByType("inkSliderController"):Setup(o.min, o.max, pos, o.step)
        end)
    end
    showName(o)
end

function Widgets.removeList(o)
    lists[o] = nil
    lockable[o] = nil
    ns.removeOption(o)
end

---------------------------------------------------------------------------------------------
-- Locking (greyed out, not interactive)
---------------------------------------------------------------------------------------------

function Widgets.setLockable(o, isLocked)
    lockable[o] = isLocked
end

local function applyLock(o, isLocked)
    local c = o.controller
    if not valid(c) then return end
    local want = isLocked() and true or false
    if o.lockShown == want and o.lockCtrl == c then return end
    pcall(function()
        local root = c:GetRootWidget()
        root:SetOpacity(want and 0.35 or 1.0)
        root:SetInteractive(not want)
    end)
    o.lockShown, o.lockCtrl = want, c
end

---------------------------------------------------------------------------------------------
-- RCF's "Configure Mods" bridge copies every Native Settings UI tab, where these widgets can't
-- work. Hide our tabs while it collects them and put them straight back.
---------------------------------------------------------------------------------------------

local hiddenTabs = nil

local function hideFromRcf(tabIds)
    local cls = "RedscriptConfigFramework.DVRCF_CetCollector"
    pcall(Observe, cls, "EmitCollect", function()
        if hiddenTabs or type(ns.data) ~= "table" then return end
        hiddenTabs = {}
        for _, id in ipairs(tabIds) do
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

---------------------------------------------------------------------------------------------

-- Call during onInit (Observe only works there). tabIds: our tab paths without the slash.
function Widgets.init(nativeSettings, tabIds)
    ns = nativeSettings
    Observe("SettingsMainGameController", "OnInitialize", function(this) mainController = this end)
    Observe("SettingsMainGameController", "PopulateCategorySettingsOptions", function(this) mainController = this end)
    Observe("SettingsMainGameController", "OnUninitialize", function() mainController = nil end)
    -- Native Settings UI writes the slider's number on every change: put the name straight back.
    ObserveAfter("SettingsSelectorControllerInt", "Refresh", function(this)
        for o in pairs(lists) do
            if o.controller and ns.isSameInstance(o.controller, this) then showName(o) return end
        end
    end)
    hideFromRcf(tabIds)
end

-- Every frame: restore names and locks on freshly built widgets, and never leave tabs hidden.
function Widgets.tick()
    if not ns then return end
    if hiddenTabs then
        for id, tab in pairs(hiddenTabs) do ns.data[id] = tab end
        hiddenTabs = nil
    end
    for o in pairs(lists) do showName(o) end
    for o, isLocked in pairs(lockable) do applyLock(o, isLocked) end
end

return Widgets
