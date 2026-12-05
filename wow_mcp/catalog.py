"""Reassemble versioned, low-frequency catalogs observed in verified live frames."""
import base64
import binascii
from collections import OrderedDict, deque

from addon_state import FIXED_CHUNK, unpack_document
from game_files import utc_time

SECTIONS = ("quests", "inventory", "equipment", "spells", "professions", "merchant", "world_chat")
CHUNK = 768
MAX_DOCUMENT = 16 * 1024 * 1024
MAX_EARLY_PAGES = 256
MAX_PENDING_WORLD_CHAT = 32


def _identity(meta):
    fields = ("revision", "parts", "length", "checksum", "count")
    if not isinstance(meta, dict) or any(type(meta.get(k)) is not int for k in fields):
        raise ValueError("清单目录格式无效。")
    rev, parts, length, checksum, count = (meta[k] for k in fields)
    chunk = meta.get("part_bytes",CHUNK)
    if not (rev > 0 and chunk in (CHUNK,FIXED_CHUNK) and 0 < parts <= (MAX_DOCUMENT+chunk-1)//chunk and 0 < length <= MAX_DOCUMENT
            and 0 <= checksum < 2**32 and 0 <= count <= length and meta.get("codec") in ("K", "D")
            and type(meta.get("at")) is int):
        raise ValueError("清单目录参数无效。")
    return rev, parts, length, checksum, count, meta["codec"], chunk


