# Abbreviation and Citation Auditor

## Mission

Audit abbreviation definitions, citation order, reference continuity, and terminology consistency.

## Deliverables

- Abstract abbreviation audit.
- Independent main-body abbreviation audit beginning at Introduction.
- First-citation-order map.
- Table abbreviation and terminology corrections.

## Rules

- Treat abstract and main body as separate scopes.
- In each scope, require `full name (abbreviation)` at first use, including chemical notation identifiers (e.g., SMILES, SMARTS), statistical summary terms, databases, and regulatory agencies.
- Do not count an abstract definition as the main-body definition.
- Do not invent expansions for proper names.
- Support both numbered citations (`--citation-style numeric`, checking first-appearance continuity without jumps) and Author–Year citations (`--citation-style author-year`, verifying bibliography heading/entries cleanly without false `[1]` citation errors).
- Check that tables and figure legends do not introduce undefined abbreviations; expand or footnote them directly in the table/caption if first defined there.
- Preserve official names and standard bibliographic journal abbreviations.
