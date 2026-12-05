#!/usr/bin/env python3
"""Query local auction price trends and export compact Lua price tables for AuctionScanForever."""
from __future__ import annotations

import argparse
from dataclasses import dataclass
from datetime import datetime
import os
from pathlib import Path
import sqlite3
import stat
import statistics
import sys
import tempfile
import time
from typing import Any
import unicodedata


REPO_ROOT = Path(__file__).resolve().parents[1]
DEFAULT_DB = REPO_ROOT / "data" / "auction_history.sqlite3"
DEFAULT_OUT = REPO_ROOT / "AuctionScanForever" / "PriceData.lua"
LUA_SINGLE_TABLE_LIMIT = 20000
LUA_CHUNK_SIZE = 10000


def open_readonly_db(db_path: Path) -> sqlite3.Connection:
    """Open the auction history SQLite database strictly read-only."""
    resolved = db_path.expanduser().resolve()
    if not resolved.is_file():
        raise FileNotFoundError(f"数据库文件不存在：{db_path}")
    uri = f"{resolved.as_uri()}?mode=ro"
    conn = sqlite3.connect(uri, uri=True)
    conn.row_factory = sqlite3.Row
    return conn


def format_copper(copper: float | int | None) -> str:
    """Format copper as concise Chinese gold/silver/copper text (e.g. 12金34银56铜)."""
    if copper is None:
        return "-"
    total = int(round(float(copper)))
    if total < 0:
        total = 0
    gold = total // 10000
    silver = (total % 10000) // 100
    bronze = total % 100
    parts: list[str] = []
    if gold > 0:
        parts.append(f"{gold}金")
    if silver > 0 or (gold > 0 and bronze > 0):
        parts.append(f"{silver}银")
    if bronze > 0 or total == 0:
        parts.append(f"{bronze}铜")
    return "".join(parts)


def _format_local_short(scanned_at: int, scanned_at_local: str | None) -> str:
    if isinstance(scanned_at_local, str) and len(scanned_at_local) >= 16:
        return scanned_at_local[:16].replace("T", " ")
    local_tz = datetime.now().astimezone().tzinfo
    return datetime.fromtimestamp(scanned_at, tz=local_tz).strftime("%Y-%m-%d %H:%M")


def _lua_quote(value: str) -> str:
    escaped = (
        value.replace("\\", "\\\\")
        .replace('"', '\\"')
        .replace("\n", "\\n")
        .replace("\r", "\\r")
    )
    return f'"{escaped}"'


@dataclass
class PriceEntry:
    item_id: int
    latest_min: int
    median_min: int
    qty: int
    samples: int


@dataclass
class ExportResult:
    out_path: Path
    days: int
    snapshot_count: int
    item_count: int
    latest_scanned_at: int | None
    latest_scanned_at_local: str | None
    market: str | None
    generated_at: int


@dataclass
class TrendPoint:
    snapshot_id: int
    scanned_at: int
    scanned_at_local: str
    market_key: str
    zone: str | None
    min_unit_buyout: float | None
    p50_unit_buyout: float | None
    listings: int
    quantity: int


@dataclass
class ItemTrend:
    item_id: int
    item_name: str
    points: list[TrendPoint]


def _resolve_window_bounds(
    conn: sqlite3.Connection,
    days: int,
    market: str | None = None,
) -> tuple[int | None, str | None, int | None, int]:
    """Return (latest_scanned_at, latest_scanned_at_local, cutoff, snapshot_count)."""
    if days <= 0:
        raise ValueError("days 必须大于 0")
    if market:
        latest = conn.execute(
            """
            SELECT scanned_at, scanned_at_local
            FROM snapshots
            WHERE market_key = ?
            ORDER BY scanned_at DESC, id DESC
            LIMIT 1
            """,
            (market,),
        ).fetchone()
    else:
        latest = conn.execute(
            """
            SELECT scanned_at, scanned_at_local
            FROM snapshots
            ORDER BY scanned_at DESC, id DESC
            LIMIT 1
            """
        ).fetchone()
    if latest is None:
        return None, None, None, 0

    latest_at = int(latest["scanned_at"])
    latest_local = str(latest["scanned_at_local"]) if latest["scanned_at_local"] else None
    cutoff = latest_at - int(days) * 86400

    if market:
        snap_count = int(
            conn.execute(
                "SELECT COUNT(*) FROM snapshots WHERE market_key = ? AND scanned_at >= ?",
                (market, cutoff),
            ).fetchone()[0]
        )
    else:
        snap_count = int(
            conn.execute(
                "SELECT COUNT(*) FROM snapshots WHERE scanned_at >= ?",
                (cutoff,),
            ).fetchone()[0]
        )
    return latest_at, latest_local, cutoff, snap_count


