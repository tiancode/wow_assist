#!/usr/bin/env python3
"""Import AuctionScanForever SavedVariables snapshots into a local SQLite time-series database."""
from __future__ import annotations

import argparse
from collections import defaultdict
from dataclasses import dataclass
from datetime import datetime
import math
import os
from pathlib import Path
import re
import sqlite3
import sys
import time
from typing import Any


REPO_ROOT = Path(__file__).resolve().parents[1]
DEFAULT_CLIENT = Path(
    "/home/tianshuai/Games/battlenet/drive_c/Program Files (x86)/World of Warcraft/_forever_"
)
DEFAULT_DB = REPO_ROOT / "data" / "auction_history.sqlite3"
SCHEMA_VERSION = 2
OFFER_BATCH_SIZE = 20000

# Classic / Forever neutral auction houses (Booty Bay, Gadgetzan, Everlook).
NEUTRAL_MAP_IDS = {210, 1434, 1446, 1452}
NEUTRAL_ZONE_MARKERS = (
    "藏宝海湾",
    "荆棘谷",
    "加基森",
    "塔纳利斯",
    "永望镇",
    "冬泉谷",
    "booty bay",
    "gadgetzan",
    "everlook",
)

QUALITY_HEX = {
    "9d9d9d": 0,
    "ffffff": 1,
    "1eff00": 2,
    "0070dd": 3,
    "a335ee": 4,
    "ff8000": 5,
    "e6cc80": 6,
    "00ccff": 7,
}
QUALITY_NAMED_RE = re.compile(r"\|cnIQ([0-7]):")
QUALITY_HEX_RE = re.compile(r"\|cff([0-9a-fA-F]{6})")


def _is_int(value: Any) -> bool:
    """Strict integer check excluding Python bools."""
    return type(value) is int


def _nonneg_int(value: Any, default: int = 0) -> int:
    if _is_int(value) and value >= 0:
        return value
    return default


# ---------------------------------------------------------------------------
# Safe, pure-Python Lua SavedVariables parser (literals only, no eval/exec)
# ---------------------------------------------------------------------------

_TOKEN_RE = re.compile(
    r"""
    (?P<LCOMMENT>--\[(=*)\[[\s\S]*?\]\2\])
  | (?P<COMMENT>--[^\r\n]*)
  | (?P<STRING>"(?:\\[\s\S]|[^"\\])*"|'(?:\\[\s\S]|[^'\\])*')
  | (?P<NUMBER>-?(?:0[xX][0-9a-fA-F]+|\d+\.\d+(?:[eE][+-]?\d+)?|\d+[eE][+-]?\d+|\.\d+(?:[eE][+-]?\d+)?|\d+))
  | (?P<IDENT>[A-Za-z_][A-Za-z0-9_]*)
  | (?P<PUNCT>[{}\[\]=,;])
  | (?P<SPACE>\s+)
  | (?P<BAD>.)
    """,
    re.VERBOSE,
)

_SIMPLE_ESCAPES = {
    "a": b"\a",
    "b": b"\b",
    "f": b"\f",
    "n": b"\n",
    "r": b"\r",
    "t": b"\t",
    "v": b"\v",
    "\\": b"\\",
    '"': b'"',
    "'": b"'",
    "\n": b"\n",
}
_ESCAPE_RE = re.compile(r"\\(\r\n|\d{1,3}|[\s\S])")


def _unescape_lua_string(raw: str) -> str:
    body = raw[1:-1]
    if "\\" not in body:
        return body
    out = bytearray()
    pos = 0
    for match in _ESCAPE_RE.finditer(body):
        if match.start() > pos:
            out.extend(body[pos : match.start()].encode("utf-8"))
        esc = match.group(1)
        if esc == "\r\n":
            out.extend(b"\n")
        elif esc.isdigit():
            code = int(esc)
            if code > 255:
                raise ValueError(f"Invalid Lua decimal escape \\{esc}")
            out.append(code)
        elif esc in _SIMPLE_ESCAPES:
            out.extend(_SIMPLE_ESCAPES[esc])
        else:
            out.extend(esc.encode("utf-8"))
        pos = match.end()
    if pos < len(body):
        out.extend(body[pos:].encode("utf-8"))
    return out.decode("utf-8", errors="replace")


def _parse_lua_number(raw: str) -> int | float:
    if raw.startswith(("0x", "0X", "-0x", "-0X")):
        return int(raw, 16)
    if "." in raw or "e" in raw or "E" in raw:
        value = float(raw)
        if not math.isfinite(value):
            raise ValueError(f"Non-finite Lua number literal {raw!r}")
        if value.is_integer() and abs(value) < (1 << 53):
            return int(value)
        return value
    return int(raw)


class _LuaParser:
    """Streaming recursive-descent parser for Lua SavedVariables assignments."""

    def __init__(self, text: str) -> None:
        if text.startswith("\ufeff"):
            text = text[1:]
        self._iter = _TOKEN_RE.finditer(text)
        self._cur: tuple[str, str, int] | None = None
        self._advance()

    def _advance(self) -> None:
        for match in self._iter:
            kind = match.lastgroup
            if kind in ("SPACE", "COMMENT", "LCOMMENT"):
                continue
            if kind == "BAD":
                raise ValueError(f"Unexpected character {match.group()!r} at offset {match.start()}")
            self._cur = (kind, match.group(), match.start())
            return
        self._cur = None

    def _expect(self, kind: str, value: str | None = None) -> str:
        cur = self._cur
        if cur is None or cur[0] != kind or (value is not None and cur[1] != value):
            got = "EOF" if cur is None else f"{cur[0]}({cur[1]!r}) at offset {cur[2]}"
            want = f"{kind}({value!r})" if value is not None else kind
            raise ValueError(f"Expected {want}, got {got}")
        self._advance()
        return cur[1]

    def parse_assignments(self) -> dict[str, Any]:
        result: dict[str, Any] = {}
        while self._cur is not None:
            name = self._expect("IDENT")
            self._expect("PUNCT", "=")
            result[name] = self._parse_value()
            if self._cur is not None and self._cur[0] == "PUNCT" and self._cur[1] == ";":
                self._advance()
        return result

    def _parse_value(self) -> Any:
        cur = self._cur
        if cur is None:
            raise ValueError("Unexpected EOF while parsing Lua value")
        kind, text, offset = cur
        if kind == "STRING":
            self._advance()
            return _unescape_lua_string(text)
        if kind == "NUMBER":
            self._advance()
            return _parse_lua_number(text)
        if kind == "IDENT":
            self._advance()
            if text == "true":
                return True
            if text == "false":
                return False
            if text == "nil":
                return None
            raise ValueError(f"Unsupported Lua identifier {text!r} at offset {offset}")
        if kind == "PUNCT" and text == "{":
            return self._parse_table()
        raise ValueError(f"Unexpected token {kind}({text!r}) at offset {offset}")

    def _parse_table(self) -> dict[Any, Any]:
        self._expect("PUNCT", "{")
        table: dict[Any, Any] = {}
        next_index = 1
        while self._cur is not None:
            kind, text, _ = self._cur
            if kind == "PUNCT" and text == "}":
                self._advance()
                return table
            if kind == "PUNCT" and text == "[":
                self._advance()
                key = self._parse_value()
                self._expect("PUNCT", "]")
                self._expect("PUNCT", "=")
                value = self._parse_value()
                if value is not None:
                    table[key] = value
            elif kind == "IDENT":
                saved = text
                self._advance()
                if self._cur is not None and self._cur[0] == "PUNCT" and self._cur[1] == "=":
                    self._advance()
                    value = self._parse_value()
                    if value is not None:
                        table[saved] = value
                else:
                    if saved == "true":
                        value = True
                    elif saved == "false":
                        value = False
                    elif saved == "nil":
                        value = None
                    else:
                        raise ValueError(f"Unexpected identifier {saved!r} in Lua table")
                    if value is not None:
                        table[next_index] = value
                    next_index += 1
            else:
                value = self._parse_value()
                if value is not None:
                    table[next_index] = value
                next_index += 1
            if self._cur is not None and self._cur[0] == "PUNCT" and self._cur[1] in (",", ";"):
                self._advance()
        raise ValueError("Unterminated Lua table literal")


