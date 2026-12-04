#!/usr/bin/env python3
"""Read-only DOI and bibliographic metadata verifier.

Checks each bibliography entry carrying a DOI against CrossRef metadata (via an
offline --crossref-cache JSON fixture and/or --live-crossref HTTP lookup):
- verifies first-author family name / corporate author match,
- checks publication year against the union of issued, print, online, and posted years,
- compares volume numbers when both entry and CrossRef supply one,
- checks normalized title token overlap to catch valid-DOI/wrong-metadata mismatches.
"""
from __future__ import annotations

import argparse
import json
import re
import time
import unicodedata
import urllib.error
import urllib.parse
import urllib.request
import zipfile
from pathlib import Path
from typing import Any
import xml.etree.ElementTree as ET

W_NS = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
DOI_RE = re.compile(r"10\.\d{4,9}/\S+", re.IGNORECASE)


def _fold(text: str) -> str:
    nfkd = unicodedata.normalize("NFKD", text)
    return "".join(ch for ch in nfkd if not unicodedata.combining(ch)).casefold()


def _extract_docx_bibliography_lines(docx_path: Path) -> list[str]:
    with zipfile.ZipFile(docx_path, "r") as zf:
        root = ET.fromstring(zf.read("word/document.xml"))
    body = root.find(f"{{{W_NS}}}body")
    if body is None:
        return []
    paras: list[str] = []
    for p in body.iter(f"{{{W_NS}}}p"):
        txt = "".join(n.text or "" for n in p.iter(f"{{{W_NS}}}t")).strip()
        if txt:
            paras.append(txt)
    start_idx: int | None = None
    for i, t in enumerate(paras):
        if t.casefold() in {"references", "bibliography", "supplementary references"}:
            start_idx = i + 1
            break
    if start_idx is None:
        return []
    entries: list[str] = []
    for t in paras[start_idx:]:
        if re.match(r"^(?:Appendix|Supplementary\s+Figures?|Figure\s+S?\d+\.|Table\s+S?\d+\.)", t, re.IGNORECASE):
            break
        entries.append(t)
    return entries


def _normalize_doi(raw_doi: str) -> str:
    doi = raw_doi.strip().rstrip(".,;:")
    while doi.endswith(")") and doi.count(")") > doi.count("("):
        doi = doi[:-1]
    while doi.endswith("]") and doi.count("]") > doi.count("["):
        doi = doi[:-1]
    return doi.rstrip(".,;:").casefold()


def _extract_entry_fields(raw: str) -> dict[str, Any]:
    doi_m = DOI_RE.search(raw)
    doi = _normalize_doi(doi_m.group(0)) if doi_m else None

    # Strip leading numeric citation label "[1]" or "1." if present
    cleaned = re.sub(r"^\s*(?:\[\d+\]|\d+[.)])\s+", "", raw).strip()

    # Publication year near the author block
    yr_m = (
        re.search(r"\(((?:19|20)\d{2})[a-z]?\)", cleaned[:260])
        or re.search(r",\s*((?:19|20)\d{2})[a-z]?\s*[.,:]", cleaned[:320])
        or re.search(r"\b((?:19|20)\d{2})[a-z]?\b", cleaned[:320])
    )
    year = int(yr_m.group(1)) if yr_m else None

    lead = cleaned[: yr_m.start()].strip() if yr_m else cleaned.split(",", 1)[0]
    first_author = _fold(lead.split(",", 1)[0].split("(", 1)[0]).strip(" .:")

    # Extract article volume token before DOI/URL: e.g. "905, 167017" or "54(8), 4733" or "30(2), e02044" or ";311:"
    before_doi = cleaned[: doi_m.start()] if doi_m else cleaned
    after_year = before_doi[yr_m.end() :] if yr_m else before_doi
    # Search in trailing journal/volume segment (last 140 chars before DOI)
    tail_meta = after_year[-140:]
    vol_m = re.search(r"(?:^|[.\s,;:])(\d{1,4})\s*(?:\([^)]+\))?\s*[,:]\s*(?:e\d+|\d+|[A-Za-z]?\d+)", tail_meta)
    volume = vol_m.group(1) if vol_m else None

    # Title approximation: sentence right after author/year up to next period + space + journal
    title_text = ""
    if yr_m:
        post_yr = after_year.lstrip(" .):,")
        # Stop at ". JournalName" where sentence ends before journal or "In:"
        parts = re.split(r"[.?]\s+(?=[A-Z]|In:)", post_yr, maxsplit=1)
        title_text = parts[0].strip()

    return {
        "raw": raw,
        "doi": doi,
        "first_author_family": first_author,
        "year": year,
        "volume": volume,
        "title_text": title_text,
    }


