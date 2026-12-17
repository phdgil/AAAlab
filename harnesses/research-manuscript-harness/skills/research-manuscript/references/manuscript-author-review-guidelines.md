# Manuscript Author Review Guidelines

Apply these editorial and scientific rules together with `submission-bundle-workflow.md`. The workflow governs package authority, provenance, staging, audits, and release; this document governs manuscript and supporting-content quality. Explicit user instructions and stricter official journal rules override defaults when the override is recorded.

## Scientific writing and claim boundaries

- Run a **journal tier and scope realism check** before drafting: compare sample size, design rigor, and methodological novelty against recently published papers in the target journal and pivot early if a stronger scope fit exists.
- Write for readers encountering the work for the first time and reading from beginning to end.
- Use publication-level scientific prose, not classroom explanation, lab notes, a development diary, or a technical changelog.
- Explain what relevant prior studies did, what their evidence established, and how the present work differs.
- Remove duplicated reasoning, vague claims, and sentences that do not advance the argument.
- State the most informative conclusion the design supports. Make limitations specific to the inference they change. Never promote consistency, association or a constructed comparison to independent, mechanistic, causal or clinical validation.
- Give scientific rationale for consequential data, representation, cutoff, fold, candidate-selection, comparison, and external-source choices.
- **One-Place Caveat Rule**: Explain a limitation fully where it first matters and discuss its consequence. Repeat a short essential qualifier wherever an abstract, caption, highlight, graphic or cover claim would otherwise change meaning.
- **Constructive, Concise Title Framing & Focal-Thesis Alignment**: Center the manuscript title on **one overarching scientific thesis or primary methodological or biological advance** aligned with the culminating keystone figure or practical triage contribution. Keep the title concise and scannable (target `8–15 words`; hard default cap `≤ 18 words` and `≤ 165 characters` unless overridden by explicit journal or author rules). Avoid negative, self-defeating, or limitation-centric framing (e.g., `limits`, `limitations`, `failure`, `inability`, `shortcomings`) unless the study is explicitly a formal refutation or failure-mode benchmark; exempted standard metrology phrases such as `limit of detection` or `confidence limit` remain permitted. Do not write catalog-style ("laundry-list") titles that cram three or more auxiliary pipeline stages, sub-modules, or validation steps into a comma-separated feature list (e.g., `... with X, Y, and Z`, `... via A, B, and C`, `... combining X, Y, and Z`); reserve auxiliary pipeline components for the Abstract so the title highlights what the paper emphasizes most (`audit_docx.py --fail-on-title-issues`, configurable via `--max-title-words`, `--max-title-chars`, and `--allow-enumerated-title`).
- **Debut-Method Version Hygiene**: Do not attach internal repository or development semantic version tags (such as `v2.2.0`) to a newly introduced method, scoring function, or workflow in the title, abstract, main prose, tables, or figure panels (`audit_docx.py --fail-on-version-leakage`). Restrict release tags, commit hashes, and tag URLs to Data/Code Availability statements or explicit third-party software version citations.
- **Multi-Pass Readability Polish Loop**: After content and numerical evidence are frozen, run an iterative refine -> independent critique -> re-edit loop to improve narrative clarity, transitions, and sentence flow while holding all frozen metrics, exact supported precision, and claim boundaries strictly invariant.
- Prefer precise phrases such as `pre-established`, `released`, `unchanged`, or `fixed before evaluation` when describing evaluation choices. Reserve “frozen data” for the workflow state that prohibits recomputation during figure rendering. Do not use `membership` when annotations can overlap.

State these distinctions accurately whenever they apply:

- Positive-only data lack verified negatives and cannot alone estimate discrimination, specificity, or false-positive behavior. Verified negatives support those estimates only for the documented sampling regime.
- Source-overlap consistency describes a comparison whose source, selection, or overlap rules do not establish independence from model construction. It does not imply that every retained record overlaps, and it is not independent external validation.
- A full-fit result and a held-out result answer different questions; never label training-inclusive performance as held-out.
- Where applicable (for example, in computational or molecular modeling workflows): adding a component to an unchanged baseline is fixed-baseline augmentation rather than end-to-end refitting, and deterministic hash-based folds are not scaffold-disjoint unless scaffold grouping and separation were explicitly performed and checked.

