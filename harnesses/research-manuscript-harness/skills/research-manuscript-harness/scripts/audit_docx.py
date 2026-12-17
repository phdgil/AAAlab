#!/usr/bin/env python3
from __future__ import annotations

import argparse
import json
import re
import zipfile
from io import BytesIO
from pathlib import Path
from typing import Iterable
import xml.etree.ElementTree as ET

try:
    from docx import Document
    from docx.enum.text import WD_ALIGN_PARAGRAPH, WD_LINE_SPACING
    from docx.oxml.ns import qn
except ImportError as exc:
    raise SystemExit("python-docx is required for DOCX auditing") from exc

try:
    from PIL import Image
except ImportError as exc:
    raise SystemExit("Pillow is required for embedded-image auditing") from exc

W_NS = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
FIGURE_CAPTION_RE = re.compile(
    r"^\s*(?:supplementary\s+)?(?:figure|fig\.?)[\s_.-]*(S?\s*\d+)\s*(?:[.:|–—-]|$)",
    re.IGNORECASE,
)
TABLE_CAPTION_RE = re.compile(
    r"^\s*(?:supplementary\s+)?table[\s_.-]*(S?\s*\d+)\s*(?:[.:|–—-]|$)",
    re.IGNORECASE,
)
HEADING_STYLE_PREFIXES = ("heading", "title", "subtitle")
POST_BIBLIOGRAPHY_HEADINGS = frozenset(
    {
        "tables",
        "table",
        "figure legends",
        "figure captions",
        "figures",
        "supporting information",
        "supplementary information",
        "acknowledgements",
        "acknowledgments",
        "funding",
        "conflict of interest",
        "conflicts of interest",
        "competing interests",
        "author contributions",
        "ethics declarations",
        "data availability",
        "appendix",
    }
)
DEFAULT_JARGON_PATTERNS = (
    ("moved_from_main_text", re.compile(r"\bmoved from (?:the )?(?:main text|manuscript|results|methods|discussion)\b", re.IGNORECASE)),
    ("draft_placeholder_token", re.compile(r"\b(?:TODO|FIXME|TBD|XXX)\b")),
    ("workflow_review_note", re.compile(r"\b(?:see tracked changes|response to reviewers?|working draft|internal draft|do not distribute)\b", re.IGNORECASE)),
    ("insert_marker", re.compile(r"\binsert (?:figure|table) here\b", re.IGNORECASE)),
)
SECTION_HEADING_RE = re.compile(
    r"^\s*(?:\d+(?:\.\d+)*\.?\s+)?(abstract|keywords?|introduction|background|results(?:\s+and\s+discussion)?|discussion|conclusions?|materials\s+and\s+methods|methods|methodology|experimental(?:\s+(?:section|procedures))?|acknowledg(?:e)?ments?|statements?\s+and\s+declarations?|funding|conflicts?\s+of\s+interest|competing\s+interests?|author\s+contributions?|ethic(?:s|al)\s+(?:approval|declarations?|statements?)|data\s+(?:and\s+code\s+)?availability|code\s+availability|references|bibliography|tables|figure\s+legends?|supplementary\s+information|supporting\s+information|appendix)\b",
    re.IGNORECASE,
)
LEAD_IN_LABEL_RE = re.compile(r"^[A-Z][A-Za-z0-9 ()/\-]{1,40}[.:]\s*$")
URL_STRIP_RE = re.compile(r"https?://\S+", re.IGNORECASE)
TITLE_METADATA_PREFIX_RE = re.compile(
    r"^\s*(?:running\s+title|short\s+title|article\s+type|manuscript\s+type|original\s+(?:research\s+)?article|research\s+article|brief\s+report|review\s+article|letter\s+to\s+the\s+editor)\b",
    re.IGNORECASE,
)
NEGATIVE_TITLE_TERMS_RE = re.compile(
    r"\b(?:limit(?:s|ed|ation|ations)?|fail(?:s|ed|ure|ures|ing)?|cannot|can't|inabilit(?:y|ies)|lack(?:s|ed|ing)?|shortcoming(?:s)?|weakness(?:es)?|pitfall(?:s)?|deficienc(?:y|ies)|flaw(?:s|ed)?|unable|broken|inadequa(?:te|cy))\b",
    re.IGNORECASE,
)
METROLOGY_LIMIT_EXEMPT_RE = re.compile(
    r"\b(?:(?:detection|quantification|quantitation|confidence|exposure|threshold|tolerance|regulatory|upper|lower|reporting)\s+limits?|limits?\s+of\s+(?:detection|quantification|quantitation|agreement|blank))\b",
    re.IGNORECASE,
)
PROSE_COMMA_RE = re.compile(r",\s+")
CATALOG_TITLE_CONNECTOR_RE = re.compile(
    r"\b(?:with|via|using|through|by|combining|integrating|uniting|coupling|incorporating|featuring)\b",
    re.IGNORECASE,
)
CATALOG_TITLE_CONJUNCTION_RE = re.compile(r"(?:\b(?:and|or)\b|&)", re.IGNORECASE)
RAW_CARET_EXPONENT_RE = re.compile(
    r"(?:\([^()\s]+\)|[A-Za-z0-9\u0370-\u03FFµ]+)\s*\^\s*(?:\{[^{}\s]+\}|\([^()\s]+\)|[+-]?\d+(?:\.\d+)?|[+-]?[A-Za-z](?:[A-Za-z0-9_+-]*)?)"
)
DEFAULT_ITALIC_LATIN_TERMS = (
    "in vitro",
    "in vivo",
    "in silico",
    "ex vivo",
    "in situ",
    "in utero",
    "de novo",
)
INTERNAL_SEMVER_RE = re.compile(
    r"\bv\d+\.\d+(?:\.\d+)?(?:[-+][A-Za-z0-9._-]+)?\b",
    re.IGNORECASE,
)
AVAILABILITY_HEADING_RE = re.compile(
    r"^\s*(?:\d+(?:\.\d+)*\.?\s+)?(?:data|code|software)(?:\s+and\s+(?:data|code|software))?\s+availability\b",
    re.IGNORECASE,
)