def parse_saved_variables(text: str) -> dict[str, Any]:
    """Parse top-level Lua SavedVariables assignments into Python objects."""
    return _LuaParser(text).parse_assignments()


# ---------------------------------------------------------------------------
# Market, item variant, quality, and offer-book analytics
# ---------------------------------------------------------------------------


def extract_quality(link: str | None) -> int | None:
    if not isinstance(link, str) or not link:
        return None
    named = QUALITY_NAMED_RE.search(link)
    if named:
        return int(named.group(1))
    colored = QUALITY_HEX_RE.search(link)
    if colored:
        return QUALITY_HEX.get(colored.group(1).lower())
    return None


def normalize_variant_key(raw_key: Any, item_id: int) -> tuple[str, int]:
    """Return (variant_key, is_linked) with scanner-character level/spec stripped."""
    if _is_int(raw_key):
        return f"unlinked:{item_id}", 0
    key_str = str(raw_key)
    if key_str.startswith("item:"):
        parts = key_str.split(":")
        # WoW itemString: item:itemID:enchant:g1:g2:g3:g4:suffix:uniqueID:linkLevel:specID:...
        # Strip uniqueID (8), scanner linkLevel (9), and scanner specID (10) so curves stay continuous
        # across level-ups and bank alts while preserving enchant, gems, suffix, and bonus IDs.
        for idx in (8, 9, 10):
            if idx < len(parts):
                parts[idx] = ""
        while len(parts) > 2 and parts[-1] == "":
            parts.pop()
        return ":".join(parts), 1
    if key_str.startswith("battlepet:"):
        parts = key_str.split(":")
        # Strip pet GUID (field 7+) if present, keep species:level:quality:health:power:speed.
        return ":".join(parts[:7]), 1
    return key_str, 1


def normalize_market(snapshot_key: str, snapshot: dict[str, Any]) -> tuple[str, str | None]:
    """Return (market_key, ah_house) uniting same-faction capitals while separating neutral AH."""
    map_id = snapshot.get("mapID")
    zone = snapshot.get("zone")
    faction = snapshot.get("playerFaction")
    zone_lower = zone.lower() if isinstance(zone, str) else ""

    is_neutral = (_is_int(map_id) and map_id in NEUTRAL_MAP_IDS) or any(
        marker in zone_lower for marker in NEUTRAL_ZONE_MARKERS
    )
    if is_neutral:
        ah_house: str | None = "Neutral"
    elif isinstance(faction, str) and faction:
        ah_house = faction
    else:
        ah_house = None

    if snapshot_key.startswith("unassigned/"):
        return snapshot_key, ah_house

    region = snapshot.get("region")
    realm = snapshot.get("realm")
    game_mode_id = snapshot.get("gameModeID")
    character = snapshot.get("character")

    if isinstance(realm, str) and realm:
        scope, identity = "realm", realm
    elif _is_int(game_mode_id):
        scope, identity = "mode", str(game_mode_id)
    elif isinstance(character, str) and character:
        scope, identity = "character", character
    else:
        return snapshot_key, ah_house

    if not _is_int(region) or ah_house is None:
        return snapshot_key, ah_house
    return f"{scope}:{region}:{identity}:{ah_house}", ah_house


def _local_iso(timestamp: int) -> str:
    local_tz = datetime.now().astimezone().tzinfo
    return datetime.fromtimestamp(timestamp, tz=local_tz).isoformat(timespec="seconds")


def _weighted_percentile(sorted_tiers: list[tuple[float, int]], total_qty: int, quantile: float) -> float:
    target = quantile * total_qty
    cumulative = 0
    for price, qty in sorted_tiers:
        cumulative += qty
        if cumulative >= target:
            return price
    return sorted_tiers[-1][0]


@dataclass
class OfferBucket:
    quantity: int
    min_bid_copper: int
    bid_copper: int
    buyout_copper: int
    lot_count: int


@dataclass
class MergedVariant:
    item_id: int
    variant_key: str
    raw_item_key: str
    is_linked: int
    display_name: str | None
    base_name: str | None
    base_link: str | None
    quality: int | None
    listings: int
    quantity: int
    offers: dict[tuple[int, int, int, int], int]
    fallback_min_buyout: float | None


def _parse_offer_key(offer_key: str) -> tuple[int, int, int, int] | None:
    parts = offer_key.split(",")
    if len(parts) != 4:
        return None
    try:
        qty, min_bid, bid, buyout = (int(p) for p in parts)
    except ValueError:
        return None
    if qty <= 0 or min_bid < 0 or bid < 0 or buyout < 0:
        return None
    return qty, min_bid, bid, buyout


def merge_snapshot_items(raw_items: dict[Any, Any]) -> list[MergedVariant]:
    """Normalize keys and merge any variants that collide after stripping scanner level/spec."""
    merged: dict[str, MergedVariant] = {}
    for raw_key, entry in raw_items.items():
        if not isinstance(entry, dict):
            continue
        item_id = entry.get("itemID")
        if not _is_int(item_id) or item_id <= 0:
            continue
        variant_key, is_linked = normalize_variant_key(raw_key, item_id)
        name = entry.get("name") if isinstance(entry.get("name"), str) and entry.get("name") else None
        base_name = (
            entry.get("baseName") if isinstance(entry.get("baseName"), str) and entry.get("baseName") else None
        )
        base_link = (
            entry.get("baseLink") if isinstance(entry.get("baseLink"), str) and entry.get("baseLink") else None
        )
        display_name = name or base_name
        quality = extract_quality(base_link)
        listings = _nonneg_int(entry.get("listings"))
        quantity = _nonneg_int(entry.get("quantity"))
        fallback_min = entry.get("minUnitBuyoutCopper")
        fallback_min_f = (
            round(float(fallback_min), 4)
            if type(fallback_min) in (int, float) and math.isfinite(fallback_min) and fallback_min > 0
            else None
        )

        existing = merged.get(variant_key)
        if existing is None:
            existing = MergedVariant(
                item_id=item_id,
                variant_key=variant_key,
                raw_item_key=str(raw_key),
                is_linked=is_linked,
                display_name=display_name,
                base_name=base_name,
                base_link=base_link,
                quality=quality,
                listings=0,
                quantity=0,
                offers=defaultdict(int),
                fallback_min_buyout=fallback_min_f,
            )
            merged[variant_key] = existing
        else:
            if not existing.display_name and display_name:
                existing.display_name = display_name
            if not existing.base_name and base_name:
                existing.base_name = base_name
            if not existing.base_link and base_link:
                existing.base_link = base_link
            if existing.quality is None and quality is not None:
                existing.quality = quality
            if fallback_min_f is not None:
                if existing.fallback_min_buyout is None or fallback_min_f < existing.fallback_min_buyout:
                    existing.fallback_min_buyout = fallback_min_f

        existing.listings += listings
        existing.quantity += quantity

        raw_offers = entry.get("offers")
        if isinstance(raw_offers, dict):
            for offer_key, lot_count in raw_offers.items():
                if not isinstance(offer_key, str) or not _is_int(lot_count) or lot_count <= 0:
                    continue
                parsed = _parse_offer_key(offer_key)
                if parsed is not None:
                    existing.offers[parsed] += lot_count

    return list(merged.values())


