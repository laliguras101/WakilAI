"""Deterministic Nepal legal calculators, converters, and company-registration checks.

Zero LLM arithmetic: every court fee, land area, amount-in-words, BS<->AD date,
myad deadline, days-between, and Companies Act 2063 share-math result is
computed exactly in Python.
"""

from __future__ import annotations

import datetime as dt
import re
from typing import Any, Optional

import nepali_datetime

_DEV_DIGITS = str.maketrans("०१२३४५६७८९", "0123456789")
_ENG_TO_DEV = str.maketrans("0123456789", "०१२३४५६७८९")


def _to_ascii(text: Any) -> str:
    return str(text or "").translate(_DEV_DIGITS).strip()


def _to_nepali_digits(text: str) -> str:
    return text.translate(_ENG_TO_DEV)


def _format_nepal_grouping(num: int) -> str:
    """Format integer with South Asian grouping (e.g. 15,00,000)."""
    s = str(abs(int(num)))
    if len(s) <= 3:
        out = s
    else:
        last3 = s[-3:]
        rest = s[:-3]
        groups: list[str] = []
        while len(rest) > 2:
            groups.insert(0, rest[-2:])
            rest = rest[:-2]
        if rest:
            groups.insert(0, rest)
        out = ",".join(groups) + "," + last3
    return f"-{out}" if num < 0 else out


# ---------------------------------------------------------------------------
# 1. Court Fee Calculator (Muluki Civil Procedure Code 2074, Sec. 69/70/73/74/76)
# ---------------------------------------------------------------------------

_COURT_FEE_SLABS: tuple[tuple[float, float, str], ...] = (
    (25_000, -1.0, "Up to NPR 25,000 (flat NPR 500)"),
    (25_000, 0.05, "Next NPR 25,000 (25,001–50,000) @ 5%"),
    (50_000, 0.035, "Next NPR 50,000 (50,001–1,00,000) @ 3.5%"),
    (400_000, 0.02, "Next NPR 4,00,000 (1,00,001–5,00,000) @ 2%"),
    (2_000_000, 0.015, "Next NPR 20,00,000 (5,00,001–25,00,000) @ 1.5%"),
    (float("inf"), 0.01, "Above NPR 25,00,000 @ 1%"),
)


