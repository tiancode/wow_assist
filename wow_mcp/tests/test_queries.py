from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import patch
import zlib

from PIL import Image
import zxingcpp

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "wow_mcp"))
from addon_state import decode_state, ENVELOPE, MAGIC, FIXED_HEADER, FIXED_MAGIC, FIXED_SIZE, LiveFrames
from game_files import recent_events, saved_frame, utc_time


def lua_panels(now, size="small", sample=""):
    bitmap = io.BytesIO(subprocess.check_output(["lua", "wow_mcp/tests/panel_fixture.lua", str(now), size, sample], cwd=ROOT))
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
        subprocess.run(["lua", "wow_mcp/tests/qr_masks.lua"], cwd=ROOT, check=True)

    def test_live_updates_do_not_evict_static_qr_pages(self):
        subprocess.run(["lua", "wow_mcp/tests/panel_fixture.lua", str(self.now), "small", "pagecache"],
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


class GameFileTests(unittest.TestCase):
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
