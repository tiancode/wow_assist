# /// script
# requires-python = ">=3.11"
# dependencies = ["mcp>=2.3,<3", "pillow>=10.4", "zxing-cpp>=2.3,<4", "python-xlib>=0.33; sys_platform == 'linux'"]
# ///
"""Read-only WoW Forever tools, with a stdio entry point."""
import asyncio
import base64
from contextlib import closing, contextmanager
from io import BytesIO
import json
import sqlite3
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
from game_files import client_dir, file_info, log_file, recent_events, saved_frame, screenshot_file, utc_time
from game_window import WindowCapture, live_frame
from world_chat_db import WorldChatStore


server = MCPServer("wow-infinite", version="2.4.0", instructions=(
    "为玩《魔兽世界：无限》的玩家提供只读查询。角色、位置、目标、战斗和追踪任务优先用 wow_player_state。"
    "本人蓝量、图腾和队伍也在实时快照中。完整任务、物品、技能、配方、商人和大脚世界频道最近喊话（world_chat）用 wow_collection，"
    "synchronizing 表示还在收集同一版分片。检索历史世界频道聊天用 wow_world_chat_history，"
    "统计热门副本组队或提取世界频道金币报价用 wow_world_chat_analytics。需要看界面时用 wow_screenshot。"
    "区分实时窗口、旧截图、日志和公开资料。闲聊可直接回答。公开资料查询仅传游戏名词、记录编号或游戏地点，回答保留资料来源链接。"
))
LOCAL = ToolAnnotations(read_only_hint=True, open_world_hint=False)
PUBLIC = ToolAnnotations(read_only_hint=True, open_world_hint=True)
DATABASE = "https://wuxianwow.com/mcp"
GUIDE_TIMEOUT_SECONDS = 18
Keyword = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=80)]
SearchLimit = Annotated[int, Field(ge=1, le=20)]
_panel_box = None
_last_crop_bytes = None
_capture_lock = Lock()
_fixed_capture_finished = None
_world_chat_store = WorldChatStore()
_catalog = CatalogCache()
_live_frames = LiveFrames()
_sampling = False
_sample_error = None
_sample_state = None
_wake = Event()
_last_activity = 0.0
_consecutive_errors = 0
_guide_lock = None
_guide_loop = None
_guide_client = None
_guide_close = None
_guide_task = None


def _wait_interruptible(stop, delay):
    if _wake.is_set():
        _wake.clear()
        return
    if delay <= 0.1:
        stop.wait(delay)
        _wake.clear()
        return
    deadline = time.monotonic() + delay
    while not stop.is_set():
        if _wake.is_set():
            _wake.clear()
            return
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            return
        stop.wait(min(0.05, remaining))


def _pop_pending_world_chat():
    pop = getattr(_catalog, "pop_pending_world_chat", None)
    return pop() if pop is not None else []


def _flush_world_chat(docs):
    for doc in docs:
        _world_chat_store.ingest_doc(doc)


def _sample_loop(stop):
    global _sample_error, _sample_state, _consecutive_errors
    with closing(WindowCapture()) as capture:
        while not stop.is_set():
            pending_chat = []
            with _capture_lock:
                try:
                    started = time.monotonic()
                    _sample_state = _capture_state(capture.read)
                    _sample_error = None
                    _consecutive_errors = 0
                    interval = 0.065
                    age = _sample_state.get("age_seconds") if _sample_state else None
                    if started - _last_activity > 15 and age is not None and age < 4 and _catalog.is_synced():
                        # Each QR stays visible for at least 120 ms. A multipart live
                        # snapshot must be read before the next revision replaces it.
                        interval = 0.09 if _live_frames.page_count > 1 else 0.5
                    delay = max(0, interval - (time.monotonic() - started))
                except (OSError, ValueError) as exc:
                    _consecutive_errors += 1
                    cached = _live_frames.current(time.time()) if _live_frames.session else None
                    if cached is None or _consecutive_errors >= 3:
                        _sample_state = None
                        _sample_error = str(exc)
                    delay = min(4.0, 0.25 * (2 ** min(_consecutive_errors - 1, 4)))
                finally:
                    pending_chat = _pop_pending_world_chat()
            if pending_chat:
                _flush_world_chat(pending_chat)
            _wait_interruptible(stop, delay)