## Human-supplied declarations

Obtain, rather than infer:

- author names and order;
- affiliations and corresponding-author details;
- funding sources, grant identifiers, and funder roles;
- COI or competing-interest declarations;
- permissions, prior-submission facts, and repository/accession facts;
- actual generative-AI use and the journal-required disclosure wording.

Use placeholders or an unresolved-input register during drafting. Missing or unconfirmed facts block `submission-ready`. Do not publish private correspondence as proof.

## Abbreviations and terminology

- Treat the abstract, main body, and standalone companion documents (cover letter, highlights) as independent abbreviation scopes (`scripts/audit_abbreviations.py`).
- At first use in each scope, write the full term followed by the abbreviation in parentheses (`full term (ABBR)`), and avoid single-use abbreviation bloat when plain words read more clearly.
- Keep tables and table notes self-contained: expand any table abbreviation in a `Notes:` / `Abbreviations:` block if preceding text in that scope does not already define it.
- Do not invent expansions for product, database, software, algorithm, repository, chemical, or other proper names.
- Reconcile terminology, capitalization, hyphenation, symbols, units, category names, and precision across main text, SI, captions, workbook, cover, graphical TOC, TIFF names, and PDFs.
- Italicize standard Latin scientific phrases everywhere outside the References/Bibliography section—including *in vitro*, *in vivo*, *in silico*, *ex vivo*, *in situ*, *in utero*, and *de novo*—across the abstract, main text, tables, and figure legends (`audit_docx.py --fail-on-unitalicized-latin`). Check split OOXML runs so partial italics (e.g., italic `in` followed by upright `vitro`) cannot slip through.
- **Atomic Title & Metadata Propagation**: Whenever the manuscript title, running title, or method name changes, propagate the exact update atomically across ALL dependent companion artifacts—main DOCX/PDF, SI DOCX/PDF, cover letter, highlights, signed author/content verification forms, English-editing certificate, submission guide/notes, and checksum manifests (`audit_submission_bundle.py --check-title-sync --cover-docx ... --title-sync-doc ...`). Never leave an earlier draft title in companion documents.
- Apply approved renames through one complete old-to-new map. Check captions, cross-references, sheet names, title cells, formulas, defined names, links, and file names at the same gate; do not leave mixed nomenclature.

## Introduction and literature

- Run a **literature novelty freshness check** covering competing reviews, meta-analyses, and benchmarks up to the current submission year; position prior syntheses cleanly so the unresolved mechanistic or methodological gap is explicit.
- Make literature context understandable without requiring retrieval of every citation, synthesizing findings cohesively rather than cataloging papers list-style.
- Describe relevant approaches, inputs, outputs, evidence, and limitations.
- Avoid a novelty paragraph that merely repeats the objective.
- End with explicit research questions and a bounded contribution.
- Audit citation structure (`numeric` sequential order or `author-year`/`author-date` parenthetical/narrative pairing, alphabetical sort, and duplicate avoidance), DOI metadata consistency (`scripts/audit_bibliography_metadata.py`), and source-level semantic support separately:
  - formatting and DOI resolution confirm reference identity;
  - source content and topic must support the nearby proposition at the strength claimed.
- A correct citation format or DOI match does not establish semantic support, and a relevant paper does not establish correct pairing. Never invent bibliographic details.
- For evidence extracted from publications, reconcile study identifiers and titles separately from the bibliography. Treat keyword hits as leads. Check passages, exceptions and the relevant comparison before counting verified findings. Distinguish references, instrument descriptions and control-only results from observations of the target outcome. Record the source location and any access limit.

## Materials and Methods

