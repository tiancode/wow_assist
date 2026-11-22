"""Read the game client's own screenshots and combat logs."""
import csv
from datetime import datetime, timezone
import os
from pathlib import Path
import re
import stat

from PIL import Image


def client_dir():
    configured = os.environ.get("WOW_CLIENT_DIR")
    if configured:
        return Path(configured).expanduser()
    return Path.home() / "Games/battlenet/drive_c/Program Files (x86)/World of Warcraft/_forever_"


def utc_time(seconds):
    return datetime.fromtimestamp(seconds, timezone.utc).isoformat(timespec="seconds")


def latest_file(folder, prefix, extensions):
    """Select a regular file from a game-owned directory, even during rotation."""
    newest = None
    try:
        for path in folder.iterdir():
            if not path.name.lower().startswith(prefix) or path.suffix.lower() not in extensions:
                continue
            try:
                info = path.lstat()
            except FileNotFoundError:
                continue
            if stat.S_ISREG(info.st_mode):
                candidate = (info.st_mtime_ns, path)
                if newest is None or candidate > newest:
                    newest = candidate
    except FileNotFoundError:
        pass
    return newest[1] if newest else None


def log_file():
    return latest_file(client_dir() / "Logs", "wowcombatlog", {".txt"})


def screenshot_file():
    return latest_file(client_dir() / "Screenshots", "wowscrnshot", {".jpg", ".jpeg", ".png", ".tga"})


def file_info(path):
    if not path:
        return None
    info = path.stat()
    return {"file": path.name, "modified_at": utc_time(info.st_mtime), "bytes": info.st_size}


MAX_PIXELS = 40_000_000


def saved_frame():
    path = screenshot_file()
    if path is None:
        raise ValueError("Screenshots 中还没有 WoWScrnShot 截图。请使用游戏的截图键，或查询实时窗口。")
    with path.open("rb") as stream, Image.open(stream, formats=("JPEG", "PNG", "TGA")) as image:
        if image.width * image.height > MAX_PIXELS:
            raise ValueError("游戏截图尺寸过大。")
        metadata = {"source": "saved", "file": path.name,
                    "file_modified_at": utc_time(os.fstat(stream.fileno()).st_mtime)}
        return metadata, image.convert("RGB")


LOG_TAIL_BYTES = 512 * 1024
LOG_LINE = re.compile(r"^(\d{1,2}/\d{1,2}(?:/\d{2,4})?\s+\d{1,2}:\d{2}:\d{2}"
                      r"(?:\.\d+)?(?:[+-]\d{1,4}(?::\d{2})?)?)\s+([A-Z][A-Z_0-9]*,.*)$")
UNIT_EVENTS = {"UNIT_DIED", "UNIT_DESTROYED", "UNIT_DISSIPATES", "PARTY_KILL", "ENVIRONMENTAL_DAMAGE"}
EXTRA_SPELL_EVENTS = {"SPELL_INTERRUPT", "SPELL_DISPEL", "SPELL_DISPEL_FAILED", "SPELL_STOLEN",
                      "SPELL_AURA_BROKEN_SPELL"}


def combat_event(line):
    match = LOG_LINE.match(line)
    if not match:
        return None
    try:
        fields = next(csv.reader([match[2]], strict=True))
    except csv.Error:
        return None
    kind = fields[0]
    event = {"at": match[1], "event": kind}
    if kind in {"ENCOUNTER_START", "ENCOUNTER_END"} and len(fields) >= 3:
        event.update(encounter_id=fields[1], encounter=fields[2])
        if kind == "ENCOUNTER_END" and len(fields) > 5 and fields[5] in {"0", "1"}:
            event["success"] = fields[5] == "1"
        return event
    if len(fields) < 9 or not (kind.startswith(("SPELL_", "SWING_", "RANGE_", "DAMAGE_")) or kind in UNIT_EVENTS):
        return None
    for key, value in (("source", fields[2]), ("target", fields[6])):
        if value not in {"", "nil"}:
            event[key] = value
    if kind.startswith(("SPELL_", "RANGE_", "DAMAGE_")) and len(fields) > 10 and fields[9].isdigit():
        event.update(spell_id=int(fields[9]), spell=fields[10])
    if kind in EXTRA_SPELL_EVENTS and len(fields) > 13 and fields[12].isdigit():
        event.update(extra_spell_id=int(fields[12]), extra_spell=fields[13])
    return event


def recent_events(limit, event_type, name):
    path = log_file()
    if path is None:
        raise ValueError("Logs 中没有 WoWCombatLog*.txt。请在游戏聊天框输入 /combatlog 开始记录，"
                         "或在 harness 中设置 WOW_CLIENT_DIR。")
    with path.open("rb") as stream:
        info = os.fstat(stream.fileno())
        start = max(0, info.st_size - LOG_TAIL_BYTES)
        stream.seek(max(0, start - 1))
        tail = stream.read(info.st_size - stream.tell())
    if start:
        tail = tail.partition(b"\n")[2]
    # The client can still be writing its last line.
    lines = tail.split(b"\n")[:-1]
    events = []
    query = (name or "").casefold()
    for raw in reversed(lines):
        event = combat_event(raw.decode("utf-8-sig", errors="replace").rstrip("\r"))
        if not event or (event_type and event["event"] != event_type.upper()):
            continue
        if query and not any(query in event.get(key, "").casefold()
                             for key in ("source", "target", "spell", "extra_spell", "encounter")):
            continue
        events.append(event)
        if len(events) == limit:
            break
    return {"file": path.name, "file_modified_at": utc_time(info.st_mtime),
            "tail_limited": bool(start), "events": events[::-1]}