def _fetch_live_crossref(
    doi: str,
    timeout: float = 15.0,
    max_retries: int = 3,
) -> tuple[dict[str, Any] | None, str | None]:
    url = f"https://api.crossref.org/works/{urllib.parse.quote(doi, safe='/')}"
    req = urllib.request.Request(
        url,
        headers={
            "User-Agent": "ResearchManuscriptHarness/1.0 (mailto:research-audit@example.org)",
            "Accept": "application/json",
        },
    )
    for attempt in range(max_retries + 1):
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                payload = json.loads(resp.read().decode("utf-8"))
            return payload.get("message"), None
        except urllib.error.HTTPError as exc:
            if exc.code in {429, 502, 503, 504} and attempt < max_retries:
                retry_after = exc.headers.get("Retry-After") if exc.headers else None
                delay = float(retry_after) if (retry_after and retry_after.isdigit()) else (1.5 * (attempt + 1))
                time.sleep(min(delay, 6.0))
                continue
            return None, f"HTTP_{exc.code}"
        except Exception as exc:
            if attempt < max_retries:
                time.sleep(1.0 * (attempt + 1))
                continue
            return None, type(exc).__name__
    return None, "MAX_RETRIES_EXCEEDED"


def _extract_crossref_years(msg: dict[str, Any]) -> set[int]:
    if "years" in msg and isinstance(msg["years"], list):
        return {int(y) for y in msg["years"] if str(y).isdigit()}
    years: set[int] = set()
    for field in ("issued", "published-print", "published-online", "created", "posted"):
        obj = msg.get(field)
        if isinstance(obj, dict):
            dp = obj.get("date-parts")
            if isinstance(dp, list) and dp and isinstance(dp[0], list) and dp[0]:
                y = dp[0][0]
                if isinstance(y, int):
                    years.add(y)
    return years


def _extract_crossref_first_authors(msg: dict[str, Any]) -> list[str]:
    if "first_author_family" in msg and isinstance(msg["first_author_family"], str):
        return [_fold(msg["first_author_family"])]
    cands: list[str] = []
    authors = msg.get("author")
    if isinstance(authors, list) and authors:
        a0 = authors[0]
        if isinstance(a0, dict):
            if a0.get("family"):
                cands.append(_fold(str(a0["family"])))
            if a0.get("name"):
                cands.append(_fold(str(a0["name"])))
            if a0.get("given") and a0.get("family"):
                cands.append(_fold(f"{a0['given']} {a0['family']}"))
    for key in ("publisher", "institution", "container-title"):
        val = msg.get(key)
        if isinstance(val, str) and val.strip():
            cands.append(_fold(val))
        elif isinstance(val, list) and val:
            cands.append(_fold(str(val[0])))
    return cands


def _content_tokens(text: str) -> set[str]:
    stop = {"with", "from", "into", "that", "this", "across", "using", "based", "under", "among", "review", "study", "analysis"}
    toks = {t for t in re.findall(r"[a-z0-9]{4,}", _fold(text)) if t not in stop}
    return toks


def verify_entry_against_metadata(entry: dict[str, Any], cr_msg: dict[str, Any]) -> list[dict[str, Any]]:
    findings: list[dict[str, Any]] = []
    doi = entry.get("doi")

    # 1. Author check
    cited_author = entry.get("first_author_family") or ""
    cr_authors = _extract_crossref_first_authors(cr_msg)
    if cited_author and cr_authors:
        cited_parts = [p for p in re.split(r"[\s\-]+", cited_author) if len(p) >= 2]
        author_ok = any(
            cited_author in cand or cand in cited_author or any(p in cand for p in cited_parts if len(p) >= 3)
            for cand in cr_authors
        )
        if not author_ok:
            findings.append(
                {
                    "severity": "blocker",
                    "code": "metadata_author_mismatch",
                    "doi": doi,
                    "cited_first_author": cited_author,
                    "crossref_candidates": cr_authors[:3],
                }
            )

    # 2. Year check
    cited_year = entry.get("year")
    cr_years = _extract_crossref_years(cr_msg)
    if cited_year is not None and cr_years and cited_year not in cr_years:
        # Allow +1 year drift only if CrossRef has posted preprint vs issue date mismatch beyond fields? No: warn or block strictly
        findings.append(
            {
                "severity": "blocker",
                "code": "metadata_year_mismatch",
                "doi": doi,
                "cited_year": cited_year,
                "crossref_years": sorted(cr_years),
            }
        )

    # 3. Volume check (only when BOTH entry and CrossRef have explicit non-empty volumes)
    cited_vol = entry.get("volume")
    cr_vol = cr_msg.get("volume")
    if cited_vol and cr_vol is not None and str(cr_vol).strip():
        if str(cited_vol).strip() != str(cr_vol).strip():
            findings.append(
                {
                    "severity": "blocker",
                    "code": "metadata_volume_mismatch",
                    "doi": doi,
                    "cited_volume": str(cited_vol).strip(),
                    "crossref_volume": str(cr_vol).strip(),
                }
            )

    # 4. Title overlap check
    cr_title_raw = cr_msg.get("title")
    cr_title = cr_title_raw[0] if isinstance(cr_title_raw, list) and cr_title_raw else (cr_title_raw if isinstance(cr_title_raw, str) else "")
    entry_title = entry.get("title_text") or entry.get("raw", "")
    cr_toks = _content_tokens(cr_title)
    en_toks = _content_tokens(entry_title)
    if len(cr_toks) >= 3 and len(en_toks) >= 2:
        overlap = len(cr_toks & en_toks) / min(len(cr_toks), 10)
        if overlap < 0.45:
            findings.append(
                {
                    "severity": "blocker",
                    "code": "metadata_title_mismatch",
                    "doi": doi,
                    "overlap": round(overlap, 3),
                    "crossref_title": cr_title,
                }
            )

    return findings