def calculate_court_fee(
    claim_amount: float = 0.0,
    mode: str = "plaint",
    fixed_category: str = "",
) -> dict[str, Any]:
    """Compute progressive court fee slabs under Muluki Civil Procedure Code 2074."""
    norm_mode = (mode or "plaint").strip().lower()
    if norm_mode in ("fixed", "lump_sum", "ekmustha"):
        cat = (fixed_category or "").strip().lower()
        if any(k in cat for k in ("habeas", "बन्दी")):
            fee = 0
            label = "Habeas Corpus writ (free)"
        elif any(k in cat for k in ("writ", "रिट", "mandamus", "certiorari")):
            fee = 500
            label = "Writ petition (fixed reference fee)"
        elif any(k in cat for k in ("partition", "अंश", "declar", "relation", "नाता")):
            fee = 500
            label = "Fixed fee under Sec. 70 (standard tier — verify exact sub-clause)"
        else:
            fee = 500
            label = "Fixed fee category under Sec. 70 (tiers commonly NPR 500 / 1,000 / 2,500 depending on matter)"
        return {
            "mode": "fixed",
            "estimated_court_fee_npr": fee,
            "note": label,
            "caveat": "Verify current Court Fee Schedule and Finance Act amendments before filing.",
        }

    amt = max(0.0, float(claim_amount or 0.0))
    remaining = amt
    base_fee = 0.0
    breakdown: list[dict[str, Any]] = []
    if amt > 0:
        for cap, rate, desc in _COURT_FEE_SLABS:
            if remaining <= 0:
                break
            chunk = remaining if cap == float("inf") else min(remaining, cap)
            if rate < 0:
                slab_fee = 500.0
            else:
                slab_fee = chunk * rate
            base_fee += slab_fee
            breakdown.append(
                {
                    "slab": desc,
                    "amount_npr": round(chunk, 2),
                    "fee_npr": round(slab_fee, 2),
                }
            )
            remaining -= chunk

    multiplier = 1.0
    filing_fee = 200
    citation = "Muluki Civil Procedure Code 2074, Sec. 69 & Sec. 97"
    if norm_mode in ("appeal", "punaravedan", "पुनरावेदन"):
        multiplier = 0.15
        total_court_fee = round(base_fee * multiplier, 2)
        filing_fee = 300
        citation = "Muluki Civil Procedure Code 2074, Sec. 73 (+15% of plaint court fee) & Sec. 208(3)"
    elif norm_mode in ("review", "punarawalokan", "पुनरावलोकन"):
        multiplier = 0.10
        total_court_fee = round(base_fee * multiplier, 2)
        filing_fee = 300
        citation = "Muluki Civil Procedure Code 2074, Sec. 74 (+10% of plaint court fee)"
    else:
        norm_mode = "plaint"
        total_court_fee = round(base_fee, 2)

    return {
        "mode": norm_mode,
        "claim_amount_npr": round(amt, 2),
        "claim_amount_formatted": f"NPR {_format_nepal_grouping(int(round(amt)))}",
        "base_plaint_fee_npr": round(base_fee, 2),
        "multiplier_applied": multiplier,
        "estimated_court_fee_npr": total_court_fee,
        "estimated_court_fee_formatted": f"NPR {_format_nepal_grouping(int(round(total_court_fee)))}",
        "separate_filing_fee_npr": filing_fee,
        "total_estimated_payable_npr": round(total_court_fee + filing_fee, 2),
        "bank_guarantee_note": (
            "If claim/fee threshold exceeds NPR 100,000, Sec. 76 bank-guarantee provisions may apply."
            if amt > 100_000
            else ""
        ),
        "slabs": breakdown,
        "statutory_reference": citation,
        "caveat": "Estimate only — confirm exact payable fee with the concerned Court Registry and latest amendments before filing.",
    }


# ---------------------------------------------------------------------------
# 2. Land Area Converter (Hill Ropani / Terai Bigha / sq ft / sq m)
# ---------------------------------------------------------------------------

_SQFT_PER_ROPANI = 5476.0
_SQFT_PER_AANA = _SQFT_PER_ROPANI / 16.0       # 342.25
_SQFT_PER_PAISA = _SQFT_PER_AANA / 4.0         # 85.5625
_SQFT_PER_DAAM = _SQFT_PER_PAISA / 4.0         # 21.390625

_SQFT_PER_BIGHA = 72900.0
_SQFT_PER_KATTHA = _SQFT_PER_BIGHA / 20.0      # 3645.0
_SQFT_PER_DHUR = _SQFT_PER_KATTHA / 20.0       # 182.25
_SQFT_PER_SQM = 10.763910416709722