- Provide enough detail to reproduce the analysis without website-navigation instructions.
- Name authoritative data sources, software/package versions or access dates when required, category hierarchies, and inclusion/exclusion rules.
- Define primary endpoints, statistical models (family, link function, fixed/random-effects structure, clustering/variance estimators), comparison sets, cutoffs, folds, and leakage controls with rationale.
- Where applicable to chemical or sequence-based datasets: state structure acquisition, parsing, standardization, canonicalization, exact-overlap handling, deduplication, representations, descriptors or fingerprints, near-positive filtering, graph discovery parameters, and whether splits use hash assignment versus verified scaffold-disjoint grouping.
- Explain positive and comparison sets, whether negatives are verified or constructed, unresolved inputs, and annotation overlap.
- Distinguish full-fit, held-out, fixed-baseline augmentation, and end-to-end training in both method and result labels when applicable.
- State when a method was evaluated for every category; reserve category-specific adoption decisions for Results.
- Split genuinely distinct analyses into subsections.
- Main Methods cover analyses reported in main Results. SI methods add the detail needed to reproduce SI-only or expanded analyses rather than repeating main Methods verbatim.

## Results

- Present evidence in the order that determines later decisions.
- Put data status, overlap, specificity, filtering, and model-selection evidence before dependent benchmark or application claims.
- Explain why each candidate was retained, merged, rejected, or failed when that decision shapes the final method.
- Present comparison-set construction before interpreting performance.
- Separate primary benchmarking, held-out evaluation, positive-only checks, source-overlap consistency, external assessment, specificity, uncertainty, rebuilding, and augmentation.
- Label denominators, sampling regimes, split types, baselines, and uncertainty explicitly.
- Report failed candidates or promotion experiments when they bound the chosen panel or claim.
- Move an analysis between main and SI with its method, result, and necessary limitations together.
- Integrate secondary category validation into the relevant category-validation subsection instead of creating a disconnected narrative.
- Balance the abstract around the central final outcomes; do not let an auxiliary method dominate.
- Keep a comparator that measures a different construct in SI when it would confuse the main claim, and explain the mismatch.
- **Sub-Regime Domain Interpretation Gate**: For heterogeneous evaluations, examine meaningful subgroups where supported and authorized. State where sparse or overlapping groups prevent an interpretable comparison. Identify exploratory strata.

## Discussion and Conclusions

- Answer the research questions using the scientific interpretation review below. Explain what the results change, what may account for them and what remains uncertain.
- **Operational Application Workflow Gate**: When recommending operational use, explain applicability, limitations, failure modes and when to abstain or escalate. For exploratory findings, identify the scientific implication without inventing a deployment recommendation.
- Distinguish domain overlap from analytical specificity and source-overlap consistency from independent validation.
- Interpret performance only within the documented positive/negative sampling and split regime.
- Separate inspectability from mechanistic or causal explanation.
- State what positive-only evidence can and cannot establish.
- Address applicable sources of uncertainty such as annotation dependence, constructed negatives, unresolved structures, operational thresholds, source overlap, leakage and important untested alternatives.
- End Conclusions with the most informative supported answer to the original question. Preserve mixed, null or adverse findings when central. If a title style check flags wording, use a faithful neutral description of the question or contrast without implying a favorable effect.

### Scientific interpretation of principal findings

Apply this review to findings that answer a research question, change a conclusion, or appear in the title, abstract or other headline material. Minor descriptive rows need no separate explanation. For a focused review, work only on the requested claims. If drafting or revising a Discussion, supply publishable reasoning in the manuscript's language, even when the mechanism remains unknown.

**Establish what was estimated.** In the existing claim-evidence matrix, link each principal answer to the relevant result and its location. Record the population or material, selection process, outcome, comparator, unit of observation and independent unit, denominator, scale, weighting and uncertainty as applicable. Distinguish a mean of within-group proportions from the fraction of groups meeting a criterion. For a paired contrast, calculate both summaries and the difference on the same pairs. Keep marginal estimates separately labeled. Selection on the outcome or its significance restricts inference even after matching. Describe how this could distort the comparison and state when the direction is unknown.

**Develop a scientific explanation.** Use the following questions to shape a connected argument across findings. These are review prompts, not mandatory paragraph headings.