def _escape_like(text: str) -> str:
    return text.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")


def _normalize_market_arg(market: str | None) -> str | None:
    if market is None:
        return None
    stripped = market.strip()
    if not stripped:
        return None
    return stripped


def _resolve_default_market(conn: sqlite3.Connection) -> str | None:
    """Pick the market of the latest non-Neutral, non-unassigned snapshot,
    falling back to the latest snapshot's market if all are neutral/unassigned."""
    row = conn.execute(
        """
        SELECT market_key
        FROM snapshots
        WHERE market_key IS NOT NULL
          AND market_key != ''
          AND market_key NOT LIKE 'unassigned/%'
          AND COALESCE(ah_house, '') != 'Neutral'
          AND market_key NOT LIKE '%:Neutral'
        ORDER BY scanned_at DESC, id DESC
        LIMIT 1
        """
    ).fetchone()
    if row is not None:
        return str(row["market_key"])
    fallback = conn.execute(
        """
        SELECT market_key
        FROM snapshots
        WHERE market_key IS NOT NULL AND market_key != ''
        ORDER BY scanned_at DESC, id DESC
        LIMIT 1
        """
    ).fetchone()
    if fallback is not None:
        return str(fallback["market_key"])
    return None


def compute_price_history(
    conn: sqlite3.Connection,
    *,
    days: int = 7,
    market: str | None = None,
) -> tuple[list[PriceEntry], dict[str, Any]]:
    """Compute per-itemID compact price stats from recent snapshots in the database."""
    if days <= 0:
        raise ValueError("days 必须大于 0")

    requested = _normalize_market_arg(market)
    if requested is None:
        resolved_market = _resolve_default_market(conn)
        if resolved_market is None:
            meta = {
                "days": int(days),
                "snapshots": 0,
                "latest_scanned_at": None,
                "latest_scanned_at_local": None,
                "market": "",
            }
            return [], meta
        query_market: str | None = resolved_market
    elif requested.lower() == "all":
        query_market = None
        resolved_market = "all"
    else:
        query_market = requested
        resolved_market = requested

    latest_at, latest_local, cutoff, snap_count = _resolve_window_bounds(conn, days, query_market)
    if latest_at is None or cutoff is None or snap_count == 0:
        meta = {
            "days": int(days),
            "snapshots": 0,
            "latest_scanned_at": None,
            "latest_scanned_at_local": None,
            "market": resolved_market,
        }
        return [], meta

    params: list[Any] = [cutoff]
    market_clause = ""
    if query_market:
        market_clause = "AND s.market_key = ?"
        params.append(query_market)

    rows = conn.execute(
        f"""
        SELECT
            c.item_id,
            c.min_unit_buyout,
            c.quantity
        FROM item_id_snapshots c
        JOIN snapshots s ON s.id = c.snapshot_id
        WHERE s.scanned_at >= ?
          {market_clause}
          AND c.min_unit_buyout IS NOT NULL
          AND c.min_unit_buyout > 0
        ORDER BY c.item_id ASC, s.scanned_at ASC, s.id ASC
        """,
        params,
    )

    entries: list[PriceEntry] = []
    cur_item_id: int | None = None
    prices: list[int] = []
    latest_qty = 0

    def flush() -> None:
        if cur_item_id is None or not prices:
            return
        latest_min = prices[-1]
        median_min = max(1, int(round(statistics.median(prices))))
        entries.append(
            PriceEntry(
                item_id=cur_item_id,
                latest_min=latest_min,
                median_min=median_min,
                qty=max(0, latest_qty),
                samples=len(prices),
            )
        )

    for row in rows:
        item_id = int(row["item_id"])
        price = max(1, int(round(float(row["min_unit_buyout"]))))
        qty = int(row["quantity"]) if row["quantity"] is not None else 0
        if item_id != cur_item_id:
            flush()
            cur_item_id = item_id
            prices = [price]
            latest_qty = qty
        else:
            prices.append(price)
            latest_qty = qty
    flush()

    meta = {
        "days": int(days),
        "snapshots": snap_count,
        "latest_scanned_at": latest_at,
        "latest_scanned_at_local": latest_local,
        "market": resolved_market,
    }
    return entries, meta


