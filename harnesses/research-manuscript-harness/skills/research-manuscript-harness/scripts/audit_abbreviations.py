#!/usr/bin/env python3
"""Read-only DOCX abbreviation scope and definition auditor.

Enforces independent-scope rules from manuscript-author-review-guidelines.md:
- Abstract, Main Body, and standalone companion documents (Cover Letter, Highlights)
  are audited as separate abbreviation scopes.
- Parenthetical definitions `full term (ABBR)` or `full term [ABBR]` must precede
  standalone reuse in the same scope; comma-separated lists `(A, B, C)` do not
  count as definitions.
- Warns on single-use abbreviation bloat and singular/plural mismatches (`MPs` vs `MP`).
- Verifies that table abbreviations are defined either in the table/its adjacent
  Notes paragraph or earlier in the Main Body.
"""
from __future__ import annotations

import argparse
import json
import re
import zipfile
from pathlib import Path
import xml.etree.ElementTree as ET

W_NS = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"

# Universal scientific units/symbols/identifiers exempt from expansion requirements
DEFAULT_ALLOWLIST = {
    "II", "III", "IV", "VI", "VII", "VIII", "IX", "X",
    "US", "UK", "EU",
    "DNA", "RNA", "mRNA", "cDNA", "rRNA", "ATP", "ADP", "NADH", "NADPH",
    "PH", "pH", "UV", "UVA", "UVB", "UVC", "IR", "NMR", "MS", "GC", "LC", "HPLC",
    "PCR", "RT", "ELISA", "ANOVA", "MANOVA", "PERMANOVA", "PCA", "NMDS",
    "SI", "VS", "OR", "AND", "IN", "ON", "AT", "BY", "TO", "OF", "NO", "OK",
    "URL", "HTML", "XML", "CSV", "TSV", "JSON", "DOCX", "XLSX", "PDF", "TIFF", "TIF", "PNG", "RGB", "LZW", "DPI",
    "OECD", "ISO", "WHO", "EPA", "FDA", "USDA", "NIH", "NSF", "IUCN", "IUPAC", "CAS",
    "SPSS", "SAS", "MATLAB", "STATA",
    "CRediT", "ORCID",
    "L2", "L1", "R2", "IC50", "EC50", "LC50", "NOEC", "LOEC",
    "COOH", "NH2", "OH", "SH", "COO",
}

TOKEN_RE = re.compile(
    r"\b(?:"
    r"[A-Z]{2,5}-(?:associated|related|linked|like|rich|dependent)"
    r"|[A-Z][A-Z0-9]{1,8}(?:/[A-Z0-9]{1,8})*s?"
    r"|[A-Z]{1,4}[a-z][A-Za-z0-9\-]{1,7}"
    r"|[a-z][A-Z]{2,6}"
    r"|[A-Z]-[A-Z]{2,6}"
    r")\b"
)

HEADER_KEYWORDS_ABSTRACT = {"abstract"}
HEADER_KEYWORDS_END_ABSTRACT = {"keywords:", "1. introduction", "introduction"}
HEADER_KEYWORDS_MAIN_START = {"1. introduction", "introduction"}
HEADER_KEYWORDS_REFS = {"references", "bibliography", "supplementary references"}


def _p_text(el: ET.Element) -> str:
    parts: list[str] = []
    for node in el.iter():
        if node.tag == f"{{{W_NS}}}t" and node.text:
            parts.append(node.text)
        elif node.tag == f"{{{W_NS}}}tab":
            parts.append("\t")
        elif node.tag in {f"{{{W_NS}}}br", f"{{{W_NS}}}cr"}:
            parts.append("\n")
    return "".join(parts).strip()


def _tbl_text(tbl: ET.Element) -> str:
    return "\n".join(_p_text(p) for p in tbl.iter(f"{{{W_NS}}}p") if _p_text(p))


def _load_blocks(docx_path: Path) -> list[dict[str, str]]:
    with zipfile.ZipFile(docx_path, "r") as zf:
        root = ET.fromstring(zf.read("word/document.xml"))
    body = root.find(f"{{{W_NS}}}body")
    if body is None:
        return []
    blocks: list[dict[str, str]] = []
    for child in body:
        tag = child.tag.rsplit("}", 1)[-1]
        if tag == "p":
            txt = _p_text(child)
            if txt:
                blocks.append({"kind": "p", "text": txt})
        elif tag == "tbl":
            txt = _tbl_text(child)
            if txt:
                blocks.append({"kind": "tbl", "text": txt})
    return blocks