def compute_offer_metrics(
    offers: dict[tuple[int, int, int, int], int],
    reported_listings: int,
    reported_quantity: int,
    fallback_min_buyout: float | None,
) -> tuple[dict[str, Any], list[OfferBucket]]:
    """Compute quantity-weighted price statistics and floor-depth metrics from an offer book."""
    buyout_tiers: dict[float, int] = defaultdict(int)
    buyout_lots: list[tuple[float, int, int, int]] = []  # (unit_buyout, qty, buyout, lot_count)
    buckets: list[OfferBucket] = []

    buyout_listings = 0
    buyout_quantity = 0
    buyout_total_copper = 0
    bid_only_listings = 0
    bid_only_quantity = 0
    min_unit_bid: float | None = None
    offer_listings_sum = 0
    offer_quantity_sum = 0

    for (qty, min_bid, bid, buyout), lot_count in offers.items():
        buckets.append(OfferBucket(qty, min_bid, bid, buyout, lot_count))
        lot_units = qty * lot_count
        offer_listings_sum += lot_count
        offer_quantity_sum += lot_units

        effective_bid = bid if bid > 0 else min_bid
        if effective_bid > 0:
            unit_bid = round(effective_bid / qty, 4)
            if min_unit_bid is None or unit_bid < min_unit_bid:
                min_unit_bid = unit_bid

        if buyout > 0:
            unit_buyout = round(buyout / qty, 4)
            buyout_tiers[unit_buyout] += lot_units
            buyout_lots.append((unit_buyout, qty, buyout, lot_count))
            buyout_listings += lot_count
            buyout_quantity += lot_units
            buyout_total_copper += buyout * lot_count
        else:
            bid_only_listings += lot_count
            bid_only_quantity += lot_units

    listings = reported_listings if reported_listings > 0 else offer_listings_sum
    quantity = reported_quantity if reported_quantity > 0 else offer_quantity_sum

    if buyout_tiers and buyout_quantity > 0:
        sorted_tiers = sorted(buyout_tiers.items(), key=lambda pair: pair[0])
        min_buyout = sorted_tiers[0][0]
        second_buyout = next((p for p, _ in sorted_tiers[1:] if p > min_buyout + 1e-6), None)
        max_buyout = sorted_tiers[-1][0]
        p10_buyout = _weighted_percentile(sorted_tiers, buyout_quantity, 0.10)
        p25_buyout = _weighted_percentile(sorted_tiers, buyout_quantity, 0.25)
        p50_buyout = _weighted_percentile(sorted_tiers, buyout_quantity, 0.50)
        mean_buyout = round(buyout_total_copper / buyout_quantity, 4)

        floor_cap = min_buyout * 1.05 + 1e-9
        low_tier_qty = 0
        low_tier_cost = 0
        for unit_buyout, qty, buyout, lot_count in buyout_lots:
            if unit_buyout <= floor_cap:
                low_tier_qty += qty * lot_count
                low_tier_cost += buyout * lot_count
    else:
        min_buyout = fallback_min_buyout
        second_buyout = None
        max_buyout = min_buyout
        p10_buyout = min_buyout
        p25_buyout = min_buyout
        p50_buyout = min_buyout
        mean_buyout = min_buyout
        low_tier_qty = 0
        low_tier_cost = 0

    metrics = {
        "listings": listings,
        "quantity": quantity,
        "buyout_listings": buyout_listings,
        "buyout_quantity": buyout_quantity,
        "bid_only_listings": bid_only_listings,
        "bid_only_quantity": bid_only_quantity,
        "offer_buckets": len(buckets),
        "min_unit_buyout": min_buyout,
        "second_unit_buyout": second_buyout,
        "p10_unit_buyout": p10_buyout,
        "p25_unit_buyout": p25_buyout,
        "p50_unit_buyout": p50_buyout,
        "mean_unit_buyout": mean_buyout,
        "max_unit_buyout": max_buyout,
        "min_unit_bid": min_unit_bid,
        "low_tier_quantity": low_tier_qty,
        "low_tier_cost_copper": low_tier_cost,
    }
    return metrics, buckets


def compute_variant_metrics(variant: MergedVariant) -> tuple[dict[str, Any], list[OfferBucket]]:
    return compute_offer_metrics(
        variant.offers,
        variant.listings,
        variant.quantity,
        variant.fallback_min_buyout,
    )


def compute_item_id_summaries(variants: list[MergedVariant]) -> list[tuple[int, int, int, dict[str, Any]]]:
    """Merge all linked and unlinked listings per item_id to get exact commodity-level percentiles."""
    by_id: dict[int, list[MergedVariant]] = defaultdict(list)
    for v in variants:
        by_id[v.item_id].append(v)

    summaries: list[tuple[int, int, int, dict[str, Any]]] = []
    for item_id, group in by_id.items():
        combined_offers: dict[tuple[int, int, int, int], int] = defaultdict(int)
        total_listings = 0
        total_quantity = 0
        fallback_min: float | None = None
        linked_variants = 0
        has_unlinked = 0
        for v in group:
            total_listings += v.listings
            total_quantity += v.quantity
            if v.is_linked:
                linked_variants += 1
            else:
                has_unlinked = 1
            if v.fallback_min_buyout is not None:
                if fallback_min is None or v.fallback_min_buyout < fallback_min:
                    fallback_min = v.fallback_min_buyout
            for key, lot_count in v.offers.items():
                combined_offers[key] += lot_count
        metrics, _ = compute_offer_metrics(combined_offers, total_listings, total_quantity, fallback_min)
        summaries.append((item_id, linked_variants, has_unlinked, metrics))
    return summaries


# ---------------------------------------------------------------------------
# SQLite schema & idempotent import engine
# ---------------------------------------------------------------------------

