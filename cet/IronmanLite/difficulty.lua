-- Ironman Lite: difficulty tiers, custom difficulty and labels
--
-- Each run stores its difficulty in the save. Custom values are copied into the save when a
-- custom run starts (or switches to custom), so later changes to the custom settings don't
-- affect it. The save also keeps the lowest difficulty the run was ever on: that's the one
-- the leaderboard shows, so raising difficulty mid-run doesn't improve the record.

-- Tier names are placeholders for now.
local D = {}

-- Values are stored as integers so they fit in quest facts:
--   rate: eddies per level step, in thousands
--   cap (buying backups): 0 unrestricted, 1 one per level gained (carried over),
--                         2 one per level (use or lose), 3 no buying
--   act1: 0 deaths don't count, 1 deaths cost eddies, 2 deaths count
--   storage/wanted/boss: 0 or 1                   success: 0 point of no return, 1 end credits
--   ft (fast travel): 0 vanilla, 1 metro only, 2 none
--   ad (autodrive): 0 vanilla, 1 Delamain cabs only, 2 none
--   sp (set piece deaths exempt): 0 or 1
D.TIERS = {
    { key = "choom",       name = "Choom",       lives = 5, cap = 0, rate = 3, storage = 1, wanted = 0, boss = 1, act1 = 0, success = 0, ft = 0, ad = 0, sp = 1 },
    { key = "edgerunner",  name = "Edgerunner",  lives = 3, cap = 1, rate = 5, storage = 1, wanted = 1, boss = 1, act1 = 0, success = 0, ft = 1, ad = 1, sp = 0 },
    { key = "fixer",       name = "Fixer",       lives = 1, cap = 2, rate = 8, storage = 1, wanted = 1, boss = 1, act1 = 1, success = 1, ft = 2, ad = 2, sp = 0 },
    { key = "cyberpsycho", name = "Cyberpsycho", lives = 1, cap = 3, rate = 8, storage = 0, wanted = 1, boss = 0, act1 = 2, success = 1, ft = 2, ad = 2, sp = 0 },
}
D.CYBERPSYCHO = 4
D.CUSTOM = 5
D.DEFAULT = 2

-- Every parameter, how to read it, and which direction is harder (higher = harder).
D.PARAMS = {
    { key = "lives",     label = "Starting backups",          harder = function(v) return -v end },
    { key = "rate",      label = "Backup price (k per level)", harder = function(v) return v end },
    { key = "cap",       label = "Buying backups",            harder = function(v) return v end },
    { key = "storage",   label = "Storage upgrades",          harder = function(v) return 1 - v end },
    { key = "wanted",    label = "Police stars prime backup", harder = function(v) return v end },
    { key = "boss",      label = "Story boss deaths exempt", harder = function(v) return 1 - v end },
    { key = "sp",        label = "Set piece deaths exempt",   harder = function(v) return 1 - v end },
    { key = "act1",      label = "Act 1 deaths",              harder = function(v) return v end },
    { key = "success",   label = "Run counts as survived at",  harder = function(v) return v end },
    { key = "ft",        label = "Fast travel",               harder = function(v) return v end },
    { key = "ad",        label = "Autodrive",                 harder = function(v) return v end },
}

D.CHOICES = {
    cap = { "Unrestricted", "1/level, carried over", "1/level, use or lose", "No" },
    success = { "Point of no return", "End credits" },
    ft = { "Allowed", "Metro only", "Disabled" },
    ad = { "Allowed", "Delamain cabs only", "Disabled" },
}

local FACT_PREFIX = "ironmanlite_c_"

function D.tierName(index)
    if index == D.CUSTOM then return "Custom" end
    local t = D.TIERS[index]
    return t and t.name or "Unknown"
end

-- Values for a run, given its stored difficulty index and a fact reader.
-- Older builds stored buying as a separate on/off value: off means no buying (cap 3).
-- Custom difficulties from before autodrive rules follow their fast travel rule, and from
-- before set piece rules count set piece deaths (as they did then).
local function upgradeLegacy(v, buy, adSet, spSet)
    if buy == 0 then v.cap = 3 end
    if adSet == 0 then v.ad = math.min(v.ft or 0, 2) end
    if spSet == 0 then v.sp = 0 end
    return v
end

function D.runValues(index, getFact)
    if index == D.CUSTOM then
        local v = {}
        for _, p in ipairs(D.PARAMS) do v[p.key] = getFact(FACT_PREFIX .. p.key) end
        return upgradeLegacy(v, getFact(FACT_PREFIX .. "buy"), getFact(FACT_PREFIX .. "ad_set"),
            getFact(FACT_PREFIX .. "sp_set"))
    end
    return D.TIERS[index] or D.TIERS[D.DEFAULT]
end

function D.writeCustom(values, setFact)
    for _, p in ipairs(D.PARAMS) do setFact(FACT_PREFIX .. p.key, values[p.key] or 0) end
    setFact(FACT_PREFIX .. "buy", 1) -- marks the values as current (see upgradeLegacy)
    setFact(FACT_PREFIX .. "ad_set", 1)
    setFact(FACT_PREFIX .. "sp_set", 1)
end

-- Custom values as currently set in the mod's settings (defaults to Edgerunner's).
function D.customFromPrefs(getPref)
    local base = D.TIERS[D.DEFAULT]
    local v = {}
    for _, p in ipairs(D.PARAMS) do v[p.key] = getPref("custom_" .. p.key, base[p.key]) end
    return upgradeLegacy(v, getPref("custom_buy", 1), 1, 1)
end

-- Rank: 1 = Choom-, then 2 x tier for an exact match and 2 x tier + 1 for "+".
-- Label: the hardest tier the values match or beat on every parameter, "+" if harder on any.
function D.rank(values)
    local best = nil
    for i = #D.TIERS, 1, -1 do
        local tier = D.TIERS[i]
        local atLeast, harder = true, false
        for _, p in ipairs(D.PARAMS) do
            local a, b = p.harder(values[p.key] or 0), p.harder(tier[p.key])
            if a < b then atLeast = false break end
            if a > b then harder = true end
        end
        if atLeast then
            best = { tier = i, plus = harder }
            break
        end
    end
    if not best then return 1 end
    return best.tier * 2 + (best.plus and 1 or 0)
end

-- A custom difficulty is never rated above Fixer+: Cyberpsycho can't be customised.
function D.rankFor(index, values)
    local r = D.rank(values)
    if index == D.CUSTOM then r = math.min(r, D.CYBERPSYCHO * 2 - 1) end
    return r
end

function D.rankLabel(rank)
    if rank <= 1 then return D.TIERS[1].name .. "-" end
    local tier = math.floor(rank / 2)
    local plus = rank % 2 == 1
    local t = D.TIERS[tier]
    if not t then return "Unknown" end
    return t.name .. (plus and "+" or "")
end

return D
