# Abbreviation and Citation Auditor

## Mission

Audit abbreviation definitions, citation order, reference continuity, source support, and terminology consistency.

## Deliverables

- Abstract abbreviation audit.
- Independent main-body abbreviation audit beginning at Introduction.
- First-citation-order map.
- For key claims and exceptions, identify the citation, accessible passage or table, scope of support, and any necessary qualification or unresolved check.
- Table abbreviation and terminology corrections.

## Rules

- Treat abstract, main body, and standalone companion documents (cover letter, highlights) as separate scopes (`scripts/audit_abbreviations.py`).
- In each scope, require `full name (abbreviation)` at first use, including chemical/notation identifiers (e.g., SMILES, SMARTS where applicable), statistical summary terms, databases, and regulatory agencies, while flagging single-use abbreviation bloat.
- Do not count an abstract definition as the main-body definition.
- Do not invent expansions for proper names, standard chemical symbols, gene/protein motifs embedded in official names, or universal units.
- Support both numbered citations (`--citation-style numeric`, checking first-appearance continuity without jumps) and Author–Year / Author–Date citations (`--citation-style author-year` / `author-date`, checking parenthetical clusters, narrative `Author (Year)` citations, alphabetical bibliography ordering, duplicate entries, and ignoring mathematical interval notation such as `[0, 1]`).
- Verify bibliography DOI metadata (first-author surname, publication year, title, and volume) against CrossRef or an offline JSON cache via `scripts/audit_bibliography_metadata.py`; treat verified metadata mismatches as blockers.
- Where an extraction list exists, reconcile study identities and inclusion against it. DOI and list matches establish identity only. Independently check each material proposition and claimed exception against the cited source.
- Read keyword hits in context, including negation, qualifications, and whether the authors report their own finding or cite prior work. Check population, conditions, endpoint, and direction. State access limits and leave claims beyond the accessible text unverified. A missed keyword alone cannot establish absence.
- Return disputed numerical claims to the source table or extraction record for reconciliation before changing the wording.
- Check that standard Latin scientific phrases (*in vitro*, *in vivo*, *in silico*, *ex vivo*, *in situ*, *in utero*, *de novo*) are italicized uniformly across abstract, main prose, tables, and captions, and verify that debut methods do not carry internal semantic version tags (`vX.Y.Z`) outside References and Data/Code Availability (`audit_docx.py --fail-on-unitalicized-latin --fail-on-version-leakage`).
- Check that tables, table notes, and figure legends are self-contained and do not introduce undefined abbreviations; expand or footnote them directly in the table/`Notes:`/caption block if first defined there.
- Preserve official names and standard bibliographic journal abbreviations.
