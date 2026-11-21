"""Build the advisor's numeric recommendations from local Forever game-data exports.

Inputs: build 1.60.1.70959 Wago DB2 CSV exports (live-Spell*.csv and
dungeon-table.csv), Classic Bestiary's 1.60.1 archive, QuestieDB's Forever
NPC names (npcs.lua, base-npcs.lua), and a CMaNGOS ClassicDB world SQL dump.
totem_encounter_spells.tsv records additional published Forever observations.
No source addon code is executed or included in the game addon.
"""
import argparse
from collections import Counter, defaultdict
import csv
import gzip
from pathlib import Path
import re
from zipfile import ZipFile

TREMOR, POISON, DISEASE, FIRE, FROST, NATURE, GROUND = 8143, 8166, 8170, 8184, 8181, 10595, 8177
PRIORITY = (TREMOR, POISON, DISEASE, FIRE, FROST, NATURE, GROUND)
WATER = {POISON, DISEASE, FIRE}
SCHOOL = {4: FIRE, 8: NATURE, 16: FROST}
ENEMY = {2, 6, 15, 16, 24, 28, 53, 54, 104, 115, 116, 129, 134}
# These Forever attacks use a script-selected target instead of an enemy target flag.
HOSTILE_SCRIPTED = {1282860, 1283250, 1301404}
DUNGEONS = {33, 34, 36, 43, 47, 48, 70, 90, 109, 129, 189, 209, 229, 230,
            289, 329, 349, 389, 429, 2959, 2970, 2974, 2994, 2998, 2999, 3001, 3039, 3065}
RAIDS = {249, 309, 409, 469, 509, 531, 533}
# The client encounter name need not be the name displayed by its unit.
ALIAS = {
    243: tuple(range(9034, 9041)), 548: (6906, 6907, 6908), 710: (15511, 15543, 15544),
    715: (15275, 15276), 1121: (16062, 16063, 16064, 16065), 2791: (9476,),
    2805: (10506,), 2810: (10508,), 2914: (6243,), 3451: (258968,), 3453: (259281,),
    3495: (261316,), 3499: (261811, 253218),
}
# In these fights a pulsing group dispel can trigger damage before players are in position.
BLOCKED = {14834: {POISON}, 11357: {POISON}, 15509: {POISON, TREMOR}, 15931: {DISEASE}}
DANGEROUS_SPELLS = {24320, 24321, 26180, 28169}


def records(path):
    with path.open(encoding="utf-8-sig", newline="") as f:
        yield from csv.DictReader(f)


def current_rows(directory, table):
    return (r for r in records(directory / f"live-{table}.csv") if r["DifficultyID"] == "0")


def spell_rules(directory):
    names = {int(r["ID"]): r["Name_lang"] for r in records(directory / "live-SpellName.csv")}
    categories = {int(r["SpellID"]): (int(r["DispelType"]), int(r["Mechanic"]), int(r["DefenseType"]))
                  for r in current_rows(directory, "SpellCategories")}
    misc = {int(r["SpellID"]): (int(r["SchoolMask"]), int(r["Attributes_1"]), int(r["Attributes_4"]), int(r["Attributes_5"]))
            for r in current_rows(directory, "SpellMisc")}
    results, links = defaultdict(set), defaultdict(set)
    non_single = set()
    for r in current_rows(directory, "SpellEffect"):
        sid = int(r["SpellID"])
        if sid in DANGEROUS_SPELLS:
            continue
        target_a, target_b = int(r["ImplicitTarget_0"]), int(r["ImplicitTarget_1"])
        if (target_a, target_b) != (6, 0) or int(r["EffectChainTargets"]) > 1:
            non_single.add(sid)
        if target_a not in ENEMY and target_b not in ENEMY and sid not in HOSTILE_SCRIPTED:
            continue
        effect, aura = int(r["Effect"]), int(r["EffectAura"])
        dispel, mechanic, defense = categories.get(sid, (0, 0, 0))
        school, cast_flags, damage_flags, resist_flags = misc.get(sid, (0, 0, 0, 0))
        if effect == 6 and aura:
            if dispel in (3, 4):
                results[sid].add(DISEASE if dispel == 3 else POISON)
            # Some damage-over-time effects carry a fear mechanic without applying loss of control.
            if ((aura in (6, 7) and mechanic in (0, 1, 5)) or
                    (aura in (2, 5, 6, 7, 12) and (mechanic in (1, 5, 10) or int(r["EffectMechanic"]) in (1, 5, 10)))):
                results[sid].add(TREMOR)
        if effect in (2, 9) or (effect in (6, 27) and aura in (3, 53, 89)):
            if school in SCHOOL and not damage_flags & 0x100 and not resist_flags & 0x800000:
                results[sid].add(SCHOOL[school])
            if (effect == 2 and school in (2, 32, 64) and defense == 1 and not cast_flags & 0x4c
                    and names.get(sid) in {"Arcane Bolt", "Shadow Bolt", "Smite"}):
                results[sid].add(GROUND)
        if effect in (64, 140, 142) or (effect == 6 and aura == 23):
            trigger = int(r["EffectTriggerSpell"])
            if trigger and sid != trigger:
                links[sid].add(trigger)
    for sid in non_single:
        if sid in results:
            results[sid].discard(GROUND)
    # Linked hostile triggers must themselves have a matching harmful effect.
    changed = True
    while changed:
        changed = False
        for parent, children in links.items():
            before = len(results[parent])
            for child in children:
                results[parent].update(v for v in results.get(child, ()) if v != GROUND)
            changed |= len(results[parent]) != before
    # A removable poison's own damage does not independently call for a second totem.
    return {sid: tuple(v for v in PRIORITY if v in options and
                      (v not in SCHOOL.values() or not options.intersection({POISON, DISEASE})))
            for sid, options in results.items() if options}


