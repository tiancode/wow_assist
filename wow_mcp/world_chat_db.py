"""Deduplicated SQLite persistence and analytics for BigFoot World Channel messages."""
from contextlib import closing, contextmanager
from datetime import datetime
import os
from pathlib import Path
import re
import sqlite3
import statistics
import sys
from threading import RLock
import time

from game_files import utc_time


DEFAULT_CHANNEL = "大脚世界频道"
MAX_GOLD_PRICE = 100000

_BG_CUES_RE = re.compile(
    r"奥山|战歌|阿拉希|小?战场|国家队|排队|旗[Dd德]|大桥|(?<![A-Za-z])(?:ALX|WSG|AB|AV)(?![A-Za-z])",
    re.IGNORECASE,
)
_STRONG_GROUP_RUN_RE = re.compile(
    r"(?:全通|速刷|速通|任务队|牌子队|周[常长]|ROLL团|roll团|内销团|(?<![A-Za-z])G团|红车|跳跳队|连刷|连打|完美|"
    r"[1-9]\s*[=＝Qq缺等]\s*[1-9]|=\s*[1-9]|"
    r"来\s*(?:[1-9个]?\s*)?(?:T|N|TN|TND|DPS|dps|奶|治疗|老板|打工|各职业|各种))",
    re.IGNORECASE,
)
_PORTAL_SERVICE_RE = re.compile(r"(?:开门|传送|拉人|接送|旅店|旅馆)", re.IGNORECASE)
_SERVICE_ONLY_RE = re.compile(
    r"(?:代工|代放|代上|代开|附魔|逃税|出售|求购|收购|现货|收\s*\[|出\s*\[|收个|出个)",
    re.IGNORECASE,
)
_DRAMA_RE = re.compile(
    r"(?:避雷|小心避|上马宏|骗子|骗我|乱[Rr需]|需走|退队跑路|黑装备|退[组租]不负责|刷到关服|请问.{0,12}哪里多)",
    re.IGNORECASE,
)

