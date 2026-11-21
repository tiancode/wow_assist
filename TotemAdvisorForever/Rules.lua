local _, ns = ...

local T = {
    tremor = 8143, poison = 8166, disease = 8170,
    fire = 8184, frost = 8181, nature = 10595, grounding = 8177,
    recall = 36936, gcd = 61304,
}
ns.totem = T

local blockPoison = { [T.poison] = true }
local blockDisease = { [T.disease] = true }
local blockWyvern = { [T.poison] = true, [T.tremor] = true }
ns.allDispelBlocks = { [T.poison] = true, [T.disease] = true, [T.tremor] = true }

-- Hakkar's Poisonous Blood protects against Blood Siphon. Breaking Huhuran's
-- Wyvern Sting causes damage, and removing Mutating Injection drops a cloud.
ns.unsafeDispel = { [24320] = blockPoison, [24321] = blockPoison, [26180] = blockWyvern, [28169] = blockDisease }
ns.encounterBlocks = { [793] = blockPoison, [714] = blockWyvern, [1111] = blockDisease }
ns.changingSchool = { [3502] = true } -- Nanaya empowers one crystal at a time.

-- Map IDs are GetInstanceInfo's instanceMapID, encounter IDs are ENCOUNTER_START IDs.
-- Boss creatures refer to their encounter ID so pre-pull casts count in the fight.
-- Each list is in casting order and contains at most one choice per element.
local tremorOnly = { T.tremor }
local venom = { T.poison }
local plague = { T.disease }
local heat = { T.fire }
local frost = { T.frost }
local lightning = { T.nature }
local cobrahn = { T.tremor, T.poison }
local magmadar = { T.tremor, T.fire }
local onyxia = { T.fire, T.tremor }

ns.instances = {
    -- Wailing Caverns. Druid's Slumber, Cobrahn's snakes, Skum's Chained Bolt.
    -- https://foreverdb.net/dungeon/43-wailing-caverns
    [43] = {
        encounters = { [585] = tremorOnly, [586] = cobrahn, [588] = tremorOnly, [589] = lightning,
            [590] = tremorOnly, [592] = tremorOnly },
        creatures = { [3671] = 585, [3669] = 586, [3670] = 588, [3674] = 589,
            [3673] = 590, [3654] = 592, [3840] = tremorOnly, [5048] = venom },
    },
    -- Witherfang's Leech Poison was dispelled in recorded Forever runs.
    -- https://foreverdb.net/dungeon/2999-ruins-of-lordaeron
    [2999] = { encounters = { [3353] = venom }, creatures = { [250483] = 3353 } },
    -- Razorfen Downs. Putrid Stench and Amnennar's Frostbolt / Frost Nova.
    -- https://foreverdb.net/dungeon/129-razorfen-downs
    [129] = { encounters = { [2781] = plague, [2785] = frost }, creatures = { [7356] = 2781, [7358] = 2785 } },
    -- Withermaw fears the party and summons disease-carrying maggots.
    -- https://www.warcrafttavern.com/forever/guides/blackmaw-hold/
    [2974] = { encounters = { [3315] = { T.tremor, T.disease }, [3334] = tremorOnly } },
    -- Shaper's Terrace. Titanosaur fears, Venomridge poisons, the two raptors deal fire and frost.
    -- Nanaya changes school with the crystal; her current cast supplies the recommendation.
    -- https://www.warcrafttavern.com/forever/guides/shapers-terrace/
    [3001] = { encounters = { [3498] = tremorOnly, [3499] = { T.fire, T.frost },
        [3500] = lightning, [3501] = venom, [3503] = heat, [3505] = lightning, [3597] = frost } },
    -- The Deathless Sorcerers in Marrow's encounter cast Fireball.
    [2970] = { encounters = { [3478] = heat }, creatures = { [260214] = heat, [268476] = heat, [270913] = heat } },
    -- Bloodmage Thalnos: Flame Spike / Fire Nova. Galgann: Fire Nova / Flame Lash.
    [189] = { encounters = { [2779] = heat }, creatures = { [4543] = 2779 } },
    [70] = { encounters = { [552] = heat }, creatures = { [7291] = 552, [7022] = venom } },
    -- Theka's Fevered Plague (8600) and Princess Theradras's Repulsive Gaze (21869).
    [209] = { encounters = { [596] = plague }, creatures = { [7272] = 596 } },
    [349] = { encounters = { [429] = tremorOnly }, creatures = { [12201] = 429 } },
    -- Molten Core. Magmadar's Panic and fire attacks, Baron Geddon's Inferno.
    -- https://foreverdb.net/dungeon/409-molten-core
    [409] = { encounters = { [664] = magmadar, [668] = heat }, creatures = { [11982] = 664, [12056] = 668 } },
    -- Onyxian Warders and Onyxia both deal fire damage. Onyxia also fears after landing.
    [249] = { finalEncounter = 1084, encounters = { [1084] = onyxia }, creatures = { [10184] = 1084, [12129] = heat } },
}

-- Outdoor entries use the Forever spell's caster list and dispel type.
-- https://www.wowhead.com/forever/spell=5416 (Venom Sting), 3583 (Deadly Poison), 3150 (Rabies).
ns.world = {
    [4696] = venom, [4697] = venom, [4699] = venom, -- Scorpashi Snapper, Lasher, Venomlash
    [5424] = venom, [7803] = venom,                 -- Scorpid Dunestalker, Duneburrower
    [11735] = venom, [11736] = venom, [11737] = venom, -- Stonelash Scorpid, Pincer, Flayer
    [4378] = venom, [2652] = venom,                 -- Darkmist Recluse, Witherbark Venomblood
    [4690] = plague, [2730] = plague, [5427] = plague, -- Rabid Bonepaw, Crag Coyote, Blisterpaw
}