def all_header_footer_paragraphs(document: Document):
    seen_p: set[int] = set()
    for section in document.sections:
        for part in (
            section.header,
            section.footer,
            section.first_page_header,
            section.first_page_footer,
            section.even_page_header,
            section.even_page_footer,
        ):
            if part is None:
                continue
            for paragraph in part.paragraphs:
                if id(paragraph._p) not in seen_p:
                    seen_p.add(id(paragraph._p))
                    yield paragraph
            seen_cells: set[int] = set()
            for table in part.tables:
                for row in table.rows:
                    for cell in row.cells:
                        if id(cell._tc) in seen_cells:
                            continue
                        seen_cells.add(id(cell._tc))
                        for paragraph in cell.paragraphs:
                            if id(paragraph._p) not in seen_p:
                                seen_p.add(id(paragraph._p))
                                yield paragraph


def detect_raw_caret_exponents(text: str) -> list[str]:
    """Return raw ASCII caret exponent tokens outside URLs (e.g., 10^-6, 2^3)."""
    cleaned = URL_STRIP_RE.sub(" ", text)
    return [match.group(0) for match in RAW_CARET_EXPONENT_RE.finditer(cleaned)]


def detect_internal_version_tags(text: str) -> list[str]:
    """Return semantic version tokens (e.g., v2.2.0) outside URLs."""
    cleaned = URL_STRIP_RE.sub(" ", text)
    return [match.group(0) for match in INTERNAL_SEMVER_RE.finditer(cleaned)]


def detect_catalog_list_title(text: str) -> tuple[bool, int]:
    """Detect catalog-style enumerated titles using prose comma boundaries (exempting IUPAC locants)."""
    prose_comma_count = len(PROSE_COMMA_RE.findall(text))
    if prose_comma_count >= 3:
        return True, prose_comma_count
    connector = CATALOG_TITLE_CONNECTOR_RE.search(text)
    if connector is not None:
        tail = text[connector.end() :]
        if len(PROSE_COMMA_RE.findall(tail)) >= 2 and CATALOG_TITLE_CONJUNCTION_RE.search(tail):
            return True, prose_comma_count
    return False, prose_comma_count


def _compile_latin_terms_pattern(terms: Iterable[str]) -> re.Pattern[str] | None:
    parts: list[str] = []
    seen: set[str] = set()
    for raw in terms:
        term = raw.strip()
        if not term:
            continue
        key = term.casefold()
        if key in seen:
            continue
        seen.add(key)
        tokens = term.split()
        parts.append(r"[\s-]+".join(re.escape(tok) for tok in tokens))
    if not parts:
        return None
    parts.sort(key=len, reverse=True)
    return re.compile(rf"\b(?:{'|'.join(parts)})\b", re.IGNORECASE)


def detect_unitalicized_latin_terms(paragraph, pattern: re.Pattern[str]) -> list[dict[str, str]]:
    """Detect Latin scientific phrases whose alphabetic characters are not all italicized."""
    chars: list[str] = []
    char_italic: list[bool] = []
    for run in paragraph.runs:
        rtext = run.text
        if not rtext:
            continue
        is_italic = bool(effective_run_font_value(run, paragraph, "italic"))
        chars.append(rtext)
        char_italic.extend([is_italic] * len(rtext))
    full_text = "".join(chars)
    if not full_text:
        return []
    hits: list[dict[str, str]] = []
    for match in pattern.finditer(full_text):
        alpha_indices = [idx for idx in range(match.start(), match.end()) if full_text[idx].isalpha()]
        if alpha_indices and any(not char_italic[idx] for idx in alpha_indices):
            hits.append(
                {
                    "term": match.group(0),
                    "excerpt": full_text[max(0, match.start() - 25) : match.end() + 25].strip(),
                }
            )
    return hits


def _extract_title_text(document: Document) -> str:
    """Heuristically extract the manuscript title from the opening paragraphs."""
    nonempty = [p for p in document.paragraphs if p.text.strip()][:10]
    for paragraph in nonempty:
        sname = ((paragraph.style.name if paragraph.style is not None else "") or "").strip().casefold()
        if sname == "title":
            return paragraph.text.strip()
    for paragraph in nonempty:
        raw = paragraph.text.strip()
        if re.match(r"^\s*(?:\d+(?:\.\d+)*\.?\s+)?abstract\b", raw, re.IGNORECASE):
            break
        if TITLE_METADATA_PREFIX_RE.match(raw):
            continue
        if len(raw.split()) >= 3:
            return raw
    return nonempty[0].text.strip() if nonempty else ""


def _resolve_section_label(paragraph, *, include_availability: bool = False) -> str | None:
    raw = paragraph.text.strip()
    if not raw:
        return None
    is_heading = _is_structured_heading(paragraph)
    if include_availability and AVAILABILITY_HEADING_RE.match(raw):
        after = raw[AVAILABILITY_HEADING_RE.match(raw).end() :].lstrip()
        has_colon_leadin = after.startswith(":")
        if is_heading or len(raw.split()) <= 6 or has_colon_leadin:
            return "availability"
    match = SECTION_HEADING_RE.match(raw)
    if not match:
        return None
    normalized = re.sub(r"\s+", " ", match.group(1).strip().casefold())
    after = raw[match.end() :].lstrip()
    has_colon_leadin = raw[match.end() :].startswith(":") or after.startswith(":")
    if is_heading or len(raw.split()) <= 6 or has_colon_leadin:
        if include_availability and normalized in {"data availability", "data and code availability", "code availability"}:
            return "availability"
        return normalized
    return None