# Ordered dungeon / raid / BG / endgame activity classification rules:
# (canonical_name, match_regex, optional_exclude_regex)
_DUNGEON_RULES: tuple[tuple[str, re.Pattern[str], re.Pattern[str] | None], ...] = (
    ("黑上", re.compile(r"黑上|黑石塔上|(?<![A-Za-z])UBRS(?![A-Za-z])", re.IGNORECASE), None),
    ("黑下", re.compile(r"黑下|黑石塔下|(?<![A-Za-z])LBRS(?![A-Za-z])", re.IGNORECASE), None),
    ("黑石深渊", re.compile(r"黑石深渊|黑色深渊|(?<![A-Za-z])BRD(?![A-Za-z])|(?<!黑暗)深渊", re.IGNORECASE), None),
    ("斯坦索姆", re.compile(r"斯坦索姆|(?<![A-Za-z])ST\s*SM(?![A-Za-z])|DK区", re.IGNORECASE), None),
    ("通灵学院", re.compile(r"通灵学院|通灵|(?<![A-Za-z])TL(?![A-Za-z])", re.IGNORECASE), None),
    ("厄运之槌", re.compile(r"厄运之槌|厄运|(?<![A-Za-z])DM(?![A-Za-z])", re.IGNORECASE), None),
    ("沉没的神庙", re.compile(r"沉没的神庙|沉没神庙|神庙|(?<![A-Za-z])ST(?!\s*SM\b)(?![A-Za-z])", re.IGNORECASE), None),
    ("塑造者平台", re.compile(r"(?:塑造者|塑造着|塑形者|构造者)(?:平台|之台|芙蕾雅)?|平台周[常长]", re.IGNORECASE), None),
    ("黑喉要塞", re.compile(r"黑喉要塞|黑喉|木喉周[常长]", re.IGNORECASE), None),
    ("奥卡兹监狱", re.compile(r"奥卡兹(?:监狱|狱)?|(?<!暴风城)监狱", re.IGNORECASE), None),
    ("暴风城监狱", re.compile(r"暴风城监狱|(?<![A-Za-z])STOCKS?(?![A-Za-z])", re.IGNORECASE), None),
    ("玛拉顿", re.compile(r"玛拉顿|(?<![A-Za-z])MLD(?![A-Za-z])", re.IGNORECASE), None),
    ("祖尔法拉克", re.compile(r"祖尔法拉克|祖尔锤|(?<![A-Za-z])ZUL(?![A-Za-z])|祖尔(?!格拉布|格|金|玛沙尔|丹)", re.IGNORECASE), None),
    (
        "血色修道院",
        re.compile(r"血色修道院|血色(?!(?:十字军|幻象|幻想|区|前门|广场|大十字军))", re.IGNORECASE),
        re.compile(r"斯坦索姆|ST\s*SM|雷霆血色", re.IGNORECASE),
    ),
    ("剃刀高地/沼泽", re.compile(r"剃刀高地|剃刀沼泽|剃刀(?!斧|之)", re.IGNORECASE), None),
    ("奥达曼", re.compile(r"奥达曼|(?<![A-Za-z])(?:ADM|ULDA)(?![A-Za-z])", re.IGNORECASE), None),
    ("诺莫瑞根", re.compile(r"诺莫瑞根|矮子本", re.IGNORECASE), None),
    ("影牙城堡", re.compile(r"影牙城堡|影牙|(?<![A-Za-z])SFK(?![A-Za-z])", re.IGNORECASE), None),
    ("哀嚎洞穴", re.compile(r"哀嚎洞穴|哀嚎|(?<![A-Za-z])WC(?![A-Za-z])", re.IGNORECASE), None),
    ("死亡矿井", re.compile(r"死亡矿井|死矿", re.IGNORECASE), None),
    ("怒焰裂谷", re.compile(r"怒焰裂谷|怒焰|(?<![A-Za-z])RFC(?![A-Za-z])", re.IGNORECASE), None),
    ("黑暗深渊", re.compile(r"黑暗深渊|(?<![A-Za-z])BFD(?![A-Za-z])", re.IGNORECASE), None),
    ("洛丹伦废墟", re.compile(r"洛丹伦废墟", re.IGNORECASE), None),
    ("河林", re.compile(r"河林(?:新本|克罗要塞|要塞|JJC|竞技场|精英|暮光之帷)", re.IGNORECASE), None),
    ("熔火之心", re.compile(r"熔火之心|(?<![A-Za-z])MC(?![A-Za-z])", re.IGNORECASE), None),
    ("黑翼之巢", re.compile(r"黑翼之巢|黑翼|(?<![A-Za-z])BWL(?![A-Za-z])", re.IGNORECASE), None),
    ("奥妮克希亚", re.compile(r"奥妮克希亚|黑龙妹妹|黑龙团|黑龙巢穴|(?<![A-Za-z])ONY(?![A-Za-z])", re.IGNORECASE), None),
    ("祖尔格拉布", re.compile(r"祖尔格拉布|祖格|(?<![A-Za-z])ZG(?![A-Za-z])", re.IGNORECASE), _BG_CUES_RE),
    ("安其拉", re.compile(r"安其拉|(?<!洛丹伦)废墟|(?<![A-Za-z])(?:TAQ|AQL|AQ20|AQ40|FX)(?![A-Za-z])", re.IGNORECASE), None),
    ("纳克萨玛斯", re.compile(r"纳克萨玛斯|(?<![A-Za-z])NAXX(?![A-Za-z])", re.IGNORECASE), None),
    ("战场", re.compile(r"奥山|战歌|阿拉希|小?战场|(?<![A-Za-z])(?:ALX|WSG|AB|AV)(?![A-Za-z])", re.IGNORECASE), None),
    ("周常/世界任务", re.compile(r"周[常长]|世界任务|泰坦[圣遗]物|伊瑟拉之泪", re.IGNORECASE), None),
    ("龙骨试炼", re.compile(r"龙骨试炼|三龙|埃博斯塔夫|克鲁纳里斯|斯克利尔|索姆努斯|埃克托兹", re.IGNORECASE), None),
    ("海加尔山", re.compile(r"海加尔山?|海山", re.IGNORECASE), None),
)
_ZG_TOKEN_RE = re.compile(r"(?<![A-Za-z])ZG(?![A-Za-z])", re.IGNORECASE)

