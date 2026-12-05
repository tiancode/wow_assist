from dataclasses import replace
import io
import shutil
import subprocess
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "wow_mcp"))
from addon_state import Fragment, LiveFrames
from catalog import CatalogCache, MAX_EARLY_PAGES, SECTIONS, _matches

LUA = shutil.which("lua5.1") or "lua"


class CollectionTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        stream = io.BytesIO(subprocess.check_output([LUA, "wow_mcp/tests/collections_fixture.lua"], cwd=ROOT))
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

    def test_live_totems_and_debuff_compaction(self):
        _, state = self.read_phase("field")
        expired = state["totems"][3]
        self.assertEqual(expired["status"], "empty")
        for key in ("name", "id", "duration", "remaining", "mod_rate"):
            self.assertNotIn(key, expired)
        player, tank, hidden = state["group"]["members"]
        self.assertNotIn("role", player)
        self.assertNotIn("role", hidden)
        self.assertNotIn("debuffs", player)
        self.assertEqual((tank["debuffs"][0]["remaining"], tank["debuffs"][0]["stacks"]), (12.3, 2))
        self.assertEqual(tank["debuffs"][1]["remaining"], 4.6)
        self.assertNotIn("stacks", tank["debuffs"][1])

    def test_suspended_quest_abort_publishes_latest_progress(self):
        cache, state = self.read_phase("questabort")
        quests = cache.result("quests", state, "", 0, 10)
        self.assertEqual(quests["entries"][0]["objectives"][0]["current"], 6)

    def test_per_section_fairness_and_merchant_priority(self):
        fair = [s["_test_detail"] for s in self.phases["fairness"]]
        prof_frames = [f for f in fair if f.section == "professions"]
        self.assertGreaterEqual(prof_frames[0].count, 5)
        self.assertEqual([f.index for f in prof_frames], list(range(1, len(prof_frames) + 1)))
        for i in range(len(fair) - 1):
            self.assertFalse(fair[i].section == "professions" and fair[i + 1].section == "professions")
        self.assertIn(("equipment", 1), [(f.section, f.index) for f in fair[:6]])

        merch = [s["_test_detail"] for s in self.phases["merchantprio"]]
        self.assertEqual([(f.section, f.index) for f in merch[:2]], [("merchant", 1), ("merchant", 2)])
        self.assertNotEqual(merch[2].section, "merchant")
        count = merch[0].count
        self.assertGreaterEqual(count, 4)
        first_pass = merch[:count + (count - 1) // 2]
        self.assertEqual([f.index for f in first_pass if f.section == "merchant"], list(range(1, count + 1)))
        self.assertGreaterEqual(len({f.section for f in first_pass}), 3)

    def test_pending_item_ids_filtering_and_resolution(self):
        cache, state = self.read_phase("pending_partial")
        partial = cache.result("inventory", state, "", 0, 10)
        self.assertEqual(partial["status"], "partial")
        self.assertTrue(partial["info"]["pending_items"])
        self.assertEqual((partial["entries"][0]["id"], partial["entries"][0]["name"]), (555, "未缓存护腕"))

        cache, state = self.read_phase("pending_resolved", cache)
        resolved = cache.result("inventory", state, "", 0, 10)
        self.assertEqual(resolved["status"], "ready")
        self.assertNotIn("pending_items", resolved["info"])
        self.assertEqual(resolved["entries"][0]["equip_slot"], "INVTYPE_WRIST")

    def test_live_gcd_compaction_and_secret_mod_rate(self):
        cache, state = self.read_phase("fixes_herb")
        self.assertEqual(state["cooldowns"]["gcd"], {"duration": 1.5, "mod_rate": 1, "remaining": 1.1})
        groups = state["cooldowns"]["groups"]
        self.assertEqual(len(groups), 1)
        self.assertEqual(groups[0]["ids"], [1002])
        self.assertEqual(groups[0]["status"], "active")
        self.assertNotIn("remaining", groups[0])
        self.assertNotIn("mod_rate", groups[0])

        spells_res = cache.result("spells", state, "", 0, 10)
        self.assertEqual(spells_res["gcd"], {"duration": 1.5, "mod_rate": 1, "remaining": 1.1})
        by_id = {row["id"]: row for row in spells_res["entries"]}
        self.assertEqual(by_id[1001]["rank"], "火焰")
        self.assertNotIn("rank", by_id[1002])
        self.assertEqual(by_id[1001]["cooldown"], {"status": "ready"})
        self.assertEqual(by_id[1003]["cooldown"], {"status": "ready"})
        self.assertEqual(by_id[1002]["cooldown"], {"status": "active", "duration": 7})

    def test_reagent_names_arriving_after_close_reach_every_cached_recipe(self):
        sampled_at = self.phases["late_reagents_open"][0]["catalog"]["manifest"]["professions"][6]
        cache, state = self.read_phase("late_reagents_closed")
        result = cache.result("professions", state, "宁神花", 0, 10)
        self.assertEqual((result["status"], result["matched"]), ("ready", 2))
        self.assertNotIn("pending_items", result["info"])
        book = result["info"]["professions"][0]
        self.assertFalse(book["window_open"])
        self.assertEqual(book["recipes_observed_at"], sampled_at)
        for row in result["entries"]:
            self.assertEqual([(opt["name"], opt["carried_at_scan"]) for opt in row["reagents"][0]["options"]],
                             [("银叶草", 10), ("宁神花", 10)])

    def test_collections_and_professions_fixes(self):
        cache, state = self.read_phase("fixes_herb")
        inv = cache.result("inventory", state, "", 0, 10)
        self.assertEqual(inv["info"]["free_slots"], 3)
        self.assertEqual([b["bag"] for b in inv["info"]["bags"]], [-2, 0, 1, 4])
        inv_by_id = {row["id"]: row for row in inv["entries"]}
        self.assertNotIn("equip_slot", inv_by_id[201])
        self.assertNotIn("item_string", inv_by_id[201])
        self.assertNotIn("stats", inv_by_id[201])
        self.assertEqual(inv_by_id[202]["equip_slot"], "INVTYPE_TRINKET")
        self.assertEqual(inv_by_id[202]["item_string"], "item:202:0:44")
        self.assertNotIn("stats", inv_by_id[202])

        equip_by_id = {row["id"]: row for row in cache.result("equipment", state, "", 0, 10)["entries"]}
        self.assertEqual(equip_by_id[900]["item_string"], "item:900:0:44")
        self.assertEqual(equip_by_id[900]["stats"], {"ITEM_MOD_INTELLECT_SHORT": 4})
        self.assertEqual(equip_by_id[901]["item_string"], "item:901:0:44")
        self.assertNotIn("stats", equip_by_id[901])

        quests = cache.result("quests", state, "", 0, 10)
        self.assertEqual(quests["status"], "partial")
        self.assertTrue(quests["info"]["expand_quest_headers"])
        quest11, = quests["entries"]
        self.assertEqual((quest11["id"], quest11["level"], quest11["zone"]), (11, 44, "荒芜之地"))

        herb = cache.result("professions", state, "", 0, 10)
        self.assertEqual(herb["status"], "ready")
        self.assertEqual(herb["info"]["unvisited"], [])
        self.assertEqual([p["id"] for p in herb["info"]["professions"]], [171, 182])

        cache, state = self.read_phase("fixes_mining", cache)
        mining = cache.result("professions", state, "", 0, 10)
        self.assertEqual(mining["status"], "partial")
        self.assertEqual(mining["info"]["unvisited"], ["采矿"])
        self.assertEqual([p["id"] for p in mining["info"]["professions"]], [171, 186])

    def test_catalog_search_and_sync_state(self):
        cache, state = self.read_phase("fixes_herb")
        self.assertEqual(cache.result("equipment", state, "44", 0, 10)["entries"], [])
        self.assertEqual(cache.result("equipment", state, "item", 0, 10)["entries"], [])
        self.assertEqual(cache.result("inventory", state, "44", 0, 10)["entries"], [])
        self.assertEqual(cache.result("inventory", state, "item", 0, 10)["entries"], [])
        self.assertFalse(_matches({"id": 900, "name": "法杖", "item_string": "item:900:0:44"}, "44"))
        self.assertFalse(_matches({"id": 900, "name": "法杖", "item_string": "item:900:0:44"}, "item"))
        self.assertTrue(_matches({"id": 900, "name": "法杖", "item_string": "item:900:0:44"}, "900"))

        all_inv = cache.result("inventory", state, "", 0, 10)
        ws_inv = cache.result("inventory", state, "   ", 0, 10)
        self.assertEqual(ws_inv["matched"], all_inv["total"])
        self.assertEqual(ws_inv["entries"], all_inv["entries"])

        sync = CatalogCache()
        self.assertFalse(sync.is_synced())
        sync.observe(self.phases["startup"][0]["catalog"])
        self.assertFalse(sync.is_synced())
        sync.observe(self.phases["field"][0]["catalog"])
        self.assertFalse(sync.is_synced())
        sync, field_state = self.read_phase("field", sync)
        self.assertTrue(sync.is_synced())
        sync.observe(self.phases["changing"][0]["catalog"])
        self.assertFalse(sync.is_synced())
        sync, after_state = self.read_phase("after", sync)
        self.assertTrue(sync.is_synced())

        unavail_dir = {"session": after_state["catalog"]["session"],
                       "manifest": {**after_state["catalog"]["manifest"],
                                    "professions": {"status": "unavailable", "revision": 99, "parts": 0, "reason": "err"}}}
        sync.observe(unavail_dir)
        self.assertTrue(sync.is_synced())

    def test_world_chat_collection_filtering_and_throttle(self):
        cache, state = self.read_phase("world_chat_first")
        chat1 = cache.result("world_chat", state, "", 0, 10)
        self.assertEqual(chat1["status"], "ready")
        self.assertEqual(chat1["info"]["channel"], "大脚世界频道")
        self.assertEqual(chat1["total"], 1)
        self.assertEqual(chat1["entries"][0]["sender"], "张三")
        self.assertEqual(chat1["entries"][0]["text"], "[自然的拥抱] 黑石深渊来1奶")

        # Simulate a newer world_chat revision announced before its pages arrive.
        next_state = self.phases["world_chat_second"][0]
        cache.observe(next_state["catalog"])
        syncing = cache.result("world_chat", next_state, "", 0, 10)
        self.assertEqual(syncing["status"], "synchronizing")
        stale = cache.result("world_chat", next_state, "", 0, 10, allow_stale=True)
        self.assertEqual(stale["status"], "ready")
        self.assertTrue(stale["stale"])
        self.assertEqual(stale["revision"], chat1["revision"])
        self.assertEqual(stale["updating_revision"], next_state["catalog"]["manifest"]["world_chat"][0])
        self.assertEqual(stale["entries"], chat1["entries"])

        cache, state = self.read_phase("world_chat_second", cache)
        chat2 = cache.result("world_chat", state, "", 0, 10)
        self.assertEqual(chat2["total"], 2)
        self.assertEqual([e["sender"] for e in chat2["entries"]], ["张三", "李四"])
        self.assertTrue(chat2["entries"][0]["text"].startswith("黑石深渊竞技场来DPS"))
        self.assertLessEqual(len(chat2["entries"][0]["text"].encode("utf-8")), 120)
        self.assertEqual(cache.result("world_chat", state, "玛拉顿", 0, 10)["matched"], 1)
        self.assertEqual(cache.result("world_chat", state, "黑石深渊", 0, 10)["matched"], 1)

        # Popping buffered world_chat docs returns completed revisions and clears the buffer.
        pending = cache.pop_pending_world_chat()
        self.assertEqual(len(pending), 2)
        self.assertEqual(cache.pop_pending_world_chat(), [])
        self.assertFalse(hasattr(cache, "has_stale"))

        # Hardened cleanChatText preserves non-color |cn text, strips control chars, and trims after UTF-8 cleanup.
        cache, state = self.read_phase("world_chat_hardened", cache)
        hardened = cache.result("world_chat", state, "", 0, 10)
        self.assertEqual(hardened["entries"][0]["sender"], "王五")
        self.assertEqual(hardened["entries"][0]["text"], "|cn not a color: 保留文本")
        self.assertEqual(len(cache.pop_pending_world_chat()), 1)

        # Direct on_world_chat callback still works without buffering in pending queue.
        received = []
        cb_cache = CatalogCache(on_world_chat=received.append)
        self.read_phase("world_chat_hardened", cb_cache)
        self.assertEqual(len(received), 1)
        self.assertEqual(received[0]["entries"][0]["sender"], "王五")
        self.assertEqual(cb_cache.pop_pending_world_chat(), [])