def _scrub_non_prose(text: str) -> str:
    text = re.sub(r"https?://\S+", " ", text)
    text = re.sub(r"10\.\d{4,9}/\S+", " ", text)
    text = re.sub(r"\[AUTHOR TO COMPLETE:[^\]]*\]", " ", text, flags=re.IGNORECASE)
    # Exclude affiliation/signature institution lines (e.g., "Department of AI-based...")
    text = re.sub(r"(?m)^.*?\bDepartment of\b[^\n]*$", " ", text)
    # Remove simple author/publisher chemical formulas like H2O2, CO2, −COOH, −NH2
    text = re.sub(r"[−\-]?(?:COOH|NH2|COO\-|SO3H)\b", " ", text)
    return text


def _is_candidate_abbrev(tok: str, allowlist: set[str]) -> bool:
    if tok in allowlist:
        return False
    # Ignore pure TitleCase words and Scottish/Irish prefixes (e.g., McGraw, MacDonald)
    if re.fullmatch(r"[A-Z][a-z]+", tok) or re.fullmatch(r"Ma?c[A-Z][a-z]+", tok):
        return False
    # Ignore hyphenated biochemical/protein descriptors inside proper names (e.g., ECH-associated)
    if re.match(r"^[A-Z]{2,5}-(?:associated|related|linked|like|rich|dependent)$", tok):
        return False
    # Exclude unit strings like mL, mg, kg, uM, nM, etc.
    if re.fullmatch(r"[munpfkMG]?[LgmolLsA-Za-z]s?", tok) and sum(1 for c in tok if c.isupper()) <= 1:
        return False
    # Require >= 2 uppercase letters, OR leading lowercase + >=2 caps (mRNA, qPCR), OR cap+digit (L2, p53)
    upper_count = sum(1 for ch in tok if ch.isupper())
    has_digit = any(ch.isdigit() for ch in tok)
    if upper_count >= 2:
        return True
    if has_digit and len(tok) >= 2 and any(ch.isalpha() for ch in tok):
        # Skip short grid/module/figure labels like M1..M9, S1..S9, A1, B2
        if re.fullmatch(r"[A-Z]\d{1,2}", tok):
            return False
        return True
    return False


def _base_form(tok: str) -> tuple[str, bool]:
    """Return (singular_base, is_plural_s)."""
    if len(tok) > 3 and tok.endswith("s") and not tok.endswith(("ss", "us", "is")) and tok[:-1].isupper():
        return tok[:-1], True
    return tok, False