_EXPLICIT_GOLD_RE = re.compile(
    r"(?<![\dA-Za-z.])(\d+(?:\.\d+)?)\s*(?:[gG](?![A-Za-z])|金(?!珍珠|棘草|锭|矿|箱|宝箱|棒|鳞))"
)
_IMPLICIT_GOLD_RE = re.compile(
    r"(?<![\dA-Za-z.=:/-])(\d+(?:\.\d+)?)\s*(?:逃税\s*)?"
    r"(?:(?<!输)出(?!了|的|现|发|来|去|门|口|本|货|自|场|怪|手)|chu(?![A-Za-z])|卖(?!的)|"
    r"收(?!费|徒|人|集|割|获|的|到|藏|回|入|益|拾)|求购)",
    re.IGNORECASE,
)
_PER_UNIT_GOLD_RE = re.compile(
    r"(?<![\dA-Za-z.=:/-])(\d+(?:\.\d+)?)\s*/\s*(?:个|组|把|件|张|次|CD|cd)"
)

_TRADE_RE = re.compile(
    r"(?:求购|收购|出售|现货|代工|代放|代上|代开|代做|附魔|开门|传送|拉人|接送|"
    r"奥金\s*CD|点金|转化|带价|逃税|便宜出|低价|成本价|私聊|(?<![A-Za-z])G团|"
    r"出个|收个|卖的|出\s*\[|收\s*\[|出奥金|收奥金|缝纫机|织布机|大水|有偿|包地板|起拍|"
    r"(?<![有能打找输])出(?!了|的|现|发|来|去|门|口|本|货|自|场|怪|手)|"
    r"(?<![有没有])卖(?!的)|(?<!有)收(?!费|徒|人|集|割|获|的|到|藏|回|入|益|拾))",
    re.IGNORECASE,
)
_GENERAL_LFG_RE = re.compile(
    r"(?:求组|开组|[1-9]\s*[=＝Qq缺等]\s*[1-9]|"
    r"来\s*(?:T|N|TN|TND|DPS|dps|奶|治疗|人|个[TN奶法战贼猎术萨德骑]|各职业|各种)|"
    r"护送|精英任务|有一起的|一起的?[吗么]|有人[来打]?[吗么]|打的[吗么])",
    re.IGNORECASE,
)

_COUNTERPARTY_SELLER_RE = re.compile(
    r"(?:有没有卖的?|有卖的?|卖的|便宜出的|有出的|出的(?=[，,\s]*(?:[mM]+|密|私|速|来|$)))",
    re.IGNORECASE,
)
_COUNTERPARTY_BUYER_RE = re.compile(
    r"(?:有人收[吗么没]?|收的(?=[，,\s]*(?:[mM]+|密|私|速|来|$)))",
    re.IGNORECASE,
)
_BUY_SERVICE_RE = re.compile(
    r"(?:找(?:个)?\s*代[工放开做]|求(?:个)?\s*代[工放开做]|有(?:人|能|没有)\s*(?:能\s*)?代[工放开做]|代工费)",
    re.IGNORECASE,
)
_BUY_INTENT_RE = re.compile(
    r"(?:求购|收购|逃税收|求[一1-9]?[个把件张套组]|求(?:个|蹭|带|代|放|开)|"
    r"(?<!有)收(?!费|徒|人|集|割|获|的|到|藏|回|入|益|拾)|"
    r"\d+(?:\.\d+)?\s*(?:[gG金]\s*)?(?:逃税\s*)?(?:求|找|收(?!费|徒|人|集|割|获|的|到|藏|回|入|益|拾))|"
    r"有偿(?:求|找|收))",
    re.IGNORECASE,
)
_SELL_INTENT_RE = re.compile(
    r"(?:出售|现货|代工|代放|代上|代开|代做|逃税出|低价出|便宜出(?![的])|\[附魔:|"
    r"(?<![有能打找输])出(?!了|的|现|发|来|去|门|口|本|货|自|场|怪|手)|"
    r"(?<![有没有])卖(?!的)|"
    r"\d+(?:\.\d+)?\s*(?:[gG金]\s*)?(?:逃税\s*)?(?:(?<!输)出(?!了|的)|chu(?![A-Za-z])|卖(?!的))|"
    r"有人收[吗么没]?|(?:需要|要|有意)的\s*(?:直接组|带价|[mM]+|密|私聊|组)|"
    r"有需要的[吗么]|支持邮寄|上门安装|全世界上门)",
    re.IGNORECASE,
)