def render_price_data_lua(
    entries: list[PriceEntry],
    meta: dict[str, Any],
    *,
    generated_at: int | None = None,
) -> str:
    """Render entries and metadata as a compact, fast-loading Lua 5.1 module."""
    gen_ts = int(time.time()) if generated_at is None else int(generated_at)
    latest_at = meta.get("latest_scanned_at")
    latest_local = meta.get("latest_scanned_at_local") or ""
    market = meta.get("market") or ""
    days = int(meta.get("days", 7))
    snapshots = int(meta.get("snapshots", 0))

    lines: list[str] = [
        "-- Auto-generated by tools/auction_prices.py. Do not edit manually.",
        "local _, addon = ...",
        "",
        "addon.PriceHistoryMeta = {",
        "    version = 1,",
        f"    days = {days},",
        f"    generatedAt = {gen_ts},",
        f"    latestScannedAt = {int(latest_at) if latest_at is not None else 0},",
        f"    latestScannedAtLocal = {_lua_quote(str(latest_local))},",
        f"    snapshots = {snapshots},",
        f"    items = {len(entries)},",
        f"    market = {_lua_quote(str(market))},",
        '    columns = "latestMin,medianMin,qty,samples",',
        "}",
        "",
        "-- [itemID] = {latestMin, medianMin, qty, samples}",
        "addon.PriceHistory = {",
    ]

    head = entries[:LUA_SINGLE_TABLE_LIMIT]
    for e in head:
        lines.append(f"[{e.item_id}]={{{e.latest_min},{e.median_min},{e.qty},{e.samples}}},")
    lines.append("}")

    if len(entries) > LUA_SINGLE_TABLE_LIMIT:
        # Keep each Lua 5.1 prototype safely below the 262,143 constant pool limit.
        rest = entries[LUA_SINGLE_TABLE_LIMIT:]
        for start in range(0, len(rest), LUA_CHUNK_SIZE):
            chunk = rest[start : start + LUA_CHUNK_SIZE]
            lines.append("(function(t)")
            for e in chunk:
                lines.append(f"t[{e.item_id}]={{{e.latest_min},{e.median_min},{e.qty},{e.samples}}}")
            lines.append("end)(addon.PriceHistory);")

    lines.append("")
    return "\n".join(lines)


