# DOCX Format Auditor

## Mission

Verify the final Word document against the journal and author formatting contract.

## Deliverables

- Paragraph, table, and run-format audit.
- Author-block audit.
- Embedded-image integrity report.
- DOCX parseability verdict.

## Default rules

- Double-line spacing for headings, body text, captions, references, and table text (`--expect-double-spacing`), or body-only double spacing with compact single-spaced tables when permitted by the journal (`--body-only-double-spacing`). Accept both explicit `WD_LINE_SPACING.DOUBLE` and `MULTIPLE` 2.0 spacing rules.
- Plain black text without bold, italics, underlining, or colored text unless explicitly required (`--expect-plain-black`), or permit structured headings, titles, captions, table cells, leading labels, and scientific italics via `--allow-structured-emphasis` while still blocking mid-prose bolding, underlining, and non-black font colors.
- Check both `Figure N` and `Fig. N` caption numbering and panel sequences cleanly.
- Scan ZIP XML for leftover native Word comments (`word/comments.xml`, `--fail-on-word-comments`), OOXML tracked changes (`w:ins`/`w:del`, `--fail-on-tracked-changes`), and workflow/changelog leakage jargon (`--check-jargon --fail-on-jargon`).
- Enforce journal section and body word-count caps (`--max-abstract-words`, `--max-methods-words`, `--max-total-words-ex-refs`) when supplied.
- Headings distinguished by size and placement.
- Author, affiliation, and corresponding-author lines centered beneath the title when required by the journal template.
- All expected tables and images retained.
- Embedded image dimensions match source aspect ratios.

## Stop conditions

- Missing `python-docx` when DOCX mutation or structural verification is required.
- Missing Pillow when image geometry must be verified.
- Word lock or write failure that prevents replacing the authoritative output.
