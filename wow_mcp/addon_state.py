"""Find WoWMCP QR symbols, verify one complete snapshot and decode its fields."""
from collections import defaultdict
from dataclasses import dataclass
import json
import re
import struct
import time
import zlib

import zxingcpp

from game_files import utc_time


MAGIC = b"WoWMCP2"
ENVELOPE = struct.Struct(">7scIIIBB")
FIXED_MAGIC = b"WoWMCP3"
FIXED_HEADER = struct.Struct(">7scc8sIIIIII")
FIXED_SIZE = 176
FIXED_CHUNK = FIXED_SIZE - FIXED_HEADER.size
LANES = {b"L":"live", b"S":"spells", b"Q":"quests", b"I":"inventory", b"E":"equipment",
         b"P":"professions", b"M":"merchant", b"C":"world_chat"}
KEYS = ("v", "at", "player", "target", "zone", "subzone", "map_id", "x", "y", "in_combat",
        "tracked_count", "quests", "name", "class", "level", "health", "max_health", "id", "title", "objective")
KEY_BYTES = [b'"' + name.encode("ascii") + b'":' for name in KEYS]
TOKENS = re.compile(b"[" + re.escape(bytes(range(1, len(KEYS) + 1))) + b"]")


def _inflate(data, length):
    # Compatible clients may supply either a raw DEFLATE stream or a zlib wrapper.
    for bits in (-zlib.MAX_WBITS, zlib.MAX_WBITS):
        inflater = zlib.decompressobj(bits)
        try:
            body = inflater.decompress(data, length + 1)
        except zlib.error:
            continue
        if inflater.eof and not inflater.unused_data and len(body) == length:
            return body
    raise ValueError("二维码压缩数据不完整，请重新查询。")


def unpack_document(body, codec, length, checksum):
    if codec not in (b"K", b"D"):
        raise ValueError("不支持的二维码压缩编码。")
    if codec == b"D":
        body = _inflate(body, length)
    if len(body) != length or zlib.adler32(body) != checksum:
        raise ValueError("完整快照的长度或校验和不符，请重新查询。")
    raw = TOKENS.sub(lambda m: KEY_BYTES[m[0][0] - 1], body)
    return json.loads(raw.decode("utf-8", errors="replace"))


def _snapshot(identity, parts, now):
    codec, stamp, length, checksum, count = identity
    if len(parts) != count:
        raise ValueError(f"同一份快照的二维码只读到 {len(parts)}/{count} 块，请保持整个面板可见。")
    body = b"".join(parts[i][0] for i in range(1, count + 1))
    state = unpack_document(body, codec, length, checksum)
    if not isinstance(state, dict) or state.get("v") != 1 or type(state.get("at")) is not int or state["at"] != stamp:
        raise ValueError("二维码快照的版本或时间格式无法识别。")
    age = now - stamp
    if not -5 <= age <= 8:
        raise ValueError(f"二维码快照时间为 {utc_time(stamp)}，与当前时间相差 {age:.1f} 秒。请重新查询。")
    state.pop("at")
    return {**state, "source": "WoWMCP", "observed_at": utc_time(stamp), "age_seconds": round(age, 1)}


