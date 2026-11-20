import hashlib
import io
import json
from pathlib import Path
import runpy
import sys
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from contextlib import redirect_stderr, redirect_stdout
from unittest.mock import MagicMock, patch

from tools.install import install


TOOLS = Path(__file__).resolve().parents[1] / "tools"


class InstallerTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.base = Path(directory.name)
        self.source = self.base / "NaiMaAssist"
        self.source.mkdir()
        self.toc = self.source / "NaiMaAssist.toc"
        self.client = self.base / "client"
        self.client.mkdir()
        (self.client / "Wow.exe").touch()
        self.target = self.client / "Interface/AddOns/NaiMaAssist"

    def install(self):
        with redirect_stdout(io.StringIO()):
            install(self.base, self.client, ["NaiMaAssist"])

    def test_requires_an_exact_interface_declaration_before_backup(self):
        self.toc.write_text("## Interface: 116001\n## Notes: 16001\n")
        with self.assertRaisesRegex(SystemExit, "interface declaration"):
            self.install()
        self.assertFalse((self.base / "backups").exists())
        self.assertFalse(self.target.exists())

    def test_preserves_extra_files_and_verifies_an_update(self):
        self.toc.write_text("\ufeff## Interface: 11509, 16001\n")
        self.target.mkdir(parents=True)
        extra = self.target / "personal.lua"
        extra.write_text("personal")
        (self.target / self.toc.name).write_text("old")
        self.install()
        manifest = json.loads((self.base / "install-manifest.json").read_text())
        backup = Path(manifest["backup"]) / "AddOns/NaiMaAssist"
        self.assertEqual((backup / self.toc.name).read_text(), "old")
        self.assertEqual(extra.read_text(), "personal")
        copied = (self.target / self.toc.name).read_bytes()
        self.assertEqual(copied, self.toc.read_bytes())
        self.assertEqual(manifest["addons"]["NaiMaAssist"]["sha256"], {self.toc.name: hashlib.sha256(copied).hexdigest()})

    def test_rejects_link_in_the_update_path(self):
        self.toc.write_text("## Interface: 16001\n")
        self.target.mkdir(parents=True)
        (self.target / self.toc.name).symlink_to("missing.toc")
        with self.assertRaisesRegex(SystemExit, "symlink"):
            self.install()
        self.assertFalse((self.base / "backups").exists())

    def test_totem_companion_install_only_copies_its_own_addon(self):
        addon = "TotemAdvisorForever"
        source = self.base / addon
        source.mkdir()
        (source / (addon + ".toc")).write_text("## Interface: 16001\n## Dependencies: SimpleTotemsForever\n")
        original = self.target.parent / "SimpleTotemsForever/Bar.lua"
        original.parent.mkdir(parents=True)
        original.write_text("original")
        with redirect_stdout(io.StringIO()):
            install(self.base, self.client, [addon])
        manifest = json.loads((self.base / "install-manifest.json").read_text())
        self.assertEqual(manifest["updated_addons"], [addon])
        self.assertEqual(original.read_text(), "original")
        self.assertEqual({p.name for p in original.parent.iterdir()}, {"Bar.lua"})
        self.assertTrue((original.parent.parent / addon / (addon + ".toc")).is_file())
        self.assertFalse(self.target.exists())

    def test_overlapping_updates_keep_distinct_snapshots_and_both_manifest_entries(self):
        self.toc.write_text("## Interface: 16001\n")
        other = self.base / "staging/AddOns/GTFO"
        other.mkdir(parents=True)
        (other / "GTFO.toc").write_text("## Interface: 16001\n")
        with patch("tools.install.datetime") as clock, redirect_stdout(io.StringIO()), ThreadPoolExecutor(2) as pool:
            clock.now.return_value.strftime.return_value = "20261118-120000"
            jobs = [pool.submit(install, self.base, self.client, [name]) for name in ("NaiMaAssist", "GTFO")]
            for job in jobs:
                job.result()
        manifest = json.loads((self.base / "install-manifest.json").read_text())
        self.assertEqual(set(manifest["addons"]), {"NaiMaAssist", "GTFO"})
        previous = json.loads((Path(manifest["backup"]) / "install-manifest-before.json").read_text())
        self.assertNotEqual(previous["backup"], manifest["backup"])
        self.assertTrue(Path(previous["backup"]).is_dir())


