import asyncio
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import AsyncMock, patch
import zlib

from PIL import Image
import zxingcpp

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "wow_mcp"))
from addon_state import (decode_state, ENVELOPE, MAGIC, FIXED_CHUNK, FIXED_HEADER, FIXED_MAGIC, FIXED_SIZE,
                         Fragment, LiveFrames, unpack_document)
from game_files import combat_event, file_info, recent_events, saved_frame, utc_time

LUA = shutil.which("lua5.1") or "lua"


def lua_panels(now, size="small", sample=""):
    bitmap = io.BytesIO(subprocess.check_output([LUA, "wow_mcp/tests/panel_fixture.lua", str(now), size, sample], cwd=ROOT))
    w,h,n = map(int,bitmap.readline().split())
    return [Image.frombytes("L",(w,h),bitmap.read(w*h)).convert("RGB") for _ in range(n)]


def collect(images, now):
    stream = LiveFrames()
    for image in images:
        frame = decode_state(image,now)
        stream.switch(frame.session)
        stream.add(frame)
    state = stream.current(now)
    if state: state.pop("catalog")
    return state


def qr_image(raw):
    code = zxingcpp.create_barcode(raw, zxingcpp.BarcodeFormat.QRCode)
    return Image.fromarray(code.to_image(scale=3)).convert("RGB")


class PanelTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.now = 1_800_000_000
        cls.small = lua_panels(cls.now)
        cls.expected = {
            "v": 1, "source": "WoWMCP", "observed_at": utc_time(cls.now), "age_seconds": 1,
            "player": {"name": "测试萨满", "class": "萨满祭司", "level": 38, "health": 700, "max_health": 900},
            "target": {"name": "训练假人", "class": "萨满祭司", "level": 38, "max_health": 900},
            "zone": "艾尔文森林", "subzone": '金闪镇 "入口"', "map_id": 1429, "x": 42.5, "y": 65.3,
            "in_combat": False, "tracked_count": 2,
            "quests": [{"id": 42, "title": "找回物资", "objective": "物资 2/5"},
                       {"id": 43, "title": "返回旅店", "objective": "物资 2/5"}],
        }

    def test_real_lua_qr_preserves_all_fields_at_each_size_and_scale(self):
        for size in ("small", "normal", "large"):
            panels = self.small if size == "small" else lua_panels(self.now, size)
            for factor in (0.8, 1, 1.25, 1.5):
                with self.subTest(size=size, factor=factor):
                    samples = []
                    for panel in panels:
                        frame = Image.new("RGB", (1180,740), (80, 90, 100))
                        frame.paste(panel,(frame.width-panel.width,frame.height-panel.height))
                        samples.append(frame.resize((round(frame.width*factor),round(frame.height*factor)),Image.Resampling.BILINEAR))
                    self.assertEqual(collect(samples,self.now+1), self.expected)

    def test_ecc_repairs_local_damage(self):
        samples = [im.copy() for im in self.small]
        for frame in samples:
            x, y = frame.width // 2, frame.height // 2
            frame.paste("white", (x, y, x+8, y+6))
        self.assertEqual(collect(samples,self.now+1), self.expected)

    def test_packed_masks_match_reference(self):
        subprocess.run([LUA, "wow_mcp/tests/qr_masks.lua"], cwd=ROOT, check=True)

    def test_live_updates_do_not_evict_static_qr_pages(self):
        subprocess.run([LUA, "wow_mcp/tests/panel_fixture.lua", str(self.now), "small", "pagecache"],
                       cwd=ROOT, check=True)

    def test_identical_frame_replay_skips_redraw_and_size_change_redraws(self):
        subprocess.run([LUA, "wow_mcp/tests/panel_fixture.lua", str(self.now), "small", "dedup"],
                       cwd=ROOT, check=True)

    def test_cancelled_hidden_layer_never_leaks_into_next_snapshot(self):
        restored = lua_panels(self.now, sample="cancel")
        self.assertEqual([x.tobytes() for x in restored], [x.tobytes() for x in self.small])

    def test_multipart_keeps_long_utf8_and_rejects_missing_part(self):
        panels = lua_panels(self.now, "small", "long")
        self.assertGreater(len(panels),len(self.small))
        self.assertEqual({p.size for p in panels}, {(122,122)})
        state = collect(reversed(panels), self.now+1)
        self.assertEqual(len(state["quests"]), 2)
        for quest in state["quests"]:
            self.assertEqual(quest["objective"], "物资 2/5 " * 175 + "\n终点")
        self.assertIsNone(collect(panels[1:],self.now+1))

    def test_priority_and_size_are_independent_of_lane(self):
        counts = {}
        for mode in ("mixed","battle"):
            frames = lua_panels(self.now, sample=mode)
            self.assertEqual({p.size for p in frames}, {(122,122)})
            lanes = [decode_state(p).section for p in frames]
            counts[mode] = lanes.count("quests")
            self.assertGreater(counts[mode],0)
        self.assertGreater(counts["mixed"],counts["battle"])

    def test_cached_crop_follows_drag(self):
        import server

        raw = dict(self.expected)
        for key in ("source","observed_at","age_seconds"): raw.pop(key)
        raw["at"] = self.now
        body = json.dumps(raw,ensure_ascii=False).encode()
        single = qr_image(ENVELOPE.pack(MAGIC,b"K",self.now,len(body),zlib.adler32(body),1,1)+body)
        frame = Image.new("RGB", (3840, 2160))
        frame.paste(single, (17, 20))
        calls = []

        def capture(box=None):
            calls.append(box)
            return {}, frame.crop(box) if box is not None else frame

        with patch.object(server, "_panel_box", None), patch.object(server, "live_frame", side_effect=capture), \
                patch("addon_state.time.time", return_value=self.now + 1):
            self.assertEqual(server.wow_player_state(), self.expected)
            original_box = server._panel_box
            self.assertEqual(server.wow_player_state(), self.expected)
            frame.paste("black", (17, 20, 17 + single.width, 20 + single.height))
            frame.paste(single, (frame.width - single.width, frame.height - single.height))
            self.assertEqual(server.wow_player_state(), self.expected)
            self.assertEqual(server.wow_player_state(), self.expected)
            self.assertNotEqual(original_box, server._panel_box)
            self.assertEqual(calls, [None, original_box, original_box, None, server._panel_box])

    def test_overlapping_live_and_catalog_queries_share_one_capture(self):
        import server
        from catalog import CatalogCache
        from mcp.server.mcpserver.exceptions import ToolError

        stamp = int(time.time())
        session = b"12345678"
        body = json.dumps({"v": 1, "at": stamp, "group": {"members": []},
                           "catalog": {"session": session.hex(), "manifest": {}}}).encode()
        wire = zlib.compress(body)
        packet = FIXED_HEADER.pack(FIXED_MAGIC, b"L", b"D", session, stamp, stamp, len(body),
                                   zlib.adler32(body), len(wire), 1) + wire
        frame = qr_image(packet.ljust(FIXED_SIZE, b"\0"))
        ready = threading.Barrier(4)
        mutex = threading.Lock()

        class ConcurrentPolls:
            def __enter__(self):
                ready.wait(timeout=5)
                mutex.acquire()

            def __exit__(self, *_):
                mutex.release()

        with patch.object(server, "_panel_box", None), patch.object(server, "_live_frames", LiveFrames()), \
                patch.object(server, "_catalog", CatalogCache()), \
                patch.object(server, "live_frame", return_value=({}, frame)) as capture:
            with patch.object(server, "_capture_lock", ConcurrentPolls()), ThreadPoolExecutor(4) as pool:
                jobs = [pool.submit(server.wow_player_state), pool.submit(server.wow_player_state),
                        pool.submit(server.wow_collection, "group", wait_seconds=0),
                        pool.submit(server.wow_collection, "inventory", wait_seconds=0)]
                player, other, group, inventory = [job.result(timeout=8) for job in jobs]
            self.assertEqual(player["observed_at"], other["observed_at"])
            self.assertEqual(group["status"], "ready")
            self.assertEqual(inventory["status"], "synchronizing")
            self.assertEqual(capture.call_count, 1)
            # A later poll must see a window disappearing and then recovering.
            capture.side_effect = ValueError("window closed")
            with self.assertRaisesRegex(ToolError, "window closed"):
                server.wow_player_state()
            capture.side_effect = None
            self.assertEqual(server.wow_player_state()["observed_at"], player["observed_at"])
            self.assertEqual(capture.call_count, 3)

    def test_background_reader_serves_idle_sample_without_recapture(self):
        import server

        stop = threading.Event()
        sample = {"player": {"name": "测试萨满"}}
        def capture(read_frame):
            stop.set()
            return sample

        with patch.object(server, "_sampling", True), patch.object(server, "_sample_state", None), \
                patch.object(server, "_sample_error", None), patch.object(server, "_live_frames", LiveFrames()), \
                patch.object(server, "_capture_state", side_effect=capture) as captured, \
                patch.object(server, "WindowCapture") as camera:
            server._sample_loop(stop)
            self.assertEqual(server.wow_player_state(), sample)
            self.assertEqual(server.wow_player_state(), sample)
            captured.assert_called_once_with(camera.return_value.read)
            camera.return_value.close.assert_called_once()

    def test_waiting_poll_rechecks_snapshot_expiry(self):
        import server

        live = LiveFrames()
        live.last = {"source": "WoWMCP"}
        live.stamp = self.now
        with patch.object(server, "_live_frames", live), patch.object(server, "_fixed_capture_finished", 20), \
                patch("server.time.monotonic_ns", return_value=10), patch("server.time.time", return_value=self.now+9), \
                patch.object(server, "_capture_state") as capture:
            with server._state_poll() as state:
                self.assertIsNone(state)
            capture.assert_not_called()

    def test_compression_checksum_freshness_and_unrelated_qr(self):
        body = json.dumps({"v": 1, "at": self.now, "zone": "荒芜之地"}).encode()
        header = ENVELOPE.pack(MAGIC, b"D", self.now, len(body), zlib.adler32(body), 1, 1)
        for bits in (-15, 15):
            compressor = zlib.compressobj(wbits=bits)
            data = compressor.compress(body) + compressor.flush()
            self.assertEqual(decode_state(qr_image(header + data), self.now)["zone"], "荒芜之地")
        bad = ENVELOPE.pack(MAGIC, b"K", self.now, len(body), zlib.adler32(body) ^ 1, 1, 1)
        with self.assertRaisesRegex(ValueError, "校验"):
            decode_state(qr_image(bad + body), self.now)
        self.assertIsNone(collect(self.small,self.now+20))
        with self.assertRaisesRegex(ValueError, "未找到 WoWMCP 二维码"):
            decode_state(qr_image(b"https://example.org"), self.now)

    def test_unpack_codec_try_rotate_ntp_jump_and_clock_skew(self):
        import server
        from mcp.server.mcpserver.exceptions import ToolError

        with self.assertRaisesRegex(ValueError, "不支持的二维码压缩编码"):
            unpack_document(b"{}", b"X", 2, zlib.adler32(b"{}"))

        with patch("addon_state.zxingcpp.read_barcodes", wraps=zxingcpp.read_barcodes) as reader:
            decode_state(self.small[0], self.now + 1)
        self.assertFalse(reader.call_args.kwargs["try_rotate"])
        self.assertFalse(reader.call_args.kwargs["try_invert"])

        session = b"87654321"
        def live_frag(stamp, zone):
            body = json.dumps({"v": 1, "at": stamp, "zone": zone,
                               "catalog": {"session": session.hex(), "manifest": {}}}).encode()
            pkt = FIXED_HEADER.pack(FIXED_MAGIC, b"L", b"K", session, stamp, stamp,
                                    len(body), zlib.adler32(body), len(body), 1) + body
            return Fragment.parse(pkt.ljust(FIXED_SIZE, b"\0"))

        stream = LiveFrames()
        stream.switch(session.hex())
        mono = 100.0
        with patch("addon_state.time.monotonic", side_effect=lambda: mono):
            self.assertEqual(stream.add(live_frag(self.now + 30, "跳变前"))["zone"], "跳变前")
            mono = 105.0
            self.assertIsNone(stream.add(live_frag(self.now, "过早回退")))
            mono = 109.0
            jumped = stream.add(live_frag(self.now, "NTP校时后"))
            self.assertEqual(jumped["zone"], "NTP校时后")
            self.assertEqual(stream.stamp, self.now)
            mono = 111.0
            self.assertIsNone(stream.clock_skew(self.now + 1))
            self.assertEqual(stream.clock_skew(self.now + 25.4), 25.4)
            self.assertEqual(stream.clock_skew(self.now - 12.2), -12.2)
            mono = 118.0
            self.assertIsNone(stream.clock_skew(self.now + 25.4))

        skewed = LiveFrames()
        skewed.switch(session.hex())
        skewed.last = {"source": "WoWMCP", "player": {"name": "测试萨满"}}
        skewed.stamp = self.now
        skewed.completed = 105.0
        ticks = iter([100.0, 109.0, 109.0])
        with patch.object(server, "_sampling", True), patch.object(server, "_sample_error", None), \
                patch.object(server, "_live_frames", skewed), \
                patch("server.time.monotonic", side_effect=lambda: next(ticks, 109.0)), \
                patch("server.time.time", return_value=self.now + 30):
            with self.assertRaisesRegex(ToolError, r"游戏时间与本机时钟相差 \+30\.0 秒"):
                server.wow_player_state()

    def test_pixel_diff_short_circuit_and_read_panel_failure_clears_box(self):
        import server
        from catalog import CatalogCache

        session = b"11223344"
        body = json.dumps({"v": 1, "at": self.now, "zone": "铁炉堡",
                           "catalog": {"session": session.hex(), "manifest": {}}}).encode()
        pkt = FIXED_HEADER.pack(FIXED_MAGIC, b"L", b"K", session, self.now, self.now,
                                len(body), zlib.adler32(body), len(body), 1) + body
        qr = qr_image(pkt.ljust(FIXED_SIZE, b"\0"))
        canvas = Image.new("RGB", (qr.width + 80, qr.height + 80))
        canvas.paste(qr, (40, 40))
        capture = lambda box=None: ({}, canvas.crop(box) if box is not None else canvas)

        with patch.object(server, "_sampling", True), patch.object(server, "_panel_box", None), \
                patch.object(server, "_last_crop_bytes", None), patch.object(server, "_live_frames", LiveFrames()), \
                patch.object(server, "_catalog", CatalogCache()), \
                patch("server.time.time", return_value=self.now + 1), \
                patch("server.decode_state", wraps=server.decode_state) as dec:
            self.assertEqual(server._capture_state(capture)["zone"], "铁炉堡")
            self.assertIsNotNone(server._panel_box)
            self.assertEqual(dec.call_count, 0)
            self.assertEqual(server._capture_state(capture)["zone"], "铁炉堡")
            self.assertEqual(dec.call_count, 1)
            self.assertEqual(server._capture_state(capture)["zone"], "铁炉堡")
            self.assertEqual(dec.call_count, 1)

        blank = Image.new("RGB", (200, 200))
        blank_capture = lambda box=None: ({}, blank.crop(box) if box is not None else blank)
        with patch.object(server, "_sampling", False), patch.object(server, "_panel_box", (10, 10, 100, 100)), \
                patch.object(server, "_last_crop_bytes", b"stale"):
            with self.assertRaisesRegex(ValueError, "未找到 WoWMCP 二维码"):
                server._capture_state(blank_capture)
            self.assertIsNone(server._panel_box)
            self.assertIsNone(server._last_crop_bytes)

    def test_sample_loop_transient_error_tolerance_and_adaptive_idle_delay(self):
        import server
        from mcp.server.mcpserver.exceptions import ToolError

        live = LiveFrames()
        live.session = "aa" * 8
        live.last = {"source": "WoWMCP", "player": {"name": "测试萨满"}}
        live.stamp = self.now
        live.completed = 100.0
        stop = threading.Event()
        snapshots = []

        def record_wait(ev, delay):
            snapshots.append((delay, server._consecutive_errors, server._sample_error, server._sample_state))
            if len(snapshots) == 3:
                ev.set()

        with patch.object(server, "_sampling", True), patch.object(server, "_live_frames", live), \
                patch.object(server, "_sample_state", live.current(self.now + 1)), \
                patch.object(server, "_sample_error", None), patch.object(server, "_consecutive_errors", 0), \
                patch.object(server, "_capture_state", side_effect=ValueError("面板被遮挡")), \
                patch.object(server, "_wait_interruptible", side_effect=record_wait), \
                patch.object(server, "WindowCapture"), \
                patch("server.time.time", return_value=self.now + 1):
            server._sample_loop(stop)
            self.assertEqual([s[:3] for s in snapshots], [
                (0.25, 1, None),
                (0.5, 2, None),
                (1.0, 3, "面板被遮挡"),
            ])
            self.assertIsNotNone(snapshots[0][3])
            self.assertIsNotNone(snapshots[1][3])
            self.assertIsNone(snapshots[2][3])
            with self.assertRaisesRegex(ToolError, "面板被遮挡"):
                server.wow_player_state()

        delays = []
        stop2 = threading.Event()
        scenarios = [(95.0, True, 1), (80.0, True, 1), (80.0, False, 1), (80.0, True, 4)]
        idx = [0]
        catalog_synced = [True]

        class FakeCatalog:
            def is_synced(self):
                return catalog_synced[0]

        def fake_capture(_read):
            last_act, synced, age = scenarios[idx[0]]
            server._last_activity = last_act
            catalog_synced[0] = synced
            return {"source": "WoWMCP", "age_seconds": age}

        def record_delay(ev, delay):
            delays.append(delay)
            idx[0] += 1
            if idx[0] >= len(scenarios):
                ev.set()

        with patch.object(server, "_sampling", True), patch.object(server, "_catalog", FakeCatalog()), \
                patch.object(server, "_live_frames", LiveFrames()), \
                patch.object(server, "_last_activity", 0.0), patch.object(server, "_consecutive_errors", 0), \
                patch.object(server, "_capture_state", side_effect=fake_capture), \
                patch.object(server, "_wait_interruptible", side_effect=record_delay), \
                patch.object(server, "WindowCapture"), \
                patch("server.time.monotonic", return_value=100.0):
            server._sample_loop(stop2)
        self.assertEqual(delays, [0.065, 0.5, 0.065, 0.065])

    def test_idle_reader_keeps_up_when_live_snapshots_grow_to_four_pages(self):
        import server

        session = "61" * 8
        batches = []
        for second in range(45):
            stamp = self.now + second
            doc = {"v": 1, "at": stamp, "catalog": {"session": session}, "target": {"name": str(second)}}
            if second >= 3:
                doc["quests"] = [{"objective": "x" * 340}]
            body = json.dumps(doc).encode()
            pages = [Fragment("live", b"K", session, stamp, stamp, len(body), zlib.adler32(body),
                              len(body), index + 1, body[start:start + FIXED_CHUNK])
                     for index, start in enumerate(range(0, len(body), FIXED_CHUNK))]
            self.assertEqual(len(pages), 1 if second < 3 else 4)
            batches.append(pages)

        live = LiveFrames()
        live.switch(session)
        elapsed, capture_cost = 0.0, 0.04
        completed, delays = [], []
        stop = threading.Event()

        def capture(_read):
            nonlocal elapsed
            second = int(elapsed)
            slot = int(elapsed * 8) % 8
            # A new version each second, with detail slots between live QR frames.
            page = 0 if second < 3 else (0, 1, None, 2, 3, None, 0, 1)[slot]
            if page is not None and live.add(batches[second][page]) is not None:
                completed.append(second)
            elapsed += capture_cost
            return live.current(self.now + elapsed)

        def advance(event, delay):
            nonlocal elapsed
            delays.append(round(capture_cost + delay, 3))
            elapsed += delay
            if elapsed >= len(batches):
                event.set()

        with patch.object(server, "_live_frames", live), patch.object(server._catalog, "is_synced", return_value=True), \
                patch.object(server, "_last_activity", -30), patch.object(server, "_capture_state", side_effect=capture), \
                patch.object(server, "_sample_state", None), patch.object(server, "_sample_error", None), \
                patch.object(server, "_consecutive_errors", 0), patch.object(server, "WindowCapture"), \
                patch("server.time.monotonic", side_effect=lambda: elapsed), \
                patch.object(server, "_wait_interruptible", side_effect=advance):
            server._sample_loop(stop)
        self.assertIn(0.5, delays)
        self.assertIn(0.09, delays)
        self.assertEqual([second for second in completed if second >= 4], list(range(4, 45)))
        self.assertEqual(live.current(self.now + elapsed)["target"]["name"], "44")

    def test_guide_query_reuses_client_and_retries_after_error(self):
        import server
        from mcp.server.mcpserver.exceptions import ToolError
        from mcp.types import CallToolResult, TextContent

        outcomes = ["第一条", "第二条", RuntimeError("connection reset"), "重连成功",
                    RuntimeError("fail1"), RuntimeError("fail2")]
        stats = {"opened": 0, "closed": 0, "calls": []}

        class FakeClient:
            def __init__(self, url, read_timeout_seconds=None):
                self.url = url

            async def __aenter__(self):
                stats["opened"] += 1
                self.cid = stats["opened"]
                return self

            async def __aexit__(self, *exc):
                stats["closed"] += 1

            async def call_tool(self, tool, arguments):
                stats["calls"].append((self.cid, tool, arguments))
                next_item = outcomes.pop(0)
                if isinstance(next_item, Exception):
                    raise next_item
                return CallToolResult(content=[TextContent(text=next_item)], is_error=False)

        async def scenario():
            r1 = await server.guide_query("search", {"query": "火球"})
            r2 = await server.guide_query("search", {"query": "寒冰"})
            self.assertEqual((stats["opened"], stats["closed"]), (1, 0))
            self.assertEqual((r1.content[0].text, r2.content[0].text), ("第一条", "第二条"))
            r3 = await server.guide_query("search", {"query": "风暴"})
            self.assertEqual((stats["opened"], stats["closed"]), (2, 1))
            self.assertEqual(r3.content[0].text, "重连成功")
            self.assertIn("wuxianwow.com", r3.content[-1].text)
            with self.assertRaisesRegex(ToolError, "无限图鉴当前无法完成查询"):
                await server.guide_query("search", {"query": "失败"})
            self.assertEqual((stats["opened"], stats["closed"]), (3, 3))
            await server._close_guide()

        with patch.object(server, "Client", FakeClient), \
                patch.object(server, "_guide_loop", None), patch.object(server, "_guide_lock", None), \
                patch.object(server, "_guide_client", None), patch.object(server, "_guide_close", None), \
                patch.object(server, "_guide_task", None):
            asyncio.run(scenario())

    def test_guide_deadline_covers_queue_without_disconnecting_the_owner(self):
        import server
        from mcp.server.mcpserver.exceptions import ToolError
        from mcp.types import CallToolResult

        async def scenario():
            entered, release = asyncio.Event(), asyncio.Event()

            async def call(tool, arguments):
                if tool == "busy":
                    entered.set()
                    await release.wait()
                return CallToolResult(content=[])

            client = AsyncMock()
            client.__aenter__.return_value = client
            client.call_tool.side_effect = call
            with patch.object(server, "Client", return_value=client) as connect:
                owner = asyncio.create_task(server.guide_query("busy", {}))
                try:
                    await asyncio.wait_for(entered.wait(), 1)
                    with patch.object(server, "GUIDE_TIMEOUT_SECONDS", 0.03):
                        with self.assertRaisesRegex(ToolError, "超时"):
                            await asyncio.wait_for(server.guide_query("queued", {}), 1)
                    self.assertFalse(owner.done())
                    client.__aexit__.assert_not_awaited()
                    client.call_tool.assert_awaited_once_with("busy", {})
                    release.set()
                    await owner
                    await server.guide_query("next", {})
                    self.assertEqual(connect.call_count, 1)

                    # Timing out after taking ownership should instead retire that client.
                    release.clear()
                    with patch.object(server, "GUIDE_TIMEOUT_SECONDS", 0.03):
                        with self.assertRaisesRegex(ToolError, "超时"):
                            await asyncio.wait_for(server.guide_query("busy", {}), 1)
                    await server.guide_query("reconnected", {})
                    self.assertEqual(connect.call_count, 2)
                finally:
                    release.set()
                    await owner
                    await server._close_guide()

        asyncio.run(scenario())


