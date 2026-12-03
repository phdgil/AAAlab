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
    from docx.enum.text import WD_LINE_SPACING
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
    if rule == WD_LINE_SPACING.MULTIPLE:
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


def font_color_marker(font):
    if font.color.rgb is not None:
        return str(font.color.rgb).upper()
    if font.color.type is not None:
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
    parser.add_argument("--body-only-double-spacing", action="store_true")
    parser.add_argument("--expect-plain-black", action="store_true")
    parser.add_argument("--allow-structured-emphasis", action="store_true")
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

    if "{" in text or "}" in text:
        findings.append({"severity": "blocker", "check": "unresolved_brace_comment"})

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
            [p for p in body_paragraphs if p.text.strip()]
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
        run_failures = []
        run_index = 0
        for paragraph in paragraphs:
            allow_bold_paragraph = (
                args.allow_structured_emphasis
                and (
                    _is_structured_heading(paragraph)
                    or _is_caption_paragraph(paragraph)
                    or id(paragraph._p) in table_paragraph_ids
                    or id(paragraph._p) == first_nonempty_body_id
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
                    args.allow_structured_emphasis
                    and is_first_run
                    and bool(LEAD_IN_LABEL_RE.match(run.text))
                )
                if color_value is not None and color_value != "000000":
                    run_failures.append(run_index)
                elif underline not in {None, False}:
                    run_failures.append(run_index)
                elif bold is True and not allow_bold_run:
                    run_failures.append(run_index)
                elif italic is True and not args.allow_structured_emphasis:
                    run_failures.append(run_index)
                run_index += 1
        if run_failures:
            findings.append({"severity": "blocker", "check": "plain_black_text", "run_indices": run_failures[:50], "failure_count": len(run_failures)})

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
        repeated_header_rows = []
        for row_index, row in enumerate(table.rows[1:], start=2):
            first_cell = row.cells[0].text.strip().casefold()
            if first_cell in {"category", "category a", "fragment"}:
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

    return {
        "document": str(args.docx),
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
