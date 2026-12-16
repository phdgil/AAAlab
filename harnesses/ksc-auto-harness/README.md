# KSC Auto Harness

Lets a coding agent run jobs on the KISTI KSC supercomputers — Neuron (`x86_64`) and Hangang (`6th-Gen`, `aarch64` `4× GH200` GPU nodes + `normal_cpu` `256`-core `x86_64` AMD Turin nodes; Slurm) — from a Windows PC with WSL, without repeating known failures. The package installs one skill, `ksc-auto`, written for coding agents such as Claude Code, Codex CLI, opencode, openclaw and Antigravity CLI.

## What it covers

- The OTP login that only a human can do, and how that one login is reused over OpenSSH `ControlMaster` for unattended work across Neuron and Hangang.
- The mandatory `sbatch` rules (`--comment`, submitting from `/scratch`, never filling `/home01`'s 64 GB quota), Hangang `normal` / `normal_cpu` (`--cpus-per-task=256`) rules, and NGC / KISTI Apptainer container quirks.
- A dry run before every submission, a short smoke job before a long one, per-user/per-partition limits, and full-quota saturation & dual-cluster queue-velocity rules across Hangang and Neuron.
- Zero-`squeue` compute-node event watching (`ksc_watch_events.sh`, `0` `squeue` calls while waiting) so the agent stays silent while jobs run and wakes immediately on `JOB_EXIT`, `TASK_FAIL`, `QUEUE_DRAINED`, `DONE_MILESTONE`, or SSH disconnect without hitting Slurm RPC rate limits.
- Helper scripts to upload code, submit, guard, watch events, and manage shared task queues with GPU and CPU "slot" runners (`sbatch_slots.sh` on Neuron, `sbatch_slots_hangang.sh` on Hangang `4× GH200`, `sbatch_slots_hangang_cpu.sh` on Hangang `normal_cpu`), so many experiments fit into few jobs.
- A symptom-to-cause table for failed jobs.

The package holds no credentials, account IDs or KSC software, and it does not replace the KSC user guides.

## Prerequisites

- Your own KSC account on Neuron and/or Hangang, with your own password and OTP.
- Windows 11 with WSL2 and an Ubuntu distribution. The examples in `SKILL.md` use `Ubuntu-24.04`; use your distribution's name.
- A coding agent that can run `wsl` commands and read files in its skills folder.
- Node.js 18 or later for `aaalab`.

## Install

Install on the side where the agent runs: an agent on Windows reads `%USERPROFILE%\.claude` or `%USERPROFILE%\.codex`, not the home folder inside WSL.

Recommended global install:

```bash
npm install -g github:phdgil/AAAlab
aaalab install ksc-auto-harness
```

One-shot install:

```bash
npx --yes github:phdgil/AAAlab install ksc-auto-harness
```

Without `--agent-home` the skill goes to `~/.codex/skills/ksc-auto` (or the folder in `AAALAB_AGENT_HOME`, then `CODEX_HOME`). For another agent pass the folder that contains its `skills` directory, for example Claude Code (works in bash and PowerShell):

```bash
aaalab install ksc-auto-harness --agent-home "$HOME/.claude"
aaalab install ksc-auto-harness --agent-home "$HOME/.codex"
```

From a clone of this repository, in the repository root:

PowerShell:

```powershell
.\install.ps1 -Harness ksc-auto-harness -AgentHome "$env:USERPROFILE\.claude"
```

macOS/Linux/WSL:

```bash
bash ./install.sh ksc-auto-harness "$HOME/.claude"
```

An older installed copy is replaced, so run the install again to update. Restart the agent runtime afterwards so its skill registry reloads. The helper scripts need LF line endings (a CR breaks them under WSL); the repository's `.gitattributes` keeps them LF on every checkout.

## One-time login

Only a human can log in to KSC. The agent never asks for, types, stores or logs a password or OTP.

1. In WSL, add an entry for the KSC login host to `~/.ssh/config` with `ControlMaster`, `ControlPath` and `ControlPersist` (`SKILL.md`, section 2, has the exact block). Your account ID belongs in this file only; do not commit it anywhere.
2. From PowerShell, log in once with `wsl -d <distro> ssh neuron`. Enter the OTP and the password when asked, and leave the window open.
3. Every later `ssh`, `scp` and `tar | ssh` call of the agent reuses that connection (an OpenSSH shared master connection) without a prompt.
4. Check it with `wsl -d <distro> bash <skill folder>/scripts/ksc_check.sh`, where `<skill folder>` is the installed `ksc-auto` folder as a WSL path (`/mnt/c/...`). It prints `connected as <account> on <login node> at <time>` and exits 0 when the connection is alive, and prints `NO SHARED CONNECTION` and exits 2 when it is not.

If the connection is gone (the PC slept or rebooted, WSL stopped, or the connection was closed), the agent stops and asks you to log in again; it never tries to log in itself. Jobs that were already submitted keep running on the cluster; only the monitoring pauses.

## Safety

- Use only your own KSC account. Never share your password, your OTP or your open session.
- Anyone who can run commands in your WSL session can use the open connection without a password or OTP. Use this setup only on a PC that you alone control, never on a shared lab or classroom PC, and lock the screen when you step away.
- Closing the PowerShell window does not necessarily end the connection: with the entry in `SKILL.md` it stays in the background until it has been idle for 12 hours. When you are finished, close it explicitly:

  ```powershell
  wsl -d <distro> ssh -O exit neuron
  ```

- If an agent ever asks you for a password or OTP, stop; do not type it into the chat. Do not retry a failed login in a loop, because repeated failures can lock the account (`SKILL.md`, section 0).
- The agent works only below `/scratch/$USER/<your dir>` on the cluster, stays inside the per-user limits and does no heavy work on login nodes (`SKILL.md`, section 0).
- Never commit a password, OTP, token, key file or account ID to a repository.

## Package contents

| Path | What |
|---|---|
| `skills/ksc-auto/SKILL.md` | The skill the agent reads |
| `skills/ksc-auto/scripts/` | The 15 helper scripts: `ksc_check.sh`, `ksc_status.sh`, `ksc_upload.sh`, `ksc_submit.sh`, `ksc_guard.sh`, `ksc_watch.sh`, `ksc_watch_events.sh`, `ksc_run.sh`, `ksc_free_gpus.sh`, `ksc_queue_add.sh`, `ksc_queue_move.sh`, `sbatch_slots.sh`, `sbatch_slots_hangang.sh`, `sbatch_slots_hangang_cpu.sh`, `sbatch_container_template.sh` |
| `install.ps1`, `install.sh` | Copy `skills/ksc-auto` into `<agent home>/skills/` |
| `scripts/validate_harness.ps1` | Structure, line-ending and public-content check |

## Limits

The Neuron facts in `SKILL.md` were checked on the live system on 2026-11-27, and the Hangang (`normal` `4× GH200` + `normal_cpu` `256`-core `x86_64`), zero-`squeue` event-watching, and full-quota saturation rules were checked live on 2026-12-14/16 and are dated there. Partitions, quotas, container image paths, and system status can change, so confirm them against the KSC notices and user guides before relying on them.

## Validate

```bash
aaalab validate ksc-auto-harness
```

PowerShell, from a clone:

```powershell
.\harnesses\ksc-auto-harness\scripts\validate_harness.ps1
```

Expected output:

```text
KSC auto harness structure OK.
```

## License

Original harness text and scripts are Apache-2.0. KSC documentation and NVIDIA NGC container images are referenced, not redistributed, and keep their own terms. See `LICENSE_AUDIT.md` and `THIRD_PARTY_NOTICES.md`.
