-- Ironman Lite: configuration
-- Stage 1 (core loop). Values marked "placeholder" get tuned later.

return {
    VERSION = "0.8.0-stage4",

    -- Dev build: lets a run start on an existing save and lets lost lives be restored.
    -- Runs started in a dev build are flagged as Test runs in the ledger. Must be false in release.
    DEV = true,

    -- Allowed outages per run: play without the mod, or an unexplained exit while primed when
    -- the native plugin isn't there to tell a crash from a quit. Fixed for now.
    ALLOWED_OUTAGES = 3,

    -- Dogtown start (Phantom Liberty skip): backup prices count this many extra levels, since
    -- the run starts higher than a typical early Act 2. Placeholder, to be tuned.
    DOGTOWN_LEVEL_OFFSET = 5,

    -- Story bosses: deaths to these don't use a backup while "Story bosses" is set to "Deaths
    -- don't count". Keyed by the boss's character record (from the game's own boss records).
    -- Value: where they're fought, for reference. Royce is left out by design (not boss-like).
    STORY_BOSSES = {
        ["Character.q110_animals_boss"] = "Sasquatch (I Walk the Line)",
        ["Character.main_boss_oda"] = "Oda (Play It Safe)",
        ["Character.q112_smasher"] = "Adam Smasher",
        ["Character.main_boss_adam_smasher"] = "Adam Smasher",
        ["Character.main_boss_chimera"] = "Phantom Liberty story boss",
        ["Character.q304_kurt_miniboss"] = "Phantom Liberty story boss",
    },
    -- Story boss fights recognised by the tracked mission step instead of the boss (for fights with
    -- quick-time events or set pieces, where V doesn't die to the boss's own hits).
    -- Keys are "quest id/objective id" as the death log shows them.
    STORY_BOSS_STEPS = {
        ["q301_q302_rescue_myers/hide_wait"] = "Phantom Liberty story boss sequence",
        ["q301_q302_rescue_myers/attach_the_explosives_04"] = "Phantom Liberty story boss sequence",
        ["q301_q302_rescue_myers/wait_for_elevator"] = "Phantom Liberty story boss sequence",
        ["q301_q302_rescue_myers/shoot_cables"] = "Phantom Liberty story boss sequence",
        ["q301_q302_rescue_myers/face_damaged_spidertank"] = "Phantom Liberty story boss sequence",
        ["q301_q302_rescue_myers/destroy_weakspots"] = "Phantom Liberty story boss sequence",
        ["q301_q302_rescue_myers/destroy_all_drones"] = "Phantom Liberty story boss sequence",
    },
    -- Story boss fights that run across several mission steps: everything from the start step
    -- until the end quest is tracked counts as the fight (so steps nobody logged are covered).
    -- Saved in the save as a quest fact, so loading mid-fight keeps it.
    BOSS_SEQUENCES = {
        { id = "pl_chimera", quest = "q301_q302_rescue_myers", start = "hide_wait", endQuest = "q302_reed",
          label = "Phantom Liberty story boss sequence" },
    },

    -- Set pieces: scripted fights or events that don't use a backup when the difficulty's
    -- "Set pieces" rule says so. Keys as for STORY_BOSS_STEPS.
    SETPIECE_STEPS = {
        ["q301_q302_rescue_myers/fend_off_enemies"] = "Phantom Liberty set piece",
    },

    -- Mission steps where V isn't the one playing (another character's flashback): treated like
    -- Johnny's scenes, so nothing primes, deaths don't count and the counter is hidden.
    NOT_V_STEPS = {
        ["mq301_bomb/02a_search_squot"] = "Phantom Liberty flashback",
    },

    BOSS_HIT_WINDOW = 15, -- seconds: the boss must have hit V this recently for the death to be put down to them

    -- Deaths within this many seconds of a load don't count (death-loop protection), and
    -- nothing primes the backup during this time, so leaving again straight away is free.
    DEATH_GRACE_SECONDS = 10,

    -- Seconds to wait after a load before reading the save and showing the lives message,
    -- so the HUD is ready to display it.
    LOAD_MESSAGE_DELAY = 3,

    -- Rage-quit protection. The engram backup is "primed" while V is in combat, and stays
    -- primed this many seconds after combat ends (or until the game saves). Leaving the
    -- session while primed (loading a save, quitting to menu, Alt-F4) costs a backup.
    ARM_HOLD_SECONDS = 0,
    -- How often the primed state's timestamp is refreshed, and how far it may lag the
    -- game's last heartbeat before a leftover primed state is treated as stale (a bug).
    ARM_REFRESH_SECONDS = 2,
    ARM_STALE_SECONDS = 6,
    -- Consecutive failed checks (4 per second) before failing safe and standing down.
    ARM_MAX_CHECK_FAILURES = 4,

    -- Stuck-combat release: if the game keeps V "in combat" with nothing happening, V is
    -- released once all of these hold: no health lost for this long, the regular health bar
    -- full (overshield ignored), and healing item charges full.
    STALE_COMBAT_SECONDS = 60,
    ARM_POLL_SECONDS = 0.25,

    -- Difficulty tiers live in difficulty.lua.


    -- Quest fact names. Facts are signed 32-bit ints stored in the save by the game itself,
    -- so they survive a save being loaded and re-saved without this mod.
    FACT = {
        run    = "ironmanlite_run_id",
        diff   = "ironmanlite_difficulty",
        bought = "ironmanlite_lives_bought",
        test   = "ironmanlite_test_run",
        lowest = "ironmanlite_lowest_rank",     -- lowest difficulty rank played (leaderboard)
        upgrades = "ironmanlite_storage_upgrades",
        announced = "ironmanlite_announced",
    dogtown = "ironmanlite_dogtown", -- 1 when the run started with the Phantom Liberty skip
    act1deaths = "ironmanlite_act1_deaths", -- Act 1 deaths owed for (Act 1: deaths cost eddies)
    act1paid = "ironmanlite_act1_paid",     -- 1 once that debt has been paid to Viktor
    lastbuy = "ironmanlite_last_buy_level", -- level of the last backup bought (one-per-level limit)   -- Viktor has told V about the backups
    },
}