def bestiary_spells(archive):
    with ZipFile(archive) as f:
        lines = f.read("ClassicBestiary/Data/Forever.lua").decode().splitlines()
    tables = {line[:7]: line for line in lines if line.startswith("local ")}
    spells = [int(s) for s in re.findall(r"\{s=(\d+),d=\d+,m=v\[\d+\]\}", tables["local a"])]
    bundles = [[spells[int(i) - 1] for i in re.findall(r"a\[(\d+)\]", row)]
               for row in re.findall(r"\{([^{}]*)\}", tables["local b"])]
    members = re.findall(r"\[(\d+)\]=\{a=\d+,t=\d+,b=b\[(\d+)\]\}", next(l for l in lines if l.startswith("return {m=")))
    if not spells or not bundles or not members:
        raise ValueError("Unrecognized Forever bestiary format")
    return {int(n): set(bundles[int(group) - 1]) for n, group in members}


def normalize(name):
    return re.sub("[^a-z0-9]", "", name.lower())


def npc_names(directory):
    result = {}
    pattern = re.compile(r"""^\[(\d+)\]\s*=\s*\{(['"])((?:\\.|(?!\2).)*)\2,""")
    for line in (directory / "npcs.lua").read_text().splitlines():
        match = pattern.match(line.lstrip())
        if match:
            result[int(match[1])] = match[3].replace("\\", "")
    for npc, name in re.findall(r"\[(\d+)\] = \{ -- (.*?) : https?://", (directory / "base-npcs.lua").read_text()):
        result[int(npc)] = name
    return result


def classic_records(path, casts, spell_map, known_npcs):
    locations = defaultdict(set)
    with gzip.open(path, "rt", encoding="utf-8", errors="replace") as source:
        for line in source:
            if line.startswith("INSERT INTO `creature` VALUES"):
                for npc, area in re.findall(r"\(\d+,(\d+),(\d+),", line):
                    locations[int(npc)].add(int(area))
            elif line.startswith("INSERT INTO `creature_ai_scripts` VALUES"):
                for fields in re.findall(r"\(((?:-?\d+,){24})'", line):
                    row = list(map(int, fields[:-1].split(",")))
                    npc = row[1]
                    if npc not in known_npcs:
                        continue
                    for i in (12, 16, 20):
                        if row[i] == 11 and row[i + 1] in spell_map:  # EventAI CAST
                            casts.setdefault(npc, set()).add(row[i + 1])
            elif line.startswith("INSERT INTO `creature_spell_list` VALUES"):
                for group, spell in re.findall(r"\((\d+),\d+,(\d+),", line):
                    npc, sid = int(group) // 100, int(spell)
                    if npc in known_npcs and sid in spell_map:
                        casts.setdefault(npc, set()).add(sid)
    return locations


def profile(casts, spell_map, excluded=()):
    counts = Counter(t for sid in casts for t in spell_map.get(sid, ()) if t not in excluded)
    # Keep one water choice. A cleanse takes priority over resistance; if both
    # dispel kinds apply, prefer the one backed by more distinct hostile spells.
    cleanses = [t for t in (POISON, DISEASE) if t in counts]
    water = max(cleanses, key=counts.get) if cleanses else FIRE
    return tuple(t for t in PRIORITY if t in counts and (t not in WATER or t == water)
                 and (t != GROUND or NATURE not in counts))


def grouped(lines, target, mapping, refs):
    groups = defaultdict(list)
    for key, value in sorted(mapping.items()):
        if value:
            groups[value].append(key)
    for value, ids in sorted(groups.items()):
        lines.append(f"assign({target}, p{refs[value]}, {{")
        for i in range(0, len(ids), 16):
            lines.append("    " + ", ".join(map(str, ids[i:i + 16])) + ",")
        lines.append("})")


def _load_observations(path, casts, locations):
    observed, specific_npcs = defaultdict(set), defaultdict(set)
    for line in path.read_text().splitlines():
        line = line.partition("#")[0].strip()
        if not line:
            continue
        area, enc, npc, *spells = map(int, line.split())
        if enc:
            observed[enc].update(spells)
            if npc:
                specific_npcs[enc].add(npc)
        if npc:
            casts.setdefault(npc, set()).update(spells)
            locations[npc].add(area)
    return observed, specific_npcs


