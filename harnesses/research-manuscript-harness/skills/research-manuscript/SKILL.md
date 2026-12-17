---
name: research-manuscript
description: "Prepare or revise a research manuscript and its coordinated submission bundle: main text, Supporting Information, workbook, cover, graphical TOC, figure TIFFs, PDFs, references, provenance, and QA. Use directly for bounded work or as the protocol source for research-manuscript-harness."
---

# Research Manuscript Protocol

Use this protocol for manuscript creation, substantive revision, editorial QA, or a complete submission-ready package. It preserves scientific claim boundaries while coordinating every artifact that can become stale when the manuscript changes.

## Required references

Load both before editing:

1. `references/submission-bundle-workflow.md` — authoritative package, provenance, staging, audit, readiness, and publication workflow.
2. `references/manuscript-author-review-guidelines.md` — authoritative scientific-writing, SI, workbook, figure, reference, DOCX, cover, and visual-review rules.

Explicit user instructions and official target-journal requirements override defaults. Record the source and scope of every override in the single run plan.

## Operating contract

1. Maintain one authoritative bundle and one executable `run-plan.json`.
2. Reconcile the latest author edits and verify recoverable preimage copies outside the bundle before mutation.
3. Hash and preserve immutable numerical evidence separately from document recovery preimages.
4. Keep edits within the user's authorized scope. Recommend reader-facing table removal when justified, but do not delete it without authority; preserve exact data and provenance.
5. Update dependent main/SI/workbook/cover/graphical-TOC/figure-TIFF/PDF/reference artifacts together.
6. Use independent producer-reviewer gates. Machine checks cannot certify visual readability, citation meaning, or scientific correctness.
7. Never infer author, funding, COI, permissions, submission, or AI-use facts.
8. Never call partial or stale work submission-ready.

For a narrow request, execute only affected stages, but still establish authority, preimages, evidence, dependencies, and downstream invalidation. For a full multi-agent package, invoke the sibling `$research-manuscript-harness` skill and retain this document as the protocol source.

## Workflow

### 1. Discover authority and write the single plan

- Read the official journal instructions, perform a **journal tier and scope realism preflight** (benchmark sample size, study design, and recent competing papers in the target journal), and record user constraints.
- Inventory candidate main documents, SI, workbooks, figures, figure TIFFs, graphical-TOC assets, highlights, PDFs, reference sources, comments, and tracked changes; record optional bundle overrides (`--no-si-docx`, `--no-workbook`, `--no-tiff-dir`, `--no-toc`, `--data-archive`, `--highlights-docx`).
- Establish content authority; do not select by filename or timestamp alone.
- Reconcile the latest author edits or stop on an unresolved branch. Keep any co-author-annotated Word-comment copy in `reviews/` outside the upload bundle while keeping bundle DOCX files completely comment-free.
- Create verified byte-for-byte recovery preimages outside the candidate bundle.
- Freeze and hash the numerical evidence, formulas, scripts, domain-specific structures (`SMARTS` or equivalent pattern/code definitions, where applicable), and provenance needed to support the submission.
- Inventory every literal `{...}` instruction and embedded author comment. Map local and global effects; remove only when both are complete and removal is authorized.
- Write the one evidence-grounded plan before mutation. When the user steers, revise that plan and append the decision; do not create a duplicate plan.

### 2. Map evidence and coordinated dependencies

