import hashlib
import io
import json
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from contextlib import redirect_stderr, redirect_stdout
from unittest.mock import MagicMock, patch

from tools.install import ADDONS, CUSTOM_ADDONS, LOCAL_ADDONS, build_parser, install, parse_args, supports_forever


REPO = Path(__file__).resolve().parents[1]
TOOLS = REPO / "tools"
WORLD_CHANNEL_LUA = REPO / "BigFootWorldJoin" / "WorldChannel.lua"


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

    def test_mcp_install_only_copies_its_own_addon(self):
        addon = "WoWMCP"
        source = self.base / addon
        source.mkdir()
        (source / (addon + ".toc")).write_text("## Interface: 16001\n")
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

    def test_worldchat_addon_is_local_and_installs_with_sha256_verification(self):
        self.assertIn("BigFootWorldJoin", LOCAL_ADDONS)
        self.assertTrue(supports_forever(REPO / "BigFootWorldJoin"))

        source = self.base / "BigFootWorldJoin"
        source.mkdir()
        toc = source / "BigFootWorldJoin.toc"
        lua = source / "WorldChannel.lua"
        toc.write_text("## Interface: 16001\n## Version: 1.0.1\nWorldChannel.lua\n", encoding="utf-8")
        lua.write_text("local channel = '大脚世界频道'\n", encoding="utf-8")
        self.assertTrue(supports_forever(source))

        with redirect_stdout(io.StringIO()):
            install(self.base, self.client, ["BigFootWorldJoin"])

        target = self.client / "Interface/AddOns/BigFootWorldJoin"
        manifest = json.loads((self.base / "install-manifest.json").read_text(encoding="utf-8"))
        self.assertEqual(manifest["updated_addons"], ["BigFootWorldJoin"])
        self.assertEqual(manifest["addons"]["BigFootWorldJoin"]["files"], 2)
        expected_hashes = {
            "BigFootWorldJoin.toc": hashlib.sha256(toc.read_bytes()).hexdigest(),
            "WorldChannel.lua": hashlib.sha256(lua.read_bytes()).hexdigest(),
        }
        self.assertEqual(manifest["addons"]["BigFootWorldJoin"]["sha256"], expected_hashes)
        self.assertEqual((target / "BigFootWorldJoin.toc").read_bytes(), toc.read_bytes())
        self.assertEqual((target / "WorldChannel.lua").read_bytes(), lua.read_bytes())
        self.assertFalse(self.target.exists())

    def test_all_custom_installs_all_four_addons_in_one_pass(self):
        expected_addons = ["NaiMaAssist", "WoWMCP", "AuctionScanForever", "BigFootWorldJoin"]
        self.assertEqual(CUSTOM_ADDONS, expected_addons)
        self.assertEqual(LOCAL_ADDONS, set(expected_addons))

        for name in expected_addons:
            source = self.base / name
            source.mkdir(exist_ok=True)
            (source / f"{name}.toc").write_text("## Interface: 16001\n", encoding="utf-8")

        selected = parse_args(["--all-custom"])
        self.assertEqual(selected, expected_addons)
        with redirect_stdout(io.StringIO()):
            install(self.base, self.client, selected)

        backups = list((self.base / "backups").iterdir())
        self.assertEqual(len(backups), 1)
        manifest = json.loads((self.base / "install-manifest.json").read_text(encoding="utf-8"))
        self.assertEqual(manifest["updated_addons"], expected_addons)
        self.assertEqual(set(manifest["addons"]), set(expected_addons))
        for name in expected_addons:
            installed_toc = self.client / "Interface/AddOns" / name / f"{name}.toc"
            self.assertTrue(installed_toc.is_file())
            self.assertEqual(
                manifest["addons"][name]["sha256"],
                {f"{name}.toc": hashlib.sha256(installed_toc.read_bytes()).hexdigest()},
            )

    def test_cli_argument_parsing_for_worldchat_and_all_custom(self):
        self.assertEqual(parse_args(["--worldchat-only"]), ["BigFootWorldJoin"])
        self.assertEqual(
            parse_args(["--all-custom"]),
            ["NaiMaAssist", "WoWMCP", "AuctionScanForever", "BigFootWorldJoin"],
        )
        self.assertEqual(parse_args(["--custom-only"]), ["NaiMaAssist"])
        self.assertEqual(parse_args(["--mcp-only"]), ["WoWMCP"])
        self.assertEqual(parse_args(["--auctions-only"]), ["AuctionScanForever"])
        self.assertEqual(parse_args([]), ADDONS)

        for conflicting in (
            ["--worldchat-only", "--all-custom"],
            ["--custom-only", "--worldchat-only"],
            ["--mcp-only", "--all-custom"],
        ):
            with self.subTest(conflicting=conflicting), redirect_stderr(io.StringIO()):
                with self.assertRaises(SystemExit):
                    parse_args(conflicting)

    def test_all_custom_help_text_avoids_atomic_claim(self):
        help_text = " ".join(build_parser().format_help().split())
        self.assertIn("with a single backup and SHA-256 verification pass", help_text)
        self.assertNotIn("atomic backup", help_text)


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