def _build_encounters(directory, by_name, casts, locations, spell_map, observed, specific_npcs):
    encounters, map_bosses = {}, {}
    for row in records(directory / "dungeon-table.csv"):
        area, enc = int(row["MapID"]), int(row["ID"])
        if area not in DUNGEONS | RAIDS or row["DifficultyID"] not in ("0", "1"):
            continue
        matches = [i for i in by_name[normalize(row["Name_lang"])] if
                   (area >= 2900 and i >= 230000) or (area < 2900 and i < 20000)]
        if len(matches) > 1 and area < 2900:
            matches = [i for i in matches if area in locations[i] or (not locations[i] and casts.get(i))]
        ids = sorted(set(matches) | set(ALIAS.get(enc, ())) | specific_npcs[enc])
        spells = set(observed[enc])
        for npc in ids:
            spells.update(casts.get(npc, ()))
        excluded = {t for i in ids for t in BLOCKED.get(i, ())}
        encounters[area, enc] = profile(spells, spell_map, excluded)
        map_bosses[area, enc] = ids
    return encounters, map_bosses


def _render_catalog(spell_map, mobs, encounters, map_bosses, locations):
    unique = (set(spell_map.values()) | set(mobs.values()) | set(encounters.values())) - {()}
    refs = {v: i for i, v in enumerate(sorted(unique), 1)}
    lines = [
        "-- Generated by tools/build_totem_catalog.py for Forever 1.60.1.70959.",
        "-- Spell effects and encounter IDs: https://wago.tools/db2/DungeonEncounter",
        "-- NPC spell associations: https://www.curseforge.com/wow/addons/classicbestiary/files/9364653",
        "-- Creature identities: https://github.com/Questie/QuestieDB",
        "-- Classic spawns and explicit creature casts: https://github.com/cmangos/classic-db",
        "-- Dungeon observations and their sources are in tools/totem_encounter_spells.tsv.",
        "local _, ns = ...",
        "local function assign(target, rules, ids)",
        "    for _, id in ipairs(ids) do target[id] = target[id] or rules end",
        "end",
    ]
    for v, i in refs.items():
        lines.append(f"local p{i} = {{ " + ", ".join(map(str, v)) + " }")
    lines.extend(["", "ns.creatureRules = {}", "ns.castRules = {}"])
    grouped(lines, "ns.creatureRules", {i: v for i, v in mobs.items() if not locations[i]}, refs)
    grouped(lines, "ns.world", {i: v for i, v in mobs.items() if locations[i] & {0, 1}}, refs)
    grouped(lines, "ns.castRules", spell_map, refs)
    lines.extend([
        "", "local area",
        "local function zone(map)",
        "    area = ns.instances[map] or { encounters = {} }",
        "    ns.instances[map] = area",
        "    area.creatures = area.creatures or {}",
        "end",
        "local function boss(id, rules, ...)",
        "    area.encounters[id] = area.encounters[id] or rules",
        "    for i = 1, select('#', ...) do area.creatures[select(i, ...)] = id end",
        "end",
    ])
    last = None
    for (area, enc), rec in sorted(encounters.items()):
        if area != last:
            lines.append(f"zone({area})")
            grouped(lines, "area.creatures", {i: v for i, v in mobs.items() if area in locations[i]}, refs)
            last = area
        ids = map_bosses[area, enc]
        args = [str(enc), f"p{refs[rec]}" if rec else "nil", *map(str, ids)]
        # Even a mechanics-free boss can have a reviewed override in Rules.lua.
        if ids or rec:
            lines.append("boss(" + ", ".join(args) + ")")
    lines.extend([
        "", "ns.instanceBoss = {}",
        "for _, instance in pairs(ns.instances) do",
        "    for npc, rule in pairs(instance.creatures or {}) do",
        "        if type(rule) == 'number' then ns.instanceBoss[npc] = true end",
        "    end",
        "end",
    ])
    return "\n".join(lines) + "\n"


def build(directory, archive, classic):
    spell_map = spell_rules(directory)
    casts = bestiary_spells(archive)
    names = npc_names(directory)
    locations = classic_records(classic, casts, spell_map, names.keys() | casts.keys())
    by_name = defaultdict(list)
    for i, name in names.items():
        by_name[normalize(name)].append(i)
    observed, specific_npcs = _load_observations(Path(__file__).with_name("totem_encounter_spells.tsv"), casts, locations)
    mobs = {i: profile(spells, spell_map, BLOCKED.get(i, ())) for i, spells in casts.items()}
    encounters, map_bosses = _build_encounters(directory, by_name, casts, locations, spell_map, observed, specific_npcs)
    return _render_catalog(spell_map, mobs, encounters, map_bosses, locations), mobs, encounters, spell_map


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("bestiary", type=Path)
    parser.add_argument("classic", type=Path, help="CMaNGOS ClassicDB world SQL gzip")
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    content, mobs, encounters, spells = build(args.directory, args.bestiary, args.classic)
    args.output.write_text(content)
    print(f"{sum(map(bool, mobs.values()))} creature profiles, {sum(map(bool, encounters.values()))} "
          f"encounter profiles across {len({k[0] for k in encounters})} maps; {len(spells)} harmful spells")
