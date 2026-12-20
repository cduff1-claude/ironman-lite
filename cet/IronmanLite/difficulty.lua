-- Ironman Lite: difficulty tiers, custom difficulty and labels
--
-- Each run stores its difficulty in the save. Custom values are copied into the save when a
-- custom run starts (or switches to custom), so later changes to the custom settings don't
-- affect it. The save also keeps the lowest difficulty the run was ever on: that's the one
-- the leaderboard shows, so raising difficulty mid-run doesn't improve the record.

-- Tier names are placeholders for now.
local D = {}

-- Values are stored as integers so they fit in quest facts:
--   rate: eddies per level step, in thousands     cap: 0 none, 1 cumulative, 2 per level
--   buy/storage/wanted/boss: 0 or 1                success: 0 point of no return, 1 end credits
--   ft (fast travel): 0 vanilla, 1 metro only, 2 none
D.TIERS = {
    { key = "choom",       name = "Choom",       lives = 5, rate = 3, cap = 0, buy = 1, storage = 1, allowance = 3, wanted = 0, boss = 1, success = 0, ft = 0 },
    { key = "edgerunner",  name = "Edgerunner",  lives = 3, rate = 5, cap = 1, buy = 1, storage = 1, allowance = 2, wanted = 1, boss = 1, success = 0, ft = 1 },
    { key = "fixer",       name = "Fixer",       lives = 1, rate = 8, cap = 2, buy = 1, storage = 1, allowance = 1, wanted = 1, boss = 1, success = 1, ft = 2 },
    { key = "cyberpsycho", name = "Cyberpsycho", lives = 1, rate = 8, cap = 2, buy = 0, storage = 0, allowance = 1, wanted = 1, boss = 0, success = 1, ft = 2 },
}
D.CYBERPSYCHO = 4
D.CUSTOM = 5
D.DEFAULT = 2

-- Every parameter, how to read it, and which direction is harder (higher = harder).
D.PARAMS = {
    { key = "lives",     label = "Starting backups",          harder = function(v) return -v end },
    { key = "rate",      label = "Backup price (k per level)", harder = function(v) return v end },
    { key = "cap",       label = "Purchase limit",            harder = function(v) return v end },
    { key = "buy",       label = "Buying backups",            harder = function(v) return 1 - v end },
    { key = "storage",   label = "Storage upgrades",          harder = function(v) return 1 - v end },
    { key = "allowance", label = "Untracked-play allowance",  harder = function(v) return -v end },
    { key = "wanted",    label = "Police stars prime backup", harder = function(v) return v end },
    { key = "boss",      label = "Mandatory boss deaths exempt", harder = function(v) return 1 - v end },
    { key = "success",   label = "Run counts as survived at",  harder = function(v) return v end },
    { key = "ft",        label = "Fast travel",               harder = function(v) return v end },
}

D.CHOICES = {
    cap = { "None", "One per level gained (carries over)", "One per level (no carry-over)" },
    success = { "Point of no return", "End credits" },
    ft = { "Allowed", "Metro only", "Disabled" },
}

local FACT_PREFIX = "ironmanlite_c_"

function D.tierName(index)
    if index == D.CUSTOM then return "Custom" end
    local t = D.TIERS[index]
    return t and t.name or "Unknown"
end

-- Values for a run, given its stored difficulty index and a fact reader.
function D.runValues(index, getFact)
    if index == D.CUSTOM then
        local v = {}
        for _, p in ipairs(D.PARAMS) do v[p.key] = getFact(FACT_PREFIX .. p.key) end
        return v
    end
    return D.TIERS[index] or D.TIERS[D.DEFAULT]
end

function D.writeCustom(values, setFact)
    for _, p in ipairs(D.PARAMS) do setFact(FACT_PREFIX .. p.key, values[p.key] or 0) end
end

-- Custom values as currently set in the mod's settings (defaults to Edgerunner's).
function D.customFromPrefs(getPref)
    local base = D.TIERS[D.DEFAULT]
    local v = {}
    for _, p in ipairs(D.PARAMS) do v[p.key] = getPref("custom_" .. p.key, base[p.key]) end
    return v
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