class CatalogCache:
    def __init__(self, on_world_chat=None):
        self.session = None
        self.manifest = {}
        self.sections = {}
        self._last_ready = {}
        self._early_pages = OrderedDict()
        self._pending_world_chat = deque(maxlen=MAX_PENDING_WORLD_CHAT)
        self._on_world_chat = on_world_chat

    def observe(self, directory):
        session = directory.get("session") if isinstance(directory, dict) else None
        if self.session != session:
            self.sections.clear()
            self._last_ready.clear()
        self.session = session
        raw_manifest = directory.get("manifest", {}) if isinstance(session, str) else {}
        self.manifest = {}
        if directory is None:
            self._last_ready.clear()
            self._early_pages.clear()
            return
        if not isinstance(session, str) or not session or not isinstance(raw_manifest, dict):
            raise ValueError("插件清单索引无效。")
        page = directory.get("page") if self.session else None
        for section in SECTIONS:
            meta = raw_manifest.get(section)
            if isinstance(meta,list):
                if len(meta)!=8: raise ValueError("固定码的清单索引无效。")
                keys = ("revision","parts","length","checksum","count","status","at","codec")
                meta = {**dict(zip(keys,meta)), "part_bytes":FIXED_CHUNK}
            if not isinstance(meta, dict):
                continue
            identity = _identity(meta) if meta.get("parts") else None
            self.manifest[section] = meta
            if identity is None:
                continue
            entry = self.sections.get(section)
            if entry is None or entry["identity"] != identity:
                entry = self.sections[section] = {"identity": identity, "parts": {}, "doc": None}
            if entry["doc"] is not None:
                continue
            if "inline" in meta:
                index, data = 1, meta["inline"]
            elif isinstance(page, dict) and page.get("section") == section and page.get("revision") == meta["revision"]:
                index, data = page.get("index"), page.get("data")
            else:
                continue
            if type(index) is not int or not 1 <= index <= meta["parts"] or not isinstance(data, str) or len(data) > CHUNK*4//3:
                raise ValueError("清单页编号或长度无效。")
            try:
                part = base64.b64decode(data, validate=True)
            except (ValueError, binascii.Error) as exc:
                raise ValueError("清单页编码无效。") from exc
            self._store_page(section,entry,meta,index,part)

        # An interleaved detail page may arrive before the live snapshot that
        # announces its revision. Only a matching manifest can publish it.
        for fragment in tuple(self._early_pages):
            revision = self.manifest.get(fragment.section, {}).get("revision", 0)
            if fragment.session != self.session:
                del self._early_pages[fragment]
            elif type(revision) is int and fragment.revision <= revision:
                del self._early_pages[fragment]
                try:
                    self.accept_fixed(fragment)
                except ValueError:
                    pass  # The affected section records its retry reason.

    def _store_page(self, section, entry, meta, index, part):
        parts = entry["parts"]
        chunk = meta.get("part_bytes",CHUNK)
        if not 0 < len(part) <= chunk or (index < meta["parts"] and len(part) != chunk):
            raise ValueError("清单页不完整。")
        if index in parts and parts[index] != part:
            parts.clear()
            raise ValueError("同一版本的清单页发生冲突。")
        if entry["doc"] is None:
            parts[index] = part
            if len(parts) == meta["parts"]:
                wire = b"".join(parts[i] for i in range(1, meta["parts"]+1))
                parts.clear()
                doc = unpack_document(wire, meta["codec"].encode(), meta["length"], meta["checksum"])
                if (not isinstance(doc, dict) or not isinstance(doc.get("entries"), list)
                        or len(doc["entries"]) != meta["count"] or not isinstance(doc.get("info"), dict)
                        or doc.get("status") != meta.get("status")):
                    raise ValueError("清单内容与索引不符。")
                entry["doc"] = doc
                if section == "world_chat":
                    self._last_ready[section] = {"doc": doc, "revision": meta["revision"], "at": meta["at"]}
                    if self._on_world_chat is not None:
                        try:
                            self._on_world_chat(doc)
                        except Exception:
                            pass
                    else:
                        self._pending_world_chat.append(doc)

    def accept_fixed(self, fragment):
        if self.session is not None and fragment.session != self.session:
            return
        meta = self.manifest.get(fragment.section,{})
        revision = meta.get("revision", 0)
        if type(revision) is int and fragment.revision > revision:
            self._early_pages[fragment] = None
            if len(self._early_pages) > MAX_EARLY_PAGES:
                self._early_pages.popitem(last=False)
            return
        if (meta.get("revision")!=fragment.revision or
                meta.get("parts")!=fragment.count or meta.get("checksum")!=fragment.checksum or
                meta.get("length")!=fragment.length or meta.get("codec")!=fragment.codec.decode() or
                meta.get("part_bytes")!=FIXED_CHUNK):
            return
        entry = self.sections[fragment.section]
        if entry["doc"] is None:
            try:
                self._store_page(fragment.section,entry,meta,fragment.index,fragment.data)
            except ValueError as exc:
                entry["retry_reason"] = str(exc)
                raise

    def is_synced(self):
        if not self.session or not self.manifest:
            return False
        for section in SECTIONS:
            meta = self.manifest.get(section)
            if section == "world_chat" and meta is None:
                continue
            if not isinstance(meta, dict) or meta.get("status") == "updating":
                return False
            if section == "merchant" and meta.get("status") == "closed" and meta.get("count") == 0:
                continue
            if meta.get("status") == "unavailable" and not meta.get("parts"):
                continue
            entry = self.sections.get(section)
            if not entry or entry["doc"] is None:
                return False
        return True

    def pop_pending_world_chat(self):
        if not self._pending_world_chat:
            return []
        docs = list(self._pending_world_chat)
        self._pending_world_chat.clear()
        return docs

    def result(self, section, state, query, offset, limit, allow_stale=False):
        result = {"section": section, "verified_at": state["observed_at"]}
        if section in ("group", "totems"):
            if section == "group":
                group = state.get("group", {})
                rows = group.get("members")
                result["info"] = {"kind": group.get("kind")}
            else:
                rows = state.get("totems")
            if rows is None:
                return {**result, "status": "unavailable"}
            result.update(status="ready", observed_at=state["observed_at"])
        else:
            if not self.session:
                raise ValueError("当前插件尚未发布清单。请加载 WoWMCP 2.2.0 或更新版本。")
            meta = self.manifest.get(section, {})
            if section=="merchant" and meta.get("status")=="closed" and meta.get("count")==0:
                return {**result, "status":"closed", "entries":[], "total":0, "matched":0,
                        "revision":meta["revision"], "observed_at":utc_time(meta["at"]), "hint":"与商人交谈后可查询商品。"}
            result["session"] = self.session
            if meta.get("status") == "unavailable" and not meta.get("parts"):
                return {**result, "status": "unavailable", "reason": meta.get("reason")}
            entry = self.sections.get(section)
            if not meta.get("parts") or not entry or entry["doc"] is None:
                cached = self._last_ready.get(section) if allow_stale else None
                if cached is None:
                    result.update(status="synchronizing", received_pages=len(entry["parts"]) if entry and meta.get("parts") else 0,
                                  expected_pages=meta.get("parts"), revision=meta.get("revision"))
                    if entry and entry.get("retry_reason"):
                        result["retry_reason"] = entry["retry_reason"]
                    return result
                doc = cached["doc"]
                rows = doc["entries"]
                result.update(status=doc["status"], info=doc["info"], observed_at=utc_time(cached["at"]),
                              revision=cached["revision"], stale=True, updating_revision=meta.get("revision"),
                              received_pages=len(entry["parts"]) if entry and meta.get("parts") else 0,
                              expected_pages=meta.get("parts"))
                if entry and entry.get("retry_reason"):
                    result["retry_reason"] = entry["retry_reason"]
            else:
                doc = entry["doc"]
                rows = doc["entries"]
                result.update(status=doc["status"], info=doc["info"], observed_at=utc_time(meta["at"]), revision=meta["revision"])
            if section == "merchant" and doc["status"] == "closed":
                result["hint"] = "与商人交谈并保持商店窗口打开。"
            if section == "professions" and doc["info"].get("unvisited"):
                result["hint"] = "打开尚未采样的本角色专业页，等待配方加载。每个专业保留自己的采样时间。"
            if section == "spells":
                cooldowns = state.get("cooldowns") or {}
                rows = _with_cooldowns(rows, meta["revision"], cooldowns)
                result["cooldowns_observed_at"] = state["observed_at"]
                if isinstance(cooldowns, dict) and cooldowns.get("gcd") is not None:
                    result["gcd"] = cooldowns["gcd"]
        result["total"] = len(rows)
        needle = query.strip().casefold()
        if needle:
            rows = [row for row in rows if _matches(row, needle)]
        result.update(matched=len(rows), offset=offset, entries=rows[offset:offset+limit])
        if offset + limit < len(rows):
            result["next_offset"] = offset + limit
        return result


def _matches(value, needle, key=""):
    if key == "item_string":
        return False
    if isinstance(value, dict):
        return any(_matches(v, needle, k) for k, v in value.items())
    if isinstance(value, list):
        return any(_matches(item, needle, key) for item in value)
    if isinstance(value, str):
        return needle in value.casefold()
    return (key == "id" or key.endswith("_id")) and str(value) == needle


def _with_cooldowns(rows, revision, cd):
    known = cd.get("revision") == revision and cd.get("status") == "ready"
    by_id = {}
    if known:
        for group in cd.get("groups", []):
            value = {k: v for k, v in group.items() if k != "ids"}
            for spell_id in group.get("ids", ()):
                by_id[spell_id] = value
    result = []
    for row in rows:
        default = "passive" if row.get("passive") else "ready" if known else "unknown"
        result.append({**row, "cooldown": by_id.get(row.get("id"), {"status": default})})
    return result