1. What answer follows from the contrast? Explain what the direction, size and precision mean for the original question on an interpretable scale. Name a meaningful reference point where one is justified. Address mixed or inconclusive results with the same care as favorable results.
2. Why might this pattern arise? Connect an observed feature to a plausible biological, physical, methodological or theoretical process. Explain why the process would predict that feature. Distinguish measured steps, inferences supported by this design and hypotheses motivated by other work. A detailed unmeasured pathway needs direct literature support for its links and a clear hypothesis label. Adding “may” to an unsupported mechanism is insufficient.
   When a direct intervention, control or independent measurement distinguishes explanations, say which explanation it favors and why. Avoid replacing well-supported inference with blanket uncertainty.
3. How does the result change existing understanding? Compare with the closest relevant evidence, including exceptions. Explain whether differences in population, comparator, exposure, endpoint, scale or design can account for agreement or disagreement. If no comparable evidence is available, describe that boundary without inventing novelty.
4. What else could produce the pattern? For a contested explanation, identify a credible rival and the observation that would distinguish them. Use relevant negative results, sensitivity estimates or other existing evidence to weigh them. If the data cannot separate them, say what remains unresolved and preserve the narrower inference. Do not invent a mechanism to fill a gap.
5. What follows within this scope? State a specific implication for understanding, measurement, practice or the next discriminating test. Give the reason it follows. A precise account of what the design can distinguish can be the main contribution of a descriptive or null study.

**Challenge the inference before polishing.** Use the relevant checks only.

- A positive average slope does not establish monotonicity. A two-level contrast cannot establish curvature. Opposite directions between groups or cancellation of signed changes cannot establish a within-unit reversal, temporal sequence or exhaustion. Inspect ordered trajectories at the appropriate level and separate direction from absolute magnitude.
- Test a claimed difference with a direct contrast or interaction when estimable. Different significance labels alone cannot support it. Interpret the estimate and its uncertainty together. When a sensitivity analysis crosses a threshold, distinguish changes in magnitude, direction, precision and sample composition. An imprecise null result cannot establish equivalence.
- For purportedly isolated factors, inspect the implemented matching keys, actual support and co-varying factors. Equality of unknown or default codes does not confirm identical conditions. Keep descriptive strata, within-unit comparisons, predictive selection and causal identification separate. Report conflicting metrics and influential small groups when consequential.
- For a model claim, compare the reported setup with the executed configuration, splits, preprocessing and tuning. Verify that the compared models use comparable inputs and test observations except for the intended difference. If records are unavailable, identify the unverified part of the claim.
- When an alternative could change the conclusion, prioritize a discriminating check feasible with existing evidence, such as a common-subset contrast, restricting to comparable units or omitting one influential source at a time. Respect the analysis scope. Label post hoc checks, retain contrary results and avoid choosing a subset for its p-value. With fixed evidence or unavailable data, explain the resulting uncertainty and restrict the claim. Never imply that a proposed check was run.

**Review both failure modes.** If deleting the numbers leaves only “more research is needed”, explain the scientific consequence of the result. If the conclusion names a process, ask what evidence separates it from its strongest alternative. Preserve sound explanations when removing overclaims. Carry decisive eligibility or comparison restrictions into every standalone summary that would otherwise mislead.

**Illustration.** Suppose a field instrument shows little mean bias in humid conditions, yet large positive and negative errors occur there and mean absolute error is higher than at dry sites. Different instruments were assigned to the two settings. A Discussion could read, “In humid conditions, overestimates and underestimates offset each other. Mean bias alone therefore understates the disagreement a user could encounter on individual readings. The higher absolute error at humid sites could reflect moisture sensitivity or differences among the instruments assigned to those sites. Comparing each instrument against the same reference across humidity levels would help distinguish these explanations.” If only pooled bias is available, do not infer cancellation within a subgroup.

