import sys
from pathlib import Path
from types import SimpleNamespace
import unittest
from unittest.mock import MagicMock, patch

from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from game_window import WindowCapture, _read_surface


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