class WorldChannelLuaTests(unittest.TestCase):
    LUA_HARNESS_HEADER = r"""
local addonPath = arg[1]
local SECRET = setmetatable({}, {
    __index = function() error("secret value indexed") end,
    __concat = function() error("secret value concatenated") end,
    __lt = function() error("secret value compared (<)") end,
    __le = function() error("secret value compared (<=)") end,
    __tostring = function() error("secret value tostring") end,
})

local function newEnv(opts)
    opts = opts or {}
    local state = {
        channelId = opts.channelId or 0,
        messages = {},
        joinCalls = {},
        addChannelCalls = {},
        globalAddChannelCalls = {},
        timers = {},
        registeredEvents = {},
        windowChannels = opts.windowChannels or {},
        frameNames = opts.frameNames or {},
        onEvent = nil,
        eventFrame = nil,
    }

    local env = {}
    setmetatable(env, { __index = _G })
    env._G = env
    env.SECRET = SECRET
    env.NUM_CHAT_WINDOWS = opts.numChatWindows or 10
    env.SlashCmdList = {}

    env.issecretvalue = function(v)
        return rawequal(v, SECRET)
    end

    env.CreateFrame = function()
        local f = {}
        function f:RegisterEvent(ev)
            state.registeredEvents[ev] = true
        end
        function f:SetScript(name, fn)
            if name == "OnEvent" then
                state.onEvent = fn
            end
        end
        state.eventFrame = f
        return f
    end

    env.C_Timer = {
        After = function(delay, fn)
            table.insert(state.timers, { delay = delay, fn = fn })
        end,
    }

    local defaultFrame = {
        channelList = opts.defaultChannelList or {},
        GetID = function() return 1 end,
        AddMessage = function(_, msg)
            table.insert(state.messages, msg)
        end,
    }
    if opts.useMethodAddChannel ~= false then
        defaultFrame.AddChannel = function(self, name)
            table.insert(state.addChannelCalls, { frame = self, name = name })
            if not opts.silentAddFailure then
                table.insert(self.channelList, name)
                state.windowChannels[1] = state.windowChannels[1] or {}
                table.insert(state.windowChannels[1], name)
            end
        end
    end
    env.DEFAULT_CHAT_FRAME = defaultFrame
    env.ChatFrame1 = defaultFrame

    if opts.chatFrames then
        for idx, cf in pairs(opts.chatFrames) do
            env["ChatFrame" .. idx] = cf
        end
    end

    if opts.useGlobalAddChannel then
        env.ChatFrame_AddChannel = function(chatFrame, name)
            table.insert(state.globalAddChannelCalls, { frame = chatFrame, name = name })
            if not opts.silentAddFailure then
                chatFrame.channelList = chatFrame.channelList or {}
                table.insert(chatFrame.channelList, name)
            end
        end
    else
        env.ChatFrame_AddChannel = nil
    end

    env.GetChannelName = function(name)
        if name == "大脚世界频道" then
            return state.channelId
        end
        return 0
    end

    env.GetChatWindowChannels = function(frameId)
        local list = state.windowChannels[frameId]
        if not list then
            return
        end
        return unpack(list)
    end

    env.GetChatWindowInfo = function(frameId)
        return state.frameNames[frameId]
    end

    env.JoinPermanentChannel = function(name, password, frameId)
        table.insert(state.joinCalls, { name = name, password = password, frameId = frameId })
        if opts.syncJoinId then
            state.channelId = opts.syncJoinId
        end
    end

    local chunk, err = loadfile(addonPath)
    assert(chunk, err)
    setfenv(chunk, env)
    chunk()

    function state:fireEvent(event, ...)
        assert(self.registeredEvents[event], "event not registered: " .. tostring(event))
        assert(self.onEvent, "OnEvent script missing")
        self.onEvent(self.eventFrame, event, ...)
    end

    function state:runTimers()
        local pending = self.timers
        self.timers = {}
        for i = 1, #pending do
            pending[i].fn()
        end
    end

    function state:slash(msg)
        env.SlashCmdList.BIGFOOTWORLDJOIN(msg or "")
    end

    return env, state
end
"""

    def run_lua(self, body):
        script = self.LUA_HARNESS_HEADER + "\n" + body
        result = subprocess.run(
            ["lua5.1", "-", str(WORLD_CHANNEL_LUA)],
            input=script,
            text=True,
            capture_output=True,
            check=False,
        )
        if result.returncode != 0:
            self.fail(f"lua5.1 failed (rc={result.returncode}):\nSTDOUT:\n{result.stdout}\nSTDERR:\n{result.stderr}")

    def test_zone_transition_does_not_rejoin_or_hijack(self):
        self.run_lua(
            r"""
            local _, st = newEnv({ channelId = 0 })

            -- Zone / instance loading screen (false, false) must be ignored
            st:fireEvent("PLAYER_ENTERING_WORLD", false, false)
            assert(#st.timers == 0, "zone transition must not schedule auto-join timer")
            assert(#st.joinCalls == 0, "zone transition must not call JoinPermanentChannel")
            assert(#st.addChannelCalls == 0, "zone transition must not call AddChannel")

            -- Initial login (true, false) triggers auto-join
            st:fireEvent("PLAYER_ENTERING_WORLD", true, false)
            assert(#st.timers == 1, "initial login must schedule auto-join timer")
            st:runTimers()
            assert(#st.joinCalls == 1, "initial login timer must send JoinPermanentChannel")
            assert(st.joinCalls[1].frameId == 1, "expected frameId 1 passed to JoinPermanentChannel")

            -- Subsequent zone transition after login must not re-join
            st.channelId = 0
            st:fireEvent("PLAYER_ENTERING_WORLD", false, false)
            assert(#st.timers == 0, "subsequent zone transition must not schedule timer")
            assert(#st.joinCalls == 1, "subsequent zone transition must not re-join")

            -- Minimal mock with (nil, nil) allows once per session only
            local _, minimal = newEnv({ channelId = 0 })
            minimal:fireEvent("PLAYER_ENTERING_WORLD")
            assert(#minimal.timers == 1, "minimal nil/nil mock must allow once")
            minimal:runTimers()
            minimal:fireEvent("PLAYER_ENTERING_WORLD")
            assert(#minimal.timers == 0, "minimal nil/nil mock must not re-run")
            """
        )

    def test_async_join_waits_for_channel_notice_and_uses_frame_method(self):
        self.run_lua(
            r"""
            local env, st = newEnv({
                channelId = 0,
                useMethodAddChannel = true,
                useGlobalAddChannel = false,
            })
            assert(env.ChatFrame_AddChannel == nil, "global ChatFrame_AddChannel should be absent")

            -- Manual /bfworld sends async join without prematurely attaching or claiming attached
            st:slash("")
            assert(#st.joinCalls == 1, "expected 1 JoinPermanentChannel call")
            assert(st.joinCalls[1].name == "大脚世界频道")
            assert(st.joinCalls[1].frameId == 1, "expected frameId 1")
            assert(#st.addChannelCalls == 0, "must not attach before server confirms join")
            assert(#st.messages == 1, "expected 1 pending message")
            assert(st.messages[1]:find("等待服务器确认后自动添加到主聊天窗口", 1, true),
                "unexpected pending message: " .. tostring(st.messages[1]))
            assert(not st.messages[1]:find("已添加到主聊天窗口", 1, true),
                "must not claim attached before confirmation")

            -- Unrelated channel notice must not attach or clear pending flag
            st:fireEvent("CHAT_MSG_CHANNEL_NOTICE", "YOU_JOINED", "", "", "2. 交易", "", "", 0, 2, "交易")
            assert(#st.addChannelCalls == 0, "unrelated channel must not trigger attach")

            -- Server confirms join for 大脚世界频道
            st.channelId = 4
            st:fireEvent("CHAT_MSG_CHANNEL_NOTICE", "YOU_JOINED", "", "", "4. 大脚世界频道", "", "", 0, 4, "大脚世界频道")
            assert(#st.addChannelCalls == 1, "expected chatFrame:AddChannel call after YOU_JOINED")
            assert(st.addChannelCalls[1].name == "大脚世界频道")
            assert(#st.messages == 2, "expected confirmation message after YOU_JOINED")
            assert(st.messages[2]:find("已加入并添加到主聊天窗口", 1, true),
                "unexpected confirm message: " .. tostring(st.messages[2]))

            -- Duplicate YOU_JOINED after pending cleared must be a no-op
            st:fireEvent("CHAT_MSG_CHANNEL_NOTICE", "YOU_JOINED", "", "", "4. 大脚世界频道", "", "", 0, 4, "大脚世界频道")
            assert(#st.addChannelCalls == 1, "must not re-attach after pending flag cleared")
            assert(#st.messages == 2, "must not spam confirmation")

            -- Fallback to global ChatFrame_AddChannel when method is absent, via YOU_CHANGED
            local _, fb = newEnv({
                channelId = 0,
                useMethodAddChannel = false,
                useGlobalAddChannel = true,
            })
            fb:slash("")
            assert(#fb.globalAddChannelCalls == 0)
            fb.channelId = 5
            fb:fireEvent("CHAT_MSG_CHANNEL_NOTICE", "YOU_CHANGED", "", "", "5. 大脚世界频道", "", "", 0, 5, nil)
            assert(#fb.globalAddChannelCalls == 1, "expected global ChatFrame_AddChannel fallback")
            assert(fb.messages[2]:find("已加入并添加到主聊天窗口", 1, true))

            -- Silent attachment failure must never falsely claim attached
            local _, failSt = newEnv({
                channelId = 4,
                useMethodAddChannel = true,
                silentAddFailure = true,
            })
            failSt:slash("")
            assert(#failSt.addChannelCalls == 1)
            assert(failSt.messages[1]:find("未能添加到主聊天窗口", 1, true),
                "must report failure when attachment is not confirmed: " .. tostring(failSt.messages[1]))
            assert(not failSt.messages[1]:find("已添加到主聊天窗口", 1, true))
            """
        )

    def test_respects_custom_chat_frame_and_alachat_tab(self):
        self.run_lua(
            r"""
            -- Case 1: Already joined and shown in ChatFrame3.channelList (alaChat/custom tab)
            local _, st1 = newEnv({
                channelId = 4,
                chatFrames = {
                    [3] = {
                        name = "世界频道",
                        channelList = { "大脚世界频道" },
                    },
                },
            })
            st1:fireEvent("PLAYER_ENTERING_WORLD", true, false)
            st1:runTimers()
            assert(#st1.joinCalls == 0, "already joined must not re-join")
            assert(#st1.addChannelCalls == 0, "must NOT duplicate into DEFAULT_CHAT_FRAME when shown in ChatFrame3")

            -- Manual /bfworld reports ChatFrame3 instead of duplicating into DEFAULT_CHAT_FRAME
            st1:slash("")
            assert(#st1.addChannelCalls == 0, "manual /bfworld must not duplicate when already shown in ChatFrame3")
            assert(st1.messages[1]:find("聊天窗口 3", 1, true),
                "expected ChatFrame3 reported: " .. tostring(st1.messages[1]))

            -- /bfworld status also reports ChatFrame3
            st1:slash("status")
            assert(st1.messages[2]:find("聊天窗口 3", 1, true),
                "expected status to report ChatFrame3: " .. tostring(st1.messages[2]))

            -- Case 2: Not joined yet, but GetChatWindowChannels(3) already has 大脚世界频道
            local _, st2 = newEnv({
                channelId = 0,
                windowChannels = {
                    [3] = { "大脚世界频道" },
                },
                frameNames = {
                    [3] = "世界",
                },
            })
            st2:fireEvent("PLAYER_ENTERING_WORLD", false, true)
            st2:runTimers()
            assert(#st2.joinCalls == 1, "reload should join when not yet in channel")
            assert(st2.joinCalls[1].frameId == 3,
                "must pass existing frameId 3 (not 1) to JoinPermanentChannel: got " .. tostring(st2.joinCalls[1].frameId))
            st2.channelId = 4
            st2:fireEvent("CHAT_MSG_CHANNEL_NOTICE", "YOU_JOINED", "", "", "4. 大脚世界频道", "", "", 0, 4, "大脚世界频道")
            assert(#st2.addChannelCalls == 0, "must NOT attach to DEFAULT_CHAT_FRAME when GetChatWindowChannels(3) has channel")
            """
        )

    def test_secret_values_in_events_never_error(self):
        self.run_lua(
            r"""
            local env, st = newEnv({ channelId = 0 })

            -- Secret args in PLAYER_ENTERING_WORLD must not error or trigger auto-join
            st:fireEvent("PLAYER_ENTERING_WORLD", env.SECRET, false)
            st:fireEvent("PLAYER_ENTERING_WORLD", env.SECRET, env.SECRET)
            assert(#st.timers == 0, "secret PLAYER_ENTERING_WORLD args must not trigger auto-join")

            -- Trigger a pending async join so CHAT_MSG_CHANNEL_NOTICE inspects all args
            st:slash("")
            assert(#st.joinCalls == 1)

            -- Secret values in every position of CHAT_MSG_CHANNEL_NOTICE must not error
            st:fireEvent("CHAT_MSG_CHANNEL_NOTICE", env.SECRET, env.SECRET, env.SECRET, env.SECRET,
                env.SECRET, env.SECRET, env.SECRET, env.SECRET, env.SECRET)
            st:fireEvent("CHAT_MSG_CHANNEL_NOTICE", "YOU_JOINED", "", "", env.SECRET, "", "", 0, env.SECRET, env.SECRET)
            assert(#st.addChannelCalls == 0, "secret channel notice must not attach")

            -- Valid YOU_JOINED afterwards still works cleanly (even with secret channelIndex)
            st.channelId = 4
            st:fireEvent("CHAT_MSG_CHANNEL_NOTICE", "YOU_JOINED", "", "", "4. 大脚世界频道", "", "", 0, env.SECRET, "大脚世界频道")
            assert(#st.addChannelCalls == 1, "valid notice after secret notices must still attach")
            assert(st.messages[2]:find("已加入并添加到主聊天窗口", 1, true))
            """
        )

    def test_baozi_emote_assets_match_lua_table(self):
        import re

        addon_dir = WORLD_CHANNEL_LUA.parent
        emote_dir = addon_dir / "Textures" / "Emote"
        self.assertTrue((addon_dir / "Textures" / "roll_normal.blp").is_file())
        self.assertTrue((addon_dir / "Textures" / "emote_normal.blp").is_file())
        actual_names = {p.name for p in emote_dir.iterdir() if p.is_file()}
        lua = (addon_dir / "Emotes.lua").read_text(encoding="utf-8")
        referenced = re.findall(r'file\s*=\s*"([^"]+)"', lua)
        self.assertEqual(len(referenced), 52)
        for stem in referenced:
            self.assertIn(f"{stem}.tga", actual_names)

    def test_chat_bar_roll_and_baozi_emotes_runtime(self):
        script = r"""
local addonDir = arg[1]
local SECRET = setmetatable({}, {
    __tostring = function() error("secret touched") end,
    __index = function() error("secret indexed") end,
})
local createdFrames = {}
local filters = {}
local openedChats = {}
local rolls = {}
local activated = 0
local deactivated = 0
local inserted = {}
local shiftDown = false
local instanceGroup = false

local editBox = {
    focused = false,
    text = "",
    attrs = {},
    HasFocus = function(self) return self.focused end,
    GetText = function(self) return self.text end,
    SetText = function(self, t) self.text = t end,
    GetAttribute = function(self, k) return self.attrs[k] end,
    Insert = function(self, s)
        self.text = self.text .. s
        table.insert(inserted, s)
    end,
}

local function makeWidget(kind, name, parent)
    local w = {
        kind = kind, name = name, parent = parent, shown = true,
        scripts = {}, children = {}, points = {},
    }
    function w:SetSize(width, height) self.w, self.h = width, height end
    function w:SetPoint(...) table.insert(self.points, { ... }) end
    function w:ClearAllPoints() self.points = {} end
    function w:SetFrameStrata(s) self.strata = s end
    function w:SetClampedToScreen(v) self.clamped = v end
    function w:SetMovable(v) self.movable = v end
    function w:EnableMouse(v) self.mouse = v end
    function w:RegisterForDrag(...) end
    function w:RegisterForClicks(...) end
    function w:RegisterEvent(e) self.events = self.events or {}; self.events[e] = true end
    function w:SetScript(k, fn) self.scripts[k] = fn end
    function w:Show() self.shown = true end
    function w:Hide() self.shown = false end
    function w:IsShown() return self.shown end
    function w:CreateTexture()
        return {
            SetAllPoints = function() end,
            SetPoint = function() end,
            SetWidth = function() end,
            SetHeight = function() end,
            SetColorTexture = function() end,
            SetTexture = function() end,
        }
    end
    function w:CreateFontString()
        local fs = {}
        function fs:SetFont() end
        function fs:SetPoint() end
        function fs:SetText(t) self.text = t end
        function fs:SetTextColor(...) self.color = { ... } end
        return fs
    end
    if parent and parent.children then
        table.insert(parent.children, w)
    end
    if name then createdFrames[name] = w end
    return w
end

local env = setmetatable({
    issecretvalue = function(v) return rawequal(v, SECRET) end,
    UIParent = makeWidget("Frame", "UIParent"),
    DEFAULT_CHAT_FRAME = makeWidget("ScrollingMessageFrame", "ChatFrame1"),
    UISpecialFrames = {},
    SlashCmdList = {},
    LE_PARTY_CATEGORY_INSTANCE = 2,
    IsShiftKeyDown = function() return shiftDown end,
    IsInGroup = function(cat) return cat == 2 and instanceGroup end,
    RandomRoll = function(a, b) table.insert(rolls, { a, b }) end,
    SendChatMessage = function() error("SendChatMessage must never be hooked or called") end,
    GetChannelName = function(name)
        if name == "大脚世界频道" then return 4 end
        if name == "综合" then return 1 end
        if name == "交易" then return 2 end
        return 0
    end,
    ChatFrameUtil = {
        AddMessageEventFilter = function(ev, fn) filters[ev] = fn end,
        GetActiveWindow = function() return editBox.focused and editBox or nil end,
        ChooseBoxForSend = function() return editBox end,
        ActivateChat = function(eb) activated = activated + 1; eb.focused = true end,
        DeactivateChat = function(eb) deactivated = deactivated + 1; eb.focused = false end,
        OpenChat = function(txt)
            table.insert(openedChats, txt)
            editBox.focused = true
            editBox.text = txt
            if txt:match("^/s ") then editBox.attrs.chatType = "SAY"
            elseif txt:match("^/p ") then editBox.attrs.chatType = "PARTY"
            elseif txt:match("^/ra ") then editBox.attrs.chatType = "RAID"
            elseif txt:match("^/i ") then editBox.attrs.chatType = "INSTANCE_CHAT"
            elseif txt:match("^/g ") then editBox.attrs.chatType = "GUILD"
            elseif txt:match("^/(%d+) ") then
                editBox.attrs.chatType = "CHANNEL"
                editBox.attrs.channelTarget = tonumber(txt:match("^/(%d+) "))
            end
        end,
        ParseText = function(eb)
            table.insert(openedChats, eb.text)
            if eb.text:match("^/p ") then eb.attrs.chatType = "PARTY"
            elseif eb.text:match("^/ra ") then eb.attrs.chatType = "RAID"
            elseif eb.text:match("^/i ") then eb.attrs.chatType = "INSTANCE_CHAT"
            elseif eb.text:match("^/(%d+) ") then
                eb.attrs.chatType = "CHANNEL"
                eb.attrs.channelTarget = tonumber(eb.text:match("^/(%d+) "))
            end
        end,
    },
    CreateFrame = makeWidget,
}, { __index = _G })
env._G = env
env.DEFAULT_CHAT_FRAME.AddMessage = function() end
env.DEFAULT_CHAT_FRAME.GetID = function() return 1 end

local ns = {}
for _, file in ipairs({ "WorldChannel.lua", "Emotes.lua", "ChatBar.lua" }) do
    local chunk, err = loadfile(addonDir .. "/" .. file)
    assert(chunk, err)
    setfenv(chunk, env)
    chunk("BigFootWorldJoin", ns)
end

-- Verify incoming Baozi emote filter (zero blocking, zero SendChatMessage hook, secret-safe)
assert(filters.CHAT_MSG_CHANNEL, "CHAT_MSG_CHANNEL filter missing")
assert(filters.CHAT_MSG_SAY, "CHAT_MSG_SAY filter missing")
local blocked, out1 = filters.CHAT_MSG_CHANNEL(nil, "CHAT_MSG_CHANNEL", "打本啦{大笑}{Biglaugh}{rt8}{骷髅}")
assert(blocked == false)
assert(out1:find("Textures\\Emote\\biglaugh:0|t", 1, true), "Chinese Baozi token failed: " .. tostring(out1))
assert(out1:find("UI%-RaidTargetingIcon_8:0|t"), "Raid icon token failed: " .. tostring(out1))
local blocked2, out2 = filters.CHAT_MSG_CHANNEL(nil, "CHAT_MSG_CHANNEL", "普通消息无表情")
assert(blocked2 == false and out2 == "普通消息无表情")
local blocked3, out3 = filters.CHAT_MSG_CHANNEL(nil, "CHAT_MSG_CHANNEL", SECRET)
assert(blocked3 == false and rawequal(out3, SECRET), "secret message must pass through untouched")

-- Initialize chat bar and test channel switching, Roll, and Baozi picker
local bar = ns.InitChatBar()
assert(bar and bar:IsShown(), "chat bar should be shown by default")
bar.buttons.say.scripts.OnClick(bar.buttons.say, "LeftButton")
assert(openedChats[#openedChats] == "/s ")
-- Preserve typed text when switching channels mid-sentence
editBox.text = "/s 来治疗"
bar.buttons.party.scripts.OnClick(bar.buttons.party, "LeftButton")
assert(openedChats[#openedChats] == "/p 来治疗", "mid-sentence text lost: " .. tostring(openedChats[#openedChats]))
-- Clicking same active channel toggles editBox closed
bar.buttons.party.scripts.OnClick(bar.buttons.party, "LeftButton")
assert(deactivated == 1 and not editBox.focused)
-- World channel and Raid/Instance auto-switching
bar.buttons.world.scripts.OnClick(bar.buttons.world, "LeftButton")
assert(openedChats[#openedChats] == "/4 ")
editBox.focused = false
instanceGroup = true
bar.buttons.raid.scripts.OnClick(bar.buttons.raid, "LeftButton")
assert(openedChats[#openedChats] == "/i ")

-- Roll button
bar.buttons.roll.scripts.OnClick(bar.buttons.roll, "LeftButton")
assert(#rolls == 1 and rolls[1][1] == 1 and rolls[1][2] == 100)

-- Emote picker inserts plain {星形} / {天使} tokens without hooking SendChatMessage
bar.buttons.emote.scripts.OnClick(bar.buttons.emote, "LeftButton")
local picker = createdFrames.BigFootWorldJoinEmotePicker
assert(picker and picker:IsShown() and #picker.children == 60)
shiftDown = true
picker.children[1].scripts.OnClick(picker.children[1], "LeftButton")
assert(inserted[1] == "{星形}" and picker:IsShown(), "Shift-click should keep picker open")
shiftDown = false
picker.children[9].scripts.OnClick(picker.children[9], "LeftButton")
assert(inserted[2] == "{天使}" and not picker:IsShown(), "normal click should insert Baozi token and hide picker")

-- Slash commands /bfworld bar and /bfworld reset
env.SlashCmdList.BIGFOOTWORLDJOIN("bar")
assert(not bar:IsShown() and env.BigFootWorldJoinDB.barHidden == true)
env.SlashCmdList.BIGFOOTWORLDJOIN("reset")
assert(bar:IsShown() and env.BigFootWorldJoinDB.barHidden == false and env.BigFootWorldJoinDB.barPos == nil)
"""
        result = subprocess.run(
            ["lua5.1", "-", str(WORLD_CHANNEL_LUA.parent)],
            input=script,
            text=True,
            capture_output=True,
        )
        self.assertEqual(result.returncode, 0, msg=f"Lua test failed:\nSTDOUT:\n{result.stdout}\nSTDERR:\n{result.stderr}")
