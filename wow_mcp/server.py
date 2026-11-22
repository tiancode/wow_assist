# /// script
# requires-python = ">=3.11"
# dependencies = ["mcp>=2.3,<3", "pillow>=10.4", "zxing-cpp>=2.3,<4", "python-xlib>=0.33; sys_platform == 'linux'"]
# ///
"""Read-only WoW Forever tools for an existing MCP harness. Transport: stdio."""
import asyncio
import base64
from contextlib import closing, contextmanager
from io import BytesIO
import json
from threading import Event, Lock, Thread
import time
from typing import Annotated, Any, Literal

from mcp import Client
from mcp.server import MCPServer
from mcp.server.mcpserver.exceptions import ToolError
from mcp.types import CallToolResult, ImageContent, TextContent, ToolAnnotations
from PIL import Image
from pydantic import Field, StringConstraints

from addon_state import Fragment, LiveFrames, decode_state, read_panel
from catalog import CatalogCache
from game_files import client_dir, file_info, log_file, recent_events, saved_frame, screenshot_file
from game_window import WindowCapture, live_frame


server = MCPServer("wow-infinite", version="2.3.2", instructions=(
    "为玩《魔兽世界：无限》的玩家提供只读查询。角色、位置、目标、战斗和追踪任务优先用 wow_player_state。"
    "本人蓝量、图腾和队伍也在实时快照中。完整任务、物品、技能、配方和商人用 wow_collection，"
    "synchronizing 表示还在收集同一版分片。需要看界面时用 wow_screenshot。区分实时窗口、旧截图、日志和公开资料。"
    "闲聊可直接回答。公开资料查询仅传游戏名词、记录编号或游戏地点，回答保留资料来源链接。"
))
LOCAL = ToolAnnotations(read_only_hint=True, open_world_hint=False)
PUBLIC = ToolAnnotations(read_only_hint=True, open_world_hint=True)
DATABASE = "https://wuxianwow.com/mcp"
Keyword = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=80)]
SearchLimit = Annotated[int, Field(ge=1, le=20)]
_panel_box = None
_capture_lock = Lock()
_fixed_capture_finished = None
_catalog = CatalogCache()
_live_frames = LiveFrames()
_sampling = False
_sample_error = None
_sample_state = None


def _sample_loop(stop):
    global _sample_error, _sample_state
    with closing(WindowCapture()) as capture:
        while not stop.is_set():
            with _capture_lock:
                try:
                    _sample_state = _capture_state(capture.read)
                    _sample_error = None
                    delay = .065
                except (OSError, ValueError) as exc:
                    _sample_state = None
                    _sample_error = str(exc)
                    delay = 1
            stop.wait(delay)

@server.tool(annotations=LOCAL)
def wow_status() -> dict[str, Any]:
    """检查本机无限服目录、最近战斗日志和游戏截图的文件时间。安装状态与在线状态是独立的。"""
    directory = client_dir()
    return {"client_dir": str(directory), "wow_executable_found": (directory / "Wow.exe").is_file(),
            "addon_installed": (directory / "Interface/AddOns/WoWMCP/WoWMCP.toc").is_file(),
            "latest_combat_log": file_info(log_file()), "latest_saved_screenshot": file_info(screenshot_file())}


@server.tool(annotations=LOCAL)
def wow_screenshot(source: Literal["live", "saved"] = "live") -> CallToolResult:
    """看玩家的游戏。live 按需截取当前魔兽窗口，saved 读取游戏最近保存的截图。返回带时间的图片。"""
    try:
        metadata, image = live_frame() if source == "live" else saved_frame()
    except (OSError, ValueError) as exc:
        raise ToolError(str(exc)) from exc
    metadata["original_size"] = list(image.size)
    image.thumbnail((1920, 1080), Image.Resampling.LANCZOS)
    metadata["image_size"] = list(image.size)
    output = BytesIO()
    image.save(output, "JPEG", quality=88, subsampling=0)
    return CallToolResult(content=[
        TextContent(text=json.dumps(metadata, ensure_ascii=False)),
        ImageContent(data=base64.b64encode(output.getvalue()).decode("ascii"), mime_type="image/jpeg"),
    ])


def _capture_state(capture=None):
    global _panel_box
    if capture is None:
        capture = live_frame
    state = None
    if _panel_box is not None:
        _, crop = capture(box=_panel_box)
        try:
            state = decode_state(crop)
        except ValueError:
            pass  # Rediscover after movement or a change in the symbol dimensions.
    if state is None:
        _, frame = capture()
        state, _panel_box = read_panel(frame)
    if isinstance(state,Fragment):
        if _live_frames.switch(state.session):
            _catalog.observe(None)
        if state.section == "live":
            new = _live_frames.add(state)
            if new is not None:
                try:
                    _catalog.observe(new.pop("catalog"))
                except ValueError as exc:
                    new["collection_error"] = str(exc)
        else:
            try:
                _catalog.accept_fixed(state)
            except ValueError:
                pass  # The low-priority section records its retry reason; live data is independent.
        return _live_frames.current(time.time())
    _live_frames.switch(None)
    directory = state.pop("catalog", None)
    try:
        _catalog.observe(directory)
    except ValueError as exc:
        state["collection_error"] = str(exc)
    return state