class GameFileTests(unittest.TestCase):
    def test_file_info_returns_none_when_file_missing(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.assertIsNone(file_info(Path(tmp, "missing.txt")))
            self.assertIsNone(file_info(None))

    def test_combat_event_parses_modern_and_legacy_payloads(self):
        v20_dmg = (
            '11/22/2026 14:00:05.123+8  SPELL_DAMAGE,Player-1-0001,"法师",0x511,0x0,'
            'Creature-0-1-2-3-4-5,"训练假人",0x10a28,0x0,133,"火球术",4,'
            'Creature-0-1-2-3-4-5,0000000000000000,8500,10000,500,0,3000,0,100,100,0,0,'
            '-123.45,678.90,1429,1.5708,60,'
            '1450,1450,250,4,0,0,0,1,nil,nil,0'
        )
        ev = combat_event(v20_dmg)
        self.assertEqual((ev["event"], ev["spell_id"], ev["amount"], ev["overkill"], ev["critical"]),
                         ("SPELL_DAMAGE", 133, 1450, 250, True))

        v21_heal = (
            '11/22/2026 14:00:06.456+8  SPELL_HEAL,Player-1-0001,"萨满",0x511,0x0,'
            'Player-1-0002,"战士",0x512,0x0,8004,"次级治疗波",8,'
            'Player-1-0002,0000000000000000,4200,5000,200,400,1200,300,0,3000,5000,250,0,'
            '12.34,-56.78,1429,3.1415,60,'
            '1800,1800,600,0,1'
        )
        ev = combat_event(v21_heal)
        self.assertEqual((ev["event"], ev["spell_id"], ev["amount"], ev["overhealing"], ev["critical"]),
                         ("SPELL_HEAL", 8004, 1800, 600, True))

        legacy_swing = combat_event(
            '11/22/2026 14:00:07.000+8  SWING_DAMAGE,Player-1,"战士",0x511,0x0,'
            'Creature-2,"野猪",0x10a28,0x0,320,40,1,0,0,0,1,nil,nil'
        )
        self.assertEqual((legacy_swing["amount"], legacy_swing["overkill"], legacy_swing["critical"]),
                         (320, 40, True))

        legacy_heal = combat_event(
            '11/22/2026 14:00:08.000+8  SPELL_HEAL,Player-1,"牧师",0x511,0x0,'
            'Player-2,"战士",0x512,0x0,2061,"快速治疗",2,950,150,0,1'
        )
        self.assertEqual((legacy_heal["amount"], legacy_heal["overhealing"], legacy_heal["critical"]),
                         (950, 150, True))

        spell_miss = combat_event(
            '11/22/2026 14:00:09.000+8  SPELL_MISSED,Player-1,"法师",0x511,0x0,'
            'Creature-2,"火元素",0x10a28,0x0,133,"火球术",4,RESIST,nil,0'
        )
        self.assertEqual((spell_miss["spell_id"], spell_miss["miss_type"]), (133, "RESIST"))

        swing_miss = combat_event(
            '11/22/2026 14:00:10.000+8  SWING_MISSED,Creature-2,"野猪",0x10a28,0x0,'
            'Player-1,"盗贼",0x511,0x0,DODGE,nil'
        )
        self.assertEqual(swing_miss["miss_type"], "DODGE")

        env_dmg = combat_event(
            '11/22/2026 14:00:11.000+8  ENVIRONMENTAL_DAMAGE,0000000000000000,nil,0x80000000,0x80000000,'
            'Player-1,"猎人",0x511,0x0,FALLING,412,0,1,0,0,0,nil,nil,nil'
        )
        self.assertEqual((env_dmg["target"], env_dmg["environmental_type"], env_dmg["amount"]),
                         ("猎人", "FALLING", 412))

    def test_log_rotation_attribution_and_incomplete_tail(self):
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, WOW_CLIENT_DIR=tmp):
            logs = Path(tmp, "Logs")
            logs.mkdir()
            (logs / "WoWCombatLog.txt").write_text("old\n")
            os.utime(logs / "WoWCombatLog.txt", (100, 100))
            current = logs / "WoWCombatLog-2026-11-22.txt"
            current.write_text(
                '11/22/2026 14:00:01.000+8  ENCOUNTER_START,42,"练习",1,5\n'
                '11/22/2026 14:00:02.500+8  SPELL_DISPEL,Player-1,"治疗,队友",0x1,0x0,Player-2,'
                '"猎人",0x1,0x0,526,"消毒术",8,3358,"毒",8,DEBUFF\n'
                '11/22/2026 14:00:03.000+8  ENCOUNTER_END,42,"练习",1,5,1\n'
                '11/22/2026 14:00:04.000+8  SPELL_HEAL,half', encoding="utf8")
            result = recent_events(5, None, None)
            self.assertEqual(result["file"], current.name)
            self.assertEqual(len(result["events"]), 3)
            self.assertTrue(result["events"][-1]["success"])
            event, = recent_events(5, "spell_dispel", "猎人")["events"]
            self.assertEqual((event["source"], event["extra_spell_id"]), ("治疗,队友", 3358))
            self.assertEqual(recent_events(1, None, None)["events"], result["events"][-1:])
            with patch("game_files.LOG_TAIL_BYTES", 95):
                self.assertTrue(recent_events(5, None, None)["tail_limited"])

    def test_saved_screenshot_has_its_own_timestamp(self):
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, WOW_CLIENT_DIR=tmp):
            shots = Path(tmp, "Screenshots")
            shots.mkdir()
            with self.assertRaisesRegex(ValueError, "截图"):
                saved_frame()
            path = shots / "WoWScrnShot_sample.tga"
            Image.new("RGB", (48, 24)).save(path)
            os.utime(path, (1234567, 1234567))
            meta, image = saved_frame()
            self.assertEqual((meta["source"], image.size), ("saved", (48, 24)))
            self.assertEqual(datetime.fromisoformat(meta["file_modified_at"]).timestamp(), 1234567)
