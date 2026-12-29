"""Nepal Standard Time (Asia/Kathmandu, UTC+5:45) AD + BS date & event extraction utilities."""

from __future__ import annotations

import re
from dataclasses import dataclass
from datetime import date, datetime, timedelta, timezone
from typing import Optional

NEPAL_TZ = timezone(timedelta(hours=5, minutes=45))

try:
    import nepali_datetime  # type: ignore
except Exception:  # pragma: no cover - optional fallback in stripped envs
    nepali_datetime = None

_WEEKDAYS = ("Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday")
_ISO_DATE_RE = re.compile(r"\b(20\d{2}|19\d{2})[-/](\d{1,2})[-/](\d{1,2})\b")
_DEVANAGARI_DIGITS = str.maketrans("०१२३४५६७८९", "0123456789")


@dataclass(frozen=True, slots=True)
class NepalDateContext:
    """Resolved current Nepal AD & BS datetime for agent prompts and memory scoring."""

    ad_date: str
    bs_date: str
    weekday: str
    time_24h: str
    iso_now: str
    prompt_line: str


def nepal_now(now_utc: Optional[datetime] = None) -> datetime:
    ref = now_utc if now_utc is not None else datetime.now(timezone.utc)
    if ref.tzinfo is None:
        ref = ref.replace(tzinfo=timezone.utc)
    return ref.astimezone(NEPAL_TZ)


def ad_to_bs_str(ad_val: date | datetime | str) -> str:
    """Convert an AD date/datetime/ISO string to exact BS `YYYY-MM-DD`, or `''` if unavailable."""
    if nepali_datetime is None:
        return ""
    try:
        if isinstance(ad_val, datetime):
            ad_d = ad_val.astimezone(NEPAL_TZ).date() if ad_val.tzinfo else ad_val.date()
        elif isinstance(ad_val, date):
            ad_d = ad_val
        else:
            raw = str(ad_val or "").strip()
            if not raw:
                return ""
            if "T" in raw:
                dt = datetime.fromisoformat(raw.replace("Z", "+00:00"))
                ad_d = dt.astimezone(NEPAL_TZ).date()
            else:
                ad_d = date.fromisoformat(raw[:10])
        bs = nepali_datetime.date.from_datetime_date(ad_d)
        return f"{bs.year:04d}-{bs.month:02d}-{bs.day:02d}"
    except Exception:
        return ""


def bs_to_ad_date(bs_str: str) -> Optional[date]:
    """Convert a BS `YYYY-MM-DD` string to an AD `date`, or `None` on invalid input."""
    if nepali_datetime is None:
        return None
    try:
        raw = str(bs_str or "").translate(_DEVANAGARI_DIGITS).strip()
        m = _ISO_DATE_RE.search(raw)
        if not m:
            return None
        y, mo, d = int(m.group(1)), int(m.group(2)), int(m.group(3))
        if y < 2000 or y > 2099:
            return None
        bs = nepali_datetime.date(y, mo, d)
        return bs.to_datetime_date()
    except Exception:
        return None


def nepal_date_context(now_utc: Optional[datetime] = None) -> NepalDateContext:
    """Return full Nepal AD + BS date, weekday, time, and a concise prompt header."""
    now_np = nepal_now(now_utc)
    ad_d = now_np.date()
    ad_str = ad_d.isoformat()
    bs_str = ad_to_bs_str(ad_d)
    weekday = _WEEKDAYS[ad_d.weekday()]
    time_24h = now_np.strftime("%H:%M")
    if bs_str:
        prompt_line = (
            f"Current Nepal date & time (Asia/Kathmandu, UTC+5:45): "
            f"{weekday}, {ad_str} AD ({bs_str} BS), {time_24h} NPT."
        )
    else:
        prompt_line = (
            f"Current Nepal date & time (Asia/Kathmandu, UTC+5:45): "
            f"{weekday}, {ad_str} AD, {time_24h} NPT."
        )
    return NepalDateContext(
        ad_date=ad_str,
        bs_date=bs_str,
        weekday=weekday,
        time_24h=time_24h,
        iso_now=now_np.isoformat(),
        prompt_line=prompt_line,
    )


def format_date_badge(iso_ts: str, *, event_date: str = "", today_ad: Optional[str] = None) -> str:
    """Format a compact AD (+BS) timestamp badge for prompts and memory display."""
    raw = str(iso_ts or "").strip()
    if not raw:
        return ""
    try:
        dt = datetime.fromisoformat(raw.replace("Z", "+00:00"))
        ad_d = dt.astimezone(NEPAL_TZ).date() if dt.tzinfo else dt.date()
    except Exception:
        try:
            ad_d = date.fromisoformat(raw[:10])
        except Exception:
            return raw[:10]
    bs = ad_to_bs_str(ad_d)
    base = f"{ad_d.isoformat()} / {bs} BS" if bs else ad_d.isoformat()
    ev = str(event_date or "").strip()
    if ev and re.match(r"^\d{4}-\d{2}-\d{2}$", ev):
        ref = today_ad or nepal_now().date().isoformat()
        ev_bs = ad_to_bs_str(ev)
        ev_lbl = f"{ev} / {ev_bs} BS" if ev_bs else ev
        status = "PAST" if ev < ref else ("TODAY" if ev == ref else "UPCOMING")
        return f"updated {base}; event {ev_lbl} • {status}"
    return f"updated {base}"


def extract_event_date_ad(text: str, reference_ad: Optional[date] = None) -> str:
    """Extract an unambiguous AD `YYYY-MM-DD` event/deadline date from EN/NP text, or `''`."""
    raw = str(text or "").translate(_DEVANAGARI_DIGITS).strip()
    if not raw:
        return ""
    ref = reference_ad or nepal_now().date()
    low = raw.lower()

    # Check explicit YYYY-MM-DD / YYYY/MM/DD dates first (auto-converting BS 2070..2099).
    for m in _ISO_DATE_RE.finditer(raw):
        y, mo, d = int(m.group(1)), int(m.group(2)), int(m.group(3))
        if not (1 <= mo <= 12 and 1 <= d <= 32):
            continue
        span_end = min(len(low), m.end() + 8)
        span_start = max(0, m.start() - 6)
        ctx = low[span_start:span_end]
        is_bs = ("bs" in ctx or "वि.सं" in ctx or "बि.सं" in ctx) or (
            y >= ref.year + 40 and y <= 2099
        )
        if is_bs:
            ad_d = bs_to_ad_date(f"{y:04d}-{mo:02d}-{d:02d}")
            if ad_d is not None:
                return ad_d.isoformat()
        else:
            try:
                return date(y, mo, d).isoformat()
            except ValueError:
                continue

    # Relative Nepali / English date terms only when accompanied by action/date words.
    if re.search(r"\b(?:day after tomorrow)\b|पर्सी", low):
        return (ref + timedelta(days=2)).isoformat()
    if re.search(r"\b(?:tomorrow)\b|भोलि", low):
        return (ref + timedelta(days=1)).isoformat()
    if re.search(r"\b(?:yesterday)\b|हिजो", low):
        return (ref - timedelta(days=1)).isoformat()
    if re.search(r"\b(?:today)\b|आज", low) and re.search(
        r"\b(?:peshi|hearing|tarekh|myad|deadline|court|filing|due)\b|पेशी|तारेख|म्याद|अदालत",
        low,
    ):
        return ref.isoformat()
    if re.search(r"\bnext week\b|अर्को हप्ता", low):
        return (ref + timedelta(days=7)).isoformat()
    return ""