def _fmt_gold(value: float) -> int | float:
    rounded = round(float(value), 2)
    return int(rounded) if rounded.is_integer() else rounded


def _extract_gold_prices(text: str) -> list[int | float]:
    matches: list[tuple[int, int | float]] = []
    for pattern in (_EXPLICIT_GOLD_RE, _IMPLICIT_GOLD_RE, _PER_UNIT_GOLD_RE):
        for m in pattern.finditer(text):
            val = float(m.group(1))
            if 0 < val <= MAX_GOLD_PRICE:
                matches.append((m.start(), _fmt_gold(val)))
    matches.sort(key=lambda item: item[0])
    prices: list[int | float] = []
    seen: set[int | float] = set()
    for _, num in matches:
        if num not in seen:
            seen.add(num)
            prices.append(num)
    return prices


def _intent_flags(text: str) -> tuple[bool, bool]:
    has_cp_seller = bool(_COUNTERPARTY_SELLER_RE.search(text))
    has_cp_buyer = bool(_COUNTERPARTY_BUYER_RE.search(text))
    has_buy_service = bool(_BUY_SERVICE_RE.search(text))
    cleaned = _COUNTERPARTY_SELLER_RE.sub(" ", text)
    cleaned = _COUNTERPARTY_BUYER_RE.sub(" ", cleaned)
    cleaned = _BUY_SERVICE_RE.sub(" ", cleaned)
    is_buy = bool(_BUY_INTENT_RE.search(cleaned)) or has_cp_seller or has_buy_service
    is_sell = bool(_SELL_INTENT_RE.search(cleaned)) or has_cp_buyer
    return is_buy, is_sell


def _detect_price_intent(text: str, query: str = "") -> str:
    is_buy, is_sell = _intent_flags(text)
    if is_buy and not is_sell:
        return "buy"
    if is_sell and not is_buy:
        return "sell"
    if is_buy and is_sell and query:
        q_low = query.strip().casefold()
        idx = text.casefold().find(q_low)
        if idx >= 0:
            window = text[max(0, idx - 16): min(len(text), idx + len(q_low) + 16)]
            wb, ws = _intent_flags(window)
            if wb and not ws:
                return "buy"
            if ws and not wb:
                return "sell"
            prefix = _BUY_SERVICE_RE.sub(" ", _COUNTERPARTY_BUYER_RE.sub(" ", _COUNTERPARTY_SELLER_RE.sub(" ", text[:idx])))
            last_buy = max((m.end() for m in _BUY_INTENT_RE.finditer(prefix)), default=-1)
            last_sell = max((m.end() for m in _SELL_INTENT_RE.finditer(prefix)), default=-1)
            if last_buy > last_sell:
                return "buy"
            if last_sell > last_buy:
                return "sell"
    return "quote"


