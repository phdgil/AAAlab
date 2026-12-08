#!/usr/bin/env python3
from __future__ import annotations

import contextlib
import hashlib
import io
import json
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest import mock
from xml.sax.saxutils import escape

sys.path.insert(0, str(Path(__file__).resolve().parent))

import audit_abbreviations  # noqa: E402
import audit_bibliography_metadata  # noqa: E402
import audit_docx  # noqa: E402
from audit_submission_bundle import BundleConfig, audit_bundle, main as bundle_main  # noqa: E402

try:
    import docx  # noqa: F401
    from docx.enum.text import WD_ALIGN_PARAGRAPH
    from docx.oxml import parse_xml
    from docx.oxml.ns import nsdecls, qn
    from docx.shared import Inches, Pt, RGBColor

    HAS_DOCX = True
except ImportError:
    HAS_DOCX = False

try:
    from PIL import Image

    HAS_PILLOW = True
except ImportError:
    HAS_PILLOW = False

W = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
R = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
A = "http://schemas.openxmlformats.org/drawingml/2006/main"
WP = "http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing"
PIC = "http://schemas.openxmlformats.org/drawingml/2006/picture"
REL = "http://schemas.openxmlformats.org/package/2006/relationships"


def _sha256_file(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def _write_sha256sums(bundle_root: Path, manifest_name: str = "SHA256SUMS") -> Path:
    lines: list[str] = []
    for item in sorted(p for p in bundle_root.rglob("*") if p.is_file()):
        rel = item.relative_to(bundle_root).as_posix()
        if rel == manifest_name or item.name.startswith("~$"):
            continue
        lines.append(f"{_sha256_file(item)}  {rel}")
    manifest_path = bundle_root / manifest_name
    manifest_path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    return manifest_path


def _write_minimal_docx(
    path: Path,
    paragraphs: list[str],
    *,
    tables: list[list[list[str]]] | None = None,
    images: list[tuple[str, bytes, int, int]] | None = None,
    before_caption_images: dict[int, int] | None = None,
) -> None:
    """Create a valid minimal OOXML DOCX archive without external dependencies."""
    content_types = [
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>',
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">',
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>',
        '<Default Extension="xml" ContentType="application/xml"/>',
        '<Default Extension="png" ContentType="image/png"/>',
        '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>',
        "</Types>",
    ]
    pkg_rels = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        f'<Relationships xmlns="{REL}">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>'
        "</Relationships>"
    )
    doc_rels_items: list[str] = []
    media_files: dict[str, bytes] = {}
    for idx, (fname, blob, _, _) in enumerate(images or [], start=1):
        rid = f"rImg{idx}"
        doc_rels_items.append(
            f'<Relationship Id="{rid}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/{fname}"/>'
        )
        media_files[f"word/media/{fname}"] = blob
    doc_rels = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        f'<Relationships xmlns="{REL}">{"".join(doc_rels_items)}</Relationships>'
    )

    body_xml: list[str] = []
    for p_idx, text in enumerate(paragraphs):
        if before_caption_images and p_idx in before_caption_images and images:
            img_idx = before_caption_images[p_idx]
            _, _, cx, cy = images[img_idx]
            rid = f"rImg{img_idx + 1}"
            body_xml.append(
                f'<w:p><w:r><w:drawing><wp:inline>'
                f'<wp:extent cx="{cx}" cy="{cy}"/>'
                f'<a:graphic><a:graphicData><pic:pic><pic:blipFill>'
                f'<a:blip r:embed="{rid}"/>'
                f"</pic:blipFill></pic:pic></a:graphicData></a:graphic>"
                f"</wp:inline></w:drawing></w:r></w:p>"
            )
        body_xml.append(f'<w:p><w:r><w:t xml:space="preserve">{escape(text)}</w:t></w:r></w:p>')

    for tbl in tables or []:
        row_xml = []
        for row in tbl:
            cells = "".join(
                f'<w:tc><w:p><w:r><w:t xml:space="preserve">{escape(cell)}</w:t></w:r></w:p></w:tc>'
                for cell in row
            )
            row_xml.append(f"<w:tr>{cells}</w:tr>")
        body_xml.append(f"<w:tbl>{''.join(row_xml)}</w:tbl>")

    document_xml = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        f'<w:document xmlns:w="{W}" xmlns:r="{R}" xmlns:a="{A}" xmlns:wp="{WP}" xmlns:pic="{PIC}">'
        f"<w:body>{''.join(body_xml)}<w:sectPr/></w:body></w:document>"
    )

    path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("[Content_Types].xml", "".join(content_types))
        zf.writestr("_rels/.rels", pkg_rels)
        zf.writestr("word/_rels/document.xml.rels", doc_rels)
        zf.writestr("word/document.xml", document_xml)
        for member, blob in media_files.items():
            zf.writestr(member, blob)