def _audit_scope(
    text: str,
    scope_name: str,
    allowlist: set[str],
    inherited_defined: set[str] | None = None,
) -> tuple[list[dict[str, object]], set[str]]:
    scrubbed = _scrub_non_prose(text)
    inherited = set(inherited_defined or set())

    # Identify valid single-term parenthetical/bracketed definitions: "... lowercase words (ABBR)" or "(ABBR; gloss)"
    # Also support explicit singular notation such as "(MPs; singular MP, <5 mm)"
    defined_positions: dict[str, int] = {}
    defined_exact_forms: set[str] = set()

    for m in re.finditer(r"[\(\[]([^()\[\]]{2,180}?)[\)\]]", scrubbed):
        inner = m.group(1).strip()
        before = scrubbed[max(0, m.start() - 120) : m.start()]
        # Must be preceded by spelled-out lowercase words (allowing trailing factor/protein numeral like "factor 2 ")
        if not re.search(r"(?:[a-z]{3,}|[a-z]{2,}\s+\d+)\s*$", before):
            continue
        # Comma-separated acronym lists like "(ROS, MDA, LPO)" are NOT definitions
        first_part = re.split(r"[;,]", inner, maxsplit=1)[0].strip()
        cands = [t for t in TOKEN_RE.findall(first_part) if _is_candidate_abbrev(t, allowlist)]
        if "," in inner and len(TOKEN_RE.findall(inner)) >= 2 and not re.search(r"\bsingular\b", inner, re.IGNORECASE):
            # Multiple bare tokens separated by commas inside parens -> list, not definition
            continue
        if len(cands) == 1 and len(first_part.split()) <= 2:
            tok = cands[0]
            pos = m.start() + 1
            base, _ = _base_form(tok)
            defined_exact_forms.add(tok)
            if base not in defined_positions:
                defined_positions[base] = pos
            # Check explicit singular helper clause like "singular MP"
            for sm in re.finditer(r"\bsingular\s+([A-Z][A-Za-z0-9\-/]{1,10})\b", inner):
                st = sm.group(1)
                if _is_candidate_abbrev(st, allowlist):
                    defined_exact_forms.add(st)
                    sbase, _ = _base_form(st)
                    if sbase not in defined_positions:
                        defined_positions[sbase] = pos

    # Also recognize "Abbreviations: ..." or "Notes: ABBR, definition; ..." inline definitions
    abbr_block_m = re.search(r"\b(?:Abbreviations?|Notes?):\s*(.+)$", scrubbed, flags=re.MULTILINE)
    if abbr_block_m:
        blk = abbr_block_m.group(1)
        blk_offset = abbr_block_m.start()
        for entry in re.split(r";\s*", blk):
            pair = entry.strip().split(",", 1)
            if len(pair) == 2:
                tok = pair[0].strip()
                if _is_candidate_abbrev(tok, allowlist):
                    base, _ = _base_form(tok)
                    defined_exact_forms.add(tok)
                    if base not in defined_positions:
                        defined_positions[base] = blk_offset

    # Scan all token occurrences in scope
    occurrences: dict[str, list[tuple[int, str, str]]] = {}
    for m in TOKEN_RE.finditer(scrubbed):
        tok = m.group(0)
        if not _is_candidate_abbrev(tok, allowlist):
            continue
        base, _ = _base_form(tok)
        ctx = scrubbed[max(0, m.start() - 25) : min(len(scrubbed), m.end() + 25)].replace("\n", " ")
        occurrences.setdefault(base, []).append((m.start(), tok, ctx))

    findings: list[dict[str, object]] = []
    for base, occs in sorted(occurrences.items()):
        first_pos, first_tok, first_ctx = occs[0]
        all_forms = {tok for _, tok, _ in occs}
        dpos = defined_positions.get(base)

        if dpos is None and base not in inherited:
            findings.append(
                {
                    "scope": scope_name,
                    "severity": "blocker",
                    "code": "undefined_abbreviation",
                    "abbreviation": first_tok,
                    "count": len(occs),
                    "first_context": first_ctx,
                }
            )
            continue

        if dpos is not None and base not in inherited and first_pos < dpos - 2:
            # Skip table check warning when Notes/Abbreviations block at bottom of table defines all terms
            if not scope_name.startswith("Table"):
                findings.append(
                    {
                        "scope": scope_name,
                        "severity": "blocker",
                        "code": "used_before_defined",
                        "abbreviation": first_tok,
                        "count": len(occs),
                        "first_context": first_ctx,
                    }
                )
        elif dpos is not None and len(occs) == 1 and scope_name in {"Abstract", "Cover Letter / Standalone"}:
            findings.append(
                {
                    "scope": scope_name,
                    "severity": "warning",
                    "code": "defined_once_never_reused",
                    "abbreviation": first_tok,
                    "context": first_ctx,
                }
            )

        # Check plural defined (e.g. MPs) -> bare singular (MP) used without explicit singular declaration
        if f"{base}s" in defined_exact_forms and base in all_forms and base not in defined_exact_forms and base not in inherited:
            findings.append(
                {
                    "scope": scope_name,
                    "severity": "warning",
                    "code": "plural_singular_mismatch",
                    "abbreviation": base,
                    "defined_form": f"{base}s",
                }
            )

    all_defined = set(defined_positions) | inherited
    return findings, all_defined