def convert_land_area(
    *,
    ropani: float = 0,
    aana: float = 0,
    paisa: float = 0,
    daam: float = 0,
    bigha: float = 0,
    kattha: float = 0,
    dhur: float = 0,
    sq_ft: float = 0,
    sq_m: float = 0,
) -> dict[str, Any]:
    """Convert Nepal Hill/Terai land measurements bi-directionally."""
    total_sqft = (
        float(ropani or 0) * _SQFT_PER_ROPANI
        + float(aana or 0) * _SQFT_PER_AANA
        + float(paisa or 0) * _SQFT_PER_PAISA
        + float(daam or 0) * _SQFT_PER_DAAM
        + float(bigha or 0) * _SQFT_PER_BIGHA
        + float(kattha or 0) * _SQFT_PER_KATTHA
        + float(dhur or 0) * _SQFT_PER_DHUR
        + float(sq_ft or 0)
        + float(sq_m or 0) * _SQFT_PER_SQM
    )
    if total_sqft <= 0:
        return {"error": "Provide at least one positive land measurement."}

    rem_h = total_sqft
    r_out = int(rem_h // _SQFT_PER_ROPANI)
    rem_h -= r_out * _SQFT_PER_ROPANI
    a_out = int(rem_h // _SQFT_PER_AANA)
    rem_h -= a_out * _SQFT_PER_AANA
    p_out = int(rem_h // _SQFT_PER_PAISA)
    rem_h -= p_out * _SQFT_PER_PAISA
    d_out = round(rem_h / _SQFT_PER_DAAM, 2)

    rem_t = total_sqft
    b_out = int(rem_t // _SQFT_PER_BIGHA)
    rem_t -= b_out * _SQFT_PER_BIGHA
    k_out = int(rem_t // _SQFT_PER_KATTHA)
    rem_t -= k_out * _SQFT_PER_KATTHA
    dh_out = round(rem_t / _SQFT_PER_DHUR, 2)

    return {
        "sq_ft": round(total_sqft, 2),
        "sq_m": round(total_sqft / _SQFT_PER_SQM, 2),
        "hill_ropani_system": {
            "ropani": r_out,
            "aana": a_out,
            "paisa": p_out,
            "daam": d_out,
            "formatted": f"{r_out}-{a_out}-{p_out}-{d_out:g} (Ropani-Aana-Paisa-Daam)",
        },
        "terai_bigha_system": {
            "bigha": b_out,
            "kattha": k_out,
            "dhur": dh_out,
            "formatted": f"{b_out}-{k_out}-{dh_out:g} (Bigha-Kattha-Dhur)",
        },
        "exact_totals": {
            "total_ropani": round(total_sqft / _SQFT_PER_ROPANI, 4),
            "total_aana": round(total_sqft / _SQFT_PER_AANA, 4),
            "total_bigha": round(total_sqft / _SQFT_PER_BIGHA, 4),
            "total_kattha": round(total_sqft / _SQFT_PER_KATTHA, 4),
        },
    }


# ---------------------------------------------------------------------------
# 3. Amount in Words (Bilingual Nepali & English, Lakh/Crore system)
# ---------------------------------------------------------------------------

_EN_0_19 = [
    "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine",
    "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen",
    "seventeen", "eighteen", "nineteen",
]
_EN_TENS = ["", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]
_NE_0_99 = [
    "शून्य", "एक", "दुई", "तीन", "चार", "पाँच", "छ", "सात", "आठ", "नौ",
    "दश", "एघार", "बाह्र", "तेह्र", "चौध", "पन्ध्र", "सोह्र", "सत्र", "अठार", "उन्नाइस",
    "बीस", "एक्काइस", "बाइस", "तेइस", "चौबीस", "पच्चीस", "छब्बीस", "सत्ताइस", "अठ्ठाइस", "उनन्तीस",
    "तीस", "एकतीस", "बत्तीस", "तेत्तीस", "चौतीस", "पैंतीस", "छत्तीस", "सैंतीस", "अठतीस", "उनन्चालीस",
    "चालीस", "एकचालीस", "बयालीस", "त्रिचालीस", "चवालीस", "पैंतालीस", "छयालीस", "सत्चालीस", "अठचालीस", "उनन्चास",
    "पचास", "एकाउन्न", "बाउन्न", "त्रिपन्न", "चौवन्न", "पचपन्न", "छपन्न", "सन्ताउन्न", "अन्ठाउन्न", "उनन्साठी",
    "साठी", "एकसट्ठी", "बयसट्ठी", "त्रिसट्ठी", "चौंसट्ठी", "पैंसट्ठी", "छयसट्ठी", "सतसट्ठी", "अठसट्ठी", "उनन्सत्तरी",
    "सत्तरी", "एकहत्तर", "बहत्तर", "त्रिहत्तर", "चौहत्तर", "पचहत्तर", "छयहत्तर", "सतहत्तर", "अठहत्तर", "उनासी",
    "असी", "एकासी", "बयासी", "त्रियासी", "चौरासी", "पचासी", "छयासी", "सतासी", "अठासी", "उनान्नब्बे",
    "नब्बे", "एकानब्बे", "बयानब्बे", "त्रियानब्बे", "चौरानब्बे", "पन्चानब्बे", "छयानब्बे", "सन्तानब्बे", "अन्ठानब्बे", "उनान्सय",
]


def _num_to_en(n: int) -> str:
    if n < 20:
        return _EN_0_19[n]
    if n < 100:
        return _EN_TENS[n // 10] + ("" if n % 10 == 0 else " " + _EN_0_19[n % 10])
    if n < 1000:
        return _EN_0_19[n // 100] + " hundred" + ("" if n % 100 == 0 else " " + _num_to_en(n % 100))
    for scale_val, scale_name in ((10_000_000_000, "kharba"), (1_000_000_000, "arab"), (10_000_000, "crore"), (100_000, "lakh"), (1000, "thousand")):
        if n >= scale_val:
            head = _num_to_en(n // scale_val)
            rem = n % scale_val
            return f"{head} {scale_name}" + ("" if rem == 0 else " " + _num_to_en(rem))
    return str(n)


def _num_to_ne(n: int) -> str:
    if n < 100:
        return _NE_0_99[n]
    if n < 1000:
        return _NE_0_99[n // 100] + " सय" + ("" if n % 100 == 0 else " " + _NE_0_99[n % 100])
    for scale_val, scale_name in ((100_000_000_000, "खर्ब"), (1_000_000_000, "अर्ब"), (10_000_000, "करोड"), (100_000, "लाख"), (1000, "हजार")):
        if n >= scale_val:
            head = _num_to_ne(n // scale_val)
            rem = n % scale_val
            return f"{head} {scale_name}" + ("" if rem == 0 else " " + _num_to_ne(rem))
    return _to_nepali_digits(str(n))


def format_amount_in_words(amount: float) -> dict[str, Any]:
    """Format NPR amount into exact legal Nepali & English words using South Asian grouping."""
    val = float(amount)
    if val < 0:
        return {"error": "Amount must be non-negative."}
    rupees = int(val)
    paisa = int(round((val - rupees) * 100))
    if paisa == 100:
        rupees += 1
        paisa = 0
    grouped_en = _format_nepal_grouping(rupees)
    grouped_ne = _to_nepali_digits(grouped_en)
    words_en = _num_to_en(rupees).capitalize()
    words_ne = _num_to_ne(rupees)
    if paisa:
        en_full = f"NPR {grouped_en}.{paisa:02d}/- ({words_en} rupees and {_num_to_en(paisa)} paisa only)"
        ne_full = f"रु. {grouped_ne}.{_to_nepali_digits(f'{paisa:02d}')}/- (अक्षरेपी {words_ne} रुपैयाँ {_NE_0_99[paisa]} पैसा मात्र)"
    else:
        en_full = f"NPR {grouped_en}/- ({words_en} rupees only)"
        ne_full = f"रु. {grouped_ne}/- (अक्षरेपी {words_ne} रुपैयाँ मात्र)"
    return {
        "amount": round(val, 2),
        "english": en_full,
        "nepali": ne_full,
    }


# ---------------------------------------------------------------------------
# 4. BS <-> AD Date Converter, Myad Deadline & Days Between Dates
# ---------------------------------------------------------------------------

def _parse_ymd(raw: str) -> tuple[int, int, int]:
    cleaned = _to_ascii(raw).replace("/", "-").replace(".", "-")
    m = re.match(r"^(\d{4})-(\d{1,2})-(\d{1,2})$", cleaned)
    if not m:
        raise ValueError(f"Expected YYYY-MM-DD date format, got '{raw}'.")
    return int(m.group(1)), int(m.group(2)), int(m.group(3))


def convert_bs_ad_date(date_str: str, source_calendar: str = "auto") -> dict[str, Any]:
    """Convert exactly between Bikram Sambat (BS) and Gregorian (AD) via `nepali_datetime`."""
    y, m, d = _parse_ymd(date_str)
    cal = (source_calendar or "auto").strip().lower()
    if cal == "auto":
        cal = "bs" if y >= 2050 and y <= 2100 else "ad"
    if cal == "bs":
        bs_d = nepali_datetime.date(y, m, d)
        ad_d = bs_d.to_datetime_date()
    else:
        ad_d = dt.date(y, m, d)
        bs_d = nepali_datetime.date.from_datetime_date(ad_d)
    return {
        "bs": bs_d.strftime("%Y-%m-%d"),
        "bs_nepali": _to_nepali_digits(bs_d.strftime("%Y-%m-%d")),
        "bs_readable": bs_d.strftime("%d %B %Y BS"),
        "ad": ad_d.isoformat(),
        "ad_readable": ad_d.strftime("%d %B %Y (%A)"),
        "weekday": ad_d.strftime("%A"),
        "is_saturday_court_closed": ad_d.weekday() == 5,
    }


def calculate_myad_deadline(
    start_date: str,
    days: int,
    source_calendar: str = "auto",
) -> dict[str, Any]:
    """Calculate statutory `myad` deadline (counting starts the day after notice/order)."""
    conv = convert_bs_ad_date(start_date, source_calendar)
    ad_start = dt.date.fromisoformat(conv["ad"])
    n_days = max(0, int(days))
    ad_end = ad_start + dt.timedelta(days=n_days)
    bs_end = nepali_datetime.date.from_datetime_date(ad_end)
    adjusted_note = ""
    if ad_end.weekday() == 5:
        adjusted_ad = ad_end + dt.timedelta(days=1)
        adjusted_bs = nepali_datetime.date.from_datetime_date(adjusted_ad)
        adjusted_note = (
            f"Deadline falls on Saturday (court closed). Next open day is typically "
            f"{adjusted_bs.strftime('%Y-%m-%d')} BS ({adjusted_ad.isoformat()} AD)."
        )
    return {
        "start_bs": conv["bs"],
        "start_ad": conv["ad"],
        "days_added": n_days,
        "last_day_bs": bs_end.strftime("%Y-%m-%d"),
        "last_day_bs_nepali": _to_nepali_digits(bs_end.strftime("%Y-%m-%d")),
        "last_day_ad": ad_end.isoformat(),
        "last_day_weekday": ad_end.strftime("%A"),
        "saturday_note": adjusted_note,
        "caveat": "Verify public holidays and official court calendar notices (if the last day is a public holiday, courts typically accept filing on the next working day).",
    }


def calculate_days_between(
    start_date: str,
    end_date: str,
    source_calendar: str = "auto",
) -> dict[str, Any]:
    """Compute exact days and weeks+days between two BS or AD dates for `hadmyad` checks."""
    c1 = convert_bs_ad_date(start_date, source_calendar)
    c2 = convert_bs_ad_date(end_date, source_calendar)
    d1 = dt.date.fromisoformat(c1["ad"])
    d2 = dt.date.fromisoformat(c2["ad"])
    diff = (d2 - d1).days
    abs_d = abs(diff)
    return {
        "start_bs": c1["bs"],
        "start_ad": c1["ad"],
        "end_bs": c2["bs"],
        "end_ad": c2["ad"],
        "days": diff,
        "abs_days": abs_d,
        "weeks_and_days": f"{abs_d // 7} week(s) and {abs_d % 7} day(s)",
    }


# ---------------------------------------------------------------------------
# 5. Companies Act 2063 Private Company Validator (MOA/AOA math & compliance)
# ---------------------------------------------------------------------------

_RESTRICTED_PVT_WORDS = (
    "bank", "banking", "insurance", "pension", "mutual fund", "debenture", "public deposit",
    "बैंक", "बीमा", "निवृत्तिभरण", "म्युचुअल फण्ड",
)


def validate_company_registration(
    *,
    company_name: str = "",
    shareholders_count: int = 1,
    directors_count: int = 1,
    authorized_capital_npr: float = 0.0,
    issued_capital_npr: float = 0.0,
    paid_up_capital_npr: float = 0.0,
    share_par_value_npr: float = 100.0,
    objectives: str = "",
) -> dict[str, Any]:
    """Validate Private Limited company setup under Companies Act 2063 (Sec. 9, 12, 86)."""
    errors: list[str] = []
    warnings: list[str] = []
    sh = int(shareholders_count or 1)
    dr = int(directors_count or 1)
    auth = float(authorized_capital_npr or 0)
    iss = float(issued_capital_npr or 0)
    paid = float(paid_up_capital_npr or 0)
    par = float(share_par_value_npr or 100)

    if sh < 1 or sh > 101:
        errors.append(
            f"Private company shareholder count ({sh}) must be between 1 and 101 under Companies Act 2063, Sec. 9."
        )
    if dr < 1 or dr > 11:
        errors.append(
            f"Private company board directors ({dr}) must be between 1 and 11 under Companies Act 2063."
        )
    if par <= 0:
        errors.append("Share par value must be positive (commonly NPR 100 per share).")
    if auth > 0 and iss > auth:
        errors.append(f"Issued capital (NPR {_format_nepal_grouping(int(iss))}) cannot exceed Authorized capital (NPR {_format_nepal_grouping(int(auth))}).")
    if iss > 0 and paid > iss:
        errors.append(f"Paid-up capital (NPR {_format_nepal_grouping(int(paid))}) cannot exceed Issued capital (NPR {_format_nepal_grouping(int(iss))}).")
    if paid > 0 and auth > 0 and paid > auth:
        errors.append("Paid-up capital cannot exceed Authorized capital.")
    if auth > 0 and par > 0 and (auth % par != 0):
        warnings.append("Authorized capital is not evenly divisible by share par value.")

    blob = f"{company_name} {objectives}".lower()
    restricted_hits = [w for w in _RESTRICTED_PVT_WORDS if w in blob]
    if restricted_hits:
        warnings.append(
            f"Potential Companies Act 2063 Sec. 12 restriction: {', '.join(restricted_hits)} activities generally require a Public Company or special regulator approval (NRB / Insurance Authority)."
        )

    clean_name = company_name.strip()
    if clean_name and not any(k in clean_name.lower() for k in ("pvt. ltd", "pvt ltd", "private limited", "प्रा.लि")):
        warnings.append("Private company names normally end with 'Pvt. Ltd.' / 'प्रा.लि.'.")

    # Commonly cited OCR private company registration fee schedule (verify current Finance Act / OCR notice!).
    est_fee: Optional[int] = None
    if auth > 0:
        if auth <= 100_000:
            est_fee = 1_000
        elif auth <= 500_000:
            est_fee = 4_500
        elif auth <= 2_500_000:
            est_fee = 9_500
        elif auth <= 10_000_000:
            est_fee = 16_000
        elif auth <= 20_000_000:
            est_fee = 19_000
        elif auth <= 30_000_000:
            est_fee = 22_000
        elif auth <= 40_000_000:
            est_fee = 25_000
        elif auth <= 50_000_000:
            est_fee = 28_000
        elif auth <= 60_000_000:
            est_fee = 31_000
        elif auth <= 70_000_000:
            est_fee = 34_000
        elif auth <= 80_000_000:
            est_fee = 37_000
        elif auth <= 90_000_000:
            est_fee = 40_000
        elif auth <= 100_000_000:
            est_fee = 43_000
        else:
            extra_blocks = int((auth - 100_000_000 + 9_999_999) // 10_000_000)
            est_fee = 43_000 + (extra_blocks * 3_000)

    return {
        "valid": len(errors) == 0,
        "errors": errors,
        "warnings": warnings,
        "share_math": {
            "authorized_shares": int(auth // par) if (auth > 0 and par > 0) else 0,
            "issued_shares": int(iss // par) if (iss > 0 and par > 0) else 0,
            "paid_up_shares": int(paid // par) if (paid > 0 and par > 0) else 0,
            "par_value_npr": par,
        },
        "estimated_ocr_fee_npr": est_fee,
        "ocr_camis_reminder": "Match objectives with OCR CAMIS NSIC codes before submitting MOA/AOA.",
        "caveat": "Confirm latest OCR registration fee schedule and Finance Act updates before payment.",
    }
