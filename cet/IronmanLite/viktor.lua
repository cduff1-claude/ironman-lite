-- Ironman Lite: buying from Viktor, in his ripperdoc chair
--
-- On Viktor's ripperdoc screen (and only his), two lines are added to the key hints at the
-- bottom: an engram backup and a relic storage upgrade, each on a key that screen doesn't use.
-- The first press asks for confirmation (the hint changes), a second press within 5 seconds buys.
-- Lines that can't be bought say why, e.g. "relic storage full".

local Run = require("run")
local GameHUD = require("lib/GameHUD")

local Viktor = {}

local VIKTOR_VENDOR = "Vendors.wat_lch_ripperdoc_01"
local OFFERS = {
    { key = "backup",  action = "sell_junk",        name = "Engram backup",
      offer = function() return Run.backupOffer() end, buy = function() return Run.buyBackup() end },
    { key = "storage", action = "disassemble_item", name = "Relic storage upgrade",
      offer = function() return Run.storageOffer() end, buy = function() return Run.buyStorage() end },
}
local CONFIRM_SECONDS = 5

local screen = nil         -- Viktor's ripperdoc screen controller while it's open
local armed = {}           -- offer key -> time of the first press
local results = {}         -- offer key -> { text, at }: shown on the hint for a few seconds after buying
local refresh = 0

local function log(msg) spdlog.info("[IronmanLite] " .. msg) end

local function isViktor(controller)
    local ok, yes = pcall(function()
        if controller.screen ~= CyberwareScreenType.Ripperdoc then return false end
        local id = controller.VendorDataManager:GetVendorID()
        return id == TweakDBID.new(VIKTOR_VENDOR)
    end)
    return ok and yes
end

local function label(o)
    local r = results[o.key]
    if r and os.time() - r.at <= 3 then return r.text end
    local can, price, why, isDebt = o.offer()
    if isDebt then
        if not can then return ("Act 1 debt (%dk): %s"):format(price, why) end
        if armed[o.key] and os.time() - armed[o.key] <= CONFIRM_SECONDS then
            return ("Confirm: pay Act 1 debt of %dk"):format(price)
        end
        return ("Pay Act 1 debt (%dk), then buy backups"):format(price)
    end
    if not can then
        if price and price > 0 then return ("%s (%dk): %s"):format(o.name, price, why) end
        return ("%s: %s"):format(o.name, why)
    end
    if armed[o.key] and os.time() - armed[o.key] <= CONFIRM_SECONDS then
        return ("Confirm: buy %s for %dk"):format(o.name:lower(), price)
    end
    return ("Buy %s (%dk)"):format(o.name:lower(), price)
end

local function showHints()
    if not screen then return end
    pcall(function()
        local hints = screen.buttonHintsController
        if not hints then return end
        for _, o in ipairs(OFFERS) do
            if Run.isActive() then
                hints:AddButtonHint(CName.new(o.action), label(o))
            else
                hints:RemoveButtonHint(CName.new(o.action))
            end
        end
    end)
end

-- The eddies total at the top of the screen belongs to the vendor menu around the ripperdoc
-- screen. It only refreshes on vendor events, so nudge it after a purchase.
local hub = nil
local function refreshMoney()
    if not hub then return end
    local ok = pcall(function() hub:UpdateMoney() end)
    if ok then return end
    pcall(function()
        local amount = Run.money()
        local animator = hub.playerMoneyAnimator or hub.m_playerMoneyAnimator
        animator:SetMoney(amount, 0.1, 0.25)
    end)
end

local function press(o)
    local can = o.offer()
    if not can then return end
    if not (armed[o.key] and os.time() - armed[o.key] <= CONFIRM_SECONDS) then
        armed[o.key] = os.time()
        showHints()
        return
    end
    armed[o.key] = nil
    local ok, msg = o.buy()
    log(msg)
    if ok then refreshMoney() end
    results[o.key] = { text = msg, at = os.time() }
    GameHUD.ShowMessage((ok and "Viktor: " or "Relic: ") .. msg, 8)
    showHints()
end

function Viktor.init()
    ObserveAfter("RipperDocGameController", "OnInitialize", function(this)
        if not Run.isActive() or not isViktor(this) then return end
        screen = this
        armed = {}
        showHints()
    end)
    ObserveAfter("VendorHubMenuGameController", "OnInitialize", function(this) hub = this end)
    Observe("VendorHubMenuGameController", "OnUninitialize", function(this) hub = nil end)
    Observe("RipperDocGameController", "OnUninitialize", function(this)
        if screen and IsDefined(this) then screen = nil end
    end)
    Observe("RipperDocGameController", "OnReleaseInput", function(this, e)
        if not screen or not Run.isActive() then return end
        for _, o in ipairs(OFFERS) do
            local ok, hit = pcall(function()
                return e:IsAction(CName.new(o.action)) and not e:IsHandled()
            end)
            if ok and hit then
                pcall(function() e:Handle() end)
                press(o)
                return
            end
        end
    end)
end

-- Keeps the hint text current (prices, eddies, confirmation timing) while the screen is open.
function Viktor.tick(delta)
    if not screen then return end
    refresh = refresh + delta
    if refresh < 0.5 then return end
    refresh = 0
    for k, t in pairs(armed) do
        if os.time() - t > CONFIRM_SECONDS then armed[k] = nil end
    end
    showHints()
end

return Viktor