def _classify_message(text: str) -> tuple[str, list[str]]:
    has_price = bool(_extract_gold_prices(text))
    is_drama = bool(_DRAMA_RE.search(text))
    has_group_run = bool(_STRONG_GROUP_RUN_RE.search(text))
    is_service_only = (
        (bool(_SERVICE_ONLY_RE.search(text)) or bool(_PORTAL_SERVICE_RE.search(text)))
        and not has_group_run
    )

    dungeons: list[str] = []
    if not is_drama and not is_service_only:
        for name, pattern, exclude in _DUNGEON_RULES:
            if pattern.search(text) and (exclude is None or not exclude.search(text)):
                dungeons.append(name)
        if "战场" not in dungeons and _ZG_TOKEN_RE.search(text) and _BG_CUES_RE.search(text):
            dungeons.append("战场")

    if dungeons:
        return "lfg", dungeons
    if has_price or _TRADE_RE.search(text):
        return "trade", []
    if not is_drama and _GENERAL_LFG_RE.search(text):
        return "lfg", []
    return "other", []
SCHEMA = """
CREATE TABLE IF NOT EXISTS world_chat_messages (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    day TEXT NOT NULL,
    sender TEXT NOT NULL,
    text TEXT NOT NULL,
    first_seen_at INTEGER NOT NULL,
    last_seen_at INTEGER NOT NULL,
    seen_count INTEGER NOT NULL DEFAULT 1,
    channel TEXT NOT NULL DEFAULT '大脚世界频道',
    UNIQUE(day, sender, text)
);
CREATE INDEX IF NOT EXISTS idx_world_chat_last_seen
    ON world_chat_messages(last_seen_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS idx_world_chat_sender
    ON world_chat_messages(sender);
"""

UPSERT_SQL = """
INSERT INTO world_chat_messages (day, sender, text, first_seen_at, last_seen_at, seen_count, channel)
VALUES (?, ?, ?, ?, ?, 1, ?)
ON CONFLICT(day, sender, text) DO UPDATE SET
    first_seen_at = MIN(world_chat_messages.first_seen_at, excluded.first_seen_at),
    seen_count = CASE
        WHEN excluded.last_seen_at > world_chat_messages.last_seen_at
        THEN world_chat_messages.seen_count + 1
        ELSE world_chat_messages.seen_count
    END,
    last_seen_at = MAX(world_chat_messages.last_seen_at, excluded.last_seen_at)
"""


def default_db_path() -> Path:
    configured = os.environ.get("WOW_MCP_WORLD_CHAT_DB", "").strip()
    if configured:
        return Path(configured).expanduser()
    return Path(__file__).resolve().parent.parent / "data" / "world_chat.sqlite3"


def _escape_like(value: str) -> str:
    return value.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")


def _local_day(epoch: int) -> str:
    return datetime.fromtimestamp(epoch).astimezone().strftime("%Y-%m-%d")


