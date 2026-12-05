import io
import os
import sqlite3
import stat
import subprocess
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path

from tools.auction_prices import (
    LUA_CHUNK_SIZE,
    LUA_SINGLE_TABLE_LIMIT,
    PriceEntry,
    export_price_data,
    format_copper,
    main as prices_main,
    open_readonly_db,
    query_item_trends,
    render_price_data_lua,
)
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


class AuctionPricesTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.base = Path(self.tmp.name)
        self.db_path = self.base / "auction_history.sqlite3"
        self._seed_multi_snapshot_db()

    def _seed_multi_snapshot_db(self):
        # Build 4 snapshots:
        #   Day 0 (old, outside 7-day window): 1795000000
        #   Day 10: 1795864000 (golden sansam min=1000, qty=51)
        #   Day 12: 1796036800 (golden sansam min=1400, qty=30)
        #   Day 14: 1796209600 (golden sansam min=1200, qty=40; bid-only item 99999)
        def make_sv(ts: int, sansam_unit: int, sansam_qty: int, bracer_buyout: int, include_bid_only: bool = False) -> str:
            bid_only_block = ""
            if include_bid_only:
                bid_only_block = """
                ["item:99999"] = {
                    ["itemID"] = 99999,
                    ["name"] = "纯竞价测试物",
                    ["listings"] = 1,
                    ["quantity"] = 1,
                    ["offers"] = { ["1,5000,5000,0"] = 1 },
                },
                """
            return f"""
AuctionScanForeverDB = {{
    ["version"] = 1,
    ["latestKey"] = "mode/5/14/Horde/1458",
    ["snapshots"] = {{
        ["mode/5/14/Horde/1458"] = {{
            ["region"] = 5,
            ["gameModeID"] = 14,
            ["playerFaction"] = "Horde",
            ["mapID"] = 1458,
            ["zone"] = "幽暗城",
            ["scannedAt"] = {ts},
            ["items"] = {{
                ["item:13464::::::::49:1489:::::::::"] = {{
                    ["itemID"] = 13464,
                    ["name"] = "黄金参",
                    ["listings"] = 3,
                    ["quantity"] = {sansam_qty},
                    ["minUnitBuyoutCopper"] = {sansam_unit},
                    ["offers"] = {{
                        ["1,{sansam_unit},0,{sansam_unit}"] = 1,
                        ["{sansam_qty - 1},{sansam_unit * (sansam_qty - 1)},0,{(sansam_unit + 200) * (sansam_qty - 1)}"] = 2,
                    }},
                }},
                ["item:14320::::::::49:1489::1:1:12756:1:28:5241:::::"] = {{
                    ["itemID"] = 14320,
                    ["name"] = "奥法惩戒之光辉护腕",
                    ["listings"] = 2,
                    ["quantity"] = 2,
                    ["minUnitBuyoutCopper"] = {bracer_buyout},
                    ["offers"] = {{
                        ["1,{bracer_buyout - 5000},0,{bracer_buyout}"] = 2,
                    }},
                }},
                {bid_only_block}
            }},
        }},
    }},
}}
"""

        conn = open_database(self.db_path)
        try:
            snapshots = [
                ("s0.lua", 1795000000, 99999, 10, 80000, False),  # 14 days older than latest -> excluded from 7d
                ("s1.lua", 1795864000, 1000, 51, 50000, False),
                ("s2.lua", 1796036800, 1400, 30, 55000, False),
                ("s3.lua", 1796209600, 1200, 40, 60000, True),
            ]
            for filename, ts, unit, qty, bracer, bid_only in snapshots:
                f = self.base / filename
                f.write_text(make_sv(ts, unit, qty, bracer, bid_only), encoding="utf-8")
                import_saved_variables_file(conn, f, now=ts + 60)
        finally:
            conn.close()

    def test_format_copper(self):
        self.assertEqual(format_copper(None), "-")
        self.assertEqual(format_copper(0), "0铜")
        self.assertEqual(format_copper(56), "56铜")
        self.assertEqual(format_copper(3400), "34银")
        self.assertEqual(format_copper(3456), "34银56铜")
        self.assertEqual(format_copper(120000), "12金")
        self.assertEqual(format_copper(120056), "12金0银56铜")
        self.assertEqual(format_copper(123456), "12金34银56铜")

    def test_export_generates_valid_lua51_price_table_within_window(self):
        out_lua = self.base / "PriceData.lua"
        buf = io.StringIO()
        with redirect_stdout(buf):
            code = prices_main(
                ["export", "--db", str(self.db_path), "--out", str(out_lua), "--days", "7"]
            )
        self.assertEqual(code, 0)
        self.assertTrue(out_lua.is_file())
        self.assertIn("2 种物品 / 3 份快照", buf.getvalue())

        # Load generated PriceData.lua with real lua5.1 and verify exact values!
        lua_check = """
local path = arg[1]
local chunk = assert(loadfile(path))
local addon = {}
chunk("AuctionScanForever", addon)
assert(addon.PriceHistoryMeta.version == 1)
assert(addon.PriceHistoryMeta.days == 7)
assert(addon.PriceHistoryMeta.snapshots == 3)
assert(addon.PriceHistoryMeta.items == 2)
assert(addon.PriceHistoryMeta.latestScannedAt == 1796209600)

-- Item 13464: window prices [1000, 1400, 1200] -> latest=1200, median=1200, qty=40, samples=3
local h = assert(addon.PriceHistory[13464])
assert(h[1] == 1200 and h[2] == 1200 and h[3] == 40 and h[4] == 3)

-- Item 14320: window prices [50000, 55000, 60000] -> latest=60000, median=55000, qty=2, samples=3
local b = assert(addon.PriceHistory[14320])
assert(b[1] == 60000 and b[2] == 55000 and b[3] == 2 and b[4] == 3)

-- Bid-only item 99999 must not appear in buyout history
assert(addon.PriceHistory[99999] == nil)
print("LUA51_OK")
"""
        check_lua = self.base / "verify_price_data.lua"
        check_lua.write_text(lua_check, encoding="utf-8")
        proc = subprocess.run(
            ["lua5.1", str(check_lua), str(out_lua)],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(proc.returncode, 0, msg=f"lua5.1 failed: {proc.stderr}\n{proc.stdout}")
        self.assertIn("LUA51_OK", proc.stdout)

        # Direct API call with 30-day window includes all 4 snapshots (median of [99999, 1000, 1400, 1200] = 1300)
        out_30 = self.base / "PriceData30.lua"
        res30 = export_price_data(self.db_path, out_30, days=30)
        self.assertEqual(res30.snapshot_count, 4)
        self.assertEqual(res30.item_count, 2)
        text30 = out_30.read_text(encoding="utf-8")
        self.assertIn("[13464]={1200,1300,40,4},", text30)

    def test_query_by_chinese_substring_and_item_id_with_days_and_limit(self):
        # Query by Chinese name substring (30-day window includes all 4 snapshots)
        out_cn = io.StringIO()
        with redirect_stdout(out_cn):
            code = prices_main(
                ["query", "黄金参", "--db", str(self.db_path), "--days", "30", "--limit", "5"]
            )
        self.assertEqual(code, 0)
        text_cn = out_cn.getvalue()
        self.assertIn("[13464] 黄金参", text_cn)
        self.assertIn("近30天 4 次快照", text_cn)
        self.assertIn("12银", text_cn)
        self.assertIn("10银", text_cn)
        self.assertIn("14银", text_cn)

        # Query by numeric item_id with 7-day window (only 3 snapshots)
        out_id = io.StringIO()
        with redirect_stdout(out_id):
            code_id = prices_main(
                ["query", "14320", "--db", str(self.db_path), "--days", "7"]
            )
        self.assertEqual(code_id, 0)
        text_id = out_id.getvalue()
        self.assertIn("[14320]", text_id)
        self.assertIn("近7天 3 次快照", text_id)
        self.assertIn("5金", text_id)
        self.assertIn("5金50银", text_id)
        self.assertIn("6金", text_id)

        # Query non-existent item exits cleanly
        out_miss = io.StringIO()
        with redirect_stdout(out_miss):
            code_miss = prices_main(["query", "不存在的物品名", "--db", str(self.db_path)])
        self.assertEqual(code_miss, 0)
        self.assertIn("未找到匹配", out_miss.getvalue())

        # Query via Python API respects limit
        conn = open_readonly_db(self.db_path)
        self.addCleanup(conn.close)
        trends = query_item_trends(conn, "护腕", days=7, limit=1)
        self.assertEqual(len(trends), 1)
        self.assertEqual(trends[0].item_id, 14320)
        self.assertEqual(len(trends[0].points), 3)

        # Missing DB returns non-zero exit code
        err_buf = io.StringIO()
        with redirect_stderr(err_buf):
            code_err = prices_main(["export", "--db", str(self.base / "missing.sqlite3")])
        self.assertEqual(code_err, 1)

    def test_import_auctions_export_prices_flag(self):
        sv_file = self.base / "AuctionScanForever.lua"
        sv_file.write_text(SAMPLE_LUA, encoding="utf-8")
        db_file = self.base / "with_export.sqlite3"
        out_lua = self.base / "ExportedPriceData.lua"

        buf = io.StringIO()
        with redirect_stdout(buf):
            code = main(
                [
                    "--input",
                    str(sv_file),
                    "--db",
                    str(db_file),
                    "--export-prices",
                    "--prices-out",
                    str(out_lua),
                    "--prices-days",
                    "7",
                ]
            )
        self.assertEqual(code, 0)
        self.assertIn("已导出价格表", buf.getvalue())
        self.assertTrue(out_lua.is_file())
        content = out_lua.read_text(encoding="utf-8")
        self.assertIn("[13464]={1000,1000,51,1},", content)
        self.assertIn("[10111]={14000,14000,4,1},", content)

    def test_render_price_data_lua_multi_chunk_above_30000_compiles_and_loads_in_lua51(self):
        # Generate head (20,000) + 2 IIFE chunks (10,000 + 50) = 30,050 items
        total_items = LUA_SINGLE_TABLE_LIMIT + LUA_CHUNK_SIZE + 50
        entries = [
            PriceEntry(item_id=i, latest_min=100 + i, median_min=200 + i, qty=i % 20, samples=3)
            for i in range(1, total_items + 1)
        ]
        meta = {
            "days": 7,
            "snapshots": 3,
            "latest_scanned_at": 1796209600,
            "latest_scanned_at_local": "2026-12-05T12:00:00+08:00",
            "market": "mode:5:14:Horde",
        }
        lua_text = render_price_data_lua(entries, meta, generated_at=1796209700)
        self.assertGreaterEqual(lua_text.count("end)(addon.PriceHistory);"), 2)

        big_lua = self.base / "BigPriceData.lua"
        big_lua.write_text(lua_text, encoding="utf-8")

        # 1. Verify luac5.1 syntax compilation passes cleanly
        compile_proc = subprocess.run(
            ["luac5.1", "-p", str(big_lua)],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(compile_proc.returncode, 0, msg=f"luac5.1 failed: {compile_proc.stderr}")

        # 2. Verify lua5.1 executes cleanly and populates all 30,050 items across chunks
        verify_script = self.base / "verify_big.lua"
        verify_script.write_text(
            f"""
local path = arg[1]
local chunk = assert(loadfile(path))
local addon = {{}}
chunk("AuctionScanForever", addon)
assert(addon.PriceHistoryMeta.items == {total_items})
local count = 0
for _ in pairs(addon.PriceHistory) do count = count + 1 end
assert(count == {total_items}, "expected {total_items}, got " .. tostring(count))
for _, id in ipairs({{1, {LUA_SINGLE_TABLE_LIMIT}, {LUA_SINGLE_TABLE_LIMIT + 1}, {LUA_SINGLE_TABLE_LIMIT + LUA_CHUNK_SIZE}, {LUA_SINGLE_TABLE_LIMIT + LUA_CHUNK_SIZE + 1}, {total_items}}}) do
    local t = assert(addon.PriceHistory[id], "missing item " .. tostring(id))
    assert(t[1] == 100 + id and t[2] == 200 + id and t[4] == 3)
end
print("BIG_LUA51_OK")
""",
            encoding="utf-8",
        )
        run_proc = subprocess.run(
            ["lua5.1", str(verify_script), str(big_lua)],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(run_proc.returncode, 0, msg=f"lua5.1 failed: {run_proc.stderr}\n{run_proc.stdout}")
        self.assertIn("BIG_LUA51_OK", run_proc.stdout)

    def test_export_price_data_permissions_default_preserve_and_repair_0600(self):
        out_lua = self.base / "PermPriceData.lua"
        export_price_data(self.db_path, out_lua, days=7)
        self.assertEqual(stat.S_IMODE(out_lua.stat().st_mode), 0o644)

        # Preserve non-0600 existing mode (e.g. 0664)
        os.chmod(out_lua, 0o664)
        export_price_data(self.db_path, out_lua, days=7)
        self.assertEqual(stat.S_IMODE(out_lua.stat().st_mode), 0o664)

        # Repair previously clobbered 0600 mode back to 0644
        os.chmod(out_lua, 0o600)
        export_price_data(self.db_path, out_lua, days=7)
        self.assertEqual(stat.S_IMODE(out_lua.stat().st_mode), 0o644)

    def test_multi_market_export_smart_default_and_import_prices_market_option(self):
        def make_market_sv(
            snap_key: str,
            faction: str,
            map_id: int,
            zone: str,
            ts: int,
            price: int,
            *,
            include_mode: bool = True,
        ) -> str:
            mode_line = '["gameModeID"] = 14,' if include_mode else ""
            return f"""
AuctionScanForeverDB = {{
    ["version"] = 1,
    ["latestKey"] = "{snap_key}",
    ["snapshots"] = {{
        ["{snap_key}"] = {{
            ["region"] = 5,
            {mode_line}
            ["playerFaction"] = "{faction}",
            ["mapID"] = {map_id},
            ["zone"] = "{zone}",
            ["scannedAt"] = {ts},
            ["items"] = {{
                ["item:2589"] = {{
                    ["itemID"] = 2589,
                    ["name"] = "亚麻布",
                    ["listings"] = 1,
                    ["quantity"] = 10,
                    ["minUnitBuyoutCopper"] = {price},
                    ["offers"] = {{ ["10,{price * 10},0,{price * 10}"] = 1 }},
                }},
            }},
        }},
    }},
}}
"""

        multi_db = self.base / "multi_market.sqlite3"
        conn = open_database(multi_db)
        try:
            fixtures = [
                ("horde.lua", "mode/5/14/Horde/1458", "Horde", 1458, "幽暗城", 1796000000, 1000, True),
                ("alliance.lua", "mode/5/14/Alliance/1453", "Alliance", 1453, "暴风城", 1796010000, 4000, True),
                ("neutral.lua", "mode/5/14/Horde/1434", "Horde", 1434, "藏宝海湾", 1796020000, 9000, True),
                ("unassigned.lua", "unassigned/5//Horde/", "Horde", 1454, "奥格瑞玛", 1796030000, 7777, False),
            ]
            for fname, skey, fac, mid, zone, ts, price, inc_mode in fixtures:
                p = self.base / fname
                p.write_text(make_market_sv(skey, fac, mid, zone, ts, price, include_mode=inc_mode), encoding="utf-8")
                import_saved_variables_file(conn, p, now=ts + 10)
        finally:
            conn.close()

        # 1. Default market=None picks latest non-Neutral/non-unassigned market (Alliance = 4000), NOT blended "all"!
        out_default = self.base / "DefaultMarket.lua"
        res_default = export_price_data(multi_db, out_default, days=7)
        self.assertEqual(res_default.market, "mode:5:14:Alliance")
        self.assertEqual(res_default.snapshot_count, 1)
        self.assertIn("[2589]={4000,4000,10,1},", out_default.read_text(encoding="utf-8"))

        # 2. Explicit market="all" blends all 4 snapshots
        out_all = self.base / "AllMarkets.lua"
        res_all = export_price_data(multi_db, out_all, days=7, market="all")
        self.assertEqual(res_all.market, "all")
        self.assertEqual(res_all.snapshot_count, 4)

        # 3. Fallback when DB only has Neutral + unassigned snapshots picks latest snapshot's market
        only_neutral_db = self.base / "only_neutral.sqlite3"
        conn_n = open_database(only_neutral_db)
        try:
            import_saved_variables_file(conn_n, self.base / "neutral.lua", now=1796020010)
        finally:
            conn_n.close()
        out_neutral = self.base / "OnlyNeutral.lua"
        res_neutral = export_price_data(only_neutral_db, out_neutral, days=7)
        self.assertEqual(res_neutral.market, "mode:5:14:Neutral")
        self.assertIn("[2589]={9000,9000,10,1},", out_neutral.read_text(encoding="utf-8"))

        # 4. import_auctions.py --export-prices with a single-market file defaults to that market
        #    even when DB already has a newer Alliance snapshot!
        horde_new = self.base / "horde_new.lua"
        horde_new.write_text(
            make_market_sv("mode/5/14/Horde/1454", "Horde", 1454, "奥格瑞玛", 1796005000, 1200),
            encoding="utf-8",
        )
        out_imp_single = self.base / "ImpSingle.lua"
        with redirect_stdout(io.StringIO()):
            rc = main(
                [
                    "--input", str(horde_new),
                    "--db", str(multi_db),
                    "--export-prices",
                    "--prices-out", str(out_imp_single),
                    "--prices-days", "7",
                ]
            )
        self.assertEqual(rc, 0)
        txt_single = out_imp_single.read_text(encoding="utf-8")
        self.assertIn('market = "mode:5:14:Horde"', txt_single)
        self.assertIn("[2589]={1200,1100,10,2},", txt_single)  # Horde snapshots: 1000 & 1200 -> median 1100

        # 5. import_auctions.py --prices-market explicitly overrides market selection
        out_imp_override = self.base / "ImpOverride.lua"
        with redirect_stdout(io.StringIO()):
            rc2 = main(
                [
                    "--input", str(horde_new),
                    "--db", str(multi_db),
                    "--export-prices",
                    "--prices-out", str(out_imp_override),
                    "--prices-market", "mode:5:14:Alliance",
                ]
            )
        self.assertEqual(rc2, 0)
        txt_override = out_imp_override.read_text(encoding="utf-8")
        self.assertIn('market = "mode:5:14:Alliance"', txt_override)
        self.assertIn("[2589]={4000,4000,10,1},", txt_override)

        # 6. Multi-market single-file import delegates to auction_prices.py's smart default (skips Neutral)
        both_sv = self.base / "both_horde_neutral.lua"
        both_sv.write_text(
            """
AuctionScanForeverDB = {
    ["version"] = 1,
    ["latestKey"] = "mode/5/14/Horde/1434",
    ["snapshots"] = {
        ["mode/5/14/Horde/1458"] = {
            ["region"] = 5, ["gameModeID"] = 14, ["playerFaction"] = "Horde",
            ["mapID"] = 1458, ["zone"] = "幽暗城", ["scannedAt"] = 1796100000,
            ["items"] = {
                ["item:2589"] = { ["itemID"] = 2589, ["name"] = "亚麻布", ["listings"] = 1, ["quantity"] = 5, ["minUnitBuyoutCopper"] = 1500, ["offers"] = { ["5,7500,0,7500"] = 1 } },
            },
        },
        ["mode/5/14/Horde/1434"] = {
            ["region"] = 5, ["gameModeID"] = 14, ["playerFaction"] = "Horde",
            ["mapID"] = 1434, ["zone"] = "藏宝海湾", ["scannedAt"] = 1796110000,
            ["items"] = {
                ["item:2589"] = { ["itemID"] = 2589, ["name"] = "亚麻布", ["listings"] = 1, ["quantity"] = 5, ["minUnitBuyoutCopper"] = 8800, ["offers"] = { ["5,44000,0,44000"] = 1 } },
            },
        },
    },
}
""",
            encoding="utf-8",
        )
        both_db = self.base / "both_horde_neutral.sqlite3"
        out_both = self.base / "BothOut.lua"
        with redirect_stdout(io.StringIO()):
            rc3 = main(
                [
                    "--input", str(both_sv),
                    "--db", str(both_db),
                    "--export-prices",
                    "--prices-out", str(out_both),
                ]
            )
        self.assertEqual(rc3, 0)
        txt_both = out_both.read_text(encoding="utf-8")
        self.assertIn('market = "mode:5:14:Horde"', txt_both)
        self.assertIn("[2589]={1500,1500,5,1},", txt_both)

    def test_query_item_trends_non_ascii_digits_like_escaping_window_filter_and_suffix_dedup(self):
        q_db = self.base / "query_edge.sqlite3"
        conn = open_database(q_db)
        try:
            # Build 20+ random-suffix variants for item 2001 (sample_name won't match "之剑" if base_name is NULL
            # and sample_name was first inserted as a non-matching variant "普通长柄"), plus item 2002 matching "之剑".
            suffix_entries = [
                """
                ["item:2001::::::-1"] = {
                    ["itemID"] = 2001, ["name"] = "普通长柄",
                    ["listings"] = 1, ["quantity"] = 1, ["minUnitBuyoutCopper"] = 1000,
                    ["offers"] = { ["1,1000,0,1000"] = 1 },
                },
                """
            ]
            for sfx in range(2, 27):
                suffix_entries.append(
                    f"""
                ["item:2001::::::-{sfx}"] = {{
                    ["itemID"] = 2001, ["name"] = "词缀{sfx}之剑",
                    ["listings"] = 1, ["quantity"] = 1, ["minUnitBuyoutCopper"] = {1000 + sfx * 10},
                    ["offers"] = {{ ["1,{1000 + sfx * 10},0,{1000 + sfx * 10}"] = 1 }},
                }},
                    """
                )
            suffix_entries.append(
                """
                ["item:2002::::::-1"] = {
                    ["itemID"] = 2002, ["name"] = "另一柄普通武器",
                    ["listings"] = 1, ["quantity"] = 1, ["minUnitBuyoutCopper"] = 2000,
                    ["offers"] = { ["1,2000,0,2000"] = 1 },
                },
                ["item:2002::::::-2"] = {
                    ["itemID"] = 2002, ["name"] = "寒冰之剑",
                    ["listings"] = 1, ["quantity"] = 1, ["minUnitBuyoutCopper"] = 2500,
                    ["offers"] = { ["1,2500,0,2500"] = 1 },
                },
                ["item:3001"] = {
                    ["itemID"] = 3001, ["name"] = "100%纯棉_布\\\\卷",
                    ["listings"] = 1, ["quantity"] = 1, ["minUnitBuyoutCopper"] = 500,
                    ["offers"] = { ["1,500,0,500"] = 1 },
                },
                ["item:3002"] = {
                    ["itemID"] = 3002, ["name"] = "1000纯棉A布X卷",
                    ["listings"] = 1, ["quantity"] = 1, ["minUnitBuyoutCopper"] = 600,
                    ["offers"] = { ["1,600,0,600"] = 1 },
                },
                ["item:4002"] = {
                    ["itemID"] = 4002, ["name"] = "近期窗口药水",
                    ["listings"] = 1, ["quantity"] = 1, ["minUnitBuyoutCopper"] = 900,
                    ["offers"] = { ["1,900,0,900"] = 1 },
                },
                """
            )
            recent_sv = self.base / "q_recent.lua"
            recent_sv.write_text(
                f"""
AuctionScanForeverDB = {{
    ["version"] = 1,
    ["latestKey"] = "mode/5/14/Horde/1458",
    ["snapshots"] = {{
        ["mode/5/14/Horde/1458"] = {{
            ["region"] = 5, ["gameModeID"] = 14, ["playerFaction"] = "Horde",
            ["mapID"] = 1458, ["zone"] = "幽暗城", ["scannedAt"] = 1796200000,
            ["items"] = {{
                {"".join(suffix_entries)}
            }},
        }},
    }},
}}
""",
                encoding="utf-8",
            )
            # Old snapshot (60 days earlier) with an item matching "窗口药水" that must NOT starve limit=1 in 7-day window
            old_sv = self.base / "q_old.lua"
            old_sv.write_text(
                """
AuctionScanForeverDB = {
    ["version"] = 1,
    ["latestKey"] = "mode/5/14/Horde/1458",
    ["snapshots"] = {
        ["mode/5/14/Horde/1458"] = {
            ["region"] = 5, ["gameModeID"] = 14, ["playerFaction"] = "Horde",
            ["mapID"] = 1458, ["zone"] = "幽暗城", ["scannedAt"] = 1791000000,
            ["items"] = {
                ["item:4001"] = {
                    ["itemID"] = 4001, ["name"] = "窗口药水",
                    ["listings"] = 1, ["quantity"] = 1, ["minUnitBuyoutCopper"] = 300,
                    ["offers"] = { ["1,300,0,300"] = 1 },
                },
            },
        },
    },
}
""",
                encoding="utf-8",
            )
            import_saved_variables_file(conn, old_sv, now=1791000010)
            import_saved_variables_file(conn, recent_sv, now=1796200010)
        finally:
            conn.close()

        ro = open_readonly_db(q_db)
        self.addCleanup(ro.close)

        # 1. Non-ASCII Unicode digits ("²", "٣") must NOT crash with ValueError
        self.assertEqual(query_item_trends(ro, "²", days=30), [])
        self.assertEqual(query_item_trends(ro, "٣", days=30), [])

        # 2. LIKE escaping for '%', '_', and '\' matches ONLY literal characters
        self.assertEqual([t.item_id for t in query_item_trends(ro, "100%", days=30)], [3001])
        self.assertEqual([t.item_id for t in query_item_trends(ro, "_布", days=30)], [3001])
        self.assertEqual([t.item_id for t in query_item_trends(ro, "\\卷", days=30)], [3001])

        # 3. Candidate search respects --days window: old exact-name 4001 must NOT starve recent 4002 when limit=1
        in_window = query_item_trends(ro, "窗口药水", days=7, limit=1)
        self.assertEqual([t.item_id for t in in_window], [4002])
        self.assertEqual(len(in_window[0].points), 1)

        # 4. Multi-suffix deduplication BEFORE LIMIT: 25 suffixes of 2001 must NOT starve 2002 when limit=2!
        swords = query_item_trends(ro, "之剑", days=7, limit=2)
        self.assertEqual({t.item_id for t in swords}, {2001, 2002})


if __name__ == "__main__":
    unittest.main()
