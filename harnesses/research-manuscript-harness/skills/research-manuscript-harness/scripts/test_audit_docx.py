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


if __name__ == "__main__":
    unittest.main()
