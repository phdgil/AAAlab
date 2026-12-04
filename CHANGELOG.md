# Changelog

## Unreleased

- Upgraded `research-manuscript-harness` structural auditors (`audit_submission_bundle.py`, `audit_docx.py`, plus new `audit_abbreviations.py` and `audit_bibliography_metadata.py`): prevented trailing tables/captions after `References` from polluting numeric bibliography parsing, fixed percent/decimal false positives in table/figure cross-references, added fail-closed journal-profile and optional deliverable flags (`--citation-style author-year|author-date|auto`, `--figure-placement legends-only`, `--si-tiff-policy embedded-only`, `--data-archive`, `--no-si-docx`, `--no-workbook`, `--no-tiff-dir`, `--no-toc`, `--require-lzw`, `--highlights-docx`/`--highlights-max-chars`), added full Author-Year/Harvard parenthetical & narrative citation pairing with Latin Extended diacritics, expanded `Fig.`/`Figure` caption and math-set `{...}` handling, added `MULTIPLE 2.0` spacing and Word `w:val="auto"` black color recognition, `--expect-font`, `--expect-justified-prose`, merged-cell empty-paragraph warnings, native Word comment (`word/comments.xml`), OOXML tracked-change (`w:ins`/`w:del`), workflow-jargon, and section word-count cap audits.
- Strengthened editorial and QA gates in `research-manuscript` / `research-manuscript-harness` with Journal Tier & Scope Realism Preflight, Literature Novelty Freshness Check, Co-Author Annotated Review Copy separation (`reviews/` vs clean upload bundle), One-Place Caveat Rule without self-defeating scope disclaimers, Sub-Regime Domain Interpretation Gate, Operational Application Workflow Gate, native print-scale / `-0` / superscript exponent checks, domain-agnostic Methods rules, and concise story-driven cover letter constraints (forbidding formatting/word-count compliance boasts and database dumps).
- Added an installable `ksc-auto-harness` for running jobs on the KISTI KSC supercomputers (Neuron, Hangang) from a Windows PC with WSL: one human OTP login reused for unattended work without handling a password or OTP, mandatory `sbatch` rules, dry-run submission, early-failure guards, a shared slot-job queue and failure triage.
- Bundled `qsar-evolve` to capture run feedback, validate reusable harness improvements and carry a recorded version into subsequent runs while preserving active research evidence.
- Added QSAR collection, curation, preprocessing, feature generation, training, evaluation, improvement and independent review skills, with 12 native agent roles and portable runtime tools.
- Added auditable source coverage, molecular identity and curation evidence, fold-local model search, sealed evaluation and release checks.
- Hardened interrupted training recovery: reconcile saved evidence before reuse, preserve failed attempts and reject duplicate search choices so trial counts and recorded costs remain accurate.
- Require Python 3.11+ in QSAR runtime preflight and report missing prerequisites with a nonzero exit status.

## 0.2.0 - 2026-09-26

- Added an installable OpenMRA harness for running supported RM workbooks through the tested Windows application and validating its native exports.
- Added input/report identity checks, preserved model warnings, isolated outputs, and recovery for interrupted batches.
- Added CLI discovery, installation and runtime checks, with automated provenance/resume tests in CI. OpenMRA and research datasets remain external.