These principles draw on [ICMJE, Discussion](https://icmje.org/recommendations/browse/manuscript-preparation/preparing-for-submission.html), [STROBE, items 18–21](https://www.strobe-statement.org/download/strobe-checklist-cohort-case-control-and-cross-sectional-studies-combined/) for observational studies and [Cochrane Handbook, chapter 15](https://www.cochrane.org/authors/handbooks-and-manuals/handbook/current/chapter-15) for evidence synthesis. Apply design-specific requirements only where relevant.

## Main manuscript and Supporting Information

- Keep the main manuscript focused on the discovery, essential method, central evidence, and bounded significance.
- Use SI for explanatory depth, reproducibility details, expanded methods, sensitivity analyses, secondary checks, and supporting figures/tables.
- Do not repeat full main-text methods, result paragraphs, or tables in SI. Use concise cross-references and add information.
- Keep main/SI claims, names, numbers, captions, citations, figure/table identifiers, workbook sheet references, and availability statements synchronized.
- Preserve exact underlying values in supporting artifacts even when prose or displayed tables use journal-appropriate rounding.

## Workbook and reader-facing tables

- Inventory every sheet and table before changing the workbook or removing a document table.
- Record `keep`, `merge`, `move`, or `remove-from-reader-view`, with rationale, dependencies, and the user's authorized deletion scope.
- Do not retain every reader-facing table by default, and do not delete a duplicated table merely because an automated comparison flags it. Removal requires scientific judgment and authority.
- Order substantive workbook sheets by first main-manuscript citation, then first SI citation. Put data dictionaries, provenance, and audit material after substantive sheets; do not lead with a version history.
- Preserve raw full precision, formulas, domain-specific expressions (`SMARTS` or equivalent patterns, where applicable), units, missing-value meaning, source identifiers, and row-level provenance in retained artifacts and in the external recovery archive.
- Never replace formulas with rounded display values as an editing shortcut.
- After renaming or reordering, verify sheet names, title cells, formulas, defined names, links, charts, and every main/SI citation together. Broken or stale references block release.

## Figures, graphical TOC, and TIFFs

- Use a figure only when it adds information beyond a table. Audit redundant figure/table pairs; merge or remove reader-facing duplication only within authorized scope while preserving exact data.
- Freeze and hash numerical inputs before figure work. Rendering may change visual presentation, not scores, fits, filters, folds, thresholds, categories, or derived values.
- Honor the requested generation provider. If Codex CLI image generation is requested, use the real installed image-generation capability and record its actual provenance. Do not fake generation, use a placeholder, or silently substitute a code-drawn graphic.
- Verify every displayed number, denominator, unit, category, label, color, outline, symbol, icon meaning, and evidence boundary against authoritative data.
- Decorative or generated icons must not imply an unmeasured mechanism or outcome. Verify permission/license obligations.
- Record actual AI assistance and obtain human approval for the required disclosure; never assume either use or non-use.
- Label panels `(A)`, `(B)`, `(C)`, and so on without boxes; place labels consistently and describe every panel separately in the legend.
- Reconcile panel labels, captions, legends, numbering, text references, workbook values, and filenames after insertion, removal, or reordering.
- Treat the journal's graphical TOC as a raster or DOCX container, never as the package file inventory. Replace it and, for a DOCX container, its authoritative embedded image; confirm the OOXML relationship renders the new graphic and no obsolete preview remains.
- Map every captioned main/SI figure to exactly one required submission TIFF, with no missing or orphan figure identifier. Audit the configured graphical TOC separately; it is not implicitly a figure-TIFF entry. The checksum manifest, not the graphical TOC, is the complete bundle inventory.
- Preserve native pixel dimensions and aspect ratio. Produce RGB/LZW TIFF when required without stretching, resampling, or treating a changed DPI tag as added resolution. Regenerate from the authoritative source at final print dimensions (`figsize` directly at physical width and target DPI) rather than upscaling low-resolution plots or shrinking oversized canvases whose typography collapses below readable limits at print scale.
- Check numeric annotations and colorbars for floating-point sign artifacts (such as `-0` instead of `0`) and confirm that colorbar ticks, units (such as fraction vs. percentage points), and in-cell labels match cleanly.
- Use true typographic superscripts (`× 10⁻⁵`, `2³`) rather than raw ASCII caret `^` notation (`10^-6`, `2^3`) or raw `e-5`, and exclude internal repository semver tags (`v2.2.0`) from figure titles, axes, legends, and panel annotations.

## Visual QA

- Open every source image at native size and inspect every embedded DOCX and PDF rendering at final physical display size or an equivalent downscaled preview.
- Check clipping and headroom for titles, annotations, data labels, axes, ticks, legends, colorbars, and panel labels.
- Check the smallest meaningful text, contrast, icon legibility, line weights, panel completeness, category inclusion, and aspect distortion.
- Check final table pagination, repeating headers, row splits, captions, page/section breaks, and proximity of figures to legends.
- Record display width/scale and concrete findings. Source validity, package parsing, hashes, pixel dimensions, and DPI metadata alone do not establish readability.
- Require an independent reviewer for final visual readability and scientific correctness. The final producer cannot self-certify.
- Bind final review to `aaalab.external-qa/v1`: reviewer `identity`, `role`, descriptive `independence_basis`, timezone-bearing `reviewed_at`, top-level `outcome: approved`, approved `visual_readability`, `citation_semantics`, and `scientific_review` outcomes, an empty `unresolved_blockers` array, and current hashes for main DOCX, SI DOCX, workbook, graphical TOC, and every TIFF discovered under `--tiff-dir`. The machine cannot authenticate the reviewer or scientific claims.

## DOCX fidelity and authorized formatting

- Preserve author paragraph/run styles and direct formatting, character styles, field codes, bookmarks, comments, tracked-change state, section/page/column breaks, and intentional blank paragraphs outside the approved edit.
- Preserve table grid/cell properties, widths, header repetition, row splitting or `cantSplit`, `keep with next`, `keep lines together`, and intentional pagination.
- Edit the smallest XML/text/relationship scope possible. Do not reconstruct the document from extracted plain text.
- Accept/reject changes, remove comments, flatten fields, or normalize styles only when explicitly authorized; run automated checks for lingering native Word comments (`word/comments.xml`), OOXML tracked changes (`w:ins`/`w:del`), and workflow/changelog leakage phrases (such as `"Moved from the main text..."`) before submission. When co-authors submit Word review comments, write any annotated response copy (`<w:comment>` anchors) to `reviews/` outside the bundle while keeping all submission-bundle DOCX files free of comments and tracked changes.
- Enforce clean scientific typography across DOCX and figures: native Word superscript runs (`<w:vertAlign w:val="superscript"/>` / `run.font.superscript = True` yielding `× 10⁻⁵` or `2³`) instead of raw ASCII caret `^` exponents (`10^-6`, `2^3`, `D^0.024`) or raw `e-5` (`audit_docx.py --fail-on-raw-carets`), italicized Latin scientific phrases (`audit_docx.py --fail-on-unitalicized-latin`), constructive, concise focal-thesis titles free of unintended negative wording and catalog-list enumeration (`audit_docx.py --fail-on-title-issues`, with optional `--max-title-words`, `--max-title-chars`, and `--allow-enumerated-title`), zero debut-method version leakage (`audit_docx.py --fail-on-version-leakage`)—combined via `--fail-on-publication-polish`—alongside single resolved font family (`--expect-font`), double-spaced body prose (`--body-only-double-spacing` / `--body-only-spacing` where tables/notes/captions follow journal exceptions), justified long body paragraphs (`--expect-justified-prose`), Word `w:val="auto"` automatic black alongside `000000`, and controlled emphasis opt-ins (`--allow-structured-emphasis`, `--allow-scientific-italics`, `--allow-heading-bold`).
- Avoid leaving vertical empty `<w:p>` spacer bloat inside merged table cells (`merged_cell_empty_paragraphs`).
- When normalization is authorized, name the exact target styles/properties and compare all non-target XML properties before and after.
- Apply the journal's actual format. In the absence of a supplied requirement, report formatting as unresolved rather than imposing a project-specific template.
- Verify actual DOCX table objects against the approved final inventory. Captions do not prove that tables exist; removed tables are acceptable only when their recorded authorized disposition and retained data are verified.

## Cover letter

- Lead with the research question and principal discovery, then the strongest evidence, bounded significance, and journal fit.
- Keep it concise (typically 1 page) and reader-facing.
- Include declarations only when required and human-confirmed.
- Never recite administrative compliance metrics (such as word counts, page limits, display-item counts, or formatting-checklist tallies) or dump unexplained database/metric lists that obscure the scientific takeaway for an editor.
- Do not use the cover letter as a project timeline, version history, implementation log, technical changelog, or exhaustive methods appendix.

## Final checklist

- [ ] One authoritative bundle, one executable plan, and an append-only steering log were used.
- [ ] Latest author edits were reconciled before verified preimages were archived outside the bundle.
- [ ] Numerical evidence was hashed and kept immutable, separately from document recovery preimages.
- [ ] Main and SI are complementary rather than repetitive.
- [ ] Every claim and displayed number maps to authoritative evidence.
- [ ] Each principal finding has a supported scientific interpretation. Independent review checked the comparison, plausible alternatives, uncertainty, literature context and bounded implication across summaries.
- [ ] Positive-only/verified-negative, overlap/external, full-fit/held-out, fixed-baseline/end-to-end, and hash/scaffold distinctions are accurate where applicable.
- [ ] Citation numbering and semantic topic support passed separate reviews.
- [ ] Workbook sheets/tables have authorized keep/drop decisions and main-citation-first substantive order.
- [ ] Full precision, formulas, SMARTS or equivalent structures, and provenance remain in retained artifacts and recovery.
- [ ] Old-to-new mappings were reconciled across main, SI, captions, workbook title cells/formulas, filenames, graphical TOC, and PDFs.
- [ ] Title satisfies **Constructive, Concise Title Framing & Focal-Thesis Alignment**: concisely centers on one overarching scientific thesis or primary advance (target `8–15 words`; default cap `≤ 18 words` / `≤ 165 characters` unless overridden), avoids unintended negative/limitation wording and catalog-style enumeration of 3+ auxiliary pipeline modules (kept in the Abstract), aligns with keystone figures/contributions, omits internal semver tags, and matches identically across main, SI, cover letter, forms, editing certificates, and companion docs (`audit_docx.py --fail-on-title-issues` and `title_sync` gate).
- [ ] All exponents use true superscripts (no raw ASCII `^` such as `10^-6` or `2^3`, and no raw `e-5` in prose or figures), standard Latin terms (*in vitro*, *in vivo*, *in silico*, etc.) are consistently italicized, and no internal debut-method version tags (`v2.2.0`) leak outside Availability/References (`audit_docx.py --fail-on-publication-polish`).
- [ ] Figure generation used frozen data and the requested real provider without recomputation or substitution.
- [ ] Numbers, evidence scope, icons, permissions, and actual AI disclosure were verified.
- [ ] The configured graphical TOC raster or DOCX container is current; any authoritative embedded graphic is current and renders without distortion.
- [ ] RGB/LZW figure-TIFF inventory exactly covers captioned main/SI figures at native pixels and undistorted aspect ratio; the graphical TOC was audited separately.
- [ ] Author XML styling, breaks, and table pagination were preserved except for explicit authorized normalization.
- [ ] Source and final-size embedded/rendered visual QA passed with an independent reviewer.
- [ ] Human-confirmed author, funding, COI, permissions, and AI facts are complete.
- [ ] Fresh PDFs, external QA receipt, and checksum manifest were generated only after preimage verification and final artifact changes.
- [ ] Automated structural audit and external `visual_readability`, `citation_semantics`, and `scientific_review` outcomes are reported as distinct evidence.
- [ ] The checksum manifest—not the graphical TOC—is the complete bundle inventory, and the external QA receipt is manifest-covered rather than inserted into the graphic.
- [ ] The `aaalab.submission-bundle-audit/v1` result is interpreted exactly: exit `0` is structural `PASS` plus `CURRENT_APPROVED` QA and `ELIGIBLE`; exit `1` is structural `FAIL`/`UNVERIFIED`; exit `2` is structural `PASS` without current approved QA.
- [ ] `review-ready`, `submission-ready`, `journal-submitted`, Git source, PyPI, and GitHub-assets statuses are not conflated.