def _paragraph_section_tags(document: Document) -> dict[int, str | None]:
    """Map body paragraph XML node ids to normalized section keys (including 'references' and 'availability')."""
    tags: dict[int, str | None] = {}
    active_section: str | None = None
    for paragraph in document.paragraphs:
        raw = paragraph.text.strip()
        if active_section == "references" and (
            _is_caption_paragraph(paragraph)
            or raw.casefold() in POST_BIBLIOGRAPHY_HEADINGS
            or (_is_structured_heading(paragraph) and raw.casefold() not in {"references", "bibliography"})
        ):
            active_section = None
        label = _resolve_section_label(paragraph, include_availability=True)
        if label is not None:
            if label in {"references", "bibliography"}:
                active_section = "references"
                tags[id(paragraph._p)] = "references"
            elif label == "availability":
                active_section = "availability"
                tags[id(paragraph._p)] = "availability"
            else:
                active_section = label
                tags[id(paragraph._p)] = active_section
            continue
        tags[id(paragraph._p)] = active_section
    return tags


def all_paragraphs(document: Document):
    yield from document.paragraphs
    seen_cells: set[int] = set()
    for table in document.tables:
        for row in table.rows:
            for cell in row.cells:
                tc_id = id(cell._tc)
                if tc_id in seen_cells:
                    continue
                seen_cells.add(tc_id)
                yield from cell.paragraphs


def inherited_style_value(style, accessor):
    current = style
    while current is not None:
        value = accessor(current)
        if value is not None:
            return value
        current = current.base_style
    return None


def effective_line_spacing_rule(paragraph):
    direct = paragraph.paragraph_format.line_spacing_rule
    if direct is not None:
        return direct
    return inherited_style_value(
        paragraph.style,
        lambda style: style.paragraph_format.line_spacing_rule,
    )


def effective_alignment(paragraph):
    direct = paragraph.paragraph_format.alignment
    if direct is not None:
        return direct
    return inherited_style_value(
        paragraph.style,
        lambda style: style.paragraph_format.alignment,
    )


def effective_line_spacing_value(paragraph):
    direct = paragraph.paragraph_format.line_spacing
    if direct is not None:
        return direct
    return inherited_style_value(
        paragraph.style,
        lambda style: style.paragraph_format.line_spacing,
    )


def is_double_spaced(paragraph) -> bool:
    rule = effective_line_spacing_rule(paragraph)
    if rule == WD_LINE_SPACING.DOUBLE:
        return True
    if rule in {None, WD_LINE_SPACING.MULTIPLE}:
        value = effective_line_spacing_value(paragraph)
        if isinstance(value, (int, float)) and abs(float(value) - 2.0) <= 0.05:
            return True
    return False


def effective_run_font_value(run, paragraph, attribute):
    direct = getattr(run.font, attribute)
    if direct is not None:
        return direct
    character_value = inherited_style_value(
        run.style,
        lambda style: getattr(style.font, attribute),
    )
    if character_value is not None:
        return character_value
    return inherited_style_value(
        paragraph.style,
        lambda style: getattr(style.font, attribute),
    )


def effective_run_font_names(run, paragraph) -> dict[str, str]:
    names: dict[str, str] = {}
    sources = [run._r.find(qn("w:rPr"))]
    for st in (run.style, paragraph.style):
        cur = st
        while cur is not None:
            sources.append(cur._element.find(qn("w:rPr")))
            cur = cur.base_style
    for rPr in sources:
        if rPr is None:
            continue
        rFonts = rPr.find(qn("w:rFonts"))
        if rFonts is not None:
            for attr in ("ascii", "hAnsi", "cs"):
                val = rFonts.get(qn(f"w:{attr}"))
                if val and attr not in names:
                    names[attr] = val
    if not names and run.font.name:
        names["ascii"] = run.font.name
    return names


_MATH_SET_CONTENT_RE = re.compile(
    r"^\s*(?:[+-]?\d+(?:\.\d+)?|[A-Za-z](?:_[0-9A-Za-z]+)?)"
    r"(?:\s*[,;|]\s*(?:[+-]?\d+(?:\.\d+)?|[A-Za-z](?:_[0-9A-Za-z]+)?))*\s*$"
)


def detect_unresolved_brace_comments(text: str) -> list[str]:
    flagged: list[str] = []
    pos = 0
    for m in re.finditer(r"\{([^{}]*)\}", text):
        between = text[pos : m.start()]
        if "{" in between or "}" in between:
            flagged.append(between.strip())
        inner = m.group(1)
        preceding = text[max(0, m.start() - 16) : m.start()]
        is_math_set = bool(_MATH_SET_CONTENT_RE.match(inner)) or bool(
            re.search(r"(?:\bin\b|[∈=⊆⊂])\s*$", preceding) and len(inner) <= 45 and len(inner.split()) <= 10
        )
        if not is_math_set:
            flagged.append(m.group(0))
        pos = m.end()
    tail = text[pos:]
    if "{" in tail or "}" in tail:
        flagged.append(tail.strip()[:80])
    return flagged


