"""Tests for deduplicated SQLite persistence and analytics of BigFoot World Channel messages."""
import asyncio
from contextlib import redirect_stderr
import io
import json
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "wow_mcp"))

from addon_state import LiveFrames
from catalog import CatalogCache
from mcp.server.mcpserver.exceptions import ToolError
import server
import world_chat_db
from world_chat_db import WorldChatStore


class WorldChatStoreTests(unittest.TestCase):
    def test_dedup_sliding_window_and_repeat_counts(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = WorldChatStore(Path(tmp) / "world_chat.sqlite3")
            base = int(time.time()) - 300

            # First batch with 2 messages
            store.ingest_doc({
                "info": {"channel": "大脚世界频道"},
                "entries": [
                    {"at": base + 10, "sender": "张三", "text": "黑石深渊来奶 4=1"},
                    {"at": base, "sender": "李四", "text": "出奥金cd"},
                ],
            })
            res = store.query()
            self.assertEqual(res["total_stored"], 2)
            self.assertEqual([e["sender"] for e in res["entries"]], ["张三", "李四"])
            self.assertEqual([e["seen_count"] for e in res["entries"]], [1, 1])

            # Overlapping sliding-window revision: exact same timestamps must NOT increment seen_count
            store.ingest_doc({
                "entries": [
                    {"at": base + 10, "sender": "张三", "text": "黑石深渊来奶 4=1"},
                    {"at": base, "sender": "李四", "text": "出奥金cd"},
                ],
            })
            res = store.query()
            self.assertEqual(res["total_stored"], 2)
            self.assertEqual([e["seen_count"] for e in res["entries"]], [1, 1])

            # Same sender repeats exact same shout later -> deduped into same row, seen_count=2
            # Same sender shouts different message -> distinct row
            recent = int(time.time()) - 15
            store.ingest_doc({
                "entries": [
                    {"at": recent - 5, "sender": "张三", "text": "黑石深渊来奶 4=1"},
                    {"at": recent, "sender": "张三", "text": "黑石深渊来T 3=2"},
                ],
            })
            res = store.query(query="黑石深渊")
            self.assertEqual(res["total_stored"], 3)
            self.assertEqual(res["matched"], 2)
            self.assertEqual(res["entries"][0]["text"], "黑石深渊来T 3=2")
            self.assertEqual(res["entries"][0]["seen_count"], 1)
            self.assertEqual(res["entries"][1]["text"], "黑石深渊来奶 4=1")
            self.assertEqual(res["entries"][1]["seen_count"], 2)
            self.assertEqual(res["entries"][1]["first_seen_at"], base + 10)
            self.assertEqual(res["entries"][1]["last_seen_at"], recent - 5)

            # Sender & time-window filters
            self.assertEqual(store.query(sender="李四")["matched"], 1)
            self.assertEqual(store.query(minutes=1)["matched"], 2)

    def test_different_days_are_kept_separate_and_like_escapes(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = WorldChatStore(Path(tmp) / "world_chat.sqlite3")
            day1 = 1796100000
            day2 = day1 + 86400
            store.ingest_entries([
                {"at": day1, "sender": "王五", "text": "100%出奥金_CD"},
                {"at": day2, "sender": "王五", "text": "100%出奥金_CD"},
            ])
            res = store.query(query="100%出奥金_")
            self.assertEqual(res["total_stored"], 2)
            self.assertEqual(res["matched"], 2)
            self.assertEqual(store.query(query="100X出奥金")["matched"], 0)

    def test_summary_dungeon_classification_counts_and_examples(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = WorldChatStore(Path(tmp) / "world_chat.sqlite3")
            empty = store.summary(minutes=60, top_n=10)
            self.assertEqual(empty["total_stored"], 0)
            self.assertEqual(empty["window_messages"], 0)
            self.assertEqual(empty["unique_senders"], 0)
            self.assertEqual(empty["category_counts"], {"lfg": 0, "trade": 0, "other": 0})
            self.assertEqual(empty["dungeons"], [])

            now = int(time.time())
            entries = [
                # 4 distinct 黑石深渊 shouts (3 unique senders) to test top examples cap=3
                {"at": now - 400, "sender": "甲", "text": "黑石深渊来奶 4=1"},
                {"at": now - 300, "sender": "乙", "text": "深渊跳火救公主来DPS"},
                {"at": now - 200, "sender": "丙", "text": "BRD全任务队来T"},
                {"at": now - 100, "sender": "甲", "text": "黑石深渊酒吧大帝路线来法系"},
                # 黑上 / 黑下 (must not cross-match 黑石深渊)
                {"at": now - 180, "sender": "丁", "text": "黑上全通G团，全部10G起，开门10G，来N =4"},
                {"at": now - 170, "sender": "戊", "text": "UBRS来T 9=1"},
                {"at": now - 160, "sender": "己", "text": "黑下牌子队 来远程dps 4=1"},
                {"at": now - 150, "sender": "庚", "text": "LBRS求组"},
                # 斯坦索姆 (STSM 血色区 must NOT match 沉没的神庙 or 血色修道院)
                {"at": now - 140, "sender": "辛", "text": "STSM 血色区来 DPS++++"},
                {"at": now - 130, "sender": "壬", "text": "斯坦索姆DK区来奶"},
                # 通灵学院 / 厄运之槌 / 神庙+周常 / 玛拉顿 / 祖尔 / 血色修道院
                {"at": now - 125, "sender": "癸", "text": "TL开组，来个法爷 4=1"},
                {"at": now - 120, "sender": "子", "text": "厄运北完美来DPS"},
                {"at": now - 115, "sender": "丑", "text": "DM东跳跳队来奶"},
                {"at": now - 110, "sender": "寅", "text": "神庙周长队，来N，4Q1"},
                {"at": now - 105, "sender": "卯", "text": "MLD公主队来治疗"},
                {"at": now - 102, "sender": "辰", "text": "ZUL任务队来T"},
                {"at": now - 101, "sender": "巳", "text": "血色4本连刷来DPS"},
                # 战场 (including CN BG ZG premade) vs Raids (MC/BWL/ZG/TAQ/FX)
                {"at": now - 95, "sender": "午", "text": "奥山 30/31 4位置 速度"},
                {"at": now - 94, "sender": "未", "text": "ZG 小队 4=1 旗D"},
                {"at": now - 93, "sender": "申", "text": "as alx zg 我负责排队 来人"},
                {"at": now - 92, "sender": "酉", "text": "MC G团来治疗"},
                {"at": now - 91, "sender": "戌", "text": "BWL全通来T"},
                {"at": now - 90, "sender": "亥", "text": "ZG 20人团来奶"},
                {"at": now - 89, "sender": "一", "text": "TAQ来DPS 38=2"},
                {"at": now - 88, "sender": "二", "text": "FX来奶 18=2"},
                # Forever 1.60 endgame / world quests
                {"at": now - 85, "sender": "三", "text": "[龙骨试炼，克鲁纳里斯]来人"},
                {"at": now - 84, "sender": "四", "text": "黑喉要塞双生熊神来N"},
                {"at": now - 83, "sender": "五", "text": "塑造者平台周常来T"},
                {"at": now - 82, "sender": "六", "text": "海山精英任务来DPS"},
                # Pure Trade / Service shouts (must NOT inflate dungeon counts)
                {"at": now - 75, "sender": "商1", "text": "厄运来个FS开门 谢谢 2G"},
                {"at": now - 74, "sender": "商2", "text": "黑上来个开门的 10G"},
                {"at": now - 73, "sender": "商3", "text": "代工黑龙头，代放缝纫机"},
                {"at": now - 72, "sender": "商4", "text": "出奥金CD 20G 私聊"},
                {"at": now - 71, "sender": "商5", "text": "附魔武器十字军 26G"},
                {"at": now - 70, "sender": "商6", "text": "收骨火 带价私聊"},
                # Other / Chat / Drama
                {"at": now - 60, "sender": "聊1", "text": "今天天气真不错"},
                {"at": now - 59, "sender": "聊2", "text": "公会黑上亲友团乱R装备大家避雷"},
                # Old message outside 60-minute window
                {"at": now - 7200, "sender": "旧人", "text": "黑石深渊旧队来人"},
            ]
            store.ingest_entries(entries)

            res = store.summary(minutes=60, top_n=25)
            self.assertEqual(res["window_minutes"], 60)
            self.assertEqual(res["total_stored"], len(entries))
            self.assertEqual(res["window_messages"], len(entries) - 1)
            self.assertEqual(
                sum(res["category_counts"].values()),
                res["window_messages"],
            )
            self.assertEqual(res["category_counts"], {"lfg": 29, "trade": 6, "other": 2})

            by_dungeon = {d["dungeon"]: d for d in res["dungeons"]}
            # Top dungeon is 黑石深渊 with 4 shouts, 3 unique senders, capped at 3 newest examples
            self.assertEqual(res["dungeons"][0]["dungeon"], "黑石深渊")
            brd = by_dungeon["黑石深渊"]
            self.assertEqual(brd["messages"], 4)
            self.assertEqual(brd["unique_senders"], 3)
            self.assertEqual(brd["latest_at"], now - 100)
            self.assertTrue(brd["latest_utc"].endswith("+00:00"))
            self.assertEqual(len(brd["recent_examples"]), 3)
            self.assertEqual(
                [ex["text"] for ex in brd["recent_examples"]],
                [
                    "黑石深渊酒吧大帝路线来法系",
                    "BRD全任务队来T",
                    "深渊跳火救公主来DPS",
                ],
            )
            # Verify anti-false-positive separation
            self.assertEqual(by_dungeon["黑上"]["messages"], 2)  # excludes 开门10G & 避雷 drama & 黑石深渊
            self.assertEqual(by_dungeon["黑下"]["messages"], 2)
            self.assertEqual(by_dungeon["斯坦索姆"]["messages"], 2)
            self.assertEqual(by_dungeon["沉没的神庙"]["messages"], 1)  # excludes STSM
            self.assertEqual(by_dungeon["血色修道院"]["messages"], 1)  # excludes STSM 血色区
            self.assertEqual(by_dungeon["厄运之槌"]["messages"], 2)  # excludes FS开门 2G
            self.assertEqual(by_dungeon["战场"]["messages"], 3)  # includes 奥山 + 2 ZG BG shouts
            self.assertEqual(by_dungeon["祖尔格拉布"]["messages"], 1)  # only the 20-man raid
            self.assertEqual(by_dungeon["熔火之心"]["messages"], 1)
            self.assertEqual(by_dungeon["黑翼之巢"]["messages"], 1)
            self.assertEqual(by_dungeon["安其拉"]["messages"], 2)  # TAQ + FX
            self.assertEqual(by_dungeon["周常/世界任务"]["messages"], 2)  # 神庙周长队 + 塑造者平台周常
            self.assertEqual(by_dungeon["龙骨试炼"]["messages"], 1)
            self.assertEqual(by_dungeon["黑喉要塞"]["messages"], 1)
            self.assertEqual(by_dungeon["塑造者平台"]["messages"], 1)
            self.assertEqual(by_dungeon["海加尔山"]["messages"], 1)
            self.assertNotIn("奥妮克希亚", by_dungeon)  # 代工黑龙头 must not match raid

            # top_n truncation and all-time (minutes=0 / None)
            top3 = store.summary(minutes=60, top_n=3)
            self.assertEqual(len(top3["dungeons"]), 3)
            all_time = store.summary(minutes=0, top_n=5)
            self.assertIsNone(all_time["window_minutes"])
            self.assertEqual(all_time["window_messages"], len(entries))
            self.assertEqual(all_time["dungeons"][0]["messages"], 5)
            all_time_none = store.summary(minutes=None, top_n=5)
            self.assertIsNone(all_time_none["window_minutes"])
            self.assertEqual(all_time_none["window_messages"], len(entries))

    def test_price_quotes_extraction_intents_and_stats(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = WorldChatStore(Path(tmp) / "world_chat.sqlite3")
            now = int(time.time())
            store.ingest_entries([
                # 骨火 quotes (explicit/implicit, spam macro dedup, counterparty phrasing)
                {"at": now - 10, "sender": "卖1", "text": "390出个骨火"},
                {"at": now - 20, "sender": "买1", "text": "350收个[骨火] 350收个[骨火] 350收个[骨火]"},
                {"at": now - 30, "sender": "买2", "text": "300逃税收个骨火盾，卖的MM谢谢"},
                {"at": now - 40, "sender": "买3", "text": "逃税收[骨火]卖的MMMMM"},
                # 爱德华 quotes (even count median, chu, neutral quote)
                {"at": now - 50, "sender": "卖2", "text": "[爱德华之手] 580chu"},
                {"at": now - 60, "sender": "卖3", "text": "[爱德华之手] 逃税 600出"},
                {"at": now - 70, "sender": "看1", "text": "[爱德华之手]"},
                # 奥金 / 狮心 multi-item intent disambiguation
                {"at": now - 80, "sender": "工1", "text": "收[奥金锭][奥术水晶]及CD 出[狮心头盔]"},
                {"at": now - 90, "sender": "买4", "text": "20G收奥金CD"},
                {"at": now - 100, "sender": "卖4", "text": "[奥金锭]CD有人收么"},
                {"at": now - 110, "sender": "卖5", "text": "20出奥金CD"},
                # Decimals, 金, /个, service buy vs sell, non-gold guards (silver & 金珍珠)
                {"at": now - 120, "sender": "箱1", "text": "收箱子 秘银1.5g 瑟银2g 开箱20y"},
                {"at": now - 130, "sender": "买5", "text": "150金收个碎灵"},
                {"at": now - 140, "sender": "买6", "text": "收3金珍珠"},
                {"at": now - 150, "sender": "卖6", "text": "[急速秘药]1攻速 头腿附魔 40/个 别问了"},
                {"at": now - 160, "sender": "买7", "text": "50G代工费，有能代工木喉外套的吗"},
                {"at": now - 170, "sender": "卖7", "text": "[专注秘药] 现货 需要的M"},
                # Older than 24h
                {"at": now - 100000, "sender": "旧商", "text": "500出骨火"},
            ])

            gh = store.price_quotes("骨火", minutes=1440)
            self.assertEqual(gh["query"], "骨火")
            self.assertEqual(gh["window_minutes"], 1440)
            self.assertEqual(gh["matched"], 4)
            self.assertEqual(
                gh["extracted_gold_prices"],
                {"count": 3, "min_g": 300, "median_g": 350, "max_g": 390},
            )
            self.assertEqual(
                [(e["intent"], e["prices_g"]) for e in gh["entries"]],
                [("sell", [390]), ("buy", [350]), ("buy", [300]), ("buy", [])],
            )
            self.assertTrue(gh["entries"][0]["last_seen_utc"].endswith("+00:00"))

            # All-time includes the 500G older shout
            gh_all = store.price_quotes("骨火", minutes=0, limit=2)
            self.assertIsNone(gh_all["window_minutes"])
            self.assertEqual(gh_all["matched"], 5)
            self.assertEqual(len(gh_all["entries"]), 2)
            self.assertEqual(gh_all["extracted_gold_prices"]["max_g"], 500)

            ed = store.price_quotes("爱德华")
            self.assertEqual(ed["extracted_gold_prices"], {"count": 2, "min_g": 580, "median_g": 590, "max_g": 600})
            self.assertEqual([e["intent"] for e in ed["entries"]], ["sell", "sell", "quote"])

            # Multi-item context disambiguation
            aojin = store.price_quotes("奥金")
            self.assertEqual([e["intent"] for e in aojin["entries"]], ["buy", "buy", "sell", "sell"])
            shixin = store.price_quotes("狮心")
            self.assertEqual(shixin["entries"][0]["intent"], "sell")

            # Decimals, silver exclusion, 金, 金珍珠 exclusion, /个, service buy, no-price None
            boxes = store.price_quotes("秘银")
            self.assertEqual(boxes["entries"][0]["prices_g"], [1.5, 2])
            self.assertEqual(store.price_quotes("碎灵")["entries"][0]["prices_g"], [150])
            self.assertIsNone(store.price_quotes("金珍珠")["extracted_gold_prices"])
            self.assertEqual(store.price_quotes("急速秘药")["entries"][0]["prices_g"], [40])
            mh = store.price_quotes("木喉外套")
            self.assertEqual(mh["entries"][0]["intent"], "buy")
            self.assertEqual(mh["entries"][0]["prices_g"], [50])
            zz = store.price_quotes("专注秘药")
            self.assertEqual(zz["entries"][0]["intent"], "sell")
            self.assertIsNone(zz["extracted_gold_prices"])

            with self.assertRaises(ValueError):
                store.price_quotes("   ")

    def test_cli_summary_and_prices_subcommands(self):
        with tempfile.TemporaryDirectory() as tmp:
            db_path = Path(tmp) / "cli_world_chat.sqlite3"
            store = WorldChatStore(db_path)
            now = int(time.time())
            store.ingest_entries([
                {"at": now - 10, "sender": "甲", "text": "STSM 血色区来DPS 4=1"},
                {"at": now - 20, "sender": "乙", "text": "380出骨火"},
                {"at": now - 30, "sender": "丙", "text": "340收骨火"},
            ])
            script = str(ROOT / "wow_mcp" / "world_chat_db.py")

            proc_summary = subprocess.run(
                [sys.executable, script, "summary", "--db", str(db_path), "--minutes", "60", "--top", "5"],
                check=True,
                capture_output=True,
                text=True,
            )
            summary_out = json.loads(proc_summary.stdout)
            self.assertEqual(summary_out["window_messages"], 3)
            self.assertEqual(summary_out["dungeons"][0]["dungeon"], "斯坦索姆")

            proc_prices = subprocess.run(
                [sys.executable, script, "prices", "骨火", "--db", str(db_path), "--minutes", "1440"],
                check=True,
                capture_output=True,
                text=True,
            )
            prices_out = json.loads(proc_prices.stdout)
            self.assertEqual(prices_out["matched"], 2)
            self.assertEqual(
                prices_out["extracted_gold_prices"],
                {"count": 2, "min_g": 340, "median_g": 360, "max_g": 380},
            )

            proc_prices_flag = subprocess.run(
                [sys.executable, script, "prices", "--db", str(db_path), "--query", "骨火", "--minutes", "0"],
                check=True,
                capture_output=True,
                text=True,
            )
            prices_flag_out = json.loads(proc_prices_flag.stdout)
            self.assertIsNone(prices_flag_out["window_minutes"])
            self.assertEqual(prices_flag_out["matched"], 2)

    def test_server_world_chat_analytics_tool_and_version(self):
        self.assertEqual(server.server.version, "2.4.0")
        self.assertIn("world_chat", server.server.instructions)
        self.assertIn("wow_world_chat_history", server.server.instructions)
        self.assertIn("wow_world_chat_analytics", server.server.instructions)

        with tempfile.TemporaryDirectory() as tmp:
            store = WorldChatStore(Path(tmp) / "server_test.sqlite3")
            now = int(time.time())
            store.ingest_entries([
                {"at": now - 30, "sender": "甲", "text": "通灵学院速刷来奶 4=1"},
                {"at": now - 40, "sender": "乙", "text": "20G收奥金CD"},
                {"at": now - 5000, "sender": "丙", "text": "黑石深渊旧队来T"},
            ])
            with patch.object(server, "_world_chat_store", store):
                summary = server.wow_world_chat_analytics(mode="summary", limit=5)
                self.assertEqual(summary["window_minutes"], 60)
                self.assertEqual(summary["window_messages"], 2)
                self.assertEqual(summary["dungeons"][0]["dungeon"], "通灵学院")

                summary_all = server.wow_world_chat_analytics(mode="summary", minutes=0, limit=5)
                self.assertIsNone(summary_all["window_minutes"])
                self.assertEqual(summary_all["window_messages"], 3)

                prices = server.wow_world_chat_analytics(mode="prices", query="奥金")
                self.assertEqual(prices["window_minutes"], 1440)
                self.assertEqual(prices["matched"], 1)
                self.assertEqual(prices["extracted_gold_prices"]["median_g"], 20)

                with self.assertRaises(ToolError):
                    server.wow_world_chat_analytics(mode="prices", query="   ")

    def test_connection_closing_wal_init_once_and_init_failure_cleanup(self):
        with tempfile.TemporaryDirectory() as tmp:
            db_path = Path(tmp) / "conn_lifecycle.sqlite3"
            store = WorldChatStore(db_path)
            opened = []
            wal_pragmas = []
            real_connect = sqlite3.connect

            class TrackingConnection(sqlite3.Connection):
                def __init__(self, *args, **kwargs):
                    super().__init__(*args, **kwargs)
                    self.closed_flag = False
                    opened.append(self)

                def execute(self, sql, *args, **kwargs):
                    if isinstance(sql, str) and "journal_mode=WAL" in sql:
                        wal_pragmas.append(sql)
                    return super().execute(sql, *args, **kwargs)

                def close(self):
                    self.closed_flag = True
                    return super().close()

            def tracking_connect(*args, **kwargs):
                kwargs["factory"] = TrackingConnection
                return real_connect(*args, **kwargs)

            with patch.object(world_chat_db.sqlite3, "connect", side_effect=tracking_connect):
                now = int(time.time())
                self.assertEqual(
                    store.ingest_entries([{"at": now, "sender": "甲", "text": "300出骨火"}]),
                    1,
                )
                self.assertEqual(len(wal_pragmas), 1)
                self.assertTrue(all(conn.closed_flag for conn in opened))

                wal_before_reads = len(wal_pragmas)
                self.assertEqual(store.query()["total_stored"], 1)
                self.assertEqual(store.summary()["window_messages"], 1)
                self.assertEqual(store.price_quotes("骨火")["matched"], 1)
                self.assertEqual(len(wal_pragmas), wal_before_reads)
                self.assertTrue(all(conn.closed_flag for conn in opened))

            # If initialization fails mid-setup, the connection must still be closed immediately.
            fail_store = WorldChatStore(Path(tmp) / "init_fail.sqlite3")
            fail_opened = []

            class FailingInitConnection(sqlite3.Connection):
                def __init__(self, *args, **kwargs):
                    super().__init__(*args, **kwargs)
                    self.closed_flag = False
                    fail_opened.append(self)

                def executescript(self, sql):
                    raise sqlite3.OperationalError("simulated init failure")

                def close(self):
                    self.closed_flag = True
                    return super().close()

            def failing_connect(*args, **kwargs):
                kwargs["factory"] = FailingInitConnection
                return real_connect(*args, **kwargs)

            with patch.object(world_chat_db.sqlite3, "connect", side_effect=failing_connect):
                with self.assertRaises(sqlite3.OperationalError):
                    fail_store.query()
            self.assertEqual(len(fail_opened), 1)
            self.assertTrue(fail_opened[0].closed_flag)
            self.assertFalse(fail_store._initialized)

    def test_deleted_or_rotated_db_file_recovery(self):
        with tempfile.TemporaryDirectory() as tmp:
            db_path = Path(tmp) / "recoverable.sqlite3"
            store = WorldChatStore(db_path)
            now = int(time.time())

            self.assertEqual(store.ingest_entries([{"at": now, "sender": "甲", "text": "黑石深渊来T"}]), 1)
            self.assertEqual(store.query()["total_stored"], 1)

            # Delete DB + WAL sidecars while store._initialized is True; read recovers cleanly.
            for suffix in ("", "-wal", "-shm"):
                sidecar = Path(f"{db_path}{suffix}")
                if sidecar.exists():
                    sidecar.unlink()
            recovered = store.query()
            self.assertEqual(recovered["total_stored"], 0)

            # Delete again and verify write also reinitializes schema cleanly.
            for suffix in ("", "-wal", "-shm"):
                sidecar = Path(f"{db_path}{suffix}")
                if sidecar.exists():
                    sidecar.unlink()
            self.assertEqual(store.ingest_entries([{"at": now + 1, "sender": "乙", "text": "通灵来奶"}]), 1)
            self.assertEqual(store.query()["total_stored"], 1)

            # Replace DB with a non-empty SQLite file lacking the table: OperationalError resets _initialized.
            for suffix in ("", "-wal", "-shm"):
                sidecar = Path(f"{db_path}{suffix}")
                if sidecar.exists():
                    sidecar.unlink()
            bare = sqlite3.connect(db_path)
            try:
                bare.execute("CREATE TABLE unrelated (x INTEGER)")
                bare.commit()
            finally:
                bare.close()
            with self.assertRaises(sqlite3.OperationalError):
                store.query()
            self.assertFalse(store._initialized)
            # Next call automatically recreates world_chat_messages schema and succeeds.
            self.assertEqual(store.query()["total_stored"], 0)
            self.assertEqual(store.ingest_entries([{"at": now + 2, "sender": "丙", "text": "MC来治疗"}]), 1)
            self.assertEqual(store.query()["total_stored"], 1)

    def test_read_queries_do_not_block_on_store_lock(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = WorldChatStore(Path(tmp) / "wal_readers.sqlite3")
            now = int(time.time())
            store.ingest_entries([{"at": now, "sender": "甲", "text": "380出骨火"}])

            locked = threading.Event()
            release = threading.Event()

            def hold_write_lock():
                with store._lock:
                    locked.set()
                    release.wait(timeout=5)

            holder = threading.Thread(target=hold_write_lock)
            holder.start()
            try:
                self.assertTrue(locked.wait(timeout=2))
                self.assertEqual(store.query()["total_stored"], 1)
                self.assertEqual(store.summary()["window_messages"], 1)
                self.assertEqual(store.price_quotes("骨火")["matched"], 1)
            finally:
                release.set()
                holder.join(timeout=2)

    def test_regex_buy_service_and_aq_ruins_classification(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = WorldChatStore(Path(tmp) / "regex_fixes.sqlite3")
            now = int(time.time())
            store.ingest_entries([
                {"at": now - 10, "sender": "买1", "text": "30G找代工[狮心头盔]"},
                {"at": now - 20, "sender": "买2", "text": "求代工[奥金斧] 15G"},
                {"at": now - 30, "sender": "买3", "text": "20G找个代做[奥金斧]"},
                {"at": now - 40, "sender": "卖1", "text": "代工[狮心头盔] 30G"},
                {"at": now - 50, "sender": "团1", "text": "废墟G团来奶 18=2"},
                {"at": now - 60, "sender": "团2", "text": "AQL废墟来T"},
                {"at": now - 70, "sender": "队1", "text": "洛丹伦废墟来T 4=1"},
            ])

            shixin = store.price_quotes("狮心头盔")
            self.assertEqual([(e["sender"], e["intent"]) for e in shixin["entries"]], [("买1", "buy"), ("卖1", "sell")])
            aojin = store.price_quotes("奥金斧")
            self.assertEqual([(e["sender"], e["intent"]) for e in aojin["entries"]], [("买2", "buy"), ("买3", "buy")])

            summary = store.summary(minutes=60, top_n=10)
            by_dungeon = {d["dungeon"]: d for d in summary["dungeons"]}
            self.assertEqual(by_dungeon["安其拉"]["messages"], 2)
            self.assertEqual(by_dungeon["洛丹伦废墟"]["messages"], 1)

    def test_sqlite_error_tool_error_minutes_zero_and_ingest_error_surfacing(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = WorldChatStore(Path(tmp) / "errors.sqlite3")
            now = int(time.time())
            store.ingest_entries([
                {"at": now - 10, "sender": "甲", "text": "380出骨火"},
                {"at": now - 100000, "sender": "旧", "text": "500出骨火"},
            ])

            # minutes=0 must work on wow_world_chat_history both directly and via MCP schema validation.
            with patch.object(server, "_world_chat_store", store):
                direct_all = server.wow_world_chat_history(minutes=0)
                self.assertEqual(direct_all["matched"], 2)
                tool_result = asyncio.run(
                    server.server.call_tool("wow_world_chat_history", {"minutes": 0})
                )
                self.assertFalse(tool_result.is_error)
                payload = json.loads(tool_result.content[0].text)
                self.assertEqual(payload["matched"], 2)

                # sqlite3.Error from store methods must become ToolError in MCP tools.
                with patch.object(store, "query", side_effect=sqlite3.DatabaseError("corrupt db")):
                    with self.assertRaisesRegex(ToolError, "corrupt db"):
                        server.wow_world_chat_history()
                with patch.object(store, "summary", side_effect=sqlite3.OperationalError("locked")):
                    with self.assertRaisesRegex(ToolError, "locked"):
                        server.wow_world_chat_analytics(mode="summary")
                with patch.object(store, "price_quotes", side_effect=sqlite3.OperationalError("io err")):
                    with self.assertRaisesRegex(ToolError, "io err"):
                        server.wow_world_chat_analytics(mode="prices", query="骨火")

                # Ingestion failure logs to stderr and surfaces last_ingest_error in history and status.
                stderr_buf = io.StringIO()
                with patch.object(
                    world_chat_db.sqlite3,
                    "connect",
                    side_effect=sqlite3.OperationalError("disk full"),
                ), redirect_stderr(stderr_buf):
                    self.assertEqual(
                        store.ingest_entries([{"at": now, "sender": "乙", "text": "写入失败"}]),
                        0,
                    )
                self.assertIn("disk full", stderr_buf.getvalue())
                self.assertEqual(store.last_error, "disk full")
                self.assertEqual(server.wow_world_chat_history()["last_ingest_error"], "disk full")
                self.assertEqual(server.wow_status()["last_ingest_error"], "disk full")

                # Subsequent successful ingest clears last_ingest_error.
                self.assertEqual(
                    store.ingest_entries([{"at": now + 1, "sender": "乙", "text": "写入恢复"}]),
                    1,
                )
                self.assertNotIn("last_ingest_error", server.wow_world_chat_history())
                self.assertNotIn("last_ingest_error", server.wow_status())

    def test_world_chat_ingest_runs_outside_capture_lock(self):
        doc = {
            "status": "ready",
            "info": {"channel": "大脚世界频道"},
            "entries": [{"at": int(time.time()), "sender": "张三", "text": "黑上全通来N"}],
        }
        lock_states = []

        class RecordingStore:
            last_error = None

            def ingest_doc(self, incoming):
                lock_states.append((server._capture_lock.locked(), incoming))
                return 1

        # 1) _sample_loop drains pending world_chat and ingests after releasing _capture_lock.
        stop = threading.Event()
        cache = CatalogCache()

        def fake_capture_loop(_read):
            cache._pending_world_chat.append(doc)
            stop.set()
            return {"source": "WoWMCP", "age_seconds": 0}

        with patch.object(server, "_catalog", cache), \
                patch.object(server, "_world_chat_store", RecordingStore()), \
                patch.object(server, "_live_frames", LiveFrames()), \
                patch.object(server, "_capture_state", side_effect=fake_capture_loop), \
                patch.object(server, "WindowCapture"):
            server._sample_loop(stop)
        self.assertEqual(lock_states, [(False, doc)])

        # 2) _state_poll (non-sampling path) also ingests after releasing _capture_lock.
        lock_states.clear()
        cache2 = CatalogCache()

        def fake_capture_poll():
            cache2._pending_world_chat.append(doc)
            return {"source": "WoWMCP"}

        with patch.object(server, "_sampling", False), \
                patch.object(server, "_fixed_capture_finished", None), \
                patch.object(server, "_catalog", cache2), \
                patch.object(server, "_world_chat_store", RecordingStore()), \
                patch.object(server, "_live_frames", LiveFrames()), \
                patch.object(server, "_capture_state", side_effect=fake_capture_poll):
            with server._state_poll() as state:
                self.assertEqual(state, {"source": "WoWMCP"})
                self.assertEqual(lock_states, [])
        self.assertEqual(lock_states, [(False, doc)])


if __name__ == "__main__":
    unittest.main()