class WorldChatStore:
    def __init__(self, path: str | Path | None = None):
        self.path = Path(path).expanduser() if path is not None else default_db_path()
        self._lock = RLock()
        self._initialized = False
        self.last_error: str | None = None

    def _file_exists(self) -> bool:
        try:
            return self.path.exists() and self.path.stat().st_size > 0
        except OSError:
            return False

    def _init_db_locked(self) -> None:
        existed = self._file_exists()
        if self._initialized and existed:
            return
        self.path.parent.mkdir(parents=True, exist_ok=True)
        conn = sqlite3.connect(self.path, timeout=5.0)
        try:
            conn.execute("PRAGMA busy_timeout=5000")
            conn.execute("PRAGMA journal_mode=WAL")
            conn.execute("PRAGMA synchronous=NORMAL")
            conn.executescript(SCHEMA)
            self._initialized = True
        except BaseException:
            self._initialized = False
            raise
        finally:
            conn.close()

    def _ensure_initialized(self) -> None:
        if not self._initialized or not self._file_exists():
            with self._lock:
                self._init_db_locked()

    @contextmanager
    def _connect(self, *, write: bool = False):
        if write:
            with self._lock:
                existed = self._file_exists()
                need_init = not self._initialized or not existed
                self.path.parent.mkdir(parents=True, exist_ok=True)
                conn = sqlite3.connect(self.path, timeout=5.0)
                try:
                    conn.row_factory = sqlite3.Row
                    conn.execute("PRAGMA busy_timeout=5000")
                    conn.execute("PRAGMA synchronous=NORMAL")
                    if need_init:
                        conn.execute("PRAGMA journal_mode=WAL")
                        conn.executescript(SCHEMA)
                        self._initialized = True
                except BaseException:
                    if need_init:
                        self._initialized = False
                    conn.close()
                    raise
                try:
                    with closing(conn):
                        with conn:
                            yield conn
                except sqlite3.OperationalError:
                    self._initialized = False
                    raise
        else:
            self._ensure_initialized()
            conn = sqlite3.connect(self.path, timeout=5.0)
            try:
                conn.row_factory = sqlite3.Row
                conn.execute("PRAGMA busy_timeout=5000")
            except BaseException:
                conn.close()
                raise
            try:
                with closing(conn):
                    yield conn
            except sqlite3.OperationalError:
                self._initialized = False
                raise

    def ingest_doc(self, doc: dict) -> int:
        if not isinstance(doc, dict):
            return 0
        entries = doc.get("entries")
        if not isinstance(entries, list) or not entries:
            return 0
        info = doc.get("info") if isinstance(doc.get("info"), dict) else {}
        channel = str(info.get("channel") or DEFAULT_CHANNEL).strip() or DEFAULT_CHANNEL
        return self.ingest_entries(entries, channel=channel)

    def ingest_entries(self, entries: list[dict], channel: str = DEFAULT_CHANNEL) -> int:
        rows = []
        fallback_now = int(time.time())
        for item in entries:
            if not isinstance(item, dict):
                continue
            text = str(item.get("text") or "").strip()
            if not text:
                continue
            sender = str(item.get("sender") or "").strip()
            raw_at = item.get("at")
            at = raw_at if type(raw_at) is int and raw_at > 0 else fallback_now
            rows.append((_local_day(at), sender, text, at, at, channel))
        if not rows:
            return 0
        # Sort oldest-first so repeated shouts within the same batch increment cleanly.
        rows.sort(key=lambda r: r[3])
        with self._lock:
            try:
                with self._connect(write=True) as conn:
                    conn.executemany(UPSERT_SQL, rows)
                self.last_error = None
                return len(rows)
            except (OSError, sqlite3.Error) as exc:
                self.last_error = str(exc)
                print(
                    f"[wow_mcp] world_chat SQLite ingest failed ({self.path}): {exc}",
                    file=sys.stderr,
                )
                return 0

    def query(
        self,
        query: str = "",
        sender: str = "",
        minutes: int | None = None,
        limit: int = 50,
        offset: int = 0,
    ) -> dict:
        clauses = []
        params: list = []
        q = query.strip()
        if q:
            pattern = f"%{_escape_like(q)}%"
            clauses.append("(text LIKE ? ESCAPE '\\' OR sender LIKE ? ESCAPE '\\')")
            params.extend([pattern, pattern])
        s = sender.strip()
        if s:
            clauses.append("sender LIKE ? ESCAPE '\\'")
            params.append(f"%{_escape_like(s)}%")
        if minutes is not None and minutes > 0:
            clauses.append("last_seen_at >= ?")
            params.append(int(time.time()) - minutes * 60)
        where = f"WHERE {' AND '.join(clauses)}" if clauses else ""

        entries: list[dict] = []
        with self._connect() as conn:
            total_stored = conn.execute("SELECT COUNT(*) FROM world_chat_messages").fetchone()[0]
            matched = conn.execute(
                f"SELECT COUNT(*) FROM world_chat_messages {where}", params
            ).fetchone()[0]
            cursor = conn.execute(
                f"""
                SELECT id, day, sender, text, first_seen_at, last_seen_at, seen_count, channel
                FROM world_chat_messages
                {where}
                ORDER BY last_seen_at DESC, id DESC
                LIMIT ? OFFSET ?
                """,
                [*params, limit, offset],
            )
            for row in cursor:
                entries.append({
                    "id": row["id"],
                    "day": row["day"],
                    "sender": row["sender"],
                    "text": row["text"],
                    "first_seen_at": row["first_seen_at"],
                    "last_seen_at": row["last_seen_at"],
                    "first_seen_utc": utc_time(row["first_seen_at"]),
                    "last_seen_utc": utc_time(row["last_seen_at"]),
                    "seen_count": row["seen_count"],
                    "channel": row["channel"],
                })
        result = {
            "db_path": str(self.path),
            "total_stored": total_stored,
            "matched": matched,
            "offset": offset,
            "entries": entries,
        }
        if offset + limit < matched:
            result["next_offset"] = offset + limit
        if self.last_error is not None:
            result["last_ingest_error"] = self.last_error
        return result

    def summary(self, minutes: int | None = 60, top_n: int = 12) -> dict:
        window_minutes = minutes if minutes is not None and minutes > 0 else None
        top_limit = max(0, top_n)
        window_senders: set[str] = set()
        category_counts = {"lfg": 0, "trade": 0, "other": 0}
        dungeon_stats: dict[str, dict] = {}
        window_messages = 0

        with self._connect() as conn:
            total_stored = conn.execute("SELECT COUNT(*) FROM world_chat_messages").fetchone()[0]
            if window_minutes is not None:
                cutoff = int(time.time()) - window_minutes * 60
                cursor = conn.execute(
                    """
                    SELECT sender, text, last_seen_at, seen_count
                    FROM world_chat_messages
                    WHERE last_seen_at >= ?
                    ORDER BY last_seen_at DESC, id DESC
                    """,
                    (cutoff,),
                )
            else:
                cursor = conn.execute(
                    """
                    SELECT sender, text, last_seen_at, seen_count
                    FROM world_chat_messages
                    ORDER BY last_seen_at DESC, id DESC
                    """
                )

            for row in cursor:
                window_messages += 1
                sender = row["sender"]
                text = row["text"]
                last_seen_at = row["last_seen_at"]
                seen_count = row["seen_count"]
                if sender:
                    window_senders.add(sender)
                category, matched_dungeons = _classify_message(text)
                category_counts[category] += 1
                for dungeon in matched_dungeons:
                    bucket = dungeon_stats.get(dungeon)
                    if bucket is None:
                        bucket = dungeon_stats[dungeon] = {
                            "dungeon": dungeon,
                            "messages": 0,
                            "senders": set(),
                            "latest_at": last_seen_at,
                            "seen_texts": set(),
                            "recent_examples": [],
                        }
                    bucket["messages"] += 1
                    if sender:
                        bucket["senders"].add(sender)
                    if last_seen_at > bucket["latest_at"]:
                        bucket["latest_at"] = last_seen_at
                    if len(bucket["recent_examples"]) < 3 and text not in bucket["seen_texts"]:
                        bucket["seen_texts"].add(text)
                        bucket["recent_examples"].append({
                            "sender": sender,
                            "text": text,
                            "last_seen_at": last_seen_at,
                            "seen_count": seen_count,
                        })

        ranked = sorted(
            dungeon_stats.values(),
            key=lambda item: (-item["messages"], -len(item["senders"]), -item["latest_at"], item["dungeon"]),
        )[:top_limit]

        dungeons = [
            {
                "dungeon": item["dungeon"],
                "messages": item["messages"],
                "unique_senders": len(item["senders"]),
                "latest_at": item["latest_at"],
                "latest_utc": utc_time(item["latest_at"]),
                "recent_examples": item["recent_examples"],
            }
            for item in ranked
        ]

        return {
            "db_path": str(self.path),
            "window_minutes": window_minutes,
            "total_stored": total_stored,
            "window_messages": window_messages,
            "unique_senders": len(window_senders),
            "category_counts": category_counts,
            "dungeons": dungeons,
        }

    def price_quotes(self, query: str, minutes: int | None = 1440, limit: int = 30) -> dict:
        q = query.strip()
        if not q:
            raise ValueError("query 不能为空。")
        window_minutes = minutes if minutes is not None and minutes > 0 else None
        entry_limit = max(0, limit)
        clauses = ["text LIKE ? ESCAPE '\\'"]
        params: list = [f"%{_escape_like(q)}%"]
        if window_minutes is not None:
            clauses.append("last_seen_at >= ?")
            params.append(int(time.time()) - window_minutes * 60)
        where = f"WHERE {' AND '.join(clauses)}"

        all_prices: list[int | float] = []
        entries: list[dict] = []
        matched = 0
        with self._connect() as conn:
            cursor = conn.execute(
                f"""
                SELECT sender, text, last_seen_at, seen_count
                FROM world_chat_messages
                {where}
                ORDER BY last_seen_at DESC, id DESC
                """,
                params,
            )
            for row in cursor:
                text = row["text"]
                prices_g = _extract_gold_prices(text)
                all_prices.extend(prices_g)
                if matched < entry_limit:
                    entries.append({
                        "sender": row["sender"],
                        "text": text,
                        "intent": _detect_price_intent(text, q),
                        "prices_g": prices_g,
                        "last_seen_at": row["last_seen_at"],
                        "last_seen_utc": utc_time(row["last_seen_at"]),
                        "seen_count": row["seen_count"],
                    })
                matched += 1

        extracted_gold_prices = None
        if all_prices:
            extracted_gold_prices = {
                "count": len(all_prices),
                "min_g": _fmt_gold(min(all_prices)),
                "median_g": _fmt_gold(statistics.median(all_prices)),
                "max_g": _fmt_gold(max(all_prices)),
            }

        return {
            "db_path": str(self.path),
            "query": q,
            "window_minutes": window_minutes,
            "matched": matched,
            "extracted_gold_prices": extracted_gold_prices,
            "entries": entries,
        }