def audit_docx_abbreviations(
    docx_path: Path,
    *,
    scope_mode: str = "manuscript",
    extra_allowlist: set[str] | None = None,
) -> dict[str, object]:
    allowlist = set(DEFAULT_ALLOWLIST)
    if extra_allowlist:
        allowlist.update(extra_allowlist)

    blocks = _load_blocks(docx_path)
    findings: list[dict[str, object]] = []

    if scope_mode == "standalone":
        full_text = "\n".join(b["text"] for b in blocks)
        f_list, defs = _audit_scope(full_text, "Cover Letter / Standalone", allowlist)
        findings.extend(f_list)
        scopes_audited = {"standalone": len(defs)}
    else:
        # Partition manuscript: Abstract vs Main Body vs Tables
        abs_start: int | None = None
        abs_end: int | None = None
        main_start: int | None = None
        main_end: int = len(blocks)

        for i, b in enumerate(blocks):
            if b["kind"] != "p":
                continue
            low = b["text"].strip().casefold()
            if abs_start is None and low in HEADER_KEYWORDS_ABSTRACT:
                abs_start = i + 1
            elif abs_start is not None and abs_end is None and any(low.startswith(k) for k in HEADER_KEYWORDS_END_ABSTRACT):
                abs_end = i
            if main_start is None and low in HEADER_KEYWORDS_MAIN_START:
                main_start = i
            if main_start is not None and low in HEADER_KEYWORDS_REFS:
                main_end = i
                break

        abs_text = "\n".join(b["text"] for b in blocks[abs_start:abs_end]) if (abs_start is not None and abs_end is not None) else ""
        if main_start is None:
            main_start = abs_end if abs_end is not None else 0

        # Separate non-table main prose (and figure captions) from tables + immediately following Notes paragraphs
        main_prose_parts: list[str] = []
        table_scopes: list[tuple[str, str]] = []
        i = main_start
        tbl_num = 0
        while i < main_end:
            b = blocks[i]
            if b["kind"] == "tbl":
                tbl_num += 1
                tbl_parts = [b["text"]]
                if i + 1 < main_end and blocks[i + 1]["kind"] == "p" and re.match(r"^(?:Notes?|Abbreviations?):", blocks[i + 1]["text"], re.IGNORECASE):
                    tbl_parts.append(blocks[i + 1]["text"])
                    i += 1
                table_scopes.append((f"Table {tbl_num}", "\n".join(tbl_parts)))
            else:
                main_prose_parts.append(b["text"])
            i += 1

        scopes_audited: dict[str, int] = {}
        if abs_text.strip():
            f_abs, defs_abs = _audit_scope(abs_text, "Abstract", allowlist)
            findings.extend(f_abs)
            scopes_audited["Abstract"] = len(defs_abs)

        main_text = "\n".join(main_prose_parts)
        f_main, defs_main = _audit_scope(main_text, "Main Body", allowlist)
        findings.extend(f_main)
        scopes_audited["Main Body"] = len(defs_main)

        for tbl_name, tbl_txt in table_scopes:
            f_tbl, _ = _audit_scope(tbl_txt, tbl_name, allowlist, inherited_defined=defs_main)
            for item in f_tbl:
                if item["code"] == "undefined_abbreviation":
                    item["code"] = "table_undefined_abbreviation"
            findings.extend(f_tbl)

    blockers = [f for f in findings if f["severity"] == "blocker"]
    return {
        "document": str(docx_path),
        "scope_mode": scope_mode,
        "scopes_defined_counts": scopes_audited,
        "findings": findings,
        "blocker_count": len(blockers),
        "verdict": "PASS" if not blockers else "BLOCK",
    }


def main() -> None:
    parser = argparse.ArgumentParser(description="Audit DOCX abbreviation scopes, definitions, and table self-containment.")
    parser.add_argument("docx", type=Path, help="Path to DOCX file.")
    parser.add_argument("--scope-mode", choices=("manuscript", "standalone"), default="manuscript")
    parser.add_argument("--allow", action="append", default=[], help="Additional allowed universal abbreviation tokens.")
    parser.add_argument("--json-out", type=Path)
    args = parser.parse_args()

    result = audit_docx_abbreviations(
        args.docx,
        scope_mode=args.scope_mode,
        extra_allowlist=set(args.allow),
    )
    out = json.dumps(result, ensure_ascii=False, indent=2)
    if args.json_out:
        args.json_out.parent.mkdir(parents=True, exist_ok=True)
        args.json_out.write_text(out, encoding="utf-8")
    print(out)
    raise SystemExit(0 if result["verdict"] == "PASS" else 1)


if __name__ == "__main__":
    main()