SCHEMA_SQL = """
CREATE TABLE IF NOT EXISTS schema_meta (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS import_files (
    source_file TEXT PRIMARY KEY,
    source_mtime_ns INTEGER NOT NULL,
    source_size INTEGER NOT NULL,
    includes_offers INTEGER NOT NULL,
    schema_version INTEGER NOT NULL,
    imported_at INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS snapshots (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    snapshot_key TEXT NOT NULL,
    market_key TEXT NOT NULL,
    scanned_at INTEGER NOT NULL,
    scanned_at_local TEXT NOT NULL,
    imported_at INTEGER NOT NULL,
    imported_at_local TEXT NOT NULL,
    updated_at INTEGER NOT NULL,
    region INTEGER,
    realm TEXT,
    game_mode_id INTEGER,
    character_name TEXT,
    player_faction TEXT,
    ah_house TEXT,
    map_id INTEGER,
    zone TEXT,
    listings INTEGER NOT NULL,
    quantity INTEGER NOT NULL,
    unlinked_listings INTEGER NOT NULL DEFAULT 0,
    base_linked_listings INTEGER NOT NULL DEFAULT 0,
    distinct_items INTEGER NOT NULL DEFAULT 0,
    distinct_variants INTEGER NOT NULL DEFAULT 0,
    has_offers INTEGER NOT NULL DEFAULT 1,
    source_file TEXT,
    source_mtime INTEGER,
    UNIQUE(snapshot_key, scanned_at)
);

CREATE INDEX IF NOT EXISTS idx_snapshots_market_time
    ON snapshots(market_key, scanned_at);

CREATE TABLE IF NOT EXISTS items (
    item_id INTEGER PRIMARY KEY,
    base_name TEXT,
    sample_name TEXT,
    base_link TEXT,
    quality INTEGER,
    first_seen_at INTEGER NOT NULL,
    last_seen_at INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_items_name
    ON items(base_name, sample_name);

CREATE TABLE IF NOT EXISTS item_id_snapshots (
    snapshot_id INTEGER NOT NULL REFERENCES snapshots(id) ON DELETE CASCADE,
    item_id INTEGER NOT NULL,
    linked_variants INTEGER NOT NULL,
    has_unlinked INTEGER NOT NULL,
    listings INTEGER NOT NULL,
    quantity INTEGER NOT NULL,
    buyout_listings INTEGER NOT NULL,
    buyout_quantity INTEGER NOT NULL,
    bid_only_listings INTEGER NOT NULL,
    bid_only_quantity INTEGER NOT NULL,
    offer_buckets INTEGER NOT NULL,
    min_unit_buyout REAL,
    second_unit_buyout REAL,
    p10_unit_buyout REAL,
    p25_unit_buyout REAL,
    p50_unit_buyout REAL,
    mean_unit_buyout REAL,
    max_unit_buyout REAL,
    min_unit_bid REAL,
    low_tier_quantity INTEGER NOT NULL DEFAULT 0,
    low_tier_cost_copper INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (snapshot_id, item_id)
);

CREATE INDEX IF NOT EXISTS idx_item_id_snapshots_item_snap
    ON item_id_snapshots(item_id, snapshot_id);

CREATE TABLE IF NOT EXISTS item_snapshots (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    snapshot_id INTEGER NOT NULL REFERENCES snapshots(id) ON DELETE CASCADE,
    item_id INTEGER NOT NULL,
    variant_key TEXT NOT NULL,
    raw_item_key TEXT NOT NULL,
    is_linked INTEGER NOT NULL,
    display_name TEXT,
    base_link TEXT,
    listings INTEGER NOT NULL,
    quantity INTEGER NOT NULL,
    buyout_listings INTEGER NOT NULL,
    buyout_quantity INTEGER NOT NULL,
    bid_only_listings INTEGER NOT NULL,
    bid_only_quantity INTEGER NOT NULL,
    offer_buckets INTEGER NOT NULL,
    min_unit_buyout REAL,
    second_unit_buyout REAL,
    p10_unit_buyout REAL,
    p25_unit_buyout REAL,
    p50_unit_buyout REAL,
    mean_unit_buyout REAL,
    max_unit_buyout REAL,
    min_unit_bid REAL,
    low_tier_quantity INTEGER NOT NULL DEFAULT 0,
    low_tier_cost_copper INTEGER NOT NULL DEFAULT 0,
    UNIQUE(snapshot_id, variant_key)
);

CREATE INDEX IF NOT EXISTS idx_item_snapshots_item_snap
    ON item_snapshots(item_id, snapshot_id);

CREATE INDEX IF NOT EXISTS idx_item_snapshots_variant_snap
    ON item_snapshots(variant_key, snapshot_id);

CREATE TABLE IF NOT EXISTS offer_snapshots (
    item_snapshot_id INTEGER NOT NULL REFERENCES item_snapshots(id) ON DELETE CASCADE,
    quantity INTEGER NOT NULL,
    min_bid_copper INTEGER NOT NULL,
    bid_copper INTEGER NOT NULL,
    buyout_copper INTEGER NOT NULL,
    lot_count INTEGER NOT NULL,
    PRIMARY KEY (item_snapshot_id, quantity, min_bid_copper, bid_copper, buyout_copper)
) WITHOUT ROWID;

DROP VIEW IF EXISTS v_item_history;
CREATE VIEW v_item_history AS
SELECT
    s.id AS snapshot_id,
    s.market_key,
    s.snapshot_key,
    s.zone,
    s.scanned_at,
    s.scanned_at_local,
    i.item_id,
    COALESCE(i.display_name, it.base_name, it.sample_name) AS item_name,
    it.quality,
    i.variant_key,
    i.is_linked,
    i.listings,
    i.quantity,
    i.buyout_quantity,
    i.bid_only_listings,
    i.min_unit_buyout,
    i.second_unit_buyout,
    i.p10_unit_buyout,
    i.p25_unit_buyout,
    i.p50_unit_buyout,
    i.mean_unit_buyout,
    i.max_unit_buyout,
    i.min_unit_bid,
    i.low_tier_quantity,
    i.low_tier_cost_copper,
    ROUND(i.min_unit_buyout / 10000.0, 4) AS min_gold,
    ROUND(i.second_unit_buyout / 10000.0, 4) AS second_gold,
    ROUND(i.p25_unit_buyout / 10000.0, 4) AS p25_gold,
    ROUND(i.p50_unit_buyout / 10000.0, 4) AS median_gold,
    ROUND(i.low_tier_cost_copper / 10000.0, 4) AS low_tier_cost_gold,
    CASE
        WHEN i.min_unit_buyout > 0 AND i.second_unit_buyout > i.min_unit_buyout
        THEN ROUND((i.second_unit_buyout - i.min_unit_buyout) * 100.0 / i.min_unit_buyout, 2)
        ELSE NULL
    END AS second_spread_pct,
    CASE
        WHEN i.min_unit_buyout > 0 AND i.p25_unit_buyout > 0
        THEN ROUND((i.p25_unit_buyout * 0.95 - i.min_unit_buyout) * 100.0 / i.min_unit_buyout, 2)
        ELSE NULL
    END AS p25_net_profit_pct,
    CASE
        WHEN i.min_unit_buyout > 0 AND i.p50_unit_buyout > 0
        THEN ROUND((i.p50_unit_buyout * 0.95 - i.min_unit_buyout) * 100.0 / i.min_unit_buyout, 2)
        ELSE NULL
    END AS median_net_profit_pct
FROM item_snapshots i
JOIN snapshots s ON s.id = i.snapshot_id
LEFT JOIN items it ON it.item_id = i.item_id;

DROP VIEW IF EXISTS v_commodity_history;
CREATE VIEW v_commodity_history AS
SELECT
    s.id AS snapshot_id,
    s.market_key,
    s.snapshot_key,
    s.zone,
    s.scanned_at,
    s.scanned_at_local,
    c.item_id,
    COALESCE(it.base_name, it.sample_name) AS item_name,
    it.quality,
    c.linked_variants,
    c.has_unlinked,
    c.listings,
    c.quantity,
    c.buyout_quantity,
    c.bid_only_listings,
    c.min_unit_buyout,
    c.second_unit_buyout,
    c.p10_unit_buyout,
    c.p25_unit_buyout,
    c.p50_unit_buyout,
    c.mean_unit_buyout,
    c.max_unit_buyout,
    c.min_unit_bid,
    c.low_tier_quantity,
    c.low_tier_cost_copper,
    ROUND(c.min_unit_buyout / 10000.0, 4) AS min_gold,
    ROUND(c.second_unit_buyout / 10000.0, 4) AS second_gold,
    ROUND(c.p25_unit_buyout / 10000.0, 4) AS p25_gold,
    ROUND(c.p50_unit_buyout / 10000.0, 4) AS median_gold,
    ROUND(c.mean_unit_buyout / 10000.0, 4) AS mean_gold,
    ROUND(c.low_tier_cost_copper / 10000.0, 4) AS low_tier_cost_gold,
    CASE
        WHEN c.min_unit_buyout > 0 AND c.second_unit_buyout > c.min_unit_buyout
        THEN ROUND((c.second_unit_buyout - c.min_unit_buyout) * 100.0 / c.min_unit_buyout, 2)
        ELSE NULL
    END AS second_spread_pct,
    CASE
        WHEN c.min_unit_buyout > 0 AND c.p25_unit_buyout > 0
        THEN ROUND((c.p25_unit_buyout * 0.95 - c.min_unit_buyout) * 100.0 / c.min_unit_buyout, 2)
        ELSE NULL
    END AS p25_net_profit_pct,
    CASE
        WHEN c.min_unit_buyout > 0 AND c.p50_unit_buyout > 0
        THEN ROUND((c.p50_unit_buyout * 0.95 - c.min_unit_buyout) * 100.0 / c.min_unit_buyout, 2)
        ELSE NULL
    END AS median_net_profit_pct
FROM item_id_snapshots c
JOIN snapshots s ON s.id = c.snapshot_id
LEFT JOIN items it ON it.item_id = c.item_id;
"""


