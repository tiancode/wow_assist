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
    try:
        info = path.stat()
    except FileNotFoundError:
        return None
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
DAMAGE_EVENTS = {"SPELL_DAMAGE", "SPELL_PERIODIC_DAMAGE", "RANGE_DAMAGE", "DAMAGE_SHIELD", "DAMAGE_SPLIT",
                 "SWING_DAMAGE"}
HEAL_EVENTS = {"SPELL_HEAL", "SPELL_PERIODIC_HEAL"}
MISS_EVENTS = {"SPELL_MISSED", "SPELL_PERIODIC_MISSED", "RANGE_MISSED", "SWING_MISSED"}


def _is_float_token(raw):
    if "." not in raw:
        return False
    whole, _, frac = raw.partition(".")
    if whole.startswith("-"):
        whole = whole[1:]
    return bool(whole) and bool(frac) and whole.isascii() and whole.isdigit() and frac.isascii() and frac.isdigit()


def _payload_offset(fields, base):
    """Return (offset, has_advanced_block) past the optional 17-19 field advanced unit block."""
    if len(fields) > base + 15 and (
            fields[base] == "0000000000000000"
            or fields[base].startswith(("Player-", "Creature-", "Pet-", "Vehicle-", "GameObject-"))):
        # All modern WoW versions end the advanced block with: posX, posY, uiMapID, facing, level.
        for i in range(base + 11, min(len(fields) - 4, base + 20)):
            if (_is_float_token(fields[i]) and _is_float_token(fields[i + 1])
                    and _parse_int(fields, i + 2) is not None and _is_float_token(fields[i + 3])):
                return i + 5, True
        return base + 17, True
    return base, False


def _parse_int(fields, index):
    if index >= len(fields):
        return None
    raw = fields[index]
    digits = raw[1:] if raw.startswith("-") else raw
    return int(raw) if digits.isascii() and digits.isdigit() else None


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
    if kind in DAMAGE_EVENTS:
        off, advanced = _payload_offset(fields, 9 if kind == "SWING_DAMAGE" else 12)
        has_base = advanced and len(fields) - off >= 10
        amount = _parse_int(fields, off)
        if amount is not None and amount >= 0:
            event["amount"] = amount
        overkill = _parse_int(fields, off + (2 if has_base else 1))
        if overkill is not None and overkill > 0:
            event["overkill"] = overkill
        crit_idx = off + (7 if has_base else 6)
        if len(fields) > crit_idx and fields[crit_idx] == "1":
            event["critical"] = True
    elif kind in HEAL_EVENTS:
        off, advanced = _payload_offset(fields, 12)
        has_base = advanced and len(fields) - off >= 5
        amount = _parse_int(fields, off)
        if amount is not None and amount >= 0:
            event["amount"] = amount
        overhealing = _parse_int(fields, off + (2 if has_base else 1))
        if overhealing is not None and overhealing > 0:
            event["overhealing"] = overhealing
        crit_idx = off + (4 if has_base else 3)
        if len(fields) > crit_idx and fields[crit_idx] == "1":
            event["critical"] = True
    elif kind in MISS_EVENTS:
        idx = 9 if kind == "SWING_MISSED" else 12
        if len(fields) > idx and fields[idx] not in {"", "nil"}:
            event["miss_type"] = fields[idx]
    elif kind == "ENVIRONMENTAL_DAMAGE":
        off, _ = _payload_offset(fields, 9)
        if len(fields) > off and fields[off] not in {"", "nil"}:
            event["environmental_type"] = fields[off]
        amount = _parse_int(fields, off + 1)
        if amount is not None and amount >= 0:
            event["amount"] = amount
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
