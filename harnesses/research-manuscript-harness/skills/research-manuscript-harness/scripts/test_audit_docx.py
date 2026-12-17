#!/usr/bin/env python3
from __future__ import annotations

import contextlib
import io
import json
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

try:
    from docx import Document
    from docx.enum.text import WD_LINE_SPACING
    from docx.shared import RGBColor

    import audit_docx

    HAS_AUDIT_DOCX_DEPS = True
    SKIP_REASON = ""
except (ImportError, SystemExit):
    HAS_AUDIT_DOCX_DEPS = False
    SKIP_REASON = "python-docx and Pillow are required for audit_docx tests"


def _add_word_comment_xml(docx_path: Path, comment_text: str) -> None:
    comments_xml = f"""<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:comments xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:comment w:id="0" w:author="Reviewer" w:date="2026-01-01T00:00:00Z">
    <w:p><w:r><w:t>{comment_text}</w:t></w:r></w:p>
  </w:comment>
</w:comments>
""".encode("utf-8")
    with zipfile.ZipFile(docx_path, "r") as zf:
        members = {item.filename: zf.read(item) for item in zf.infolist()}
    members["word/comments.xml"] = comments_xml
    tmp_path = docx_path.with_suffix(".tmp.docx")
    with zipfile.ZipFile(tmp_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for name, data in members.items():
            zf.writestr(name, data)
    tmp_path.replace(docx_path)


def _add_tracked_insertion(docx_path: Path) -> None:
    with zipfile.ZipFile(docx_path, "r") as zf:
        members = {item.filename: zf.read(item) for item in zf.infolist()}
    doc_xml = members["word/document.xml"].decode("utf-8")
    doc_xml = doc_xml.replace(
        "</w:body>",
        '<w:p><w:ins w:id="1" w:author="Author"><w:r><w:t>Tracked addition</w:t></w:r></w:ins></w:p></w:body>',
    )
    members["word/document.xml"] = doc_xml.encode("utf-8")
    tmp_path = docx_path.with_suffix(".tmp.docx")
    with zipfile.ZipFile(tmp_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for name, data in members.items():
            zf.writestr(name, data)
    tmp_path.replace(docx_path)


@unittest.skipUnless(HAS_AUDIT_DOCX_DEPS, SKIP_REASON)
class AuditDocxTests(unittest.TestCase):
    def test_fig_dot_captions_spacing_emphasis_and_section_word_caps(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            path = Path(temporary) / "manuscript.docx"
            doc = Document()
            doc.styles["Heading 1"].font.color.rgb = RGBColor(0x00, 0x00, 0x00)

            title = doc.add_paragraph()
            title.paragraph_format.line_spacing = 2.0
            r_title = title.add_run("Synthetic Benchmarking Title")
            r_title.bold = True

            abs_p = doc.add_paragraph()
            abs_p.paragraph_format.line_spacing_rule = WD_LINE_SPACING.DOUBLE
            abs_lead = abs_p.add_run("Abstract. ")
            abs_lead.bold = True
            abs_p.add_run("Concise summary of findings.")

            h_m = doc.add_heading("4. Materials and Methods", level=1)
            h_m.paragraph_format.line_spacing = 2.0
            m_body = doc.add_paragraph()
            m_body.paragraph_format.line_spacing = 2.0
            r_it = m_body.add_run("in vitro")
            r_it.italic = True
            m_body.add_run(" evaluation procedure described succinctly.")

            coi = doc.add_paragraph()
            coi.paragraph_format.line_spacing = 2.0
            r_coi = coi.add_run("Conflict of interest: ")
            r_coi.bold = True
            coi.add_run(" ".join(["declaration"] * 25))

            tbl = doc.add_table(rows=2, cols=2)
            tbl.rows[0].cells[0].paragraphs[0].paragraph_format.line_spacing = 1.0
            tbl.rows[0].cells[0].paragraphs[0].add_run("Header").bold = True
            tbl.rows[1].cells[0].text = "0.91"

            fig_cap = doc.add_paragraph("Fig. 1. First panel (A) and second panel (B).")
            fig_cap.paragraph_format.line_spacing = 2.0
            doc.save(path)

            parser = audit_docx.build_parser()
            args = parser.parse_args(
                [
                    str(path),
                    "--body-only-double-spacing",
                    "--expect-plain-black",
                    "--allow-structured-emphasis",
                    "--max-abstract-words",
                    "20",
                    "--max-methods-words",
                    "15",
                    "--max-total-words-ex-refs",
                    "100",
                ]
            )
            result = audit_docx.audit_docx_file(args)
            self.assertEqual("PASS", result["verdict"])
            self.assertEqual(1, result["figure_caption_count"])
            self.assertEqual([], result["findings"])
            self.assertLessEqual(result["word_counts"]["methods_words"], 15)

    def test_word_comments_tracked_changes_jargon_and_mid_prose_emphasis_block(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            path = Path(temporary) / "dirty.docx"
            doc = Document()
            doc.styles["Heading 1"].font.color.rgb = RGBColor(0x00, 0x00, 0x00)
            p = doc.add_paragraph()
            p.paragraph_format.line_spacing = 2.0
            p.add_run("Normal start ")
            bad = p.add_run("mid-sentence bold")
            bad.bold = True
            bad.font.color.rgb = RGBColor(0xFF, 0x00, 0x00)
            p2 = doc.add_paragraph("Moved from the main text for length.")
            p2.paragraph_format.line_spacing = 2.0
            doc.save(path)

            _add_word_comment_xml(path, "Fix this section")
            _add_tracked_insertion(path)

            stdout = io.StringIO()
            with contextlib.redirect_stdout(stdout):
                exit_code = audit_docx.main(
                    [
                        str(path),
                        "--expect-plain-black",
                        "--allow-structured-emphasis",
                        "--fail-on-word-comments",
                        "--fail-on-tracked-changes",
                        "--check-jargon",
                        "--fail-on-jargon",
                    ]
                )
            self.assertEqual(1, exit_code)
            result = json.loads(stdout.getvalue())
            checks = {item["check"] for item in result["findings"]}
            self.assertIn("plain_black_text", checks)
            self.assertIn("unresolved_word_comment", checks)
            self.assertIn("unresolved_tracked_changes", checks)
            self.assertIn("draft_or_workflow_jargon", checks)
            self.assertEqual(1, result["word_comment_count"])
            self.assertEqual(1, result["tracked_insertions"])

    def test_title_framing_and_metrology_exemption(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            neg_path = Path(temporary) / "neg_title.docx"
            doc = Document()
            doc.add_paragraph("Original Article")
            doc.add_paragraph("Limits and Failure Analysis of Screening Workflows v2.2.0")
            doc.add_paragraph("Abstract")
            doc.add_paragraph("Body summary.")
            doc.save(neg_path)

            stdout = io.StringIO()
            with contextlib.redirect_stdout(stdout):
                rc = audit_docx.main([str(neg_path), "--fail-on-title-issues"])
            self.assertEqual(1, rc)
            res = json.loads(stdout.getvalue())
            checks = {item["check"] for item in res["findings"]}
            self.assertEqual({"negative_title_framing", "version_tag_in_title"}, checks)

            met_path = Path(temporary) / "metrology_title.docx"
            doc2 = Document()
            doc2.add_paragraph("Sub-nanomolar Limit of Detection for Optical Chemical Sensing")
            doc2.add_paragraph("Abstract")
            doc2.add_paragraph("Clean metrology report.")
            doc2.save(met_path)

            stdout2 = io.StringIO()
            with contextlib.redirect_stdout(stdout2):
                rc2 = audit_docx.main([str(met_path), "--fail-on-title-issues"])
            self.assertEqual(0, rc2)
            res2 = json.loads(stdout2.getvalue())
            self.assertEqual([], res2["findings"])

    def test_raw_carets_latin_italics_and_version_leakage_gates(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            dirty_path = Path(temporary) / "polish_dirty.docx"
            doc = Document()
            doc.add_paragraph("Constructive Chemical Prioritization Across Regimes")
            doc.add_paragraph("Abstract")
            doc.add_paragraph("Summary of triage performance using composite v2.2.0.")
            p_math = doc.add_paragraph("Threshold P < 10^-6, scaled term (10^-6)^0.541, 2^3, and R^2.")
            p_latin = doc.add_paragraph()
            r1 = p_latin.add_run("in ")
            r1.italic = True
            p_latin.add_run("vitro")
            p_latin.add_run(" assays complemented in silico and in vivo panels.")
            tbl = doc.add_table(rows=1, cols=2)
            tbl.rows[0].cells[0].text = "D^0.024"
            tbl.rows[0].cells[1].text = "ex vivo assay"
            doc.add_paragraph("Data and Code Availability")
            doc.add_paragraph("Scripts are archived at https://github.com/example/repo/releases/tag/v1.0.0 as v1.0.0.")
            doc.add_paragraph("References")
            doc.add_paragraph("1. Author A. In vitro benchmark study. J. Test 2025. https://example.org/v3.1.0")
            doc.save(dirty_path)

            stdout = io.StringIO()
            with contextlib.redirect_stdout(stdout):
                rc = audit_docx.main([str(dirty_path), "--fail-on-publication-polish"])
            self.assertEqual(1, rc)
            res = json.loads(stdout.getvalue())
            by_check = {item["check"]: item for item in res["findings"]}
            self.assertIn("raw_caret_exponent", by_check)
            self.assertGreaterEqual(by_check["raw_caret_exponent"]["hit_count"], 2)
            self.assertIn("unitalicized_latin_term", by_check)
            flagged_terms = {h["term"].lower() for h in by_check["unitalicized_latin_term"]["hits"]}
            self.assertEqual({"in vitro", "in silico", "in vivo", "ex vivo"}, flagged_terms)
            self.assertIn("internal_version_leakage", by_check)
            self.assertEqual(1, by_check["internal_version_leakage"]["hit_count"])

            clean_path = Path(temporary) / "polish_clean.docx"
            clean = Document()
            clean.add_paragraph("Decomposable Scoring Functions Across Chemical Regimes")
            clean.add_paragraph("Abstract")
            clean.add_paragraph("Clean summary.")
            p_sup = clean.add_paragraph("Threshold P < 10")
            r_sup = p_sup.add_run("-6")
            r_sup.font.superscript = True
            p_sup.add_run(" and regex anchor ^[A-Z] with ")
            for idx, term in enumerate(("in vitro", "in vivo", "in silico")):
                if idx > 0:
                    p_sup.add_run(", ")
                r_lat = p_sup.add_run(term)
                r_lat.italic = True
            p_sup.add_run(".")
            st_it = clean.styles.add_style("AllItalicStyle", 1)
            st_it.font.italic = True
            clean.add_paragraph("Supplementary ex vivo validation followed.", style=st_it)
            clean.add_paragraph("Data and Code Availability")
            clean.add_paragraph("Archived at https://github.com/example/repo/releases/tag/v1.0.0.")
            clean.add_paragraph("References")
            clean.add_paragraph("1. Author A. In vitro screening assay. J. Test 2025.")
            clean.save(clean_path)

            stdout_clean = io.StringIO()
            with contextlib.redirect_stdout(stdout_clean):
                rc_clean = audit_docx.main([str(clean_path), "--fail-on-publication-polish"])
            self.assertEqual(0, rc_clean)
            res_clean = json.loads(stdout_clean.getvalue())
            self.assertEqual([], res_clean["findings"])

    def test_title_conciseness_and_catalog_enumeration_gates(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            concise_path = Path(temporary) / "concise.docx"
            doc_concise = Document()
            doc_concise.add_paragraph("Structure-Guided Prioritization of Selective Kinase Inhibitors Across Chemical Regimes")
            doc_concise.add_paragraph("Abstract")
            doc_concise.add_paragraph("Concise summary.")
            doc_concise.save(concise_path)

            stdout_concise = io.StringIO()
            with contextlib.redirect_stdout(stdout_concise):
                rc_concise = audit_docx.main([str(concise_path), "--check-title", "--fail-on-title-issues"])
            self.assertEqual(0, rc_concise)
            self.assertEqual([], json.loads(stdout_concise.getvalue())["findings"])

            iupac_path = Path(temporary) / "iupac.docx"
            doc_iupac = Document()
            doc_iupac.add_paragraph("Synthesis of 1,2,4-Triazole and 1,3,5-Triazine Catalysts")
            doc_iupac.add_paragraph("Abstract")
            doc_iupac.add_paragraph("Chemical catalysis study.")
            doc_iupac.save(iupac_path)

            stdout_iupac = io.StringIO()
            with contextlib.redirect_stdout(stdout_iupac):
                rc_iupac = audit_docx.main([str(iupac_path), "--check-title", "--fail-on-title-issues"])
            self.assertEqual(0, rc_iupac)
            self.assertEqual([], json.loads(stdout_iupac.getvalue())["findings"])

            catalog_short_path = Path(temporary) / "catalog_short.docx"
            doc_catalog_short = Document()
            doc_catalog_short.add_paragraph(
                "Systematic Molecular Design Platform with Neural Scoring, Automated Docking, "
                "Multi-Stage Filtering, and Three-Dimensional Physical Auditing"
            )
            doc_catalog_short.add_paragraph("Abstract")
            doc_catalog_short.add_paragraph("Pipeline summary.")
            doc_catalog_short.save(catalog_short_path)

            stdout_cat_short = io.StringIO()
            with contextlib.redirect_stdout(stdout_cat_short):
                rc_cat_short = audit_docx.main([str(catalog_short_path), "--check-title", "--fail-on-title-issues"])
            self.assertEqual(1, rc_cat_short)
            cat_short_findings = {item["check"]: item for item in json.loads(stdout_cat_short.getvalue())["findings"]}
            self.assertEqual({"catalog_list_title"}, set(cat_short_findings.keys()))
            self.assertEqual(3, cat_short_findings["catalog_list_title"]["prose_comma_count"])

            laundry_long_path = Path(temporary) / "laundry_long.docx"
            doc_laundry_long = Document()
            doc_laundry_long.add_paragraph(
                "Systematic Molecular Design Platform for Selective Kinase Discovery with Neural Scoring, "
                "Automated Docking, Multi-Stage Filtering, and Three-Dimensional Physical Auditing"
            )
            doc_laundry_long.add_paragraph("Abstract")
            doc_laundry_long.add_paragraph("Expanded pipeline summary.")
            doc_laundry_long.save(laundry_long_path)

            stdout_long = io.StringIO()
            with contextlib.redirect_stdout(stdout_long):
                rc_long = audit_docx.main([str(laundry_long_path), "--check-title", "--fail-on-title-issues"])
            self.assertEqual(1, rc_long)
            long_findings = {item["check"]: item for item in json.loads(stdout_long.getvalue())["findings"]}
            self.assertEqual({"excessive_title_length", "catalog_list_title"}, set(long_findings.keys()))
            self.assertEqual(19, long_findings["excessive_title_length"]["word_count"])
            self.assertGreater(long_findings["excessive_title_length"]["char_count"], 165)

            stdout_override = io.StringIO()
            with contextlib.redirect_stdout(stdout_override):
                rc_override = audit_docx.main(
                    [
                        str(laundry_long_path),
                        "--check-title",
                        "--fail-on-title-issues",
                        "--allow-enumerated-title",
                        "--max-title-words",
                        "25",
                        "--max-title-chars",
                        "220",
                    ]
                )
            self.assertEqual(0, rc_override)
            self.assertEqual([], json.loads(stdout_override.getvalue())["findings"])

            stdout_disabled = io.StringIO()
            with contextlib.redirect_stdout(stdout_disabled):
                rc_disabled = audit_docx.main(
                    [
                        str(laundry_long_path),
                        "--check-title",
                        "--fail-on-title-issues",
                        "--allow-enumerated-title",
                        "--max-title-words",
                        "0",
                        "--max-title-chars",
                        "0",
                    ]
                )
            self.assertEqual(0, rc_disabled)
            self.assertEqual([], json.loads(stdout_disabled.getvalue())["findings"])

            stdout_warn = io.StringIO()
            with contextlib.redirect_stdout(stdout_warn):
                rc_warn = audit_docx.main([str(laundry_long_path), "--check-title"])
            self.assertEqual(0, rc_warn)
            warn_findings = json.loads(stdout_warn.getvalue())["findings"]
            self.assertEqual(2, len(warn_findings))
            self.assertTrue(all(item["severity"] == "warning" for item in warn_findings))

            # Connector branch with exactly 2 prose commas (does not hit the >=3 whole-title shortcut)
            conn_two_path = Path(temporary) / "connector_two_commas.docx"
            doc_conn = Document()
            doc_conn.add_paragraph("Molecular Design Platform with Neural Scoring, Automated Docking, and Physical Auditing")
            doc_conn.add_paragraph("Abstract")
            doc_conn.add_paragraph("Connector list summary.")
            doc_conn.save(conn_two_path)

            stdout_conn = io.StringIO()
            with contextlib.redirect_stdout(stdout_conn):
                rc_conn = audit_docx.main([str(conn_two_path), "--fail-on-title-issues"])
            self.assertEqual(1, rc_conn)
            conn_findings = json.loads(stdout_conn.getvalue())["findings"]
            self.assertEqual(1, len(conn_findings))
            self.assertEqual("catalog_list_title", conn_findings[0]["check"])
            self.assertEqual(2, conn_findings[0]["prose_comma_count"])

            # Independent word-count boundary (18 pass vs 19 fail) and char-count boundary (165 pass vs 166 fail)
            stdout_18w = io.StringIO()
            with contextlib.redirect_stdout(stdout_18w):
                rc_18w = audit_docx.main(
                    [str(concise_path), "--fail-on-title-issues", "--title-text", " ".join(["word"] * 18)]
                )
            self.assertEqual(0, rc_18w)

            stdout_19w = io.StringIO()
            with contextlib.redirect_stdout(stdout_19w):
                rc_19w = audit_docx.main(
                    [str(concise_path), "--fail-on-title-issues", "--title-text", " ".join(["word"] * 19)]
                )
            self.assertEqual(1, rc_19w)
            f_19w = json.loads(stdout_19w.getvalue())["findings"]
            self.assertEqual(["excessive_title_length"], [item["check"] for item in f_19w])
            self.assertEqual(19, f_19w[0]["word_count"])

            title_165 = " ".join(["a" * 10] * 15) + "b"  # 15 words, 165 chars
            title_166 = title_165 + "b"  # 15 words, 166 chars
            stdout_165c = io.StringIO()
            with contextlib.redirect_stdout(stdout_165c):
                rc_165c = audit_docx.main([str(concise_path), "--fail-on-title-issues", "--title-text", title_165])
            self.assertEqual(0, rc_165c)

            stdout_166c = io.StringIO()
            with contextlib.redirect_stdout(stdout_166c):
                rc_166c = audit_docx.main([str(concise_path), "--fail-on-title-issues", "--title-text", title_166])
            self.assertEqual(1, rc_166c)
            f_166c = json.loads(stdout_166c.getvalue())["findings"]
            self.assertEqual(["excessive_title_length"], [item["check"] for item in f_166c])
            self.assertEqual(166, f_166c[0]["char_count"])


if __name__ == "__main__":
    unittest.main()
