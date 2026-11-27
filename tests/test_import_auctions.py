import io
import os
import sqlite3
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

from tools.import_auctions import (
    extract_quality,
    import_saved_variables_file,
    main,
    normalize_market,
    normalize_variant_key,
    open_database,
    parse_saved_variables,
    resolve_inputs,
)


SAMPLE_LUA = r'''
-- WoW SavedVariables sample
AuctionScanForeverDB = {
    ["version"] = 1,
    ["lastRequestAt"] = 1795788416,
    ["latestKey"] = "mode/5/14/Horde/1458",
    ["offerColumns"] = "quantity,minBidCopper,bidCopper,buyoutCopper",
    ["snapshots"] = {
        ["mode/5/14/Horde/1458"] = {
            ["region"] = 5,
            ["gameModeID"] = 14,
            ["playerFaction"] = "Horde",
            ["mapID"] = 1458,
            ["zone"] = "幽暗城",
            ["scannedAt"] = 1795786700,
            ["listings"] = 11,
            ["quantity"] = 57,
            ["unlinkedListings"] = 5,
            ["baseLinkedListings"] = 0,
            ["items"] = {
                -- Plain commodity split across linked + unlinked entries
                ["item:13464::::::::49:1489:::::::::"] = {
                    ["itemID"] = 13464,
                    ["name"] = "黄金参",
                    ["listings"] = 3,
                    ["quantity"] = 41,
                    ["minUnitBuyoutCopper"] = 1000,
                    ["offers"] = {
                        ["1,900,0,1000"] = 1,
                        ["20,38000,0,40000"] = 2,
                    },
                },
                [13464] = {
                    ["itemID"] = 13464,
                    ["listings"] = 1,
                    ["quantity"] = 10,
                    ["minUnitBuyoutCopper"] = 1500,
                    ["offers"] = {
                        ["10,14000,0,15000"] = 1,
                    },
                },
                -- Random-suffix gear (bonus 12756) + scanner level 49
                ["item:14320::::::::49:1489::1:1:12756:1:28:5241:::::"] = {
                    ["itemID"] = 14320,
                    ["name"] = "奥法惩戒之光辉护腕",
                    ["listings"] = 2,
                    ["quantity"] = 2,
                    ["minUnitBuyoutCopper"] = 50000,
                    ["offers"] = {
                        ["1,40000,45000,50000"] = 1,
                        ["1,25000,0,0"] = 1,
                    },
                },
                -- Same gear variant scanned with another uniqueID (should merge)
                ["item:14320:::::::777:49:1489::1:1:12756:1:28:5241:::::"] = {
                    ["itemID"] = 14320,
                    ["name"] = "奥法惩戒之光辉护腕",
                    ["listings"] = 1,
                    ["quantity"] = 1,
                    ["minUnitBuyoutCopper"] = 60000,
                    ["offers"] = {
                        ["1,50000,0,60000"] = 1,
                    },
                },
                -- Unlinked item (before /ahscan links)
                [10111] = {
                    ["itemID"] = 10111,
                    ["listings"] = 4,
                    ["quantity"] = 4,
                    ["minUnitBuyoutCopper"] = 14000,
                    ["offers"] = {
                        ["1,10000,0,14000"] = 1,
                        ["1,10000,0,14500"] = 1,
                        ["1,50000,0,54000"] = 2,
                    },
                },
            },
        },
    },
}
'''


class AuctionImportTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.base = Path(self.tmp.name)
        self.db_path = self.base / "auction.sqlite3"

    def test_lua_parser_handles_escapes_comments_mixed_keys_and_rejects_inf(self):
        lua = r'''
        -- leading comment
        TestDB = {
            --[[ block comment ]]
            ["escaped"] = "a\"b\\c\n\065",
            [10] = 123.5,
            plain = true,
            neg = -42,
            arr = { "x", "y", },
        }
        '''
        parsed = parse_saved_variables(lua)["TestDB"]
        self.assertEqual(parsed["escaped"], 'a"b\\c\nA')
        self.assertEqual(parsed[10], 123.5)
        self.assertIs(parsed["plain"], True)
        self.assertEqual(parsed["neg"], -42)
        self.assertEqual(parsed["arr"], {1: "x", 2: "y"})

        with self.assertRaisesRegex(ValueError, "Non-finite"):
            parse_saved_variables("TestDB = { x = 1e500 }")

    def test_variant_and_market_normalization(self):
        # Level 49 vs level 60 alt should produce identical variant_key.
        k49, linked = normalize_variant_key("item:14320::::::::49:1489::1:1:12756:1:28:5241:::::", 14320)
        k60, _ = normalize_variant_key("item:14320:::::::999:60:264::1:1:12756:1:28:5241:::::", 14320)
        self.assertEqual(linked, 1)
        self.assertEqual(k49, k60)
        self.assertNotIn("49", k49)
        self.assertNotIn("1489", k49)
        self.assertIn("12756", k49)

        plain, _ = normalize_variant_key("item:13464::::::::49:1489:::::::::", 13464)
        self.assertEqual(plain, "item:13464")

        unlinked, is_linked = normalize_variant_key(10111, 10111)
        self.assertEqual((unlinked, is_linked), ("unlinked:10111", 0))

        # Undercity and Orgrimmar share one Horde market; Booty Bay is Neutral.
        uc_market, uc_house = normalize_market(
            "mode/5/14/Horde/1458",
            {"region": 5, "gameModeID": 14, "playerFaction": "Horde", "mapID": 1458, "zone": "幽暗城"},
        )
        org_market, org_house = normalize_market(
            "mode/5/14/Horde/1454",
            {"region": 5, "gameModeID": 14, "playerFaction": "Horde", "mapID": 1454, "zone": "奥格瑞玛"},
        )
        bb_market, bb_house = normalize_market(
            "mode/5/14/Horde/1434",
            {"region": 5, "gameModeID": 14, "playerFaction": "Horde", "mapID": 1434, "zone": "藏宝海湾"},
        )
        self.assertEqual(uc_market, "mode:5:14:Horde")
        self.assertEqual(uc_market, org_market)
        self.assertEqual((uc_house, org_house), ("Horde", "Horde"))
        self.assertEqual((bb_market, bb_house), ("mode:5:14:Neutral", "Neutral"))

        self.assertEqual(extract_quality("|cnIQ2:|Hitem:10111::::::::49:1489:::::::::|h[天使光环]|h|r"), 2)
        self.assertEqual(extract_quality("|cffa335ee|Hitem:19019|h[风剑]|h|r"), 4)

    def test_import_commodity_table_fast_path_and_idempotent_enrichment(self):
        lua_file = self.base / "AuctionScanForever.lua"
        lua_file.write_text(SAMPLE_LUA, encoding="utf-8")

        conn = open_database(self.db_path)
        self.addCleanup(conn.close)

        res1 = import_saved_variables_file(conn, lua_file, now=1795787000)
        self.assertEqual(len(res1), 1)
        self.assertEqual(res1[0].action, "inserted")
        self.assertEqual(res1[0].distinct_items, 3)
        self.assertEqual(res1[0].distinct_variants, 4)  # 13464 linked + 13464 unlinked + merged 14320 + 10111

        # Commodity summary merges linked (1@1000 + 40@2000) + unlinked (10@1500) = 51 units!
        comm = conn.execute(
            "SELECT * FROM v_commodity_history WHERE item_id = 13464"
        ).fetchone()
        self.assertEqual(comm["item_name"], "黄金参")
        self.assertEqual(comm["linked_variants"], 1)
        self.assertEqual(comm["has_unlinked"], 1)
        self.assertEqual(comm["buyout_quantity"], 51)
        self.assertEqual(comm["min_unit_buyout"], 1000.0)
        self.assertEqual(comm["second_unit_buyout"], 1500.0)  # Captured from unlinked!
        self.assertEqual(comm["p10_unit_buyout"], 1500.0)  # 0.1 * 51 = 5.1 -> falls in 1500 tier (cum=11)
        self.assertEqual(comm["p25_unit_buyout"], 2000.0)  # 0.25 * 51 = 12.75 -> falls in 2000 tier
        self.assertEqual(comm["p50_unit_buyout"], 2000.0)
        self.assertEqual(comm["low_tier_quantity"], 1)
        self.assertEqual(comm["low_tier_cost_copper"], 1000)
        self.assertAlmostEqual(comm["p25_net_profit_pct"], 90.0)  # (2000*0.95 - 1000)/1000 = 90%

        # Check merged 14320: 1 buyout@50k, 1 buyout@60k, 1 bid-only@25k.
        bracer = conn.execute(
            "SELECT * FROM item_snapshots WHERE item_id = 14320"
        ).fetchone()
        self.assertEqual(bracer["listings"], 3)
        self.assertEqual(bracer["buyout_listings"], 2)
        self.assertEqual(bracer["bid_only_listings"], 1)
        self.assertEqual(bracer["min_unit_buyout"], 50000.0)
        self.assertEqual(bracer["second_unit_buyout"], 60000.0)
        self.assertEqual(bracer["min_unit_bid"], 25000.0)

        # Unchanged file hits the fast path immediately without reparsing.
        res_fast = import_saved_variables_file(conn, lua_file, now=1795787005)
        self.assertEqual(res_fast[0].action, "unchanged_file")

        # Touch mtime without changing contents: parses and reports skipped (not falsely enriched).
        st = lua_file.stat()
        os.utime(lua_file, ns=(st.st_atime_ns, st.st_mtime_ns + 2_000_000_000))
        res2 = import_saved_variables_file(conn, lua_file, now=1795787010)
        self.assertEqual(res2[0].action, "skipped")
        self.assertEqual(conn.execute("SELECT COUNT(*) FROM snapshots").fetchone()[0], 1)

        # Simulate /ahscan links enriching 10111 on the SAME scannedAt (without even changing baseLinkedListings).
        enriched_lua = SAMPLE_LUA.replace(
            '[10111] = {\n                    ["itemID"] = 10111,',
            '[10111] = {\n                    ["itemID"] = 10111,\n'
            '                    ["baseName"] = "天使光环",\n'
            '                    ["baseLink"] = "|cnIQ2:|Hitem:10111::::::::49:1489:::::::::|h[天使光环]|h|r",',
        )
        lua_file.write_text(enriched_lua, encoding="utf-8")
        res3 = import_saved_variables_file(conn, lua_file, now=1795787020)
        self.assertEqual(res3[0].action, "enriched")
        self.assertEqual(conn.execute("SELECT updated_at FROM snapshots").fetchone()[0], 1795787020)

        view_row = conn.execute(
            "SELECT item_name, quality, min_gold, second_gold, second_spread_pct "
            "FROM v_item_history WHERE item_id = 10111"
        ).fetchone()
        self.assertEqual(view_row["item_name"], "天使光环")
        self.assertEqual(view_row["quality"], 2)
        self.assertAlmostEqual(view_row["min_gold"], 1.4)
        self.assertAlmostEqual(view_row["second_gold"], 1.45)

        # Next scan from Orgrimmar stitches cleanly under the same market_key across level-up.
        org_lua = (
            enriched_lua.replace("mode/5/14/Horde/1458", "mode/5/14/Horde/1454")
            .replace('["mapID"] = 1458,', '["mapID"] = 1454,')
            .replace('["zone"] = "幽暗城",', '["zone"] = "奥格瑞玛",')
            .replace("1795786700", "1795790300")
            .replace("49:1489", "50:1489")
        )
        lua_file.write_text(org_lua, encoding="utf-8")
        res4 = import_saved_variables_file(conn, lua_file, now=1795790400)
        self.assertEqual(res4[0].action, "inserted")

        history = conn.execute(
            "SELECT scanned_at, zone FROM v_item_history "
            "WHERE market_key = 'mode:5:14:Horde' AND item_id = 14320 ORDER BY scanned_at"
        ).fetchall()
        self.assertEqual([(r["scanned_at"], r["zone"]) for r in history], [(1795786700, "幽暗城"), (1795790300, "奥格瑞玛")])
        self.assertEqual(
            conn.execute("SELECT COUNT(DISTINCT variant_key) FROM item_snapshots WHERE item_id = 14320").fetchone()[0],
            1,
        )

    def test_no_offers_then_backfill_force_and_input_dedup(self):
        client = self.base / "_forever_"
        sv = client / "WTF" / "Account" / "12345#1" / "SavedVariables" / "AuctionScanForever.lua"
        sv.parent.mkdir(parents=True)
        sv.write_text(SAMPLE_LUA, encoding="utf-8")

        # Duplicate overlapping inputs deduplicate cleanly.
        self.assertEqual(len(resolve_inputs([sv, sv.parent, client], client)), 1)

        out = io.StringIO()
        with redirect_stdout(out):
            code = main(["--client-dir", str(client), "--db", str(self.db_path), "--no-offers"])
        self.assertEqual(code, 0)
        self.assertIn("新增", out.getvalue())

        conn = sqlite3.connect(self.db_path)
        self.addCleanup(conn.close)
        self.assertEqual(conn.execute("SELECT COUNT(*) FROM offer_snapshots").fetchone()[0], 0)
        self.assertEqual(conn.execute("SELECT has_offers FROM snapshots").fetchone()[0], 0)
        self.assertEqual(conn.execute("SELECT COUNT(*) FROM item_id_snapshots").fetchone()[0], 3)

        # Running again without --no-offers must NOT hit unchanged_file fast path; it backfills offers!
        out2 = io.StringIO()
        with redirect_stdout(out2):
            code2 = main(["--client-dir", str(client), "--db", str(self.db_path)])
        self.assertEqual(code2, 0)
        self.assertIn("补链更新", out2.getvalue())
        self.assertGreater(conn.execute("SELECT COUNT(*) FROM offer_snapshots").fetchone()[0], 0)
        self.assertEqual(conn.execute("SELECT has_offers FROM snapshots").fetchone()[0], 1)

        # Running a third time with identical file hits fast path.
        out3 = io.StringIO()
        with redirect_stdout(out3):
            code3 = main(["--client-dir", str(client), "--db", str(self.db_path)])
        self.assertEqual(code3, 0)
        self.assertIn("文件未变更跳过", out3.getvalue())

        # Running with --force replaces cleanly without duplicating snapshots.
        out4 = io.StringIO()
        with redirect_stdout(out4):
            code4 = main(["--client-dir", str(client), "--db", str(self.db_path), "--force"])
        self.assertEqual(code4, 0)
        self.assertIn("覆盖重建", out4.getvalue())
        self.assertEqual(conn.execute("SELECT COUNT(*) FROM snapshots").fetchone()[0], 1)

    def test_bool_fields_and_malformed_snapshots_are_safely_rejected(self):
        bad_lua = '''
        AuctionScanForeverDB = {
            ["version"] = 1,
            ["snapshots"] = {
                ["bad_bool_ts"] = { ["scannedAt"] = true, ["items"] = {} },
                ["valid"] = {
                    ["region"] = true,
                    ["gameModeID"] = 14,
                    ["playerFaction"] = "Horde",
                    ["mapID"] = 1458,
                    ["scannedAt"] = 1795786700,
                    ["items"] = {
                        [1] = { ["itemID"] = true, ["offers"] = { ["1,1,0,10"] = true } },
                        ["item:2::::::::49:1489:::::::::"] = {
                            ["itemID"] = 2,
                            ["name"] = "测试物",
                            ["offers"] = { ["3,0,0,10"] = 1, ["6,0,0,20"] = 1, ["1,0,0,5"] = 1 },
                        },
                    },
                },
            },
        }
        '''
        lua_file = self.base / "bad.lua"
        lua_file.write_text(bad_lua, encoding="utf-8")
        conn = open_database(self.db_path)
        self.addCleanup(conn.close)

        warnings: list[str] = []
        results = import_saved_variables_file(conn, lua_file, now=1795787000, warnings=warnings)
        self.assertEqual(len(warnings), 1)
        self.assertEqual(len(results), 1)
        self.assertEqual(results[0].distinct_items, 1)
        # 10/3 == 20/6 -> rounded to 3.3333, so second_unit_buyout is 5.0 (NOT a bogus 3.3333 duplicate tier!)
        row = conn.execute("SELECT min_unit_buyout, second_unit_buyout FROM item_id_snapshots WHERE item_id = 2").fetchone()
        self.assertAlmostEqual(row["min_unit_buyout"], 3.3333, places=4)
        self.assertEqual(row["second_unit_buyout"], 5.0)


if __name__ == "__main__":
    unittest.main()