def font_color_marker(font):
    if font.color.rgb is not None:
        return str(font.color.rgb).upper()
    if font.color.type is not None:
        if str(font.color.type).startswith("AUTO"):
            return None
        return f"TYPE:{font.color.type}"
    return None


def effective_run_color(run, paragraph):
    direct = font_color_marker(run.font)
    if direct is not None:
        return direct
    character_value = inherited_style_value(
        run.style,
        lambda style: font_color_marker(style.font),
    )
    if character_value is not None:
        return character_value
    return inherited_style_value(
        paragraph.style,
        lambda style: font_color_marker(style.font),
    )


def _is_structured_heading(paragraph) -> bool:
    style_name = ((paragraph.style.name if paragraph.style is not None else "") or "").strip().casefold()
    return style_name.startswith(HEADING_STYLE_PREFIXES)


def _is_caption_paragraph(paragraph) -> bool:
    text = paragraph.text.strip()
    return bool(FIGURE_CAPTION_RE.match(text) or TABLE_CAPTION_RE.match(text))


def _extract_docx_package_diagnostics(docx_path: Path) -> dict[str, object]:
    comments: list[dict[str, str]] = []
    ins_count = 0
    del_count = 0
    with zipfile.ZipFile(docx_path, "r") as zf:
        names = set(zf.namelist())
        if "word/comments.xml" in names:
            root = ET.fromstring(zf.read("word/comments.xml"))
            for element in root.findall(f"{{{W_NS}}}comment"):
                comment_text = "".join(node.text or "" for node in element.iter(f"{{{W_NS}}}t")).strip()
                comments.append(
                    {
                        "id": element.get(f"{{{W_NS}}}id", ""),
                        "author": element.get(f"{{{W_NS}}}author", ""),
                        "date": element.get(f"{{{W_NS}}}date", ""),
                        "text": comment_text,
                    }
                )
        if "word/document.xml" in names:
            doc_root = ET.fromstring(zf.read("word/document.xml"))
            ins_count = sum(1 for _ in doc_root.iter(f"{{{W_NS}}}ins"))
            del_count = sum(1 for _ in doc_root.iter(f"{{{W_NS}}}del"))
    return {
        "word_comments": comments,
        "tracked_insertions": ins_count,
        "tracked_deletions": del_count,
    }


def _compute_section_word_counts(document: Document) -> dict[str, int]:
    body_paragraphs = list(document.paragraphs)
    all_pars = list(all_paragraphs(document))
    total_words = sum(len(p.text.split()) for p in all_pars)
    body_words = sum(len(p.text.split()) for p in body_paragraphs)

    def _section_label(paragraph) -> str | None:
        raw = paragraph.text.strip()
        if not raw:
            return None
        is_heading = _is_structured_heading(paragraph)
        match = SECTION_HEADING_RE.match(raw)
        if not match:
            return None
        normalized = re.sub(r"\s+", " ", match.group(1).strip().casefold())
        after = raw[match.end() :].lstrip()
        has_colon_leadin = raw[match.end() :].startswith(":") or after.startswith(":")
        if is_heading or len(raw.split()) <= 6 or has_colon_leadin:
            return normalized
        return None

    active_section: str | None = None
    abstract_words = 0
    methods_words = 0
    references_words = 0
    for paragraph in body_paragraphs:
        raw = paragraph.text.strip()
        if active_section == "references" and (
            _is_caption_paragraph(paragraph)
            or raw.casefold() in POST_BIBLIOGRAPHY_HEADINGS
            or (_is_structured_heading(paragraph) and raw.casefold() not in {"references", "bibliography"})
        ):
            active_section = None
        label = _section_label(paragraph)
        if label is not None:
            if label == "abstract":
                active_section = "abstract"
                after = raw.split(":", 1)[1].strip() if ":" in raw else ""
                if after and not raw.lower().startswith("abstract."):
                    abstract_words += len(after.split())
            elif label in {"methods", "methodology", "materials and methods", "experimental", "experimental section", "experimental procedures"}:
                active_section = "methods"
                methods_words += len(raw.split())
                continue
            elif label in {"references", "bibliography"}:
                active_section = "references"
            else:
                active_section = label
            continue
        words = len(raw.split())
        if active_section == "abstract":
            abstract_words += words
        elif active_section == "methods":
            methods_words += words
        elif active_section == "references":
            references_words += words

    return {
        "total_words_including_tables": total_words,
        "body_words_ex_tables": body_words,
        "abstract_words": abstract_words,
        "methods_words": methods_words,
        "references_words": references_words,
        "total_words_ex_references": max(0, total_words - references_words),
    }


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Audit manuscript DOCX structure and author formatting rules.")
    parser.add_argument("docx", type=Path)
    parser.add_argument("--expect-double-spacing", action="store_true")
    parser.add_argument(
        "--body-only-double-spacing",
        "--body-only-spacing",
        dest="body_only_double_spacing",
        action="store_true",
        help="Exclude table cells, blank/spacer lines, captions, and Notes paragraphs from double-spacing checks.",
    )
    parser.add_argument("--expect-plain-black", action="store_true")
    parser.add_argument("--allow-structured-emphasis", action="store_true")
    parser.add_argument(
        "--allow-scientific-italics",
        action="store_true",
        help="Allow italics (binomial species names, Latin phrases, statistical variables, journal titles) under --expect-plain-black.",
    )
    parser.add_argument(
        "--allow-heading-bold",
        action="store_true",
        help="Allow bold headings, author headers, table headers, and bold caption/label prefixes under --expect-plain-black.",
    )
    parser.add_argument(
        "--expect-font",
        help="Verify non-empty runs resolve to this font family across ascii/hAnsi/cs.",
    )
    parser.add_argument(
        "--expect-justified-prose",
        action="store_true",
        help="Verify long prose paragraphs before References use justified alignment.",
    )
    parser.add_argument("--expect-table-count", type=int)
    parser.add_argument(
        "--expect-table-shape",
        action="append",
        default=[],
        metavar="ROWSxCOLS",
        help="Expected table shape in document order; repeat for each table.",
    )
    parser.add_argument("--supporting-xlsx", type=Path)
    parser.add_argument("--expect-sheet", action="append", default=[])
    parser.add_argument("--fail-on-word-comments", action="store_true")
    parser.add_argument("--fail-on-tracked-changes", action="store_true")
    parser.add_argument("--check-jargon", action="store_true")
    parser.add_argument("--fail-on-jargon", action="store_true")
    parser.add_argument("--jargon-term", action="append", default=[])
    parser.add_argument("--max-abstract-words", type=int)
    parser.add_argument("--max-methods-words", type=int)
    parser.add_argument("--max-total-words-ex-refs", type=int)
    parser.add_argument("--check-title", action="store_true", help="Flag negative/limitation framing, excessive length, catalog-list enumeration, or version tags in the manuscript title.")
    parser.add_argument("--fail-on-title-issues", action="store_true", help="Treat title framing, conciseness, catalog-list, or version-tag issues as blockers.")
    parser.add_argument("--title-text", help="Explicit manuscript title override for title checks.")
    parser.add_argument("--max-title-words", type=int, default=18, help="Maximum allowed title word count when title checks are active (<= 0 disables; default: 18).")
    parser.add_argument("--max-title-chars", type=int, default=165, help="Maximum allowed title character count when title checks are active (<= 0 disables; default: 165).")
    parser.add_argument("--allow-enumerated-title", action="store_true", help="Allow authorized multi-part/enumerated titles when title checks are active.")
    parser.add_argument("--check-superscripts", action="store_true", help="Flag raw caret exponents such as 10^-6 or 2^3 instead of true superscripts.")
    parser.add_argument("--fail-on-raw-carets", action="store_true", help="Treat raw caret exponents as blockers.")
    parser.add_argument("--check-latin-italics", action="store_true", help="Flag unitalicized Latin scientific phrases such as in vitro, in vivo, and in silico.")
    parser.add_argument("--fail-on-unitalicized-latin", action="store_true", help="Treat unitalicized Latin scientific phrases as blockers.")
    parser.add_argument("--latin-italic-term", action="append", default=[], help="Additional Latin/scientific term requiring italicization (repeatable).")
    parser.add_argument("--include-references-latin", action="store_true", help="Also check Latin phrase italicization inside References/Bibliography.")
    parser.add_argument("--check-version-leakage", action="store_true", help="Flag internal semantic version tags such as v2.2.0 outside Availability/References.")
    parser.add_argument("--fail-on-version-leakage", action="store_true", help="Treat internal version tag leakage as blockers.")
    parser.add_argument("--check-publication-polish", action="store_true", help="Enable title, superscript, Latin italic, and version-leakage checks as warnings.")
    parser.add_argument("--fail-on-publication-polish", action="store_true", help="Enable title, superscript, Latin italic, and version-leakage checks as blockers.")
    parser.add_argument("--json-out", type=Path)
    return parser