@server.tool(annotations=LOCAL)
def wow_status() -> dict[str, Any]:
    """检查本机无限服目录、最近战斗日志和游戏截图的文件时间。安装状态与在线状态是独立的。"""
    directory = client_dir()
    result: dict[str, Any] = {
        "client_dir": str(directory),
        "wow_executable_found": (directory / "Wow.exe").is_file(),
        "addon_installed": (directory / "Interface/AddOns/WoWMCP/WoWMCP.toc").is_file(),
        "latest_combat_log": file_info(log_file()),
        "latest_saved_screenshot": file_info(screenshot_file()),
    }
    if _world_chat_store.last_error is not None:
        result["last_ingest_error"] = _world_chat_store.last_error
    return result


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
    global _panel_box, _last_crop_bytes
    if capture is None:
        capture = live_frame
    state = None
    crop_bytes = None
    if _panel_box is not None:
        _, crop = capture(box=_panel_box)
        if _sampling and _live_frames.session is not None:
            raw_bytes = crop.tobytes()
            if raw_bytes == _last_crop_bytes:
                return _live_frames.current(time.time())
            try:
                state = decode_state(crop)
                crop_bytes = raw_bytes
            except ValueError:
                _last_crop_bytes = None
        else:
            _last_crop_bytes = None
            try:
                state = decode_state(crop)
            except ValueError:
                pass  # Rediscover after movement or a change in the symbol dimensions.
    if state is None:
        _last_crop_bytes = None
        _, frame = capture()
        try:
            state, _panel_box = read_panel(frame)
        except ValueError:
            _panel_box = None
            raise
    if isinstance(state, Fragment):
        _last_crop_bytes = None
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
        _last_crop_bytes = crop_bytes
        return _live_frames.current(time.time())
    _last_crop_bytes = None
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
    pending_chat = []
    try:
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
                try:
                    state = _capture_state()
                finally:
                    pending_chat = _pop_pending_world_chat()
                if _live_frames.session is not None:
                    _fixed_capture_finished = time.monotonic_ns()
            yield state
    finally:
        if pending_chat:
            _flush_world_chat(pending_chat)


@server.tool(annotations=LOCAL)
def wow_player_state() -> dict[str, Any]:
    """读取当前角色、法力、四系图腾、目标、区域、战斗、队伍与减益及追踪任务摘要。缺少的字段为未知。"""
    global _last_activity
    started = time.monotonic()
    _last_activity = started
    _wake.set()
    deadline = started + 9
    try:
        while True:
            with _state_poll() as state:
                recent = _sampling or not _live_frames.session or _live_frames.completed >= started - 1
            if state is not None and recent:
                return state
            if time.monotonic() >= deadline:
                with _capture_lock:
                    skew = _live_frames.clock_skew(time.time())
                    stamp = _live_frames.stamp
                if skew is not None:
                    raise ValueError(
                        f"游戏时间与本机时钟相差 {skew:+.1f} 秒（快照时间 {utc_time(stamp)}），请校准系统时间或重载插件。"
                    )
                raise ValueError("实时快照暂未收齐或已过期，请保持二维码可见后重试。")
            time.sleep(.065)
    except (OSError, ValueError) as exc:
        raise ToolError(str(exc)) from exc


@server.tool(annotations=LOCAL)
def wow_collection(section: Literal["group", "totems", "quests", "inventory", "equipment", "spells", "professions", "merchant", "world_chat"],
                   query: Annotated[str, Field(max_length=100)] = "",
                   offset: Annotated[int, Field(ge=0)] = 0, limit: Annotated[int, Field(ge=1, le=100)] = 30,
                   wait_seconds: Annotated[int, Field(ge=0, le=45)] = 15) -> dict[str, Any]:
    """查询玩家自己的完整清单，可按中文名、物品或技能 ID 过滤及分页。spells 附本次公开冷却，
    professions 附专业与配方材料，merchant 仅指当前商人，world_chat 为大脚世界频道最近消息（按时间倒序）。未收齐分片时返回进度，可在同一连接继续查询。"""
    global _last_activity
    started = time.monotonic()
    _last_activity = started
    _wake.set()
    deadline = started + wait_seconds
    stale_deadline = started + min(wait_seconds, 4) if section == "world_chat" else None
    try:
        while True:
            with _state_poll() as state:
                if state is not None and state.get("collection_error") and section not in ("group", "totems"):
                    raise ValueError(state["collection_error"])
                if state is None or (not _sampling and wait_seconds and _live_frames.session and _live_frames.completed < started-1):
                    result = {"section":section,"status":"synchronizing","stage":"live",
                              "received_pages":len(_live_frames.parts)}
                else:
                    allow_stale = stale_deadline is not None and time.monotonic() >= stale_deadline
                    result = _catalog.result(section, state, query, offset, limit, allow_stale=allow_stale)
                interval = .065 if _live_frames.session else .5
            remaining = deadline - time.monotonic()
            if result["status"] != "synchronizing" or remaining <= 0:
                return result
            time.sleep(min(interval, remaining))
    except (OSError, ValueError) as exc:
        raise ToolError(str(exc)) from exc


@server.tool(annotations=LOCAL)
def wow_world_chat_history(query: Annotated[str, Field(max_length=100)] = "",
                           sender: Annotated[str, Field(max_length=80)] = "",
                           minutes: Annotated[int | None, Field(ge=0, le=43200)] = None,
                           offset: Annotated[int, Field(ge=0)] = 0,
                           limit: Annotated[int, Field(ge=1, le=200)] = 50) -> dict[str, Any]:
    """查询已去重存入本机 SQLite（data/world_chat.sqlite3）的大脚世界频道历史聊天，支持按关键词、发言人和最近分钟数过滤；minutes 传 0 或省略表示查询全部历史。"""
    try:
        return _world_chat_store.query(query=query, sender=sender, minutes=minutes, limit=limit, offset=offset)
    except (OSError, ValueError, sqlite3.Error) as exc:
        raise ToolError(str(exc)) from exc