@contextmanager
def _state_poll():
    global _fixed_capture_finished
    requested_at = time.monotonic_ns()
    with _capture_lock:
        if _sampling:
            if _sample_error:
                raise ValueError(_sample_error)
            yield _live_frames.current(time.time()) if _live_frames.session else _sample_state
            return
        # A fixed QR frame decoded while this poll was waiting has already
        # advanced the shared assemblers. Recheck the sample's age for this caller.
        if _fixed_capture_finished is not None and requested_at < _fixed_capture_finished:
            state = _live_frames.current(time.time())
        else:
            _fixed_capture_finished = None
            state = _capture_state()
            if _live_frames.session is not None:
                _fixed_capture_finished = time.monotonic_ns()
        yield state


@server.tool(annotations=LOCAL)
def wow_player_state() -> dict[str, Any]:
    """读取当前角色、法力、四系图腾、目标、区域、战斗、队伍与减益及追踪任务摘要。缺少的字段为未知。"""
    started = time.monotonic()
    deadline = started+9
    try:
        while True:
            with _state_poll() as state:
                recent = _sampling or not _live_frames.session or _live_frames.completed >= started-1
            if state is not None and recent:
                return state
            if time.monotonic() >= deadline:
                raise ValueError("实时快照暂未收齐或已过期，请保持二维码可见后重试。")
            time.sleep(.065)
    except (OSError, ValueError) as exc:
        raise ToolError(str(exc)) from exc


@server.tool(annotations=LOCAL)
def wow_collection(section: Literal["group", "totems", "quests", "inventory", "equipment", "spells", "professions", "merchant"],
                   query: Annotated[str, Field(max_length=100)] = "",
                   offset: Annotated[int, Field(ge=0)] = 0, limit: Annotated[int, Field(ge=1, le=100)] = 30,
                   wait_seconds: Annotated[int, Field(ge=0, le=45)] = 15) -> dict[str, Any]:
    """查询玩家自己的完整清单，可按中文名、物品或技能 ID 过滤及分页。spells 附本次公开冷却，
    professions 附专业与配方材料，merchant 仅指当前商人。未收齐分片时返回进度，可在同一连接继续查询。"""
    started = time.monotonic()
    deadline = started + wait_seconds
    try:
        while True:
            with _state_poll() as state:
                if state is not None and state.get("collection_error") and section not in ("group", "totems"):
                    raise ValueError(state["collection_error"])
                if state is None or (not _sampling and wait_seconds and _live_frames.session and _live_frames.completed < started-1):
                    result = {"section":section,"status":"synchronizing","stage":"live",
                              "received_pages":len(_live_frames.parts)}
                else:
                    result = _catalog.result(section, state, query, offset, limit)
                interval = .065 if _live_frames.session else .5
            remaining = deadline - time.monotonic()
            if result["status"] != "synchronizing" or remaining <= 0:
                return result
            time.sleep(min(interval, remaining))
    except (OSError, ValueError) as exc:
        raise ToolError(str(exc)) from exc


@server.tool(annotations=LOCAL)
def wow_recent_combat(limit: Annotated[int, Field(ge=1, le=100)] = 20,
                      event_type: Keyword | None = None, name: Keyword | None = None) -> dict[str, Any]:
    """读最近战斗日志的末尾，按发生顺序返回事件。可按事件类型（如 UNIT_DIED）或角色、技能名筛选。"""
    try:
        return recent_events(limit, event_type, name)
    except (OSError, ValueError) as exc:
        raise ToolError(str(exc)) from exc


async def guide_query(tool: str, arguments: dict) -> CallToolResult:
    try:
        async with asyncio.timeout(18):
            async with Client(DATABASE, read_timeout_seconds=12) as guide:
                result = await guide.call_tool(tool, arguments)
    except Exception as exc:
        raise ToolError("无限图鉴当前无法完成查询。请稍后重试。https://wuxianwow.com/ai") from exc
    return CallToolResult(content=[*result.content, TextContent(text="资料来源：https://wuxianwow.com")],
                          is_error=result.is_error)


@server.tool(annotations=PUBLIC)
async def wow_search(query: Keyword, kind: Literal["all", "recipe", "item", "quest", "npc", "instance",
                                                   "map", "page"] = "all", limit: SearchLimit = 6) -> CallToolResult:
    """用中文关键词搜索国服无限图鉴中的任务、NPC、物品、配方、副本和地图。用结果编号查询详情。"""
    return await guide_query("search", {"query": query, "kind": kind, "limit": limit})


@server.tool(annotations=PUBLIC)
async def wow_details(record_id: Annotated[str, Field(pattern=r"^[a-z][a-z0-9_]*:[\w./-]+$", max_length=128)]) -> CallToolResult:
    """查询无限图鉴的具体游戏记录。传入 search 返回的编号，例如 item:12359 或 quest:2。"""
    return await guide_query("fetch", {"id": record_id, "format": "markdown"})


@server.tool(annotations=PUBLIC)
async def wow_route(start: Keyword, destination: Keyword, faction: Literal["联盟", "部落"] | None = None) -> CallToolResult:
    """查询无限服两个游戏地点之间的路线。起终点可用区域、城镇、副本或飞行点名称。"""
    arguments = {"route_from": start, "route_to": destination}
    if faction:
        arguments["faction"] = faction
    return await guide_query("atlas", arguments)


@server.tool(annotations=PUBLIC)
async def wow_lore(query: Keyword, limit: SearchLimit = 4) -> CallToolResult:
    """边玩边聊人物、地名或故事时，查无限服时间线内的背景资料。"""
    return await guide_query("lore_search", {"query": query, "limit": limit})


if __name__ == "__main__":
    _sampling = True
    stop = Event()
    reader = Thread(target=_sample_loop, args=(stop,), name="wow-qr-reader", daemon=True)
    reader.start()
    try:
        server.run(transport="stdio")
    finally:
        stop.set()
        reader.join(timeout=2)
