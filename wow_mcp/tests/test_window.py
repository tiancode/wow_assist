import os
import sys
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import MagicMock, patch

from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from game_window import WindowCapture, _find_window, _is_game_window, _read_surface


class SurfaceTests(unittest.TestCase):
    def setUp(self):
        self.connection, self.window = MagicMock(), MagicMock()
        self.source = self.window.composite_name_window_pixmap.return_value
        self.source.get_geometry.return_value = SimpleNamespace(width=9, height=7, depth=24)
        self.window.get_attributes.return_value.visual = 17
        self.connection.display.info.image_byte_order = 0
        self.connection.display.info.pixmap_formats = [SimpleNamespace(depth=24, bits_per_pixel=24, scanline_pad=32)]
        rgb = SimpleNamespace(visual_id=17, red_mask=0xff0000, green_mask=0xff00, blue_mask=0xff)
        self.connection.screen.return_value.allowed_depths = [SimpleNamespace(visuals=[rgb])]
        self.frame = Image.new("RGB", (9, 7))
        self.frame.putdata([(x, y, x+y) for y in range(7) for x in range(9)])
        self.source.get_image.side_effect = self.reader(self.frame)

    @staticmethod
    def reader(frame):
        def get_image(x, y, width, height, *_):
            crop = frame.crop((x, y, x+width, y+height))
            stride = (width*3 + 3) // 4 * 4
            return SimpleNamespace(data=crop.tobytes("raw", "BGR", stride))
        return get_image

    def test_large_region_reads_strips_from_one_frozen_frame(self):
        frozen = self.source.create_pixmap.return_value
        expected = self.frame.crop((2, 1, 7, 6))

        def copy_area(gc, src, left, top, width, height, x, y, onerror):
            self.assertIs(src, self.source)
            frozen.get_image.side_effect = self.reader(self.frame.crop((left, top, left+width, top+height)))
            self.frame.paste("white", (0, 0, 9, 7))

        frozen.copy_area.side_effect = copy_area
        with patch("game_window._IMAGE_REPLY_BYTES", 32):
            result = _read_surface(self.connection, self.window, (2, 1, 7, 6))
        self.assertEqual(result.tobytes(), expected.tobytes())
        self.assertEqual([c.args[3] for c in frozen.get_image.call_args_list], [2, 2, 1])
        self.source.get_image.assert_not_called()
        frozen.free.assert_called_once()
        self.source.free.assert_called_once()

    def test_small_region_uses_one_direct_read(self):
        result = _read_surface(self.connection, self.window, (2, 1, 7, 6))
        self.assertEqual(result.tobytes(), self.frame.crop((2, 1, 7, 6)).tobytes())
        self.source.get_image.assert_called_once()
        self.source.create_pixmap.assert_not_called()

    def test_copy_failure_falls_back_to_one_complete_read(self):
        frozen = self.source.create_pixmap.return_value
        frozen.copy_area.side_effect = lambda *args, onerror: onerror(RuntimeError("copy failed"), None)
        with patch("game_window._IMAGE_REPLY_BYTES", 32):
            result = _read_surface(self.connection, self.window, (2, 1, 7, 6))
        self.assertEqual(result.tobytes(), self.frame.crop((2, 1, 7, 6)).tobytes())
        self.source.get_image.assert_called_once()
        frozen.get_image.assert_not_called()
        frozen.free.assert_called_once()

    def test_negative_box_is_clamped_and_cached_visual_skips_get_attributes(self):
        result = _read_surface(self.connection, self.window, (-3, -2, 5, 4), visual_id=17)
        self.assertEqual(result.tobytes(), self.frame.crop((0, 0, 5, 4)).tobytes())
        self.window.get_attributes.assert_not_called()
        self.assertEqual(self.source.get_image.call_args.args[:4], (0, 0, 5, 4))
        outside = _read_surface(self.connection, self.window, (-5, -5, -1, -1), visual_id=17)
        self.assertEqual(outside.size, (0, 0))
        self.window.get_attributes.assert_not_called()