@server.tool(annotations=LOCAL)
def wow_world_chat_analytics(mode: Literal["summary", "prices"] = "summary",
                             query: Annotated[str, Field(max_length=100)] = "",
                             minutes: Annotated[int | None, Field(ge=0, le=43200)] = None,
                             limit: Annotated[int, Field(ge=1, le=50)] = 15) -> dict[str, Any]:
    """统计本机世界频道归档（data/world_chat.sqlite3）。mode='summary' 统计热门副本/团本/战场与喊话分类（默认近 60 分钟），
    mode='prices' 按 query 提取物品或服务金币报价及买卖意向（默认近 1440 分钟）；minutes 传 0 表示统计全部历史。"""
    try:
        if mode == "prices":
            if not query.strip():
                raise ValueError("mode='prices' 时必须提供 query 关键词。")
            window = 1440 if minutes is None else minutes
            return _world_chat_store.price_quotes(query=query, minutes=window, limit=limit)
        window = 60 if minutes is None else minutes
        return _world_chat_store.summary(minutes=window, top_n=limit)
    except (OSError, ValueError, sqlite3.Error) as exc:
        raise ToolError(str(exc)) from exc


@server.tool(annotations=LOCAL)
def wow_recent_combat(limit: Annotated[int, Field(ge=1, le=100)] = 20,
                      event_type: Keyword | None = None, name: Keyword | None = None) -> dict[str, Any]:
    """读最近战斗日志的末尾，按发生顺序返回事件。可按事件类型（如 UNIT_DIED）或角色、技能名筛选。"""
    try:
        return recent_events(limit, event_type, name)
    except (OSError, ValueError) as exc:
        raise ToolError(str(exc)) from exc


def _guide_state_lock():
    global _guide_lock, _guide_loop, _guide_client, _guide_close, _guide_task
    loop = asyncio.get_running_loop()
    if _guide_loop is not loop:
        _guide_loop = loop
        _guide_lock = asyncio.Lock()
        _guide_client = _guide_close = _guide_task = None
    return _guide_lock


async def _guide_owner(ready, close_event):
    try:
        async with Client(DATABASE, read_timeout_seconds=12) as guide:
            if not ready.done():
                ready.set_result(guide)
            await close_event.wait()
    except Exception as exc:
        if not ready.done():
            ready.set_exception(exc)
    except BaseException as exc:
        if not ready.done():
            ready.set_exception(exc)
        raise


def _discard_guide():
    global _guide_client, _guide_close, _guide_task
    task, close_event = _guide_task, _guide_close
    _guide_client = _guide_close = _guide_task = None
    if close_event is not None:
        close_event.set()
    if task is not None and not task.done():
        task.cancel()


async def _close_guide():
    global _guide_client, _guide_close, _guide_task
    task, close_event = _guide_task, _guide_close
    _guide_client = _guide_close = _guide_task = None
    if close_event is not None:
        close_event.set()
    if task is not None:
        try:
            await asyncio.wait_for(task, timeout=2)
        except TimeoutError:
            task.cancel()
        except asyncio.CancelledError:
            task.cancel()
            current = asyncio.current_task()
            if current is not None and current.cancelling():
                raise
        except Exception:
            pass


async def _open_guide():
    global _guide_client, _guide_close, _guide_task
    if _guide_client is not None and _guide_task is not None and not _guide_task.done():
        return _guide_client
    await _close_guide()
    loop = asyncio.get_running_loop()
    ready = loop.create_future()
    close_event = asyncio.Event()
    task = asyncio.create_task(_guide_owner(ready, close_event))
    try:
        guide = await ready
    except BaseException:
        close_event.set()
        if not task.done():
            task.cancel()
        raise
    _guide_client, _guide_close, _guide_task = guide, close_event, task
    return guide


async def guide_query(tool: str, arguments: dict) -> CallToolResult:
    lock = _guide_state_lock()
    try:
        async with asyncio.timeout(GUIDE_TIMEOUT_SECONDS), lock:
            try:
                for attempt in range(2):
                    try:
                        guide = await _open_guide()
                        result = await guide.call_tool(tool, arguments)
                        break
                    except Exception:
                        await _close_guide()
                        if attempt:
                            raise
            except asyncio.CancelledError:
                # Only the caller that acquired the lock owns the active connection.
                _discard_guide()
                raise
    except TimeoutError as exc:
        raise ToolError("无限图鉴查询超时（含排队时间），请稍后重试。") from exc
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


@contextmanager
def sampling_runtime():
    global _sampling
    _sampling = True
    stop = Event()
    reader = Thread(target=_sample_loop, args=(stop,), name="wow-qr-reader", daemon=True)
    reader.start()
    try:
        yield
    finally:
        stop.set()
        reader.join(timeout=2)
        _sampling = False


if __name__ == "__main__":
    with sampling_runtime():
        server.run(transport="stdio")