@dataclass(frozen=True)
class Fragment:
    section: str
    codec: bytes
    session: str
    revision: int
    at: int
    length: int
    checksum: int
    wire_length: int
    index: int
    data: bytes

    @property
    def count(self):
        return (self.wire_length + FIXED_CHUNK-1)//FIXED_CHUNK

    @classmethod
    def parse(cls, packet):
        if len(packet) != FIXED_SIZE:
            raise ValueError("固定二维码长度无效。")
        _, kind, codec, session, rev, at, length, checksum, wire, index = FIXED_HEADER.unpack_from(packet)
        if (kind not in LANES or codec not in (b"K",b"D") or rev < 1 or not 0 < wire <= length <= 16*1024*1024
                or not 1 <= index <= (wire+FIXED_CHUNK-1)//FIXED_CHUNK):
            raise ValueError("固定二维码分页头无效。")
        used = min(FIXED_CHUNK, wire-(index-1)*FIXED_CHUNK)
        payload = packet[FIXED_HEADER.size:]
        if any(payload[used:]):
            raise ValueError("固定二维码填充无效。")
        return cls(LANES[kind], codec, session.hex(), rev, at, length, checksum, wire, index, payload[:used])


class LiveFrames:
    """One session and one in-flight fast snapshot; catalog frames are handled separately."""
    def __init__(self):
        self.session = self.key = self.last_key = self.last = None
        self.parts = {}
        self.page_count = 0
        self.stamp = 0
        self.completed = 0.0

    def switch(self, session):
        if self.session == session:
            return False
        self.session, self.key, self.last_key, self.last, self.stamp = session, None, None, None, 0
        self.parts.clear()
        self.page_count = 0
        self.completed = 0.0
        return True

    def add(self, f):
        key = (f.at, f.codec, f.length, f.checksum, f.wire_length)
        expired = self.last is not None and time.monotonic() - self.completed > 8
        if key == self.last_key or (not expired and (f.at < self.stamp or (self.key and f.at < self.key[0]))):
            return None
        if self.key != key:
            self.key = key
            self.page_count = f.count
            self.parts.clear()
        if f.index in self.parts and self.parts[f.index] != f.data:
            self.parts.clear()
            raise ValueError("实时快照分片冲突。")
        self.parts[f.index] = f.data
        if len(self.parts) != f.count:
            return None
        wire = b"".join(self.parts[i] for i in range(1,f.count+1))
        self.parts.clear()
        state = unpack_document(wire, f.codec, f.length, f.checksum)
        if (not isinstance(state,dict) or state.get("v")!=1 or state.get("at")!=f.at
                or not isinstance(state.get("catalog"),dict) or state["catalog"].get("session")!=self.session):
            raise ValueError("实时快照身份或时间不符。")
        state.pop("at")
        self.stamp, self.last_key, self.key = f.at, key, None
        self.completed = time.monotonic()
        self.last = {**state, "source":"WoWMCP", "observed_at":utc_time(f.at)}
        return self.last

    def current(self, now):
        if self.last and -5 <= now-self.stamp <= 8:
            return {**self.last, "age_seconds":round(now-self.stamp,1)}

    def clock_skew(self, now):
        if self.last and time.monotonic() - self.completed <= 8 and not (-5 <= now - self.stamp <= 8):
            return round(now - self.stamp, 1)
        return None


def _bounds(image, positions):
    points = [p for pos in positions for p in (pos.top_left,pos.top_right,pos.bottom_left,pos.bottom_right)]
    left, right = min(p.x for p in points), max(p.x for p in points)
    top, bottom = min(p.y for p in points), max(p.y for p in points)
    pad = min(48, max(20, (min(right - left, bottom - top) + 7) // 8))
    return max(0,left-pad), max(0,top-pad), min(image.width,right+pad), min(image.height,bottom+pad)


def read_panel(image, now=None):
    """Return verified fields and a window-local bounding box for the next capture."""
    if min(image.size) == 0:
        raise ValueError("当前取帧范围内没有二维码。")
    groups = defaultdict(dict)
    for code in zxingcpp.read_barcodes(image.convert("L"), formats=zxingcpp.BarcodeFormat.QRCode,
                                       try_invert=False, try_rotate=False):
        packet = code.bytes
        if code.valid and packet.startswith(FIXED_MAGIC):
            return Fragment.parse(packet), _bounds(image,[code.position])
        if not code.valid or not packet.startswith(MAGIC):
            continue
        if len(packet) <= ENVELOPE.size:
            raise ValueError("WoWMCP 二维码缺少快照数据。")
        _, codec, stamp, length, checksum, count, part = ENVELOPE.unpack_from(packet)
        if codec not in (b"K", b"D") or not 0 < length <= 1024 * 1024 or not 1 <= part <= count:
            raise ValueError("WoWMCP 二维码头部无效。")
        parts = groups[codec, stamp, length, checksum, count]
        data = packet[ENVELOPE.size:]
        if part in parts and parts[part][0] != data:
            raise ValueError("二维码分块内容冲突，请重新取帧。")
        parts[part] = data, code.position
    if not groups:
        raise ValueError("当前游戏画面中未找到 WoWMCP 二维码。请确认插件已启用，可输入 /wowmcp on 显示面板。")

    identity = max(groups, key=lambda key: key[1])
    parts = groups[identity]
    state = _snapshot(identity, parts, time.time() if now is None else now)
    return state, _bounds(image,[pos for _,pos in parts.values()])


def decode_state(image, now=None):
    return read_panel(image, now)[0]