def audit_docx_file(args: argparse.Namespace) -> dict[str, object]:
    document = Document(args.docx)
    paragraphs = list(all_paragraphs(document))
    body_paragraphs = list(document.paragraphs)
    table_paragraph_ids = {
        id(p._p)
        for p in paragraphs
        if p._p not in {bp._p for bp in body_paragraphs}
    }
    text = "\n".join(paragraph.text for paragraph in document.paragraphs)
    findings: list[dict[str, object]] = []

    brace_hits = detect_unresolved_brace_comments(text)
    if brace_hits:
        findings.append({"severity": "blocker", "check": "unresolved_brace_comment", "examples": brace_hits[:10]})

    package_diag = _extract_docx_package_diagnostics(args.docx)
    word_comments = package_diag["word_comments"]
    if word_comments:
        findings.append(
            {
                "severity": "blocker" if args.fail_on_word_comments else "warning",
                "check": "unresolved_word_comment",
                "count": len(word_comments),
                "comments": word_comments[:20],
            }
        )
    ins_count = int(package_diag["tracked_insertions"])
    del_count = int(package_diag["tracked_deletions"])
    if ins_count or del_count:
        findings.append(
            {
                "severity": "blocker" if args.fail_on_tracked_changes else "warning",
                "check": "unresolved_tracked_changes",
                "insertions": ins_count,
                "deletions": del_count,
            }
        )

    if args.expect_double_spacing or args.body_only_double_spacing:
        target_paragraphs = (
            [
                p
                for p in body_paragraphs
                if p.text.strip()
                and not p.text.strip().startswith(("Notes:", "Abbreviations:"))
                and not _is_caption_paragraph(p)
            ]
            if args.body_only_double_spacing
            else paragraphs
        )
        failures = [
            index
            for index, paragraph in enumerate(target_paragraphs)
            if not is_double_spaced(paragraph)
        ]
        if failures:
            findings.append({"severity": "blocker", "check": "double_spacing", "paragraph_indices": failures[:50], "failure_count": len(failures)})

    if args.expect_plain_black:
        first_nonempty_body_id = next(
            (id(p._p) for p in body_paragraphs if p.text.strip()),
            None,
        )
        allow_emphasis = args.allow_structured_emphasis or args.allow_heading_bold
        allow_italics = args.allow_structured_emphasis or args.allow_scientific_italics
        run_failures = []
        run_index = 0
        for paragraph in paragraphs:
            ptxt = paragraph.text.strip()
            sname = ((paragraph.style.name if paragraph.style is not None else "") or "").strip()
            allow_bold_paragraph = allow_emphasis and (
                _is_structured_heading(paragraph)
                or _is_caption_paragraph(paragraph)
                or id(paragraph._p) in table_paragraph_ids
                or id(paragraph._p) == first_nonempty_body_id
                or (
                    args.allow_heading_bold
                    and (
                        sname.startswith("BB_Author")
                        or (bool(ptxt) and len(ptxt) <= 220 and not ptxt.endswith("."))
                    )
                )
            )
            seen_nonempty_in_paragraph = False
            for run in paragraph.runs:
                if not run.text:
                    continue
                is_first_run = not seen_nonempty_in_paragraph
                seen_nonempty_in_paragraph = True
                bold = effective_run_font_value(run, paragraph, "bold")
                italic = effective_run_font_value(run, paragraph, "italic")
                underline = effective_run_font_value(run, paragraph, "underline")
                color_value = effective_run_color(run, paragraph)
                allow_bold_run = allow_bold_paragraph or (
                    allow_emphasis
                    and is_first_run
                    and bool(
                        LEAD_IN_LABEL_RE.match(run.text)
                        or (
                            args.allow_heading_bold
                            and (run.text.strip().endswith(":") or re.match(r"^(?:Table|Figure|Fig\.?)\s+S?\d+[.:]", run.text.strip()))
                        )
                    )
                )
                if color_value is not None and color_value != "000000" and not (args.allow_heading_bold and ptxt.startswith("Notes:")):
                    run_failures.append(run_index)
                elif underline not in {None, False}:
                    run_failures.append(run_index)
                elif bold is True and not allow_bold_run:
                    run_failures.append(run_index)
                elif italic is True and not allow_italics:
                    run_failures.append(run_index)
                run_index += 1
        if run_failures:
            findings.append({"severity": "blocker", "check": "plain_black_text", "run_indices": run_failures[:50], "failure_count": len(run_failures)})

    if args.expect_font:
        target_font = args.expect_font.casefold()
        font_failures = []
        for p_idx, paragraph in enumerate(paragraphs):
            for run in paragraph.runs:
                if not run.text.strip():
                    continue
                fnames = effective_run_font_names(run, paragraph)
                if not fnames or any(v.casefold() != target_font for v in fnames.values()):
                    font_failures.append({"paragraph_index": p_idx, "observed": fnames})
        if font_failures:
            findings.append({"severity": "blocker", "check": "font_consistency", "expected": args.expect_font, "failures": font_failures[:25], "failure_count": len(font_failures)})

    if args.expect_justified_prose:
        justify_failures = []
        for p_idx, paragraph in enumerate(body_paragraphs):
            txt = paragraph.text.strip()
            if txt.casefold() in {"references", "bibliography", "supplementary references"}:
                break
            if len(txt) < 160 or txt.startswith(("Figure ", "Fig. ", "Table ", "Notes:", "Keywords:", "Corresponding", "Supplementary ", "Sincerely", "Best regards", "Yours")):
                continue
            if effective_alignment(paragraph) != WD_ALIGN_PARAGRAPH.JUSTIFY:
                justify_failures.append(p_idx)
        if justify_failures:
            findings.append({"severity": "blocker", "check": "justified_prose", "paragraph_indices": justify_failures[:50], "failure_count": len(justify_failures)})

    if args.check_jargon or args.fail_on_jargon or args.jargon_term:
        jargon_patterns = list(DEFAULT_JARGON_PATTERNS)
        for custom in args.jargon_term:
            stripped = custom.strip()
            if stripped:
                jargon_patterns.append((f"custom:{stripped}", re.compile(re.escape(stripped), re.IGNORECASE)))
        jargon_hits = []
        for idx, paragraph in enumerate(paragraphs):
            p_text = paragraph.text.strip()
            if not p_text:
                continue
            for label, pattern in jargon_patterns:
                if pattern.search(p_text):
                    jargon_hits.append({"paragraph_index": idx, "pattern": label, "excerpt": p_text[:120]})
        if jargon_hits:
            findings.append(
                {
                    "severity": "blocker" if args.fail_on_jargon else "warning",
                    "check": "draft_or_workflow_jargon",
                    "hit_count": len(jargon_hits),
                    "hits": jargon_hits[:20],
                }
            )

    word_counts = _compute_section_word_counts(document)
    for arg_value, key, label in (
        (args.max_abstract_words, "abstract_words", "abstract"),
        (args.max_methods_words, "methods_words", "methods"),
        (args.max_total_words_ex_refs, "total_words_ex_references", "total_ex_references"),
    ):
        if arg_value is not None and word_counts[key] > arg_value:
            findings.append(
                {
                    "severity": "blocker",
                    "check": "word_count_cap_exceeded",
                    "section": label,
                    "limit": arg_value,
                    "actual": word_counts[key],
                }
            )

    table_shapes = [(len(table.rows), len(table.columns)) for table in document.tables]
    if args.expect_table_count is not None and len(document.tables) != args.expect_table_count:
        findings.append(
            {
                "severity": "blocker",
                "check": "table_count",
                "expected": args.expect_table_count,
                "actual": len(document.tables),
            }
        )
    if args.expect_table_shape:
        expected_shapes = []
        for value in args.expect_table_shape:
            match = re.fullmatch(r"(\d+)[xX](\d+)", value)
            if not match:
                raise SystemExit(f"Invalid --expect-table-shape value: {value!r}; expected ROWSxCOLS")
            expected_shapes.append((int(match.group(1)), int(match.group(2))))
        if expected_shapes != table_shapes:
            findings.append(
                {
                    "severity": "blocker",
                    "check": "table_shapes",
                    "expected": expected_shapes,
                    "actual": table_shapes,
                }
            )
    for table_index, table in enumerate(document.tables, start=1):
        if len(table.rows) >= 2:
            header_vals = [cell.text.strip().casefold() for cell in table.rows[0].cells if cell.text.strip()]
            repeated_header_rows = []
            for row_index, row in enumerate(table.rows[1:], start=2):
                row_vals = [cell.text.strip().casefold() for cell in row.cells if cell.text.strip()]
                if header_vals and len(header_vals) >= 2 and row_vals == header_vals:
                    repeated_header_rows.append(row_index)
                elif len(header_vals) == 1 and row_vals == header_vals and not re.fullmatch(r"[-+0-9.,%]+", header_vals[0]):
                    repeated_header_rows.append(row_index)
            if repeated_header_rows:
                findings.append(
                    {
                        "severity": "blocker",
                        "check": "possible_concatenated_table",
                        "table_index": table_index,
                        "repeated_header_rows": repeated_header_rows,
                    }
                )
        seen_merged_tc: set[int] = set()
        merged_bloat_cells = 0
        for row in table.rows:
            for cell in row.cells:
                tc = cell._tc
                if id(tc) in seen_merged_tc:
                    continue
                seen_merged_tc.add(id(tc))
                tcPr = tc.find(qn("w:tcPr"))
                is_merged = tcPr is not None and (tcPr.find(qn("w:gridSpan")) is not None or tcPr.find(qn("w:vMerge")) is not None)
                if is_merged and len(cell.paragraphs) > 1:
                    trailing_empty = sum(1 for p in cell.paragraphs[1:] if not p.text.strip() and not p._p.findall(f".//{qn('w:drawing')}"))
                    if trailing_empty:
                        merged_bloat_cells += 1
        if merged_bloat_cells:
            findings.append(
                {
                    "severity": "warning",
                    "check": "merged_cell_empty_paragraphs",
                    "table_index": table_index,
                    "affected_cells": merged_bloat_cells,
                }
            )

    workbook_sheets = []
    if args.supporting_xlsx:
        try:
            from openpyxl import load_workbook
        except ImportError as exc:
            raise SystemExit("openpyxl is required for supporting-workbook auditing") from exc
        workbook = load_workbook(args.supporting_xlsx, read_only=True, data_only=True)
        workbook_sheets = workbook.sheetnames
        missing_sheets = [sheet for sheet in args.expect_sheet if sheet not in workbook_sheets]
        if missing_sheets:
            findings.append(
                {
                    "severity": "blocker",
                    "check": "supporting_workbook_sheets",
                    "missing": missing_sheets,
                    "actual": workbook_sheets,
                }
            )

    image_rows = []
    for index, shape in enumerate(document.inline_shapes, start=1):
        relationship_id = shape._inline.graphic.graphicData.pic.blipFill.blip.embed
        blob = document.part.related_parts[relationship_id].blob
        with Image.open(BytesIO(blob)) as image:
            pixel_ratio = image.width / image.height
        display_ratio = shape.width / shape.height
        image_rows.append({"index": index, "pixel_ratio": pixel_ratio, "display_ratio": display_ratio, "ratio_error": abs(pixel_ratio - display_ratio)})
        if abs(pixel_ratio - display_ratio) >= 1e-4:
            findings.append({"severity": "blocker", "check": "image_aspect_ratio", "image_index": index, "pixel_ratio": pixel_ratio, "display_ratio": display_ratio})

    captions = [paragraph.text for paragraph in document.paragraphs if FIGURE_CAPTION_RE.match(paragraph.text)]
    for caption in captions:
        labels = re.findall(r"\(([A-Z])\)", caption)
        if labels and labels != [chr(ord("A") + offset) for offset in range(len(labels))]:
            findings.append({"severity": "warning", "check": "panel_caption_sequence", "caption": caption})

    detected_title = _extract_title_text(document)
    polish_warn = bool(getattr(args, "check_publication_polish", False))
    polish_fail = bool(getattr(args, "fail_on_publication_polish", False))
    check_title = polish_warn or polish_fail or bool(getattr(args, "check_title", False)) or bool(getattr(args, "fail_on_title_issues", False))
    title_severity = "blocker" if (polish_fail or getattr(args, "fail_on_title_issues", False)) else "warning"
    check_carets = polish_warn or polish_fail or bool(getattr(args, "check_superscripts", False)) or bool(getattr(args, "fail_on_raw_carets", False))
    caret_severity = "blocker" if (polish_fail or getattr(args, "fail_on_raw_carets", False)) else "warning"
    latin_custom = [t for t in (getattr(args, "latin_italic_term", []) or []) if t and t.strip()]
    check_latin = (
        polish_warn
        or polish_fail
        or bool(getattr(args, "check_latin_italics", False))
        or bool(getattr(args, "fail_on_unitalicized_latin", False))
        or bool(latin_custom)
    )
    latin_severity = "blocker" if (polish_fail or getattr(args, "fail_on_unitalicized_latin", False)) else "warning"
    check_version = polish_warn or polish_fail or bool(getattr(args, "check_version_leakage", False)) or bool(getattr(args, "fail_on_version_leakage", False))
    version_severity = "blocker" if (polish_fail or getattr(args, "fail_on_version_leakage", False)) else "warning"

    if check_title:
        effective_title = (getattr(args, "title_text", None) or "").strip() or detected_title
        max_title_words = 18 if getattr(args, "max_title_words", None) is None else int(getattr(args, "max_title_words"))
        max_title_chars = 165 if getattr(args, "max_title_chars", None) is None else int(getattr(args, "max_title_chars"))
        allow_enumerated_title = bool(getattr(args, "allow_enumerated_title", False))
        if effective_title:
            masked_title = METROLOGY_LIMIT_EXEMPT_RE.sub(" ", effective_title)
            neg_matches = [m.group(0) for m in NEGATIVE_TITLE_TERMS_RE.finditer(masked_title)]
            if neg_matches:
                findings.append(
                    {
                        "severity": title_severity,
                        "check": "negative_title_framing",
                        "title": effective_title,
                        "terms": neg_matches,
                    }
                )
            title_ver_hits = detect_internal_version_tags(effective_title)
            if title_ver_hits:
                findings.append(
                    {
                        "severity": title_severity,
                        "check": "version_tag_in_title",
                        "title": effective_title,
                        "tags": title_ver_hits,
                    }
                )
            title_words = effective_title.split()
            title_chars = len(effective_title)
            if (max_title_words > 0 and len(title_words) > max_title_words) or (
                max_title_chars > 0 and title_chars > max_title_chars
            ):
                findings.append(
                    {
                        "severity": title_severity,
                        "check": "excessive_title_length",
                        "title": effective_title,
                        "word_count": len(title_words),
                        "char_count": title_chars,
                        "max_words": max_title_words,
                        "max_chars": max_title_chars,
                    }
                )
            if not allow_enumerated_title:
                is_catalog_title, prose_comma_count = detect_catalog_list_title(effective_title)
                if is_catalog_title:
                    findings.append(
                        {
                            "severity": title_severity,
                            "check": "catalog_list_title",
                            "title": effective_title,
                            "prose_comma_count": prose_comma_count,
                        }
                    )

    section_tags = _paragraph_section_tags(document) if (check_latin or check_version) else {}

    if check_carets:
        caret_hits = []
        for idx, paragraph in enumerate(paragraphs):
            ptxt = paragraph.text.strip()
            if not ptxt:
                continue
            matches = detect_raw_caret_exponents(ptxt)
            if matches:
                caret_hits.append({"location": "body_or_table", "paragraph_index": idx, "matches": matches, "excerpt": ptxt[:120]})
        for idx, paragraph in enumerate(all_header_footer_paragraphs(document)):
            ptxt = paragraph.text.strip()
            if not ptxt:
                continue
            matches = detect_raw_caret_exponents(ptxt)
            if matches:
                caret_hits.append({"location": "header_or_footer", "paragraph_index": idx, "matches": matches, "excerpt": ptxt[:120]})
        if caret_hits:
            findings.append(
                {
                    "severity": caret_severity,
                    "check": "raw_caret_exponent",
                    "hit_count": len(caret_hits),
                    "hits": caret_hits[:20],
                }
            )

    if check_latin:
        latin_pattern = _compile_latin_terms_pattern(list(DEFAULT_ITALIC_LATIN_TERMS) + latin_custom)
        include_refs_latin = bool(getattr(args, "include_references_latin", False))
        latin_hits = []
        if latin_pattern is not None:
            for idx, paragraph in enumerate(paragraphs):
                if not paragraph.text.strip():
                    continue
                if not include_refs_latin and section_tags.get(id(paragraph._p)) == "references":
                    continue
                for hit in detect_unitalicized_latin_terms(paragraph, latin_pattern):
                    latin_hits.append({"paragraph_index": idx, **hit})
        if latin_hits:
            findings.append(
                {
                    "severity": latin_severity,
                    "check": "unitalicized_latin_term",
                    "hit_count": len(latin_hits),
                    "hits": latin_hits[:20],
                }
            )

    if check_version:
        version_hits = []
        for idx, paragraph in enumerate(paragraphs):
            ptxt = paragraph.text.strip()
            if not ptxt:
                continue
            if section_tags.get(id(paragraph._p)) in {"references", "availability"} or AVAILABILITY_HEADING_RE.match(ptxt):
                continue
            tags = detect_internal_version_tags(ptxt)
            if tags:
                version_hits.append({"paragraph_index": idx, "tags": tags, "excerpt": ptxt[:120]})
        if version_hits:
            findings.append(
                {
                    "severity": version_severity,
                    "check": "internal_version_leakage",
                    "hit_count": len(version_hits),
                    "hits": version_hits[:20],
                }
            )

    return {
        "document": str(args.docx),
        "detected_title": detected_title,
        "paragraph_count": len(paragraphs),
        "table_count": len(document.tables),
        "table_shapes": table_shapes,
        "image_count": len(document.inline_shapes),
        "figure_caption_count": len(captions),
        "word_comment_count": len(word_comments),
        "word_comments": word_comments,
        "tracked_insertions": ins_count,
        "tracked_deletions": del_count,
        "word_counts": word_counts,
        "supporting_workbook_sheets": workbook_sheets,
        "images": image_rows,
        "findings": findings,
        "verdict": "PASS" if not any(item["severity"] == "blocker" for item in findings) else "BLOCK",
    }


def main(argv: Iterable[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(list(argv) if argv is not None else None)
    result = audit_docx_file(args)
    output = json.dumps(result, ensure_ascii=False, indent=2)
    if args.json_out:
        args.json_out.parent.mkdir(parents=True, exist_ok=True)
        args.json_out.write_text(output, encoding="utf-8")
    print(output)
    return 0 if result["verdict"] == "PASS" else 1


if __name__ == "__main__":
    raise SystemExit(main())