def open_database(db_path: Path) -> sqlite3.Connection:
    db_path.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(db_path)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA journal_mode = WAL")
    conn.execute("PRAGMA foreign_keys = ON")
    conn.execute("PRAGMA synchronous = NORMAL")
    conn.executescript(SCHEMA_SQL)
    conn.execute(
        "INSERT OR REPLACE INTO schema_meta(key, value) VALUES('schema_version', ?)",
        (str(SCHEMA_VERSION),),
    )
    conn.commit()
    return conn


@dataclass
class SnapshotImportResult:
    snapshot_key: str
    market_key: str
    zone: str | None
    scanned_at: int
    scanned_at_local: str
    listings: int
    quantity: int
    distinct_items: int
    distinct_variants: int
    offer_rows: int
    action: str  # "inserted" | "enriched" | "replaced" | "skipped" | "unchanged_file"


def _upsert_item_catalog(
    conn: sqlite3.Connection,
    variants: list[MergedVariant],
    scanned_at: int,
) -> None:
    catalog_rows: dict[int, list[Any]] = {}
    for v in variants:
        plain_base = v.base_name or (v.display_name if v.variant_key == f"item:{v.item_id}" else None)
        sample_name = v.display_name or v.base_name
        row = catalog_rows.get(v.item_id)
        if row is None:
            catalog_rows[v.item_id] = [
                v.item_id,
                plain_base,
                sample_name,
                v.base_link,
                v.quality,
                scanned_at,
                scanned_at,
            ]
        else:
            if row[1] is None and plain_base is not None:
                row[1] = plain_base
            if row[2] is None and sample_name is not None:
                row[2] = sample_name
            if row[3] is None and v.base_link is not None:
                row[3] = v.base_link
            if row[4] is None and v.quality is not None:
                row[4] = v.quality

    conn.executemany(
        """
        INSERT INTO items(item_id, base_name, sample_name, base_link, quality, first_seen_at, last_seen_at)
        VALUES(?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(item_id) DO UPDATE SET
            base_name = COALESCE(items.base_name, excluded.base_name),
            sample_name = COALESCE(items.sample_name, excluded.sample_name),
            base_link = COALESCE(items.base_link, excluded.base_link),
            quality = COALESCE(items.quality, excluded.quality),
            first_seen_at = MIN(items.first_seen_at, excluded.first_seen_at),
            last_seen_at = MAX(items.last_seen_at, excluded.last_seen_at)
        """,
        catalog_rows.values(),
    )


def _flush_offers(
    cur: sqlite3.Cursor,
    offer_batch: list[tuple[int, int, int, int, int, int]],
    *,
    ignore_duplicates: bool = False,
) -> int:
    if not offer_batch:
        return 0
    verb = "INSERT OR IGNORE" if ignore_duplicates else "INSERT"
    cur.executemany(
        f"""
        {verb} INTO offer_snapshots(
            item_snapshot_id, quantity, min_bid_copper, bid_copper, buyout_copper, lot_count
        ) VALUES (?, ?, ?, ?, ?, ?)
        """,
        offer_batch,
    )
    count = len(offer_batch)
    offer_batch.clear()
    return count


def _insert_item_id_summaries(
    cur: sqlite3.Cursor,
    snapshot_id: int,
    variants: list[MergedVariant],
    *,
    ignore_duplicates: bool = False,
) -> int:
    summaries = compute_item_id_summaries(variants)
    verb = "INSERT OR IGNORE" if ignore_duplicates else "INSERT"
    rows = [
        (
            snapshot_id,
            item_id,
            linked_variants,
            has_unlinked,
            m["listings"],
            m["quantity"],
            m["buyout_listings"],
            m["buyout_quantity"],
            m["bid_only_listings"],
            m["bid_only_quantity"],
            m["offer_buckets"],
            m["min_unit_buyout"],
            m["second_unit_buyout"],
            m["p10_unit_buyout"],
            m["p25_unit_buyout"],
            m["p50_unit_buyout"],
            m["mean_unit_buyout"],
            m["max_unit_buyout"],
            m["min_unit_bid"],
            m["low_tier_quantity"],
            m["low_tier_cost_copper"],
        )
        for item_id, linked_variants, has_unlinked, m in summaries
    ]
    cur.executemany(
        f"""
        {verb} INTO item_id_snapshots(
            snapshot_id, item_id, linked_variants, has_unlinked,
            listings, quantity, buyout_listings, buyout_quantity,
            bid_only_listings, bid_only_quantity, offer_buckets,
            min_unit_buyout, second_unit_buyout,
            p10_unit_buyout, p25_unit_buyout, p50_unit_buyout,
            mean_unit_buyout, max_unit_buyout, min_unit_bid,
            low_tier_quantity, low_tier_cost_copper
        ) VALUES (
            ?, ?, ?, ?,
            ?, ?, ?, ?,
            ?, ?, ?,
            ?, ?,
            ?, ?, ?,
            ?, ?, ?,
            ?, ?
        )
        """,
        rows,
    )
    return len(rows)