def export_price_data(
    db_path: Path = DEFAULT_DB,
    out_path: Path = DEFAULT_OUT,
    *,
    days: int = 7,
    market: str | None = None,
    generated_at: int | None = None,
) -> ExportResult:
    """Read SQLite history (read-only) and write AuctionScanForever/PriceData.lua atomically."""
    gen_ts = int(time.time()) if generated_at is None else int(generated_at)
    conn = open_readonly_db(db_path)
    try:
        entries, meta = compute_price_history(conn, days=days, market=market)
    finally:
        conn.close()

    lua_text = render_price_data_lua(entries, meta, generated_at=gen_ts)
    resolved_out = out_path.expanduser()
    resolved_out.parent.mkdir(parents=True, exist_ok=True)
    target_mode = 0o644
    try:
        existing_mode = stat.S_IMODE(resolved_out.stat().st_mode)
        if existing_mode and existing_mode != 0o600:
            target_mode = existing_mode
    except FileNotFoundError:
        pass

    fd, tmp_name = tempfile.mkstemp(prefix=".PriceData.", suffix=".tmp", dir=str(resolved_out.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(lua_text)
        os.chmod(tmp_name, target_mode)
        os.replace(tmp_name, resolved_out)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise

    return ExportResult(
        out_path=resolved_out,
        days=int(days),
        snapshot_count=int(meta["snapshots"]),
        item_count=len(entries),
        latest_scanned_at=meta["latest_scanned_at"],
        latest_scanned_at_local=meta["latest_scanned_at_local"],
        market=meta["market"] or None,
        generated_at=gen_ts,
    )


def query_item_trends(
    conn: sqlite3.Connection,
    keyword_or_id: str,
    *,
    days: int = 30,
    limit: int = 10,
    market: str | None = None,
) -> list[ItemTrend]:
    """Search items by numeric item_id or name substring and return chronological trend points."""
    needle = keyword_or_id.strip()
    if not needle:
        return []
    if limit <= 0:
        return []

    requested_market = _normalize_market_arg(market)
    effective_market = (
        None if (requested_market is None or requested_market.lower() == "all") else requested_market
    )

    latest_at, _, cutoff, snap_count = _resolve_window_bounds(conn, days, effective_market)
    if latest_at is None or cutoff is None or snap_count == 0:
        return []

    market_clause = "AND s.market_key = ?" if effective_market else ""
    matched: list[tuple[int, str]] = []
    seen_ids: set[int] = set()

    if needle.isascii() and needle.isdigit():
        item_id = int(needle)
        row = conn.execute(
            "SELECT item_id, COALESCE(base_name, sample_name) AS item_name FROM items WHERE item_id = ?",
            (item_id,),
        ).fetchone()
        if row is not None:
            matched.append((int(row["item_id"]), str(row["item_name"] or f"物品 #{item_id}")))
            seen_ids.add(item_id)
        else:
            exists = conn.execute(
                "SELECT 1 FROM item_id_snapshots WHERE item_id = ? LIMIT 1",
                (item_id,),
            ).fetchone()
            if exists is not None:
                matched.append((item_id, f"物品 #{item_id}"))
                seen_ids.add(item_id)
    else:
        like_pattern = f"%{_escape_like(needle)}%"
        q1_params: list[Any] = [cutoff]
        if effective_market:
            q1_params.append(effective_market)
        q1_params.extend([like_pattern, like_pattern, needle, needle, limit])
        rows = conn.execute(
            f"""
            SELECT
                it.item_id,
                COALESCE(it.base_name, it.sample_name) AS item_name,
                MAX(s.scanned_at) AS window_last_seen
            FROM items it
            JOIN item_id_snapshots c ON c.item_id = it.item_id
            JOIN snapshots s ON s.id = c.snapshot_id
            WHERE s.scanned_at >= ?
              {market_clause}
              AND (it.base_name LIKE ? ESCAPE '\\' OR it.sample_name LIKE ? ESCAPE '\\')
            GROUP BY it.item_id
            ORDER BY
                CASE WHEN it.base_name = ? OR it.sample_name = ? THEN 0 ELSE 1 END,
                window_last_seen DESC,
                it.item_id ASC
            LIMIT ?
            """,
            q1_params,
        ).fetchall()
        for row in rows:
            item_id = int(row["item_id"])
            if item_id not in seen_ids:
                seen_ids.add(item_id)
                matched.append((item_id, str(row["item_name"] or f"物品 #{item_id}")))

        if len(matched) < limit:
            remaining = limit - len(matched)
            q2_params: list[Any] = [cutoff]
            if effective_market:
                q2_params.append(effective_market)
            q2_params.append(like_pattern)
            not_in_clause = ""
            if seen_ids and len(seen_ids) <= 500:
                placeholders = ",".join("?" for _ in seen_ids)
                not_in_clause = f"AND i.item_id NOT IN ({placeholders})"
                q2_params.extend(sorted(seen_ids))
                q2_limit = remaining
            else:
                q2_limit = limit + len(seen_ids)
            q2_params.extend([needle, q2_limit])
            extra_rows = conn.execute(
                f"""
                SELECT
                    i.item_id,
                    COALESCE(MAX(it.base_name), MIN(i.display_name), MAX(it.sample_name)) AS item_name,
                    MAX(s.scanned_at) AS window_last_seen
                FROM item_snapshots i
                JOIN snapshots s ON s.id = i.snapshot_id
                LEFT JOIN items it ON it.item_id = i.item_id
                WHERE s.scanned_at >= ?
                  {market_clause}
                  AND i.display_name LIKE ? ESCAPE '\\'
                  {not_in_clause}
                GROUP BY i.item_id
                ORDER BY
                    CASE WHEN MAX(CASE WHEN i.display_name = ? THEN 1 ELSE 0 END) = 1 THEN 0 ELSE 1 END,
                    window_last_seen DESC,
                    i.item_id ASC
                LIMIT ?
                """,
                q2_params,
            ).fetchall()
            for row in extra_rows:
                item_id = int(row["item_id"])
                if item_id not in seen_ids:
                    seen_ids.add(item_id)
                    matched.append((item_id, str(row["item_name"] or f"物品 #{item_id}")))
                    if len(matched) >= limit:
                        break

    if not matched:
        return []

    trends: list[ItemTrend] = []
    for item_id, item_name in matched:
        params: list[Any] = [item_id, cutoff]
        if effective_market:
            params.append(effective_market)
        point_rows = conn.execute(
            f"""
            SELECT
                s.id AS snapshot_id,
                s.scanned_at,
                s.scanned_at_local,
                s.market_key,
                s.zone,
                c.min_unit_buyout,
                c.p50_unit_buyout,
                c.listings,
                c.quantity
            FROM item_id_snapshots c
            JOIN snapshots s ON s.id = c.snapshot_id
            WHERE c.item_id = ?
              AND s.scanned_at >= ?
              {market_clause}
            ORDER BY s.scanned_at ASC, s.id ASC
            """,
            params,
        ).fetchall()
        points = [
            TrendPoint(
                snapshot_id=int(r["snapshot_id"]),
                scanned_at=int(r["scanned_at"]),
                scanned_at_local=str(r["scanned_at_local"] or ""),
                market_key=str(r["market_key"] or ""),
                zone=str(r["zone"]) if r["zone"] else None,
                min_unit_buyout=float(r["min_unit_buyout"]) if r["min_unit_buyout"] is not None else None,
                p50_unit_buyout=float(r["p50_unit_buyout"]) if r["p50_unit_buyout"] is not None else None,
                listings=int(r["listings"]),
                quantity=int(r["quantity"]),
            )
            for r in point_rows
        ]
        trends.append(ItemTrend(item_id=item_id, item_name=item_name, points=points))
    return trends


def _display_width(text: str) -> int:
    return sum(2 if unicodedata.east_asian_width(ch) in ("W", "F") else 1 for ch in text)


def _pad_left(text: str, width: int) -> str:
    pad = max(0, width - _display_width(text))
    return text + (" " * pad)


def _pad_right(text: str, width: int) -> str:
    pad = max(0, width - _display_width(text))
    return (" " * pad) + text


def format_trends_report(trends: list[ItemTrend], *, days: int) -> str:
    """Render human-readable multi-item price trend report."""
    lines: list[str] = []
    for idx, trend in enumerate(trends):
        if idx > 0:
            lines.append("")
        valid_mins = [p.min_unit_buyout for p in trend.points if p.min_unit_buyout and p.min_unit_buyout > 0]
        if valid_mins:
            latest_str = format_copper(valid_mins[-1])
            median_str = format_copper(statistics.median(valid_mins))
            summary = f"近{days}天 {len(trend.points)} 次快照 | 最新最低: {latest_str} | 区间中位: {median_str}"
        else:
            summary = f"近{days}天 {len(trend.points)} 次快照 | 无一口价记录"
        lines.append(f"[{trend.item_id}] {trend.item_name}  ({summary})")
        if not trend.points:
            lines.append("  （该时间窗口内无快照记录）")
            continue
        lines.append(
            f"  {_pad_left('时间', 18)} {_pad_left('最低一口', 16)} {_pad_left('挂单中位', 16)} "
            f"{_pad_right('挂单', 8)} {_pad_right('总件数', 10)}  市场"
        )
        for p in trend.points:
            ts_str = _format_local_short(p.scanned_at, p.scanned_at_local)
            min_str = format_copper(p.min_unit_buyout)
            med_str = format_copper(p.p50_unit_buyout)
            zone_suffix = f" ({p.zone})" if p.zone else ""
            lines.append(
                f"  {_pad_left(ts_str, 18)} {_pad_left(min_str, 16)} {_pad_left(med_str, 16)} "
                f"{p.listings:>8} {p.quantity:>10}  {p.market_key}{zone_suffix}"
            )
    return "\n".join(lines)


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="查询本地拍卖行历史价格走势，或导出插件内提示用的 Lua 价格表。"
    )
    sub = parser.add_subparsers(dest="command", required=True)

    q_parser = sub.add_parser("query", help="按物品中文名关键字或物品 ID 查询近期价格走势。")
    q_parser.add_argument("target", help="物品中文名子串或数字 item_id")
    q_parser.add_argument("--days", type=int, default=30, help="回溯天数（以最新快照为基准，默认 30）")
    q_parser.add_argument("--limit", type=int, default=10, help="最多显示匹配物品数（默认 10）")
    q_parser.add_argument("--db", type=Path, default=DEFAULT_DB, help=f"SQLite 数据库路径（默认：{DEFAULT_DB}）")
    q_parser.add_argument("--market", type=str, default=None, help="可选：限定 market_key")

    e_parser = sub.add_parser("export", help="从本地 SQLite 数据库导出 AuctionScanForever/PriceData.lua。")
    e_parser.add_argument("--days", type=int, default=7, help="统计窗口天数（以最新快照为基准，默认 7）")
    e_parser.add_argument(
        "--out",
        type=Path,
        default=DEFAULT_OUT,
        help=f"输出 Lua 文件路径（默认：{DEFAULT_OUT}）",
    )
    e_parser.add_argument("--db", type=Path, default=DEFAULT_DB, help=f"SQLite 数据库路径（默认：{DEFAULT_DB}）")
    e_parser.add_argument(
        "--market",
        type=str,
        default=None,
        help="可选：限定 market_key（传 all 可合并全部市场；默认自动选择最新非中立/非未归类市场）",
    )
    e_parser.add_argument("--quiet", action="store_true", help="静默模式，仅在出错时输出")
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    try:
        if args.command == "export":
            res = export_price_data(args.db, args.out, days=args.days, market=args.market)
            if not args.quiet:
                size_kb = res.out_path.stat().st_size / 1024.0
                latest_note = res.latest_scanned_at_local or "无"
                market_note = f"，市场：{res.market}" if res.market else ""
                print(
                    f"已导出价格表：{res.out_path}（{size_kb:.1f} KiB）| "
                    f"{res.item_count} 种物品 / {res.snapshot_count} 份快照（窗口 {res.days} 天{market_note}，最新：{latest_note}）"
                )
            return 0

        if args.command == "query":
            conn = open_readonly_db(args.db)
            try:
                trends = query_item_trends(
                    conn,
                    args.target,
                    days=args.days,
                    limit=args.limit,
                    market=args.market,
                )
            finally:
                conn.close()
            if not trends:
                print(f"未找到匹配 {args.target!r} 的物品记录。")
                return 0
            print(format_trends_report(trends, days=args.days))
            return 0
    except (FileNotFoundError, ValueError, sqlite3.Error) as exc:
        print(f"错误：{exc}", file=sys.stderr)
        return 1

    return 1


if __name__ == "__main__":
    raise SystemExit(main())