if __name__ == "__main__":
    import argparse
    import json

    parser = argparse.ArgumentParser(description="Manage WoWMCP world_chat SQLite archive.")
    sub = parser.add_subparsers(dest="cmd", required=True)
    p_ingest = sub.add_parser("ingest", help="Ingest a world_chat JSON document from stdin.")
    p_ingest.add_argument("--db", default=None)
    p_query = sub.add_parser("query", help="Query stored world_chat messages.")
    p_query.add_argument("--db", default=None)
    p_query.add_argument("--query", default="")
    p_query.add_argument("--sender", default="")
    p_query.add_argument("--minutes", type=int, default=None)
    p_query.add_argument("--limit", type=int, default=30)
    p_summary = sub.add_parser("summary", help="Summarize world_chat activity and hot dungeons.")
    p_summary.add_argument("--db", default=None)
    p_summary.add_argument("--minutes", type=int, default=60)
    p_summary.add_argument("--top", "--top-n", dest="top_n", type=int, default=12)
    p_prices = sub.add_parser("prices", help="Extract gold price quotes for an item or service.")
    p_prices.add_argument("positional_query", nargs="?", default="")
    p_prices.add_argument("--db", default=None)
    p_prices.add_argument("--query", default="")
    p_prices.add_argument("--minutes", type=int, default=1440)
    p_prices.add_argument("--limit", type=int, default=30)
    args = parser.parse_args()
    store = WorldChatStore(args.db)
    if args.cmd == "ingest":
        payload = json.load(sys.stdin)
        processed = store.ingest_doc(payload) if isinstance(payload, dict) else store.ingest_entries(payload)
        print(json.dumps({"processed": processed, "db_path": str(store.path)}, ensure_ascii=False))
    elif args.cmd == "query":
        print(json.dumps(store.query(args.query, args.sender, args.minutes, args.limit), ensure_ascii=False, indent=2))
    elif args.cmd == "summary":
        print(json.dumps(store.summary(minutes=args.minutes, top_n=args.top_n), ensure_ascii=False, indent=2))
    elif args.cmd == "prices":
        price_query = (args.query or args.positional_query).strip()
        if not price_query:
            parser.error("prices requires a query (positional or --query)")
        print(json.dumps(store.price_quotes(price_query, minutes=args.minutes, limit=args.limit), ensure_ascii=False, indent=2))