def _insert_snapshot_details(
    conn: sqlite3.Connection,
    snapshot_id: int,
    variants: list[MergedVariant],
    include_offers: bool,
) -> int:
    offer_rows_total = 0
    offer_batch: list[tuple[int, int, int, int, int, int]] = []
    cur = conn.cursor()
    _insert_item_id_summaries(cur, snapshot_id, variants)

    for v in variants:
        metrics, buckets = compute_variant_metrics(v)
        cur.execute(
            """
            INSERT INTO item_snapshots(
                snapshot_id, item_id, variant_key, raw_item_key, is_linked,
                display_name, base_link,
                listings, quantity, buyout_listings, buyout_quantity,
                bid_only_listings, bid_only_quantity, offer_buckets,
                min_unit_buyout, second_unit_buyout,
                p10_unit_buyout, p25_unit_buyout, p50_unit_buyout,
                mean_unit_buyout, max_unit_buyout, min_unit_bid,
                low_tier_quantity, low_tier_cost_copper
            ) VALUES (
                ?, ?, ?, ?, ?,
                ?, ?,
                ?, ?, ?, ?,
                ?, ?, ?,
                ?, ?,
                ?, ?, ?,
                ?, ?, ?,
                ?, ?
            )
            """,
            (
                snapshot_id,
                v.item_id,
                v.variant_key,
                v.raw_item_key,
                v.is_linked,
                v.display_name,
                v.base_link,
                metrics["listings"],
                metrics["quantity"],
                metrics["buyout_listings"],
                metrics["buyout_quantity"],
                metrics["bid_only_listings"],
                metrics["bid_only_quantity"],
                metrics["offer_buckets"],
                metrics["min_unit_buyout"],
                metrics["second_unit_buyout"],
                metrics["p10_unit_buyout"],
                metrics["p25_unit_buyout"],
                metrics["p50_unit_buyout"],
                metrics["mean_unit_buyout"],
                metrics["max_unit_buyout"],
                metrics["min_unit_bid"],
                metrics["low_tier_quantity"],
                metrics["low_tier_cost_copper"],
            ),
        )
        if include_offers and buckets:
            item_snap_id = cur.lastrowid
            assert item_snap_id is not None
            for b in buckets:
                offer_batch.append(
                    (item_snap_id, b.quantity, b.min_bid_copper, b.bid_copper, b.buyout_copper, b.lot_count)
                )
            if len(offer_batch) >= OFFER_BATCH_SIZE:
                offer_rows_total += _flush_offers(cur, offer_batch)

    offer_rows_total += _flush_offers(cur, offer_batch)
    return offer_rows_total


def _file_is_unchanged(
    conn: sqlite3.Connection,
    canonical_source: str,
    mtime_ns: int,
    size: int,
    include_offers: bool,
) -> bool:
    row = conn.execute(
        """
        SELECT source_mtime_ns, source_size, includes_offers, schema_version
        FROM import_files
        WHERE source_file = ?
        """,
        (canonical_source,),
    ).fetchone()
    if row is None:
        return False
    if (
        int(row["source_mtime_ns"]) != mtime_ns
        or int(row["source_size"]) != size
        or int(row["schema_version"]) != SCHEMA_VERSION
    ):
        return False
    if include_offers and int(row["includes_offers"]) == 0:
        return False
    return True


def _record_imported_file(
    conn: sqlite3.Connection,
    canonical_source: str,
    mtime_ns: int,
    size: int,
    include_offers: bool,
    imported_at: int,
) -> None:
    conn.execute(
        """
        INSERT INTO import_files(
            source_file, source_mtime_ns, source_size, includes_offers, schema_version, imported_at
        ) VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT(source_file) DO UPDATE SET
            source_mtime_ns = excluded.source_mtime_ns,
            source_size = excluded.source_size,
            includes_offers = CASE
                WHEN import_files.source_mtime_ns = excluded.source_mtime_ns
                 AND import_files.source_size = excluded.source_size
                 AND import_files.schema_version = excluded.schema_version
                THEN MAX(import_files.includes_offers, excluded.includes_offers)
                ELSE excluded.includes_offers
            END,
            schema_version = excluded.schema_version,
            imported_at = excluded.imported_at
        """,
        (canonical_source, mtime_ns, size, 1 if include_offers else 0, SCHEMA_VERSION, imported_at),
    )


