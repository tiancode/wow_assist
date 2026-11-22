from dataclasses import replace
import io
import subprocess
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "wow_mcp"))
from addon_state import Fragment, LiveFrames
from catalog import CatalogCache, MAX_EARLY_PAGES, SECTIONS


class CollectionTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        stream = io.BytesIO(subprocess.check_output(["lua", "wow_mcp/tests/collections_fixture.lua"], cwd=ROOT))
        cls.phases = {}
        for line in stream:
            phase, count = line.decode().split()
            live, detail = LiveFrames(), None
            for _ in range(int(count)):
                part = Fragment.parse(stream.read(int(stream.readline())))
                if part.section=="live":
                    live.switch(part.session)
                    live.add(part)
                else: detail=part
            state = live.current(live.stamp)
            state["_test_detail"] = detail
            cls.phases.setdefault(phase, []).append(state)

    def read_phase(self, phase, cache=None):
        cache = cache or CatalogCache()
        for state in self.phases[phase]:
            cache.observe(state["catalog"])
            if state["_test_detail"]: cache.accept_fixed(state["_test_detail"])
        return cache, state

    def test_all_sections_live_fields_and_pagination(self):
        cache, state = self.read_phase("field")
        self.assertEqual((state["player"]["mana"], state["player"]["max_mana"]), (220, 666))
        self.assertEqual([v["status"] for v in state["totems"]], ["active", "empty", "unknown", "empty"])
        self.assertEqual(state["totems"][0]["remaining"], 50)
        tank, hidden = state["group"]["members"][1:]
        self.assertEqual((tank["role"], tank["debuffs"][0]["dispel"]), ("TANK", "Poison"))
        self.assertEqual(hidden["debuff_status"], "restricted")
        self.assertNotIn("health", hidden)
        for section in SECTIONS:
            self.assertNotEqual(cache.result(section, state, "", 0, 10)["status"], "synchronizing", section)
        quests = cache.result("quests", state, "", 0, 2)
        self.assertEqual((quests["total"], quests["next_offset"]), (5, 2))
        self.assertEqual(cache.result("quests", state, "任务15", 0, 5)["entries"][0]["objectives"][1]["finished"], True)
        supplies = cache.result("inventory", state, "饮水", 0, 10)
        self.assertEqual((supplies["info"]["free_slots"], [r["bag"] for r in supplies["entries"]]), (2, [0, 4]))
        weapon, = cache.result("equipment", state, "", 0, 2)["entries"]
        self.assertEqual((weapon["id"], weapon["durability"], weapon["stats"]["ITEM_MOD_INTELLECT_SHORT"]), (900, 48, 4))
        spells = cache.result("spells", state, "", 0, 10)["entries"]
        self.assertEqual([s["cooldown"]["status"] for s in spells], ["ready", "active", "unknown", "passive"])
        self.assertEqual(spells[1]["cooldown"]["remaining"], 5)
        self.assertEqual(spells[0]["rank"], "等级 1")
        self.assertEqual(cache.result("merchant", state, "", 0, 10)["status"], "closed")

    def test_window_events_invalidation_and_combat_cadence(self):
        cache, state = self.read_phase("shops")
        merchant = cache.result("merchant", state, "", 0, 10)
        self.assertEqual(merchant["entries"][0]["price_copper"], 50)
        self.assertEqual(merchant["entries"][0]["costs"][0]["id"], 99)
        crafts = cache.result("professions", state, "", 0, 10)
        self.assertEqual(crafts["info"]["unvisited"], ["烹饪"])
        recipe, = crafts["entries"]
        self.assertEqual((recipe["id"], recipe["craftable_at_scan"]), (210, 5))
        self.assertEqual([r["id"] for r in recipe["reagents"][0]["options"]], [42, 43])
        stale = self.phases["changing"][0]
        cache.observe(stale["catalog"])
        wait = cache.result("inventory", stale, "", 0, 10)
        self.assertEqual(wait["status"], "synchronizing")
        self.assertNotIn("entries", wait)
        cache, state = self.read_phase("after", cache)
        self.assertEqual(cache.result("merchant", state, "", 0, 10)["status"], "closed")
        self.assertEqual(cache.result("inventory", state, "", 0, 10)["entries"][0]["count"], 9)
        self.assertFalse(cache.result("professions", state, "", 0, 10)["info"]["professions"][0]["window_open"])
        self.assertTrue(all(s["in_combat"] for s in self.phases["combat"]))

    def test_missing_corrupt_reordered_pages_and_character_switch(self):
        frames = [s for s in self.phases["field"] if s["_test_detail"] and s["_test_detail"].section == "quests"]
        parts = {s["_test_detail"].index:s for s in frames}
        self.assertGreater(len(parts), 1)
        cache = CatalogCache()
        for index, state in sorted(parts.items(), reverse=True):
            if index != 1:
                cache.observe(state["catalog"])
                cache.accept_fixed(state["_test_detail"])
                cache.accept_fixed(state["_test_detail"])
        self.assertEqual(cache.result("quests", state, "", 0, 100)["status"], "synchronizing")
        bad = parts[1]["_test_detail"]
        content = bytearray(bad.data)
        content[0] ^= 1
        with self.assertRaisesRegex(ValueError, "校验"):
            cache.accept_fixed(replace(bad,data=bytes(content)))
        for state in parts.values():
            cache.observe(state["catalog"])
            cache.accept_fixed(state["_test_detail"])
        self.assertEqual(cache.result("quests", state, "", 0, 100)["total"], 5)
        changed = self.phases["relogin"][0]
        cache.observe(changed["catalog"])
        self.assertEqual(cache.result("quests", changed, "", 0, 100)["status"], "synchronizing")

    def test_detail_pages_before_first_manifest_and_before_revision_change(self):
        cache = CatalogCache()
        state = self.phases["field"][-1]
        pages = {f.index: f for s in self.phases["field"]
                 if (f := s["_test_detail"]) and f.section == "quests"}
        cache.accept_fixed(pages[1])
        cache.accept_fixed(pages[1])
        cache.observe(state["catalog"])
        self.assertEqual(cache.result("quests", state, "", 0, 100)["received_pages"], 1)
        for index in range(2, len(pages)+1):
            cache.accept_fixed(pages[index])
        self.assertEqual(cache.result("quests", state, "", 0, 100)["total"], 5)

        for s in self.phases["questchange"]:
            f = s["_test_detail"]
            if f and f.section == "quests":
                cache.accept_fixed(f)
        self.assertEqual(cache.result("quests", state, "", 0, 10)["entries"][0]["objectives"][0]["current"], 2)
        state = self.phases["questchange"][-1]
        cache.observe(state["catalog"])
        after = cache.result("quests", state, "", 0, 10)
        self.assertEqual(after["entries"][0]["objectives"][0]["current"], 3)

    def test_unconfirmed_pages_are_bounded_isolated_and_checked(self):
        state = self.phases["field"][0]
        page = next(s["_test_detail"] for s in self.phases["field"] if s["_test_detail"].section == "quests")
        cache = CatalogCache()
        for revision in range(1, MAX_EARLY_PAGES+4):
            cache.accept_fixed(replace(page, revision=revision))
        self.assertEqual(len(cache._early_pages), MAX_EARLY_PAGES)
        cache.observe(self.phases["relogin"][0]["catalog"])
        self.assertFalse(cache._early_pages)
        cache.accept_fixed(page)
        self.assertFalse(cache._early_pages)
        cache.observe(None)
        cache.accept_fixed(replace(page, checksum=page.checksum ^ 1))
        cache.observe(state["catalog"])
        self.assertEqual(cache.result("quests", state, "", 0, 10)["received_pages"], 0)
        cache.observe(None)
        cache.accept_fixed(replace(page, data=bytes(len(page.data))))
        for s in self.phases["field"]:
            f = s["_test_detail"]
            if f.section == "quests" and f.index != page.index:
                cache.accept_fixed(f)
        cache.observe(state["catalog"])
        failed = cache.result("quests", state, "", 0, 10)
        self.assertEqual(failed["status"], "synchronizing")
        self.assertIn("校验", failed["retry_reason"])
        cache, state = self.read_phase("field", cache)
        self.assertEqual(cache.result("quests", state, "", 0, 10)["total"], 5)

    def test_changed_quests_get_first_pass_while_other_sections_keep_moving(self):
        frames = [s["_test_detail"] for s in self.phases["questchange"]]
        self.assertEqual([(f.section, f.index) for f in frames[:2]], [("quests", 1), ("quests", 2)])
        count = frames[0].count
        first_pass = frames[:count + (count-1)//2]
        self.assertEqual([f.index for f in first_pass if f.section == "quests"], list(range(1, count+1)))
        self.assertTrue({"equipment", "inventory", "spells"}.issubset({f.section for f in first_pass}))
        rapid = [s["_test_detail"].section for s in self.phases["rapidquests"]]
        for i in range(len(rapid)-2):
            self.assertNotEqual(rapid[i:i+3], ["quests"]*3)

    def test_pickup_burst_publishes_the_final_inventory(self):
        cache, state = self.read_phase("pickupburst")
        rows = cache.result("inventory", state, "饮水", 0, 10)["entries"]
        self.assertEqual([row["count"] for row in rows], [12, 12])