class WindowCaptureTests(unittest.TestCase):
    def test_reuses_connection_and_rediscovers_changed_selection(self):
        from Xlib import X

        connection = MagicMock()
        connection.intern_atom.side_effect = [101, 102, 103]
        connection.pending_events.side_effect = [0, 0, 1, 0, 0]
        connection.next_event.return_value = SimpleNamespace(type=X.PropertyNotify, atom=103)
        first, replacement = SimpleNamespace(id=1), SimpleNamespace(id=2)
        camera = WindowCapture()
        self.addCleanup(camera.close)
        with patch("Xlib.display.Display", return_value=connection) as open_display, \
                patch("game_window._find_window", side_effect=[first, ValueError("多个"), replacement,
                                                               ValueError("未找到")]) as find, \
                patch("game_window._is_game_window", side_effect=[True, False]), \
                patch("game_window._read_surface") as read:
            self.assertEqual(camera.read()[0]["window_id"], "0x1")
            camera.read((1, 2, 3, 4))
            with self.assertRaisesRegex(ValueError, "多个"):
                camera.read()
            self.assertEqual(camera.read()[0]["window_id"], "0x2")
            with self.assertRaisesRegex(ValueError, "未找到"):
                camera.read()
            open_display.assert_called_once()
            self.assertEqual(find.call_count, 4)
            self.assertEqual([call.args[1] for call in read.call_args_list], [first, first, replacement])
        camera.close()
        connection.close.assert_called_once()

    def test_disconnected_display_is_reopened(self):
        from Xlib.error import ConnectionClosedError

        lost, recovered = MagicMock(), MagicMock()
        lost.pending_events.side_effect = ConnectionClosedError("game display closed")
        recovered.pending_events.return_value = 0
        camera = WindowCapture()
        self.addCleanup(camera.close)
        with patch("Xlib.display.Display", side_effect=[lost, recovered]) as open_display, \
                patch("game_window._find_window", return_value=SimpleNamespace(id=3)), \
                patch("game_window._read_surface"):
            with self.assertRaisesRegex(ValueError, "窗口发生了变化"):
                camera.read()
            self.assertEqual(camera.read()[0]["window_id"], "0x3")
            self.assertEqual(open_display.call_count, 2)
        lost.close.assert_called_once()

    def test_find_window_only_watches_matched_wow_windows_and_validates_window_id(self):
        from Xlib import X

        connection = MagicMock()
        root = connection.screen.return_value.root
        root.get_full_property.return_value = SimpleNamespace(value=[10, 20])
        browser, wow = MagicMock(id=10), MagicMock(id=20)
        connection.create_resource_object.side_effect = [browser, wow]
        atoms = {"_NET_WM_NAME": 101, "_NET_WM_PID": 102, "_NET_CLIENT_LIST": 103}

        env = {k: v for k, v in os.environ.items() if k != "WOW_WINDOW_ID"}
        with patch.dict(os.environ, env, clear=True), \
                patch("game_window._is_game_window", side_effect=[False, True]):
            found = _find_window(connection, atoms, watch=True)
        self.assertIs(found, wow)
        browser.change_attributes.assert_not_called()
        wow.change_attributes.assert_called_once()
        self.assertEqual(wow.change_attributes.call_args.kwargs["event_mask"],
                         X.PropertyChangeMask | X.StructureNotifyMask)

        for bad_id in ("not-hex", "0", "-1", hex(1 << 32)):
            with self.subTest(bad_id=bad_id), patch.dict(os.environ, {"WOW_WINDOW_ID": bad_id}):
                with self.assertRaisesRegex(ValueError, "WOW_WINDOW_ID"):
                    _find_window(connection, atoms, watch=True)

    def test_selection_changed_ignores_unrelated_window_property_notify(self):
        from Xlib import X, Xatom

        camera = WindowCapture()
        camera.connection = MagicMock()
        camera.window = SimpleNamespace(id=1)
        other = SimpleNamespace(id=2)
        camera.atoms = {"_NET_WM_NAME": 101, "_NET_WM_PID": 102, "_NET_CLIENT_LIST": 103}
        camera.watched_atoms = {101, 102, 103, Xatom.WM_NAME, Xatom.WM_CLASS}

        camera.connection.pending_events.return_value = 1
        camera.connection.next_event.return_value = SimpleNamespace(
            type=X.PropertyNotify, atom=101, window=other)
        self.assertFalse(camera._selection_changed())

        camera.connection.next_event.return_value = SimpleNamespace(
            type=X.PropertyNotify, atom=999, window=camera.window)
        self.assertFalse(camera._selection_changed())

        camera.connection.next_event.return_value = SimpleNamespace(
            type=X.PropertyNotify, atom=101, window=camera.window)
        self.assertTrue(camera._selection_changed())

        camera.connection.next_event.return_value = SimpleNamespace(
            type=X.PropertyNotify, atom=103, window=other)
        self.assertTrue(camera._selection_changed())

    def test_is_game_window_proton_cmdline_fallback(self):
        from Xlib import X, Xatom

        atoms = {"_NET_WM_NAME": 101, "_NET_WM_PID": 102, "_NET_CLIENT_LIST": 103}

        def make_window(pid):
            win = MagicMock()
            win.get_attributes.return_value = SimpleNamespace(map_state=X.IsViewable)
            win.get_wm_class.return_value = ("steam_app_default", "steam_app_default")

            def full_prop(atom, prop_type):
                if atom == 101:
                    return SimpleNamespace(value="魔兽世界".encode("utf-8"))
                if atom == 102 and prop_type == Xatom.CARDINAL:
                    return SimpleNamespace(value=[pid])
                return None

            win.get_full_property.side_effect = full_prop
            return win

        real_path = Path
        with tempfile.TemporaryDirectory() as tmp:
            proc_dir = real_path(tmp) / "4242"
            proc_dir.mkdir()
            (proc_dir / "comm").write_text("MainThread\n", encoding="utf-8")
            (proc_dir / "cmdline").write_bytes(
                b"Z:\\home\\user\\Games\\World of Warcraft\\_forever_\\Wow.exe\0-console\0")

            proc_wine = real_path(tmp) / "4243"
            proc_wine.mkdir()
            (proc_wine / "comm").write_text("MainThread\n", encoding="utf-8")
            (proc_wine / "cmdline").write_bytes(
                b"/usr/bin/wine64-preloader\0C:\\Program Files\\WoW\\WowClassic.exe\0")

            proc_other = real_path(tmp) / "4244"
            proc_other.mkdir()
            (proc_other / "comm").write_text("MainThread\n", encoding="utf-8")
            (proc_other / "cmdline").write_bytes(b"/usr/bin/firefox\0wow\0")

            with patch("game_window.Path", side_effect=lambda p: real_path(tmp) if p == "/proc" else real_path(p)):
                self.assertTrue(_is_game_window(make_window(4242), atoms))
                self.assertTrue(_is_game_window(make_window(4243), atoms))
                self.assertFalse(_is_game_window(make_window(4244), atoms))