class InputToolTests(unittest.TestCase):
    def setUp(self):
        self.x, self.xt = MagicMock(), MagicMock()
        self.x.XOpenDisplay.return_value = 1
        self.x.XDefaultScreen.return_value = 0
        self.x.XDisplayWidth.return_value = 2560
        self.x.XDisplayHeight.return_value = 1440
        self.x.XDefaultRootWindow.return_value = 1
        self.x.XStringToKeysym.side_effect = {b"Return": 200, b"Shift_L": 201, b"Control_L": 202}.__getitem__
        self.x.XKeysymToKeycode.side_effect = lambda display, symbol: symbol

    def run_tool(self, filename, *args, sleep=None):
        script = TOOLS / filename
        with (
            patch.object(sys, "argv", [str(script), *args]),
            patch("ctypes.CDLL", side_effect=[self.x, self.xt]),
            patch("subprocess.check_output", return_value='_NET_WM_NAME = "World of Warcraft"'),
            patch("time.sleep", side_effect=sleep),
            redirect_stdout(io.StringIO()),
            redirect_stderr(io.StringIO()),
        ):
            runpy.run_path(str(script), run_name="__main__")

    def test_stages_printable_punctuation_without_submitting(self):
        command = "/run print('@$^&*`')"
        self.run_tool("game_input.py", command)
        events = [(call.args[1], call.args[2]) for call in self.xt.XTestFakeKeyEvent.call_args_list]
        presses = [code for code, down in events if down and code != 201]
        self.assertEqual(presses, [200, *map(ord, command)])
        shifted = set(map(ord, "@$^&*"))
        for i, (code, down) in enumerate(events):
            if down and code in shifted:
                self.assertEqual(events[i - 1], (201, 1))
        self.xt.reset_mock()
        self.run_tool("game_input.py", "--submit-only")
        self.assertEqual([call.args[1:3] for call in self.xt.XTestFakeKeyEvent.call_args_list], [(200, 1), (200, 0)])

    def test_rejects_control_characters_and_partial_command_names(self):
        for command in ("/naima-other", "/naima help\r", "/dbm test\t"):
            with self.subTest(command=command), self.assertRaises(SystemExit):
                self.run_tool("game_input.py", command)
        self.x.XOpenDisplay.assert_not_called()

    def test_interruption_releases_the_key_and_modifier(self):
        def interrupt_while_shifted(_):
            if self.xt.XTestFakeKeyEvent.call_args.args[1:3] == (ord("A"), 1):
                raise KeyboardInterrupt

        with self.assertRaises(KeyboardInterrupt):
            self.run_tool("game_input.py", "/naima A", sleep=interrupt_while_shifted)
        last_events = self.xt.XTestFakeKeyEvent.call_args_list[-2:]
        self.assertEqual([call.args[1:3] for call in last_events], [(ord("A"), 0), (201, 0)])
        self.x.XCloseDisplay.assert_called_once()

    def test_click_uses_display_pixels_and_checks_the_window_under_the_pointer(self):
        window = 0x5c00003

        def query(display, current, root, child, screen_x, screen_y, *rest):
            screen_x._obj.value, screen_y._obj.value = 2100, 1300
            child._obj.value = {1: 2, 2: window}.get(current, 0)
            return 1

        self.x.XQueryPointer.side_effect = query
        self.run_tool("game_click.py", "2100", "1300", "1")
        self.xt.XTestFakeMotionEvent.assert_called_once_with(1, 0, 2100, 1300, 0)
        self.assertEqual([call.args[2] for call in self.xt.XTestFakeButtonEvent.call_args_list], [1, 0])
        self.xt.reset_mock()
        self.x.XQueryPointer.side_effect = None
        self.x.XQueryPointer.return_value = 0
        with self.assertRaises(SystemExit):
            self.run_tool("game_click.py", "2100", "1300", "1")
        self.xt.XTestFakeButtonEvent.assert_not_called()

    def test_click_rejects_coordinates_outside_the_display_before_moving_the_pointer(self):
        self.x.XDisplayWidth.return_value = 1280
        self.x.XDisplayHeight.return_value = 720
        for x, y in ((1280, 100), (100, 720), (-1, 0)):
            with self.subTest(x=x, y=y), self.assertRaises(SystemExit):
                self.run_tool("game_click.py", str(x), str(y), "1")
        self.xt.XTestFakeMotionEvent.assert_not_called()
        self.xt.XTestFakeButtonEvent.assert_not_called()