def audit_bibliography_metadata(
    docx_path: Path,
    *,
    cache_path: Path | None = None,
    live_crossref: bool = False,
    timeout: float = 15.0,
) -> dict[str, Any]:
    cache: dict[str, dict[str, Any]] = {}
    if cache_path is not None:
        raw_cache = json.loads(cache_path.read_text(encoding="utf-8"))
        cache = {_normalize_doi(k): v for k, v in raw_cache.items()}

    raw_lines = _extract_docx_bibliography_lines(docx_path)
    entries = [_extract_entry_fields(line) for line in raw_lines]
    findings: list[dict[str, Any]] = []
    entry_reports: list[dict[str, Any]] = []

    for idx, entry in enumerate(entries, start=1):
        doi = entry["doi"]
        if not doi:
            findings.append({"severity": "warning", "code": "missing_doi", "entry_index": idx, "author": entry["first_author_family"]})
            entry_reports.append({"entry_index": idx, "doi": None, "status": "NO_DOI"})
            continue

        cr_msg = cache.get(doi)
        source = "cache" if cr_msg is not None else None
        if cr_msg is None and live_crossref:
            cr_msg, err = _fetch_live_crossref(doi, timeout=timeout)
            if cr_msg is not None:
                source = "crossref_api"
            else:
                findings.append({"severity": "blocker", "code": "doi_unresolved", "entry_index": idx, "doi": doi, "error": err})
                entry_reports.append({"entry_index": idx, "doi": doi, "status": "UNRESOLVED", "error": err})
                continue

        if cr_msg is None:
            findings.append({"severity": "unverified", "code": "doi_metadata_unverified", "entry_index": idx, "doi": doi})
            entry_reports.append({"entry_index": idx, "doi": doi, "status": "UNVERIFIED"})
            continue

        mismatches = verify_entry_against_metadata(entry, cr_msg)
        for m in mismatches:
            m["entry_index"] = idx
        findings.extend(mismatches)
        entry_reports.append(
            {
                "entry_index": idx,
                "doi": doi,
                "source": source,
                "status": "MATCH" if not mismatches else "MISMATCH",
            }
        )

    blockers = [f for f in findings if f["severity"] == "blocker"]
    unverified = [f for f in findings if f["severity"] == "unverified"]
    verdict = "BLOCK" if blockers else ("UNVERIFIED" if unverified else "PASS")
    return {
        "document": str(docx_path),
        "entry_count": len(entries),
        "doi_count": sum(1 for e in entries if e["doi"]),
        "verified_matches": sum(1 for r in entry_reports if r["status"] == "MATCH"),
        "findings": findings,
        "entries": entry_reports,
        "verdict": verdict,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description="Verify DOCX bibliography DOIs against CrossRef or offline metadata cache.")
    parser.add_argument("docx", type=Path, help="Path to manuscript or SI DOCX.")
    parser.add_argument("--crossref-cache", type=Path, help="Offline JSON cache mapping DOIs to metadata objects.")
    parser.add_argument("--live-crossref", action="store_true", help="Query CrossRef REST API for DOIs missing from cache.")
    parser.add_argument("--timeout", type=float, default=15.0, help="HTTP request timeout in seconds.")
    parser.add_argument("--json-out", type=Path)
    args = parser.parse_args()

    result = audit_bibliography_metadata(
        args.docx,
        cache_path=args.crossref_cache,
        live_crossref=args.live_crossref,
        timeout=args.timeout,
    )
    out = json.dumps(result, ensure_ascii=False, indent=2)
    if args.json_out:
        args.json_out.parent.mkdir(parents=True, exist_ok=True)
        args.json_out.write_text(out, encoding="utf-8")
    print(out)
    raise SystemExit(0 if result["verdict"] == "PASS" else 1)


if __name__ == "__main__":
    main()