def import_saved_variables_file(
    conn: sqlite3.Connection,
    source_path: Path,
    *,
    include_offers: bool = True,
    force: bool = False,
    now: int | None = None,
    warnings: list[str] | None = None,
) -> list[SnapshotImportResult]:
    """Parse one AuctionScanForever.lua file and import all valid snapshots transactionally."""
    canonical_path = source_path.resolve()
    canonical_str = str(canonical_path)
    stat_info = canonical_path.stat()
    mtime_ns = stat_info.st_mtime_ns
    file_size = stat_info.st_size
    imported_at = int(time.time()) if now is None else int(now)

    if not force and _file_is_unchanged(conn, canonical_str, mtime_ns, file_size, include_offers):
        return [
            SnapshotImportResult(
                snapshot_key="",
                market_key="",
                zone=None,
                scanned_at=0,
                scanned_at_local="",
                listings=0,
                quantity=0,
                distinct_items=0,
                distinct_variants=0,
                offer_rows=0,
                action="unchanged_file",
            )
        ]

    text = canonical_path.read_text(encoding="utf-8", errors="replace")
    parsed = parse_saved_variables(text)
    db = parsed.get("AuctionScanForeverDB")
    if not isinstance(db, dict):
        raise ValueError(f"{source_path}: missing AuctionScanForeverDB table")
    if db.get("version") != 1:
        raise ValueError(f"{source_path}: unsupported AuctionScanForeverDB version {db.get('version')!r}")
    snapshots = db.get("snapshots")
    if not isinstance(snapshots, dict):
        raise ValueError(f"{source_path}: missing snapshots table")

    imported_at_local = _local_iso(imported_at)
    source_mtime = int(stat_info.st_mtime)
    results: list[SnapshotImportResult] = []

    for snapshot_key, snapshot in sorted(snapshots.items(), key=lambda pair: str(pair[0])):
        if not isinstance(snapshot_key, str) or not isinstance(snapshot, dict):
            if warnings is not None:
                warnings.append(f"忽略格式异常的快照项：{snapshot_key!r}")
            continue
        scanned_at = snapshot.get("scannedAt")
        raw_items = snapshot.get("items")
        if not _is_int(scanned_at) or scanned_at <= 0 or not isinstance(raw_items, dict):
            if warnings is not None:
                warnings.append(f"忽略缺少有效 scannedAt 或 items 的快照：{snapshot_key}")
            continue

        market_key, ah_house = normalize_market(snapshot_key, snapshot)
        scanned_at_local = _local_iso(scanned_at)
        unlinked_listings = _nonneg_int(snapshot.get("unlinkedListings"))
        base_linked_listings = _nonneg_int(snapshot.get("baseLinkedListings"))
        zone = snapshot.get("zone") if isinstance(snapshot.get("zone"), str) else None

        with conn:
            existing = conn.execute(
                """
                SELECT id, listings, quantity, distinct_items, distinct_variants,
                       base_linked_listings, has_offers
                FROM snapshots
                WHERE snapshot_key = ? AND scanned_at = ?
                """,
                (snapshot_key, scanned_at),
            ).fetchone()

            if existing is not None and not force:
                snap_id = int(existing["id"])
                needs_offers = include_offers and int(existing["has_offers"]) == 0
                needs_item_id_summary = (
                    conn.execute(
                        "SELECT 1 FROM item_id_snapshots WHERE snapshot_id = ? LIMIT 1",
                        (snap_id,),
                    ).fetchone()
                    is None
                    and int(existing["distinct_items"]) > 0
                )
                has_missing_labels = (
                    conn.execute(
                        """
                        SELECT 1 FROM item_snapshots
                        WHERE snapshot_id = ?
                          AND (display_name IS NULL OR (is_linked = 0 AND base_link IS NULL))
                        LIMIT 1
                        """,
                        (snap_id,),
                    ).fetchone()
                    is not None
                )
                needs_links = base_linked_listings > int(existing["base_linked_listings"]) or has_missing_labels

                if not (needs_offers or needs_item_id_summary or needs_links):
                    results.append(
                        SnapshotImportResult(
                            snapshot_key=snapshot_key,
                            market_key=market_key,
                            zone=zone,
                            scanned_at=scanned_at,
                            scanned_at_local=scanned_at_local,
                            listings=int(existing["listings"]),
                            quantity=int(existing["quantity"]),
                            distinct_items=int(existing["distinct_items"]),
                            distinct_variants=int(existing["distinct_variants"]),
                            offer_rows=0,
                            action="skipped",
                        )
                    )
                    continue

                variants = merge_snapshot_items(raw_items)
                distinct_items = len({v.item_id for v in variants})
                distinct_variants = len(variants)
                listings = _nonneg_int(snapshot.get("listings")) or sum(v.listings for v in variants)
                quantity = _nonneg_int(snapshot.get("quantity")) or sum(v.quantity for v in variants)
                enriched = False
                offer_rows = 0

                _upsert_item_catalog(conn, variants, scanned_at)

                if needs_links:
                    updates = [
                        (v.display_name, v.base_link, snap_id, v.variant_key, v.display_name, v.base_link)
                        for v in variants
                        if v.display_name is not None or v.base_link is not None
                    ]
                    if updates:
                        cur = conn.executemany(
                            """
                            UPDATE item_snapshots
                            SET display_name = COALESCE(display_name, ?),
                                base_link = COALESCE(base_link, ?)
                            WHERE snapshot_id = ? AND variant_key = ?
                              AND ((display_name IS NULL AND ? IS NOT NULL)
                                OR (base_link IS NULL AND ? IS NOT NULL))
                            """,
                            updates,
                        )
                        if cur.rowcount > 0:
                            enriched = True

                if needs_item_id_summary:
                    cur = conn.cursor()
                    if _insert_item_id_summaries(cur, snap_id, variants, ignore_duplicates=True) > 0:
                        enriched = True

                if needs_offers:
                    cur = conn.cursor()
                    id_map = {
                        row["variant_key"]: int(row["id"])
                        for row in cur.execute(
                            "SELECT id, variant_key FROM item_snapshots WHERE snapshot_id = ?",
                            (snap_id,),
                        )
                    }
                    offer_batch: list[tuple[int, int, int, int, int, int]] = []
                    for v in variants:
                        item_snap_id = id_map.get(v.variant_key)
                        if item_snap_id is None:
                            continue
                        for (qty, min_bid, bid, buyout), lot_count in v.offers.items():
                            offer_batch.append((item_snap_id, qty, min_bid, bid, buyout, lot_count))
                            if len(offer_batch) >= OFFER_BATCH_SIZE:
                                offer_rows += _flush_offers(cur, offer_batch, ignore_duplicates=True)
                    offer_rows += _flush_offers(cur, offer_batch, ignore_duplicates=True)
                    conn.execute("UPDATE snapshots SET has_offers = 1 WHERE id = ?", (snap_id,))
                    enriched = True

                if base_linked_listings > int(existing["base_linked_listings"]):
                    conn.execute(
                        "UPDATE snapshots SET base_linked_listings = ? WHERE id = ?",
                        (base_linked_listings, snap_id),
                    )
                    enriched = True

                if enriched:
                    conn.execute(
                        "UPDATE snapshots SET source_mtime = ?, updated_at = ? WHERE id = ?",
                        (source_mtime, imported_at, snap_id),
                    )

                results.append(
                    SnapshotImportResult(
                        snapshot_key=snapshot_key,
                        market_key=market_key,
                        zone=zone,
                        scanned_at=scanned_at,
                        scanned_at_local=scanned_at_local,
                        listings=listings,
                        quantity=quantity,
                        distinct_items=distinct_items,
                        distinct_variants=distinct_variants,
                        offer_rows=offer_rows,
                        action="enriched" if enriched else "skipped",
                    )
                )
                continue

            variants = merge_snapshot_items(raw_items)
            distinct_items = len({v.item_id for v in variants})
            distinct_variants = len(variants)
            listings = _nonneg_int(snapshot.get("listings")) or sum(v.listings for v in variants)
            quantity = _nonneg_int(snapshot.get("quantity")) or sum(v.quantity for v in variants)

            _upsert_item_catalog(conn, variants, scanned_at)

            action = "inserted"
            if existing is not None and force:
                conn.execute("DELETE FROM snapshots WHERE id = ?", (int(existing["id"]),))
                action = "replaced"

            cur = conn.execute(
                """
                INSERT INTO snapshots(
                    snapshot_key, market_key, scanned_at, scanned_at_local,
                    imported_at, imported_at_local, updated_at,
                    region, realm, game_mode_id, character_name, player_faction,
                    ah_house, map_id, zone,
                    listings, quantity, unlinked_listings, base_linked_listings,
                    distinct_items, distinct_variants, has_offers,
                    source_file, source_mtime
                ) VALUES (
                    ?, ?, ?, ?,
                    ?, ?, ?,
                    ?, ?, ?, ?, ?,
                    ?, ?, ?,
                    ?, ?, ?, ?,
                    ?, ?, ?,
                    ?, ?
                )
                """,
                (
                    snapshot_key,
                    market_key,
                    scanned_at,
                    scanned_at_local,
                    imported_at,
                    imported_at_local,
                    imported_at,
                    snapshot.get("region") if _is_int(snapshot.get("region")) else None,
                    snapshot.get("realm") if isinstance(snapshot.get("realm"), str) else None,
                    snapshot.get("gameModeID") if _is_int(snapshot.get("gameModeID")) else None,
                    snapshot.get("character") if isinstance(snapshot.get("character"), str) else None,
                    snapshot.get("playerFaction") if isinstance(snapshot.get("playerFaction"), str) else None,
                    ah_house,
                    snapshot.get("mapID") if _is_int(snapshot.get("mapID")) else None,
                    zone,
                    listings,
                    quantity,
                    unlinked_listings,
                    base_linked_listings,
                    distinct_items,
                    distinct_variants,
                    1 if include_offers else 0,
                    canonical_str,
                    source_mtime,
                ),
            )
            snapshot_id = cur.lastrowid
            assert snapshot_id is not None
            offer_rows = _insert_snapshot_details(conn, snapshot_id, variants, include_offers)
            results.append(
                SnapshotImportResult(
                    snapshot_key=snapshot_key,
                    market_key=market_key,
                    zone=zone,
                    scanned_at=scanned_at,
                    scanned_at_local=scanned_at_local,
                    listings=listings,
                    quantity=quantity,
                    distinct_items=distinct_items,
                    distinct_variants=distinct_variants,
                    offer_rows=offer_rows,
                    action=action,
                )
            )

    with conn:
        _record_imported_file(conn, canonical_str, mtime_ns, file_size, include_offers, imported_at)

    return results


