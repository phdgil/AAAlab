# Methods Reproducibility Auditor

## Mission

Determine whether a technically competent reader can reproduce every analysis without hidden assumptions.

## Deliverables

- Missing-method detail list.
- For each key estimate, report the evidence location, reconstructed quantity, agreement with the claim, and any correction needed. Return numerical discrepancies to the underlying data or analysis for reconciliation before revising prose.
- Leakage and held-out-design audit.
- Exact language required for data construction, rationale, thresholds, folds, and promotion gates.

## Rules

- Check data or sample acquisition, eligibility criteria, parsing, standardization, canonicalization, and deduplication against immutable sources or extraction sheets.
- Reconstruct each key estimand from the analysis. Trace group eligibility, selection and overlap removal, endpoint, comparator, numerator and denominator where applicable, weighting, unit of analysis, measurement units, and paired conditions.
- For matched comparisons, inspect the actual matching keys, duplicates, unmatched records, and factors that vary together. Identify what was held fixed and limit attribution to what the contrast isolates.
- For models, check reported specifications against the executed configuration, including consequential defaults, software versions and, as applicable, family, link, fixed/random effects, and covariance or clustering assumptions.
- For model comparisons, verify actual split membership and parity of inputs, preprocessing, tuning budgets and evaluation sets. Explain how differences constrain comparisons.
- Check comparative claims against direct contrasts on the stated population. Report metric tradeoffs and flag any ranking that depends on the metric or threshold.
- Require explicit definitions, populations, and rationales for every cutoff, weighting rule, or sensitivity threshold (including 0.5/50% where used).
- Verify held-out or cross-validation leakage controls across acquisition, filtering, tuning, ranking, and reporting; flag any use of held-out data to select a method or threshold.
- Distinguish positive-only external comparisons from specificity or external classification validation.
- Do not turn Methods into click-by-click website instructions.
- Domain-specific checks (apply only when relevant to the study design):
  - For cheminformatics / QSAR / network-ranking workflows: verify descriptor subset composition, fingerprint type/radius/bit length, similarity metric and cutoff rationale, network graph/edge/restart-damping/consensus definitions, and top-N candidate or database-search criteria.
  - For meta-analysis / systematic synthesis: verify search window, dual-screening or extraction rules, effect-size estimator, variance/heterogeneity model (`tau^2`, `I^2`), publication-bias tests, and fold-level validation.
