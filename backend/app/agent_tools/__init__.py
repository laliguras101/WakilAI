"""Agentic Nepal legal tools (zero UI changes required — invoked by WakilAI on demand)."""

from app.agent_tools.calculators import (
    calculate_court_fee,
    calculate_days_between,
    calculate_myad_deadline,
    convert_bs_ad_date,
    convert_land_area,
    format_amount_in_words,
    validate_company_registration,
)
from app.agent_tools.cases_store import CaseTrackerStore
from app.agent_tools.glossary import lookup_legal_glossary

__all__ = [
    "CaseTrackerStore",
    "calculate_court_fee",
    "calculate_days_between",
    "calculate_myad_deadline",
    "convert_bs_ad_date",
    "convert_land_area",
    "format_amount_in_words",
    "lookup_legal_glossary",
    "validate_company_registration",
]