def discover_saved_variables(client_dir: Path) -> list[Path]:
    """Locate AuctionScanForever.lua files under WTF/Account/*/SavedVariables/."""
    account_root = client_dir / "WTF" / "Account"
    if not account_root.is_dir():
        return []
    found: list[Path] = []
    for candidate in sorted(account_root.glob("*/SavedVariables/AuctionScanForever.lua")):
        if candidate.is_file():
            found.append(candidate)
    return found


def resolve_inputs(inputs: list[Path] | None, client_dir: Path) -> list[Path]:
    raw_paths: list[Path] = []
    if not inputs:
        raw_paths = discover_saved_variables(client_dir)
    else:
        for path in inputs:
            expanded = path.expanduser()
            if expanded.is_file():
                raw_paths.append(expanded)
            elif expanded.is_dir():
                matches = sorted(p for p in expanded.rglob("AuctionScanForever.lua") if p.is_file())
                raw_paths.extend(matches)
            else:
                raise FileNotFoundError(f"输入路径不存在：{expanded}")

    seen: set[Path] = set()
    unique: list[Path] = []
    for path in raw_paths:
        canonical = path.resolve()
        if canonical not in seen:
            seen.add(canonical)
            unique.append(path)
    return unique


def _action_label(action: str) -> str:
    return {
        "inserted": "新增",
        "enriched": "补链更新",
        "replaced": "覆盖重建",
        "skipped": "已存在跳过",
        "unchanged_file": "文件未变更跳过",
    }.get(action, action)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="将 AuctionScanForever.lua 拍卖行快照增量导入本地 SQLite 时序数据库。"
    )
    parser.add_argument(
        "--input",
        type=Path,
        nargs="+",
        help="指定一个或多个 AuctionScanForever.lua 文件（或目录）；默认自动查找本机客户端 WTF 目录。",
    )
    parser.add_argument(
        "--db",
        type=Path,
        default=DEFAULT_DB,
        help=f"SQLite 数据库路径（默认：{DEFAULT_DB}）",
    )
    parser.add_argument(
        "--client-dir",
        type=Path,
        default=Path(os.environ.get("WOW_CLIENT_DIR", str(DEFAULT_CLIENT))).expanduser(),
        help="WoW _forever_ 客户端根目录（默认读取 WOW_CLIENT_DIR 或本机默认路径）",
    )
    parser.add_argument(
        "--no-offers",
        action="store_true",
        help="不写入 offer_snapshots 盘口明细表，仅保留聚合指标表以节省磁盘空间。",
    )
    parser.add_argument(
        "--force",
        action="store_true",
        help="若相同 snapshot_key + scannedAt 已存在，强制覆盖重建该快照。",
    )
    parser.add_argument(
        "--export-prices",
        action="store_true",
        help="导入完成后自动从数据库导出 AuctionScanForever/PriceData.lua 供游戏内物品提示使用。",
    )
    parser.add_argument(
        "--prices-out",
        type=Path,
        default=None,
        help="配合 --export-prices 指定导出的 Lua 文件路径（默认：AuctionScanForever/PriceData.lua）。",
    )
    parser.add_argument(
        "--prices-days",
        type=int,
        default=7,
        help="配合 --export-prices 指定历史价格窗口天数（默认：7）。",
    )
    parser.add_argument(
        "--prices-market",
        type=str,
        default=None,
        help="配合 --export-prices 指定导出的 market_key（传 all 可合并全部市场；默认在单市场导入时使用本次市场）。",
    )
    parser.add_argument(
        "--quiet",
        action="store_true",
        help="静默模式，仅在出错时输出。",
    )
    args = parser.parse_args(argv)

    started = time.monotonic()
    try:
        files = resolve_inputs(args.input, args.client_dir)
    except FileNotFoundError as exc:
        print(f"错误：{exc}", file=sys.stderr)
        return 1

    if not files:
        print(
            f"未找到 AuctionScanForever.lua（检查路径：{args.client_dir / 'WTF' / 'Account'}）。"
            "请确认游戏内扫描完成后已执行 /reload 或正常退出角色，或用 --input 指定文件。",
            file=sys.stderr,
        )
        return 1

    conn = open_database(args.db)
    seen_markets: set[str] = set()
    try:
        for path in files:
            warnings: list[str] = []
            file_results = import_saved_variables_file(
                conn,
                path,
                include_offers=not args.no_offers,
                force=args.force,
                warnings=warnings,
            )
            for res in file_results:
                if res.action != "unchanged_file" and res.market_key:
                    seen_markets.add(res.market_key)
            for warn in warnings:
                print(f"警告：{path}: {warn}", file=sys.stderr)
            if not args.quiet:
                print(f"来源文件：{path}")
                if not file_results:
                    print("  （文件中尚无完整拍卖快照）")
                for res in file_results:
                    if res.action == "unchanged_file":
                        print("  [文件未变更跳过] 自上次导入后文件无改动（若刚在游戏内扫描，请先输入 /reload 写盘）")
                        continue
                    zone_label = f" · {res.zone}" if res.zone else ""
                    offer_note = f"，盘口 {res.offer_rows} 档" if res.offer_rows else ""
                    print(
                        f"  [{_action_label(res.action)}] {res.scanned_at_local} | "
                        f"{res.market_key}{zone_label} | "
                        f"{res.listings} 条挂单 / {res.quantity} 件 / "
                        f"{res.distinct_items} 种物品（{res.distinct_variants} 变体）{offer_note}"
                    )

        stats = conn.execute(
            """
            SELECT COUNT(*) AS snap_count,
                   MIN(scanned_at_local) AS first_at,
                   MAX(scanned_at_local) AS last_at,
                   (SELECT COUNT(*) FROM items) AS catalog_count
            FROM snapshots
            """
        ).fetchone()
    finally:
        conn.close()

    if not args.quiet:
        elapsed = time.monotonic() - started
        db_size_mb = args.db.stat().st_size / (1024 * 1024)
        span = f"{stats['first_at']} ~ {stats['last_at']}" if stats["snap_count"] else "无"
        print(
            f"数据库：{args.db}（{db_size_mb:.2f} MiB）| "
            f"累计 {stats['snap_count']} 份快照，物品字典 {stats['catalog_count']} 种 | "
            f"时间范围：{span} | 耗时 {elapsed:.2f}s"
        )

    if args.export_prices:
        try:
            from tools.auction_prices import DEFAULT_OUT as DEFAULT_PRICES_OUT, export_price_data
        except ImportError:
            from auction_prices import DEFAULT_OUT as DEFAULT_PRICES_OUT, export_price_data
        out_path = args.prices_out if args.prices_out is not None else DEFAULT_PRICES_OUT
        prices_market = args.prices_market
        if prices_market is None and len(seen_markets) == 1:
            prices_market = next(iter(seen_markets))
        try:
            export_res = export_price_data(
                args.db,
                out_path,
                days=args.prices_days,
                market=prices_market,
            )
        except (FileNotFoundError, ValueError, sqlite3.Error) as exc:
            print(f"错误：导出价格表失败：{exc}", file=sys.stderr)
            return 1
        if not args.quiet:
            size_kb = export_res.out_path.stat().st_size / 1024.0
            market_note = f"，市场：{export_res.market}" if export_res.market else ""
            print(
                f"已导出价格表：{export_res.out_path}（{size_kb:.1f} KiB）| "
                f"{export_res.item_count} 种物品 / {export_res.snapshot_count} 份快照（窗口 {export_res.days} 天{market_note}）"
            )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
