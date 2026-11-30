# AAAlab

<p align="center">
  <img src="assets/aaalab-logo.png" alt="AAAlab logo" width="220">
</p>

AAAlab stands for Autonomous AI Agent.

AAAlab is a collection of agent harnesses for scientific and engineering workflows.

Bundled harnesses are:

| Harness | Purpose | Install name |
|---|---|---|
| [autodock-vina-harness](harnesses/autodock-vina-harness/README.md) | Multi-agent AutoDock Vina / gnina docking execution, validation, reruns, troubleshooting, and QA | `autodock-vina-harness` |
| [qsar-autoresearch-harness](harnesses/qsar-autoresearch-harness/README.md) | End-to-end QSAR stage skills, independent review and bounded improvement | `qsar-autoresearch-harness` |
| [openmra-harness](harnesses/openmra-harness/README.md) | Auditable Windows GUI execution and read-only report validation for OpenMRA v0.2.0 RM-mode workbooks | `openmra-harness` |
| [research-manuscript-harness](harnesses/research-manuscript-harness/README.md) | Complete submission-bundle preparation: main text, concise SI, essential workbooks, discovery-first cover letters, TOC graphics, matched TIFFs, references, rendered proofs, and independent QA | `research-manuscript-harness` |
| [ksc-auto-harness](harnesses/ksc-auto-harness/README.md) | KISTI KSC supercomputer (Neuron / Hangang, Slurm) job workflow from a Windows PC with WSL: a human-only OTP login reused for unattended work, mandatory sbatch rules, dry-run submission, early-failure guards, and failure triage | `ksc-auto-harness` |

## Installation Model

AAAlab has two install layers:

- `npm install -g github:phdgil/AAAlab` installs the `aaalab` command-line manager.
- `aaalab install` installs the bundled harness skills into an agent runtime's skill directory.

The second step is explicit so a global npm install does not silently modify an agent home such as `~/.codex`, `~/.claude`, or another custom runtime directory. By default, `aaalab install` uses `AAALAB_AGENT_HOME`, then `CODEX_HOME`, then `~/.codex`. Use `--agent-home <path>` to install into a different runtime.

## Install All Harnesses

Recommended global install:

```bash
npm install -g github:phdgil/AAAlab
aaalab install
```

One-shot install without keeping a global `aaalab` command:

```bash
npx --yes github:phdgil/AAAlab install
```

Custom agent home:

```bash
aaalab install --agent-home "$HOME/.codex"
```

From a local clone:

PowerShell:

```powershell
.\install.ps1
```

macOS/Linux:

```bash
./install.sh
```

Restart your agent runtime after installation so its skill or harness registry reloads.

## Install One Harness

Recommended:

```bash
aaalab install autodock-vina-harness
aaalab install qsar-autoresearch-harness
aaalab install openmra-harness
aaalab install research-manuscript-harness
aaalab install korean-document-style-harness
aaalab install ksc-auto-harness
```

One-shot:

```bash
npx --yes github:phdgil/AAAlab install autodock-vina-harness
npx --yes github:phdgil/AAAlab install qsar-autoresearch-harness
npx --yes github:phdgil/AAAlab install openmra-harness
npx --yes github:phdgil/AAAlab install research-manuscript-harness
npx --yes github:phdgil/AAAlab install korean-document-style-harness
npx --yes github:phdgil/AAAlab install ksc-auto-harness
```

Custom agent home:

```bash
aaalab install autodock-vina-harness --agent-home "$HOME/.codex"
aaalab install qsar-autoresearch-harness --agent-home "$HOME/.codex"
aaalab install openmra-harness --agent-home "$HOME/.codex"
aaalab install research-manuscript-harness --agent-home "$HOME/.codex"
aaalab install korean-document-style-harness --agent-home "$HOME/.codex"
aaalab install ksc-auto-harness --agent-home "$HOME/.codex"
```

From a local clone:

PowerShell:

```powershell
.\install.ps1 -Harness autodock-vina-harness
.\install.ps1 -Harness qsar-autoresearch-harness
.\install.ps1 -Harness openmra-harness
.\install.ps1 -Harness research-manuscript-harness
.\install.ps1 -Harness korean-document-style-harness
.\install.ps1 -Harness ksc-auto-harness
```

macOS/Linux:

```bash
./install.sh autodock-vina-harness
./install.sh qsar-autoresearch-harness
./install.sh openmra-harness
./install.sh research-manuscript-harness
./install.sh korean-document-style-harness
./install.sh ksc-auto-harness
```

## Validate

Cross-platform npm validation:

```bash
aaalab validate
```

From a local clone:

```bash
npm test
```

## Repository Layout

```text
AAAlab/
  .github/
    workflows/
      validate.yml
  harnesses/
    autodock-vina-harness/
      skills/
        autodock-vina/
        autodock-vina-harness/
    qsar-autoresearch-harness/
      skills/
        qsar-autoresearch/
        qsar-autoresearch-harness/
        qsar-collect/
        qsar-curate/
        qsar-preprocess/
        qsar-features/
        qsar-train/
        qsar-evaluate/
        qsar-improve/
        qsar-review/
        qsar-evolve/
    openmra-harness/
      skills/
        openmra-harness/
    research-manuscript-harness/
      skills/
        research-manuscript/
        research-manuscript-harness/
    ksc-auto-harness/
      skills/
        ksc-auto/
```

Each harness directory is expected to be self-contained enough to install independently, while the repo root provides shared validation and install entry points.

## GitHub Actions

The validation workflow at [.github/workflows/validate.yml](.github/workflows/validate.yml) runs all harness validators on push and pull request.

## License

AAAlab is licensed under Apache-2.0. Individual harnesses may include their own license audits and third-party notices for external tools they reference.