- Run a **literature novelty freshness check** covering recent reviews, meta-analyses, and benchmarks up to the current submission year so Introduction positions prior syntheses clearly.
- Map every numerical and scientific claim to immutable evidence.
- Apply [Scientific interpretation of principal findings](references/manuscript-author-review-guidelines.md#scientific-interpretation-of-principal-findings) to substantive writing and review. Connect each principal result to an answer, explanatory reasoning, literature, credible alternatives, uncertainty and an implication. Distinguish tested explanations from hypotheses.
- Audit and polish the manuscript title for constructive, concise focal-thesis framing (one overarching thesis or primary advance aligned with keystone figures; target `8–15 words`, default cap `≤ 18 words` / `≤ 165 characters`; no unintended negative/limitation wording and no catalog-style enumeration of 3+ auxiliary pipeline modules—keep secondary stages in the Abstract), ensure debut methods carry no internal semver tags (`vX.Y.Z`), convert raw caret exponents (`10^-6`, `2^3`) to native superscripts, italicize Latin scientific phrases (*in vitro*, *in vivo*, *in silico*, etc.), and run an iterative readability polish loop while keeping frozen metrics unchanged.
- Create simultaneous `old -> new` mappings across main/SI prose, fields, captions, cross-references, cover letter, verification forms, editing certificate, submission guide, workbook sheet names, title cells, formulas, defined names, links, graphical TOC, highlights, TIFF/PDF filenames, and checksum-manifest entries; verify cross-document title parity via `audit_submission_bundle.py --check-title-sync`.
- Distinguish positive-only from verified-negative evaluation, source-overlap consistency from independent external validation, full-fit from held-out results, and—where applicable in computational/molecular workflows—fixed-baseline augmentation from end-to-end training and hash folds from verified scaffold-disjoint folds.
- Treat source-overlap consistency as a comparison whose source, selection, or overlap rules do not establish independence from model construction; do not assert that every retained record overlaps.
- Invalidate every dependent artifact and gate when a source value, name, figure, table, or declaration changes.

### 3. Revise main manuscript and SI

Audit and revise in reading order:

- title and human-confirmed author block;
- abstract;
- Introduction;
- Materials and Methods;
- Results;
- Discussion;
- Conclusions;
- availability and SI statements;
- references.

For a Discussion revision, write the reasoning into the text. For review alone, identify missing reasoning and overreach separately and propose a concrete repair. Retain qualifiers that change the meaning of standalone claims. Do not fabricate a mechanism or force new experiments to make an informative descriptive result publishable.

Keep main text focused on the discovery, essential method, central evidence, and bounded significance. Make SI complementary: add reproducibility detail, expanded methods, secondary evidence, and supporting interpretation rather than repeating main-text prose or tables. Move a main/SI analysis with its method, result, limitation, and references together.

Preserve author-authored Word XML properties, run/paragraph styles, breaks, fields, comments, tracked-change state, and table pagination outside authorized changes. Apply style normalization only when its exact scope is approved and non-target properties are verified unchanged.

### 4. Audit workbook keep/drop decisions

- Inventory visible, hidden, and very-hidden sheets, reader-facing tables, formulas, named ranges, charts, links, title cells, and citations.
- Classify each as `keep`, `merge`, `move`, or `remove-from-reader-view`, with rationale, dependencies, and explicit authority.
- Order substantive sheets by first main-manuscript citation, then first SI citation; place dictionaries/provenance/audit material afterward.
- Preserve full-precision raw values, formulas, domain-specific structures (`SMARTS` or equivalent definitions, where applicable), units, identifiers, and row provenance in retained artifacts and the recovery archive.
- Reconcile sheet names, title cells, formulas, defined names, charts, and main/SI citations as one operation. Broken formulas or stale labels block release.

### 5. Run independent reference and terminology gates

Run citation structure, DOI metadata, scoped terminology, and semantic support as separate checks:

- citation pairing and consistency in `numeric` (first-citation numbering, continuity, cluster/range resolution) or `author-year`/`author-date` mode (parenthetical clusters, narrative citations, alphabetical sort, duplicate detection) via `scripts/audit_submission_bundle.py --citation-style`;
- bibliography DOI metadata consistency (first-author surname, year, title, volume) via `scripts/audit_bibliography_metadata.py`;
- independent abstract vs main-body vs standalone vs table-note abbreviation scopes and bloat (`scripts/audit_abbreviations.py`);
- independent reviewer verification of source-level topic and proposition support at the strength claimed.

A renumbered or metadata-matched bibliography is not a semantic citation review. Missing source support blocks readiness.

### 6. Generate figures only from fixed inputs

Hash the exact input data before rendering. Figure work may change presentation but never rescore, refit, resample, reassign folds, change thresholds, or recompute results. A numerical correction reopens evidence mapping and invalidates all downstream artifacts.

Honor the requested generator/provider. If the user requests Codex CLI image generation, use the installed real image-generation interface and record actual tool/provider provenance. If it is unavailable, block and report; never fake generation or silently substitute a code-drawn image.

Verify exact numbers, labels, units, categories, evidence scope, panel/caption consistency, icon meaning and permissions, and actual AI involvement. Human-approved disclosure wording is required when applicable.

### 7. Synchronize graphical-TOC and figure-TIFF deliverables

Treat the graphical TOC as a journal-facing raster or DOCX container, not as the bundle inventory. Replace the deliverable and, when it is a DOCX container, its authoritative embedded image. Inspect OOXML relationships and rendered output so an obsolete preview cannot survive.

Build an exact mapping from each captioned main/SI figure to the submitted figure-TIFF directory (unless `--no-tiff-dir` or `--si-tiff-policy embedded-only` applies). Require no missing or orphan TIFF identifier. Audit the graphical TOC separately as its configured raster or DOCX container (or declare optional with `--no-toc`); do not treat it as the checksum inventory or automatically add it to the captioned-figure TIFF mapping. Preserve native pixel dimensions and aspect ratio; produce RGB/LZW TIFF when required (`--require-lzw`) without stretching, resampling, or representing a changed DPI tag as new resolution. Regenerate from source when native pixels are inadequate, avoid internal repo version tags (`vX.Y.Z`) inside figure art, and render mathematical exponents with clean superscripts rather than raw `^` (`10^-6`) or `e-5` notation.

### 8. Verify source, embedded, and rendered artifacts

- Inspect each source visual at native size.
- Inspect each DOCX and PDF rendering at final physical display size or an equivalent downscaled preview.
- Check clipping, minimum readable text, contrast, icons, panel/category completeness, distortion, captions, page breaks, and table pagination.
- Cross-check every number against authoritative CSV/JSON/XLSX or equivalent evidence.
- Require an independent reviewer for visual readability, semantic citations, and scientific correctness.
- Record final approval as `aaalab.external-qa/v1` with non-empty reviewer `identity`, `role`, and `independence_basis`; timezone-bearing `reviewed_at`; top-level `outcome: approved`; approved `visual_readability`, `citation_semantics`, and `scientific_review` scope outcomes; an empty `unresolved_blockers` array; and current hashes for main DOCX, SI DOCX, workbook, configured graphical TOC, and every TIFF discovered under `--tiff-dir`.
- Render fresh PDFs only after editable artifacts are final; any later edit invalidates the derivative and its receipt.

### 9. Complete cover and human facts

Make the cover letter concise (typically 1 page) and discovery-first: research question, principal discovery, strongest evidence, bounded significance, and journal fit. Do not write a timeline, version history, implementation narrative, technical changelog, formatting/word-count compliance recitation, or unexplained database dump.

Obtain human approval for names/order, affiliations, corresponding author, funding, COI, permissions, prior/submission status, and actual AI use/disclosure. Do not infer declarations.

### 10. Finalize, audit, and publish with verified rollback

Follow the exact finalization sequence in `submission-bundle-workflow.md`:

1. verify external preimages and immutable evidence;
2. finalize all content, figure TIFFs, graphical TOC, and PDFs;
3. obtain hash-bound external visual, semantic-citation, and scientific QA;
4. include the external QA receipt as a regular bundle file, not as content in the graphical TOC;
5. write the exact-coverage checksum manifest last as the sole complete bundle inventory;
6. run `scripts/audit_submission_bundle.py` and store its JSON outside the bundle;
7. require exit `0`, `structural_machine_audit: PASS`, external-QA status `CURRENT_APPROVED`, `verdict: SUBMISSION_READY`, and `publication_eligibility: ELIGIBLE` as pre-promotion evidence; exit `1` means a structural gate failed or is unverified, and exit `2` means structural gates passed without current approved QA;
8. promote under exclusive access from same-filesystem staging: use a genuinely atomic directory operation only where supported, otherwise use a guarded recoverable transaction; report rather than delete user Office locks, preserve the prior verified bundle on any promotion or rollback failure, and withhold `submission-ready` until the completed destination is rechecked;
9. write the external publication receipt.

Treat `review-ready`, `submission-ready`, `journal-submitted`, Git source publication, PyPI release, and GitHub asset publication as separate evidence-backed statuses. The automated structural audit never proves readability or scientific correctness.

## Completion contract

Report:

- authoritative bundle and component paths using run-relative paths rather than workstation-specific paths;
- final artifact and checksum-manifest hashes;
- recovery-preimage and numerical-evidence manifest references;
- major main/SI/workbook/figure/graphical-TOC/reference changes;
- authorized removals and where their exact data remain recoverable;
- figure provider/provenance and actual AI-disclosure disposition;
- source/final-size visual, semantic-citation, scientific, DOCX, TIFF, PDF, and structural checks actually performed;
- current readiness/publication statuses with durable evidence;
- unresolved human facts, scientific limitations, and blockers.

Use the final receipt schema and example in `submission-bundle-workflow.md`. A structural pass without current independent QA is not submission-ready, and submission-ready is not journal-submitted.