def _finding_codes(receipt: dict[str, object]) -> set[str]:
    return {str(item["code"]) for item in receipt.get("findings", [])}


class AuthorDateAndModularBundleTests(unittest.TestCase):
    def test_author_date_diacritics_math_intervals_and_modular_flags(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_minimal_docx(
                root / "manuscript.docx",
                [
                    "Abstract",
                    "We evaluate response intervals within [0, 1] and thresholds in (0.1, 0.9).",
                    "Introduction",
                    "Earlier work (Dvořák and Horák, 2024; Sørensen et al., 2022) complements Agency (2021) and Müller (2023).",
                    "References",
                    "Agency, 2021. Reference guidance for empirical evaluation. J. Methods 12, 100-110.",
                    "Dvořák, J., Horák, K., 2024. Cross-cohort sensitivity checks. Ecol. Indic. 45, 22-35.",
                    "Müller, L., 2023. Calibration error bounds across quantiles. Stat. Model. 19, 10-20.",
                    "Sørensen, P., Lind, R., 2022. Variance decomposition in multi-site studies. Env. Data 8, 55-70.",
                ],
            )
            _write_minimal_docx(
                root / "highlights.docx",
                [
                    "Highlights",
                    "Structured interval bounds remain invariant under resampling.",
                    "Hierarchical clustering removes pseudo-replication across cohorts.",
                    "Out-of-sample calibration improves after baseline variance adjustment.",
                ],
            )
            _write_sha256sums(root)

            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                rc = bundle_main(
                    [
                        "--bundle-root", str(root),
                        "--main-docx", "manuscript.docx",
                        "--no-si-docx",
                        "--no-workbook",
                        "--no-tiff-dir",
                        "--no-toc",
                        "--checksum-manifest", "SHA256SUMS",
                        "--citation-style", "author-date",
                        "--highlights-docx", "highlights.docx",
                        "--highlights-max-chars", "85",
                    ]
                )
            self.assertEqual(rc, 2)
            receipt = json.loads(buf.getvalue())
            self.assertEqual(receipt["structural_machine_audit"], "PASS")
            self.assertEqual(receipt["gates"]["bibliography"]["status"], "PASS")
            self.assertEqual(receipt["gates"]["highlights"]["status"], "PASS")
            self.assertEqual(receipt["gates"]["toc"]["status"], "NOT_APPLICABLE")
            self.assertEqual(receipt["gates"]["workbook"]["status"], "NOT_APPLICABLE")
            main_doc = receipt["documents"][0]
            self.assertEqual(main_doc["citation_style"], "author-date")
            self.assertEqual(main_doc["numeric_citations"], [])
            self.assertEqual(main_doc["author_date_citation_count"], 4)
            self.assertEqual(main_doc["author_date_entry_count"], 4)

            # Verify canonical --citation-style author-year and NOT_APPLICABLE highlights when omitted
            buf2 = io.StringIO()
            with contextlib.redirect_stdout(buf2):
                rc2 = bundle_main(
                    [
                        "--bundle-root", str(root),
                        "--main-docx", "manuscript.docx",
                        "--no-si-docx",
                        "--no-workbook",
                        "--no-tiff-dir",
                        "--no-toc",
                        "--checksum-manifest", "SHA256SUMS",
                        "--citation-style", "author-year",
                    ]
                )
            self.assertEqual(rc2, 2)
            receipt2 = json.loads(buf2.getvalue())
            self.assertEqual(receipt2["gates"]["highlights"]["status"], "NOT_APPLICABLE")
            self.assertEqual(receipt2["documents"][0]["citation_style"], "author-year")
            self.assertEqual(receipt2["documents"][0]["author_date_citation_count"], 4)

    def test_author_date_dangling_duplicate_uncited_and_unsorted_detection(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_minimal_docx(
                root / "manuscript.docx",
                [
                    "Introduction",
                    "Recent work (Unlisted, 2024) and Smith et al. (Smith et al., 2022) showed mixed results.",
                    "References",
                    "Zimmer, A., 2020. Late entry out of alphabetical order. J. Test 1, 1-5.",
                    "Alpha, B., 2021. Never cited anywhere in text. J. Test 2, 10-15.",
                    "Smith, C., Jones, D., 2022a. First paper by Smith. J. Test 3, 20-25.",
                    "Smith, C., Jones, D., 2022. Duplicate key without suffix. J. Test 4, 30-35.",
                    "Smith, C., Jones, D., 2022. Second identical key without suffix. J. Test 5, 40-45.",
                ],
            )
            _write_sha256sums(root)
            receipt = audit_bundle(
                BundleConfig(
                    bundle_root=root,
                    main_docx="manuscript.docx",
                    si_docx=None,
                    workbook=None,
                    tiff_dir=None,
                    toc=None,
                    checksum_manifest="SHA256SUMS",
                    citation_style="author-date",
                )
            )
            codes = _finding_codes(receipt)
            self.assertIn("dangling_author_date_citation", codes)
            self.assertIn("duplicate_narrative_citation", codes)
            self.assertIn("bibliography_not_alphabetical", codes)
            self.assertIn("duplicate_author_date_entry", codes)
            self.assertIn("uncited_author_date_reference", codes)

    def test_highlights_char_limit_blocker(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_minimal_docx(root / "manuscript.docx", ["Introduction", "Plain prose without citations."])
            _write_minimal_docx(
                root / "highlights.docx",
                [
                    "Highlights",
                    "Bullet one is short and within eighty-five characters.",
                    "Bullet two is intentionally written to exceed the strict eighty-five character limit by several words.",
                    "Bullet three stays concise.",
                ],
            )
            _write_sha256sums(root)
            receipt = audit_bundle(
                BundleConfig(
                    bundle_root=root,
                    main_docx="manuscript.docx",
                    si_docx=None,
                    workbook=None,
                    tiff_dir=None,
                    toc=None,
                    checksum_manifest="SHA256SUMS",
                    highlights_docx="highlights.docx",
                    highlights_max_chars=85,
                )
            )
            self.assertEqual(receipt["gates"]["highlights"]["status"], "FAIL")
            self.assertIn("highlight_exceeds_char_limit", _finding_codes(receipt))

    @unittest.skipUnless(HAS_PILLOW, "Pillow required for LZW TIFF tests")
    def test_require_lzw_blocks_uncompressed_and_passes_lzw_tiff(self) -> None:
        assert HAS_PILLOW
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            img = Image.new("RGB", (40, 20), (10, 120, 200))
            png_buf = io.BytesIO()
            img.save(png_buf, format="PNG")
            png_bytes = png_buf.getvalue()

            tiff_dir = root / "tiff"
            tiff_dir.mkdir()
            img.save(tiff_dir / "Figure_1_demo.tif", format="TIFF", compression=None)

            _write_minimal_docx(
                root / "manuscript.docx",
                [
                    "Results",
                    "See Figure 1.",
                    "Figure 1. Synthetic demonstration panel.",
                ],
                images=[("fig1.png", png_bytes, 400000, 200000)],
                before_caption_images={2: 0},
            )
            _write_sha256sums(root)
            cfg = BundleConfig(
                bundle_root=root,
                main_docx="manuscript.docx",
                si_docx=None,
                workbook=None,
                tiff_dir="tiff",
                toc=None,
                checksum_manifest="SHA256SUMS",
                require_lzw=True,
            )
            fail_receipt = audit_bundle(cfg)
            self.assertEqual(fail_receipt["gates"]["images"]["status"], "FAIL")
            self.assertIn("non_lzw_tiff", _finding_codes(fail_receipt))

            img.save(tiff_dir / "Figure_1_demo.tif", format="TIFF", compression="tiff_lzw")
            _write_sha256sums(root)
            pass_receipt = audit_bundle(cfg)
            self.assertEqual(pass_receipt["gates"]["images"]["status"], "PASS")
            self.assertEqual(pass_receipt["images"]["verified_pairs"][0]["tiff_compression"], "tiff_lzw")


class AuditDocxExtensionTests(unittest.TestCase):
    def test_detect_unresolved_brace_comments_allows_math_sets_only(self) -> None:
        math_ok = audit_docx.detect_unresolved_brace_comments("Let x ∈ {0, 1, 2} and S = {A, B} denote valid strata.")
        self.assertEqual(math_ok, [])
        todos = audit_docx.detect_unresolved_brace_comments("We observed gain {TODO verify CI} in subset {draft note.")
        self.assertGreaterEqual(len(todos), 2)

    @unittest.skipUnless(HAS_DOCX and HAS_PILLOW, "python-docx and Pillow required for DOCX format tests")
    def test_docx_audit_flags_auto_color_spacing_font_justification_and_merged_bloat(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            docx_path = root / "sample.docx"
            doc = docx.Document()

            # P0: Title (bold, 2.0 spacing, Times New Roman)
            p0 = doc.add_paragraph()
            p0.paragraph_format.line_spacing = 2.0
            r0 = p0.add_run("Quantitative Evaluation Title Without Trailing Period")
            r0.font.name = "Times New Roman"
            r0.bold = True
            r0.font.color.rgb = RGBColor(0, 0, 0)

            # P1: Author line using Word automatic black (w:color w:val="auto")
            p1 = doc.add_paragraph()
            p1.paragraph_format.line_spacing = 2.0
            r1 = p1.add_run("Author One")
            r1.font.name = "Times New Roman"
            rPr = r1._r.get_or_add_rPr()
            rPr.append(parse_xml(f'<w:color {nsdecls("w")} w:val="auto"/>'))

            # P2: Justified body prose > 160 chars with scientific italics & Times New Roman
            p2 = doc.add_paragraph()
            p2.alignment = WD_ALIGN_PARAGRAPH.JUSTIFY
            p2.paragraph_format.line_spacing = 2.0
            r2a = p2.add_run(
                "Cross-cohort evaluation of empirical endpoints across diverse taxa established reproducible variance patterns in "
            )
            r2a.font.name = "Times New Roman"
            r2a.font.color.rgb = RGBColor(0, 0, 0)
            r2b = p2.add_run("Danio rerio")
            r2b.font.name = "Times New Roman"
            r2b.italic = True
            r2b.font.color.rgb = RGBColor(0, 0, 0)
            r2c = p2.add_run(" with consistent statistical significance across independent analytical folds.")
            r2c.font.name = "Times New Roman"
            r2c.font.color.rgb = RGBColor(0, 0, 0)

            # P3: Figure S1 caption (single-spaced caption allowed by --body-only-spacing, panel sequence check)
            p3 = doc.add_paragraph()
            p3.paragraph_format.line_spacing = 1.0
            r3 = p3.add_run("Figure S1. ")
            r3.font.name = "Times New Roman"
            r3.bold = True
            r3b = p3.add_run("Panel overview showing (A) baseline coverage and (B) held-out calibration.")
            r3b.font.name = "Times New Roman"

            # Table with gridSpan merged header having an extra empty trailing <w:p> -> warning
            tbl = doc.add_table(rows=2, cols=2)
            merged = tbl.cell(0, 0).merge(tbl.cell(0, 1))
            hdr_p = merged.paragraphs[0]
            hdr_p.paragraph_format.line_spacing = 1.0
            hdr_r = hdr_p.add_run("Merged Header")
            hdr_r.font.name = "Times New Roman"
            hdr_r.bold = True
            merged.add_paragraph("")  # intentional trailing empty <w:p> inside merged cell
            for col, text in enumerate(("Val 1", "Val 2")):
                cp = tbl.cell(1, col).paragraphs[0]
                cp.paragraph_format.line_spacing = 1.0
                cr = cp.add_run(text)
                cr.font.name = "Times New Roman"

            # P4: Notes paragraph (exempt from double spacing under --body-only-spacing)
            p4 = doc.add_paragraph()
            p4.paragraph_format.line_spacing = 1.0
            r4 = p4.add_run("Notes: CI, confidence interval.")
            r4.font.name = "Times New Roman"

            # P5: Sign-off left-aligned
            p5 = doc.add_paragraph()
            p5.paragraph_format.line_spacing = 2.0
            r5 = p5.add_run("Sincerely, Corresponding Author")
            r5.font.name = "Times New Roman"

            doc.save(docx_path)

            json_out = root / "audit_pass.json"
            argv = [
                "audit_docx.py",
                str(docx_path),
                "--expect-double-spacing",
                "--body-only-spacing",
                "--expect-plain-black",
                "--allow-scientific-italics",
                "--allow-heading-bold",
                "--expect-font", "Times New Roman",
                "--expect-justified-prose",
                "--json-out", str(json_out),
            ]
            with contextlib.redirect_stdout(io.StringIO()):
                rc = audit_docx.main(argv[1:])
            self.assertEqual(rc, 0)
            res = json.loads(json_out.read_text(encoding="utf-8"))
            self.assertEqual(res["verdict"], "PASS")
            self.assertEqual(res["figure_caption_count"], 1)
            warn_checks = {f["check"] for f in res["findings"] if f["severity"] == "warning"}
            self.assertIn("merged_cell_empty_paragraphs", warn_checks)

            # Now add red text and verify plain_black_text blocks
            p_bad = doc.add_paragraph()
            p_bad.paragraph_format.line_spacing = 2.0
            r_bad = p_bad.add_run("Unexpected colored emphasis.")
            r_bad.font.name = "Times New Roman"
            r_bad.font.color.rgb = RGBColor(255, 0, 0)
            doc.save(docx_path)

            json_fail = root / "audit_fail.json"
            with contextlib.redirect_stdout(io.StringIO()):
                rc2 = audit_docx.main((argv[:-1] + [str(json_fail)])[1:])
            self.assertEqual(rc2, 1)
            fail_res = json.loads(json_fail.read_text(encoding="utf-8"))
            blocker_checks = {f["check"] for f in fail_res["findings"] if f["severity"] == "blocker"}
            self.assertIn("plain_black_text", blocker_checks)


class AbbreviationAuditorTests(unittest.TestCase):
    def test_independent_scopes_special_forms_table_notes_and_allowlist(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            ms = root / "ms.docx"
            _write_minimal_docx(
                ms,
                [
                    "Abstract",
                    "Signal-to-noise ratio (SNR) improves. Here SNR doubles; one-off abbreviation (OOA) appears once.",
                    "1. Introduction",
                    # SNR was defined in Abstract only, so bare SNR in Main Body must trigger undefined_abbreviation!
                    "Main body uses SNR without redefinition, plus nuclear factor 2 (NRF2) and XYZ-associated protein reported by McDonald.",
                    "Furthermore, NRF2 stabilizes while reactive oxygen species (ROS, MDA, LPO) and synthetic polymers (POLYs; singular POLY) appear. POLY and CUSTOM follow.",
                ],
                tables=[
                    [["Metric", "Value"], ["AUC", "0.91"]],
                    [["Metric", "Value"], ["CV", "0.12"]],
                ],
            )
            # Re-build adding a Notes paragraph immediately after Table 2 defining CV, leaving Table 1 AUC undefined
            with zipfile.ZipFile(ms, "r") as zin:
                doc_xml = zin.read("word/document.xml").decode("utf-8")
            doc_xml = doc_xml.replace(
                "</w:tbl><w:sectPr/></w:body>",
                '</w:tbl><w:p><w:r><w:t xml:space="preserve">Notes: CV, coefficient of variation.</w:t></w:r></w:p><w:sectPr/></w:body>',
            )
            with zipfile.ZipFile(root / "ms2.docx", "w", compression=zipfile.ZIP_DEFLATED) as zout:
                with zipfile.ZipFile(ms, "r") as zin:
                    for item in zin.infolist():
                        data = doc_xml.encode("utf-8") if item.filename == "word/document.xml" else zin.read(item.filename)
                        zout.writestr(item.filename, data)

            res = audit_abbreviations.audit_docx_abbreviations(
                root / "ms2.docx",
                scope_mode="manuscript",
                extra_allowlist={"CUSTOM"},
            )
            codes_by_abbr = {(f.get("abbreviation"), f.get("code")) for f in res["findings"]}
            # Blockers expected: SNR in Main Body, ROS/MDA/LPO comma-list not valid definitions, AUC in Table 1
            self.assertIn(("SNR", "undefined_abbreviation"), codes_by_abbr)
            self.assertIn(("ROS", "undefined_abbreviation"), codes_by_abbr)
            self.assertIn(("AUC", "table_undefined_abbreviation"), codes_by_abbr)
            # Single-use warning in Abstract for OOA
            self.assertIn(("OOA", "defined_once_never_reused"), codes_by_abbr)
            # Ignored / passed items: NRF2 (factor 2), POLY (singular POLY), XYZ (XYZ-associated), McDonald, CUSTOM, CV (Notes)
            flagged_abbrs = {f.get("abbreviation") for f in res["findings"]}
            for clean_tok in ("NRF2", "POLY", "XYZ", "McDonald", "CUSTOM", "CV"):
                self.assertNotIn(clean_tok, flagged_abbrs)


class BibliographyMetadataAuditorTests(unittest.TestCase):
    def test_crossref_cache_sici_parentheses_and_mismatch_blocking(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cache_path = root / "crossref_cache.json"
            cache_path.write_text(
                json.dumps(
                    {
                        "10.1000/1520-0493(1999)078<0001:TESTDO>2.0.CO;2": {
                            "author": [{"family": "Novak"}],
                            "issued": {"date-parts": [[1999]]},
                            "volume": "78",
                            "title": ["Verification of probabilistic forecast models across regions"],
                        },
                        "10.1000/j.envsci.2024.100100": {
                            "author": [{"family": "Keller"}],
                            "issued": {"date-parts": [[2024]]},
                            "volume": "15",
                            "title": ["Global cross-study calibration synthesis"],
                        },
                    }
                ),
                encoding="utf-8",
            )

            pass_docx = root / "pass_refs.docx"
            _write_minimal_docx(
                pass_docx,
                [
                    "References",
                    "Novak, A., 1999. Verification of probabilistic forecast models across regions. Mon. Weather Rev. 78, 1-8. https://doi.org/10.1000/1520-0493(1999)078<0001:TESTDO>2.0.CO;2.",
                    "Keller, M., 2024. Global cross-study calibration synthesis. Environ. Sci. 15, 100100. https://doi.org/10.1000/j.envsci.2024.100100.",
                ],
            )
            pass_res = audit_bibliography_metadata.audit_bibliography_metadata(
                pass_docx, cache_path=cache_path, live_crossref=False
            )
            self.assertEqual(pass_res["verdict"], "PASS")
            self.assertEqual(pass_res["verified_matches"], 2)
            self.assertEqual(pass_res["findings"], [])

            fail_docx = root / "fail_refs.docx"
            _write_minimal_docx(
                fail_docx,
                [
                    "References",
                    "WrongAuthor, M., 2020. Global cross-study calibration synthesis. Environ. Sci. 99, 100100. https://doi.org/10.1000/j.envsci.2024.100100.",
                ],
            )
            fail_res = audit_bibliography_metadata.audit_bibliography_metadata(
                fail_docx, cache_path=cache_path, live_crossref=False
            )
            self.assertEqual(fail_res["verdict"], "BLOCK")
            codes = {f["code"] for f in fail_res["findings"]}
            self.assertEqual(
                codes,
                {"metadata_author_mismatch", "metadata_year_mismatch", "metadata_volume_mismatch"},
            )


class TitleSynchronizationGateTests(unittest.TestCase):
    def test_title_sync_not_applicable_pass_stale_and_safety(self) -> None:
        title = "Decomposable Scoring Functions Across Chemical Regimes"
        stale_title = "Old Preliminary Scoring Prototype Title"
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _write_minimal_docx(
                root / "main.docx",
                [title, "Introduction", "Method text [1].", "References", "1. Author A, 2025."],
            )
            _write_minimal_docx(
                root / "si.docx",
                [f"Supporting Information for: {title}", "Supplementary methods."],
            )
            _write_minimal_docx(
                root / "cover.docx",
                ["Dear Editor,", f"Please consider our manuscript entitled \"{title}\"."],
            )
            (root / "GUIDE.md").write_text(f"# Guide\n- **Title**: `{title}`\n", encoding="utf-8")
            (root / "notes.pdf").write_bytes(b"%PDF-1.4\n")
            _write_sha256sums(root)

            # 1) Omitted title-sync flags -> NOT_APPLICABLE
            na_receipt = audit_bundle(
                BundleConfig(
                    bundle_root=root,
                    main_docx="main.docx",
                    si_docx="si.docx",
                    checksum_manifest="SHA256SUMS",
                )
            )
            self.assertEqual(na_receipt["gates"]["title_sync"]["status"], "NOT_APPLICABLE")

            # 2) Matching title across main, SI, cover, and Markdown guide -> PASS (exit 2 without QA receipt)
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                rc = bundle_main(
                    [
                        "--bundle-root", str(root),
                        "--main-docx", "main.docx",
                        "--si-docx", "si.docx",
                        "--no-workbook",
                        "--no-tiff-dir",
                        "--no-toc",
                        "--cover-docx", "cover.docx",
                        "--title-sync-doc", "GUIDE.md",
                        "--check-title-sync",
                        "--checksum-manifest", "SHA256SUMS",
                    ]
                )
            self.assertEqual(rc, 2)
            pass_receipt = json.loads(buf.getvalue())
            self.assertEqual(pass_receipt["gates"]["title_sync"]["status"], "PASS")
            self.assertEqual(pass_receipt["title_sync"]["missing_in"], [])

            # 3) Stale cover letter title -> FAIL (stale_or_missing_title)
            _write_minimal_docx(
                root / "cover.docx",
                ["Dear Editor,", f"Please consider \"{stale_title}\"."],
            )
            _write_sha256sums(root)
            stale_receipt = audit_bundle(
                BundleConfig(
                    bundle_root=root,
                    main_docx="main.docx",
                    si_docx="si.docx",
                    cover_docx="cover.docx",
                    title_sync_docs=("GUIDE.md",),
                    check_title_sync=True,
                    checksum_manifest="SHA256SUMS",
                )
            )
            self.assertEqual(stale_receipt["gates"]["title_sync"]["status"], "FAIL")
            self.assertIn("cover.docx", stale_receipt["title_sync"]["missing_in"])
            self.assertIn(
                "stale_or_missing_title",
                {f["code"] for f in stale_receipt["findings"] if f["gate"] == "title_sync"},
            )

            # 4) Escaping path blocked under path_safety; unsupported .pdf marks title_sync UNVERIFIED
            _write_minimal_docx(
                root / "cover.docx",
                ["Dear Editor,", f"Updated title: {title}"],
            )
            _write_sha256sums(root)
            unsafe_receipt = audit_bundle(
                BundleConfig(
                    bundle_root=root,
                    main_docx="main.docx",
                    cover_docx="../outside.docx",
                    title_sync_docs=("notes.pdf",),
                    checksum_manifest="SHA256SUMS",
                )
            )
            self.assertEqual(unsafe_receipt["gates"]["path_safety"]["status"], "FAIL")
            self.assertEqual(unsafe_receipt["gates"]["title_sync"]["status"], "UNVERIFIED")


if __name__ == "__main__":
    unittest.main()
