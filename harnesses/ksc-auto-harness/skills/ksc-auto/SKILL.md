---
name: ksc-auto
description: Use the KISTI KSC supercomputers (Neuron now, Hangang when it returns) from a Windows PC with WSL. Covers the OTP login that only a human can do, reusing that login for unattended work, the mandatory sbatch rules, the NGC container quirks, dry-run before submit, watching jobs, uploading code, and a symptom-to-cause table for failed jobs. Trigger on KSC, KISTI, Neuron, Hangang, Nurion, 슈퍼컴퓨터, sbatch, squeue, Slurm job submission or monitoring.
---

# ksc-auto: run jobs on KSC (Neuron / Hangang) without repeating past failures

Everything below was checked on the live system on 2026-11-27 unless it says "from the guide" or "unverified".

## 0. Hard rules

1. **Never ask for, type, store or log a password or OTP.** KSC login needs a 6-digit OTP plus a password, entered by the human. If there is no shared connection (section 2), stop and ask the human to log in; do not try.
2. **Store everything under `/scratch/$USER/` — NEVER in `$HOME` (`/home01/$USER`).** On Neuron, `/home01/$USER` (`$HOME`) has a tight hard quota of **64 GB / 100,000 files**, whereas `/scratch/$USER` provides **100 TB / 4,000,000 files** (check live usage with `lfs quota -u "$USER" -h /home01 /scratch`). Keep all project directories, datasets, checkpoints, logs, conda envs/pkgs, project-local wheels (`--target /scratch/$USER/<dir>/pylibs`), and host/container caches (`SINGULARITY_CACHEDIR`, `APPTAINER_CACHEDIR`, `XDG_CACHE_HOME`, `HF_HOME`, `TORCH_HOME`, `PIP_CACHE_DIR`, `MPLCONFIGDIR`, `WANDB_DIR`, `TMPDIR`) under `/scratch/$USER/`. Work only below `/scratch/$USER/<your dir>` on the cluster; do not touch other directories, other users' jobs, or old project folders.
3. Before every real submission run the dry run (section 5). Submit a short smoke job before any long job.
4. Stay inside the per-user limits (section 6). Within them, submitting several variants at once is fine and often best.
5. Do not run heavy work on login nodes (CPU limits apply). Use a job.
6. Wrong logins are punished: Hangang locks the account after 5 wrong passwords or OTPs (3 failures block for 10 minutes). Never retry a login in a loop.

## 0b. Working principles (the owner's standing instructions)

1. **Compute on the cluster, not on the PC.** Model training, hyperparameter tuning and RL runs belong on KSC (much faster). Tune each algorithm in parallel across partitions and nodes (section 12), not one after the other.
2. **Do not shrink an experiment design because it looks large.** If the cluster can queue it, queue it all; decide by what the scheduler accepts (limits in section 6), and order the task list by priority.
3. **Queue early, especially on weekends** (section 6), and keep adding follow-up work whenever results call for it: there is no submission deadline, jobs keep running after you stop.
4. **Check ONCE when queue status actually updates — NEVER run 30-minute regular check-ups (owner rule 2026-12-01/02/04).** Look at every job right after it starts (`PENDING -> RUNNING`, section 9 step 6) because an error shows within minutes. Otherwise do **NOT** wake the agent on a 30-minute regular check-up schedule or timer: run a **single blocking one-shot event watcher** over existing WSL OpenSSH ControlMaster sockets (`BatchMode=yes`, `ControlMaster=no`, explicit `HOST_DOWN` detection for every host, never detached into a fire-and-forget `systemd-run` unit that exits without waking the agent) so you stay silent while `squeue` is unchanged and check/act **once** when `squeue` updates.
5. **Be economical with the model's own tokens** (the next agent may have lower usage limits): let scripts do the watching and waiting, keep a log file of job ids and outcomes (`run_log.md`), read logs only when a guard line says something happened, and do not re-read large outputs.
6. **Keep the handoff files current** while working, not only at the end: the agent that takes over (another tool, another account) may start at any moment.

## 1. Which system to use (status 2026-11-27)

| System | Status | Scheduler |
|---|---|---|
| Nurion (5th) | **Shut down** (service ended 2026-10-31, all access blocked 2026-11-10 22:00). Do not use. | PBS |
| Neuron (5th) | **In service. Use this.** Login nodes `glogin01-03` (host `neuron.ksc.re.kr`). | Slurm |
| Hangang (6th, `hangang.ksc.re.kr`, `hangang-cpu.ksc.re.kr`, data server `hangang-dm.ksc.re.kr`) | Beta service ended (notice 2026-11-16). Site banner: "system maintenance 2026-11-23 10:00 to 2026-12-12 22:00" (systems not named). Port 22 open does not mean in service. Check the notices before use. | Slurm |

Notices: `https://www.ksc.re.kr/notice/gjsh/sstgjsh` (system), `/jggj` (scheduled maintenance), `/jagj` (outages), `/gjsh` (general). The site is JavaScript-rendered: a plain web fetch returns no links; use a real browser tool, open the list URL, click the title, read the text between the lines `제목` and `목록`.

Hangang guide (the user's chosen reference): `https://docs-ksc.gitbook.io/hangang-user-guide`. Neuron guide: `https://docs-ksc.gitbook.io/neuron-user-guide`.

## 2. One-time setup and how the unattended login works

The human logs in once with OTP. A background SSH "master" connection is then reused by every later `ssh`, `scp`, `tar | ssh` call with no prompt. This only works with OpenSSH on Linux, so use **WSL** (Windows OpenSSH has no ControlMaster).

`~/.ssh/config` inside WSL (Ubuntu), with the real account IDs in place of `<ID>`:

```
Host neuron
    HostName neuron.ksc.re.kr
    User <ID>
Host *
    ServerAliveInterval 60
    ControlMaster auto
    ControlPath ~/.ssh/cm/%r@%h
    ControlPersist 12h
```
`mkdir -p ~/.ssh/cm && chmod 700 ~/.ssh ~/.ssh/cm`. Keep one alias per account (e.g. `neuron-1/2/3`); the socket path contains the user name, so each account has its own master.

**Security: the open master connection is a login.** `ControlPersist 12h` keeps an authenticated session alive for up to 12 hours, and for as long as the human's ssh window stays open. Anyone who can run commands as your WSL user during that time can use the cluster as you, without a password or OTP. Use this setup only on a PC that you alone control, never on a shared lab or classroom PC; close the connection with `ssh -O exit neuron` when you are done (`ssh -O check neuron` shows whether one is open); never share an account: every person logs in with their own KSC account and OTP.

Human step (from PowerShell, keep that window open): `wsl -d Ubuntu-24.04 ssh neuron`, answer `Password(OTP)` then `Password`.

Agent step, always first: `bash scripts/ksc_check.sh`. Exit 0 = alive. Exit 2 = no master: stop, report, wait for the human. All helper scripts use `BatchMode=yes`, so without a master they fail at once instead of prompting, and they never send a password.

Run the helper scripts through WSL, e.g. from PowerShell:
`wsl -d Ubuntu-24.04 -- bash /mnt/c/<path>/ksc-auto/scripts/ksc_status.sh`.
Put anything with quotes into a script file; nested quoting between PowerShell, bash and ssh breaks.

The master dies if the PC sleeps/reboots or WSL stops (WSL here has systemd enabled). Long jobs keep running on the cluster regardless; only your monitoring stops.

## 3. Helper scripts (in `scripts/`, all LF, host from `$KSC_HOST`, default `neuron`)

| Script | Purpose |
|---|---|
| `ksc_check.sh` | Is the shared connection alive? |
| `ksc_status.sh [since]` | Queue, accounting since a date, scratch headroom |
| `ksc_upload.sh <local_dir> <remote_dir>` | tar over ssh to `/scratch/$USER/<remote_dir>`, normalises CRLF to LF on the remote copy |
| `ksc_submit.sh [--dry-run-only] <workdir> <sbatch args> <script>` | `sbatch --test-only`, then submit only if the dry run passed; creates `logs/` first |
| `ksc_watch.sh <jobid> <workdir> [max_polls] [interval_s]` | Waits for one job to leave the queue (checks every 30 min), then prints accounting and log tails. Exit 3 means the connection died |
| `ksc_run.sh <script.sh> [args]` | Run any local bash script on the login node |
| `ksc_guard.sh [--window 10] [--tasks [--workdir '/scratch/$USER/<project>']] <jobid>...` | **Early-failure guard**: waits for each job to start (pending is not an error), then requires it to survive 10 minutes. A job that leaves the queue inside the window is reported with its log tails (`FAILED early` or `ENDED EARLY (inspect)`). With `--tasks` it also reports slot-runner tasks that fail while the job keeps running; give the project directory as a FULL path (`--workdir '/scratch/$USER/<project>'`, in single quotes so that `$USER` is expanded on the cluster): a bare directory name makes the guard print `no answer from neuron (connection lost?)`, and the default `/scratch/$USER/project` only exists if your project has that name. One event per line, so run it in the background and stream the log (see section 9) |
| `ksc_queue_add.sh [--top\|--before REGEX] [--remove REGEX [--unstarted]] [--dry-run] <workdir> <queue file> <local lines file>` | Add task lines to a live slot-runner queue **atomically** (temp file + `mv`), CR stripped, duplicates skipped. `--remove REGEX --unstarted` drops only lines that have no done/failed/claim marker yet (replace a plan that results made obsolete without touching running or finished work); `--dry-run` shows what would change first. Never overwrite a queue file that running slot jobs read |
| `ksc_queue_move.sh [--dry-run] [--count N] [--before ANCHOR_REGEX] <workdir> <queue file> <REGEX>` | **Re-order the unstarted lines** of a live queue: the first N matching lines go to the top (or in front of the first line that matches ANCHOR_REGEX); their text is unchanged, the file is replaced atomically, running / done / failed lines never move (checked 2026-11-29: an order-preserving move left the queue byte-identical). Use it to put short tasks first when a slot job nears the end of its walltime, or the follow-up that a result called for first. A slot claims the first unstarted line within seconds of becoming free, so re-order before the slots free up and look at `results/.claims` (owner = job id) first |
| `ksc_free_gpus.sh` | Free GPUs and cores per node (read-only `scontrol`), run it with `ksc_run.sh`. Shows where a slot (1 GPU + 8 cores) could start right now; `sinfo` "mix" often means idle cores but no free GPU |
| `sbatch_slots.sh` | Slot runner v2 (section 12). Copy it into the project's `ksc/` directory |
| `sbatch_container_template.sh` | Starting point for a GPU job in the NGC container |

`ksc_upload.sh` honours `KSC_UPLOAD_EXCLUDE="./logs ./tasks/queue.txt"` (extra tar excludes); exclude live queue files and `logs/` when re-uploading a project that has jobs running.

Arguments are injected into the streamed script (`set -- ...`), not passed on the ssh command line, because `bash -l` runs site profiles that overwrite `$1 $2 ...`. Commands in a streamed script that might read stdin (`sbatch`, `python`, `ssh`) need `</dev/null`, otherwise they eat the rest of the script.

## 4. sbatch rules on Neuron (violations are rejected or fail in 0-1 s)

- `#SBATCH --comment="field=<field>;appl=<program>"` is **mandatory**. Valid values: `showappl`. Used: `field=sciai;appl=pytorch`. The old `--comment pytorch` is rejected with `ERROR: --comment="field=<field>;appl=<program>" option is required`.
- Submit only from a directory under `/scratch` or `/appsdata`: otherwise `Jobs must be submitted from /scratch or /appsdata`.
- The directory of `-o/-e` must already exist (`mkdir -p logs` before `sbatch`); otherwise the job fails in about a second with no log.
- Slurm only. `#PBS` lines are ignored; `qsub` is a wrapper that calls sbatch.
- Windows checkouts often contain CRLF line endings; normalise to LF before submitting (`ksc_upload.sh` does it).
- No `set -u` in job scripts (module/conda init reads unset variables). Use `set -eo pipefail`.
- Do not export `CUDA_VISIBLE_DEVICES`; `--gres=gpu:N` selects GPUs.
- Max walltime is 2 days on every general partition.

## 5. Dry run and queue choice

`sbatch --test-only <same args>` validates the script and prints `Job N to start at <time> on <nodes> in partition <p>`; it creates no job. Run it for several partitions and pick the earliest start. Observed 2026-11-27: A100 nodes started jobs within minutes at 17:00 and showed a 19:28 estimate at 17:10, so always measure at submission time.

## 6. Neuron partitions and per-user limits (read on 2026-11-27)

Partitions (all 2-day max): `cas_v100_2` (V100 x2/node, 2 nodes), `cas_v100_4` (V100 x4, 11 nodes), `cas_v100nv_4`, `cas_v100nv_8`, `amd_a100_4`, `amd_a100nv_8` (A100 80 GB x8/node, 8 nodes, 64 CPUs), `amd_h100_2`, `amd_h200nv_8` (H200 x8), `gh200_1` (GH200, ARM), `cpu` (48 cores/node, 7 nodes), `bigmem`. Dedicated partitions (`nmsc`, `koni`, ...) belong to other groups.

QoS limits per user (running / submitted): `cv2` 2/4 GPU 6, `cv4` 4/6 GPU 60, `cvnv4` 3/6 GPU 16, `cvnv8` 3/6 GPU 40, `aanv8` 2/4 GPU 112, `ehnv8` 1/2 GPU 40, `gh1` 6/12 GPU 2, `skl` 6/12, `bigmem` 12/20. Show them with `sacctmgr -n -P show qos format=name,maxwall,maxjobspu,maxsubmitjobspu,maxtrespu`. One job may span many GPUs/nodes inside these totals.

Other users' jobs are hidden from `squeue`. The QoS limits count **running jobs**, not GPUs, so a few big multi-GPU jobs beat many small ones.

Verified 2026-11-28: partition -> QoS (running/submitted, GPU cap) -> cores per GPU you can ask for: `amd_a100nv_8` aanv8 2/4, 8; `cas_v100_4` cv4 4/6, 10; `cas_v100nv_4` cvnv4 3/6, 10; `cas_v100nv_8` cvnv8 3/6, 4; `cas_v100_2` cv2 2/4, 16; `amd_a100_4` aa4 1/2, 16; `amd_h100_2` ah2 1/2, 24; `amd_h200nv_8` ehnv8 1/2, 8; `cpu` skl 6/12; `bigmem` 12/20; `gh200_1` is ARM (container and wheels here are x86: skip). In the `showque` table the `Run/SubLimit` column shows what is **still available** to you, not the limit (it showed `0/2` while two jobs of mine were running on a 2/4 QoS).

**`showque` can list free GPUs on a node that is DOWN** (8 "free" GPUs on `gpu37`, which `sinfo -p amd_a100nv_8 -N -o "%N %t %E"` showed as `down* Not responding`). Check `sinfo` before believing free capacity. The `sbatch --test-only` estimate is the better guide, and it is pessimistic: it assumes every running job uses its full walltime.

**Weekends are quiet** (user observation 2026-11-28, Korean time): few people submit on Saturday and Sunday and many jobs on Monday. Jobs that are already queued start first, so submit follow-up work early in the weekend and on every partition you are allowed to use, as slot-runner jobs that read a shared queue file (section 12); tasks can still be added to that file later.

**`showque`** (on the login node) prints, for your account: every authorized queue with its running/submitted limits (2026-11-27: `amd_a100nv_8` 2/4, `amd_a100_4` 1/2, `cas_v100_4` 4/4, `cas_v100nv_4` 3/6, `cas_v100nv_8` 3/6, `cas_v100_2` 2/4, `amd_h100_2` 1/2, `amd_h200nv_8` 1/2, `gh200_1` 6/12, `cpu` 6/12, `bigmem` 12/20), your own pending jobs with their estimated start, and a free-capacity table (free GPUs and cores per node right now). Pipe it to a file before parsing it (`head` kills it with SIGPIPE) and strip colour codes (`sed 's/\x1b\[[0-9;]*m//g'`). A comma-separated partition list (`-p a,b,c`) is **rejected** ("not authorized for your group"); submit one job per partition instead.

**CPU cores are tied to GPUs.** A job is rejected when it asks for more CPU cores than its GPUs entitle it to: `[Partition: amd_a100nv_8] Job rejected: requested CPU cores per node (64) exceed the allowed limit (8) for 1 GPU(s)`. On `amd_a100nv_8` the entitlement is 8 cores per GPU (a node has 64 cores and 8 GPUs); other partitions have their own ratio (about node cores / node GPUs, e.g. `cas_v100_4` 10 per GPU), and the `--test-only` dry run tells you at once. A CPU-bound job therefore has to request GPUs it will not use, or go to the `cpu` partition (48 cores per node, no GPU, long queue). Plan the CPU count first, then the GPU count.

**Queue depth varies hugely with the request shape.** Measured with dry runs on 2026-11-27 at about 17:30 for a 1 h job: A100 1 GPU/8 cores about 20:06, 2 GPUs/16 cores 20:06, 4 GPUs/32 cores 23:49, 8 GPUs/64 cores (whole node) 11-29 07:44; `cas_v100_4` 4 GPUs/40 cores 11-29 19:06; `amd_h200nv_8` 2 GPUs 11-30 23:00; `amd_h100_2` 2 GPUs/48 cores 12-13; `cpu` 48 cores 12-03. Small requests start first; split work into jobs of 1-2 GPUs instead of waiting for a big node.

## 7. Python/GPU environment: the NGC container route (verified)

`module purge; module load ngc/pytorch:24.12-py3` redefines `python`, `pip`, `conda`, `mpirun` as shell functions that run `singularity run --nv --cleanenv docker://nvcr.io/nvidia/pytorch:24.12-py3 ...` (Python 3.12, torch 2.6.0a0, numpy 1.26.4, scikit-learn 1.5.2, pandas 2.2.2, PyYAML). Consequences:

- `--cleanenv` **drops the host environment** (SLURM_*, OMP_NUM_THREADS, HF_HOME, PYTHONPATH...). Export `SINGULARITYENV_<NAME>=value` for anything python must see. Always redirect BOTH host container caches (`SINGULARITY_CACHEDIR`, `SINGULARITY_TMPDIR`, `APPTAINER_CACHEDIR`, `APPTAINER_TMPDIR`) and container paths (`SINGULARITYENV_XDG_CACHE_HOME`, `SINGULARITYENV_XDG_CONFIG_HOME`, `SINGULARITYENV_HF_HOME`, `SINGULARITYENV_TORCH_HOME`, `SINGULARITYENV_PIP_CACHE_DIR`, `SINGULARITYENV_MPLCONFIGDIR`, `SINGULARITYENV_WANDB_DIR`, `SINGULARITYENV_TMPDIR`) to `/scratch/$USER/.cache`, `/scratch/$USER/.config`, and `/scratch/$USER/.tmp` so nothing leaks into `$HOME` (`64 GB / 100,000` files quota).
- The user site `~/.local/lib/python3.12/site-packages` is visible, but never install new packages into `~/.local` (other projects use it, and `$HOME` has a 64 GB / 100,000-file quota). Build project-local packages under `/scratch/$USER/<dir>/pylibs` instead: `pip install --no-cache-dir --no-deps --target /scratch/$USER/<dir>/pylibs ...` and `export SINGULARITYENV_PYTHONPATH=$PWD/pylibs`. Likewise, if installing Miniconda or conda environments, place them under `/scratch/$USER/miniconda3` with `CONDA_ENVS_PATH=/scratch/$USER/conda_envs` and `CONDA_PKGS_DIRS=/scratch/$USER/conda_pkgs` (never `$HOME/miniconda3`).
- `torchrun` is not wrapped; use `python -m torch.distributed.run`.
- Compute nodes have **outbound internet** (PyPI, Hugging Face, GitHub, nvcr.io returned HTTP 200 from a job); the login node too.
- Alternative route, unverified end to end: `module load conda/pytorch_2.9.1_cuda12`. `module load conda/...` does not give a `conda` command; for a full Miniconda use `source /apps/applications/Miniconda/25.11.1/etc/profile.d/conda.sh` and wrap `conda activate` in `set +u ... set -u` (activate hooks fail under `set -u`).
- V100 is compute capability 7.0: pip's default newest torch wheel (cu130) has no V100 kernels; pin cu121 there. The NGC image is fine on V100 and A100.

## 8. Moving files

Code and small data (megabytes): `ksc_upload.sh` (tar over the shared connection, no OTP; verified both directions on 2026-11-27). Results back: `ssh neuron 'tar czf - -C /scratch/$USER/<dir> results' | tar xzf - -C <local>`. Put the `-C` option before the paths in `tar czf`; GNU tar warns about options placed after paths.

Dedicated data-mover nodes (not needed so far, recorded for later; user confirmed they exist):

| Node | Facts |
|---|---|
| `neuron-dm.ksc.re.kr` | Ports 21 and 22 both accept TCP connections (checked 2026-11-27); the Neuron login node `neuron.ksc.re.kr` has 21 closed. From the Neuron guide (`system/user-environment.md`, page dated 2024-11-22): `ftp neuron-dm.ksc.re.kr` needs **no OTP**; `sftp [ID@]neuron-dm.ksc.re.kr [-P 22]` needs an OTP; ssh/scp also work; no compiling or job submission; no CPU time limit, so use it for wget/git downloads and large transfers (login nodes have a CPU limit and can cut a long transfer off). Not stated by the guide: whether the node mounts Neuron's `/scratch` (the page describes the old Nurion mounts, and Nurion is gone), rsync support, bandwidth or file-size limits, automation policy. Check `ls /scratch/$USER` after connecting before relying on it. |
| `hangang-dm.ksc.re.kr` | Same idea for Hangang; FTP without OTP (user confirmed), sftp with OTP. Backup window for the ended beta: 2026-11-23 to 2026-12-08 10:00. |

FTP is plain text on the wire (password and data readable on the network). Use it only for non-sensitive research data, type the password yourself, and never put it in a script or this skill. An OTP-free path still needs the human's password, so unattended agents cannot use it either; the shared SSH connection is the agent's route.

**Storage quotas & purge policy (verified on Neuron):** `/home01/$USER` (`$HOME`) has a hard quota of **64 GB / 100,000 files**, while `/scratch/$USER` provides **100 TB / 4,000,000 files**. Always save files, datasets, checkpoints, conda envs, wheels, and caches under `/scratch/$USER/`. Inspect quotas instantly via Lustre metadata (`lfs quota -u "$USER" -h /home01 /scratch` — avoid slow recursive `du` across large Lustre trees). Scratch is purged: files not accessed for 15 days get a `ToBeDelete_` prefix and are deleted 20-30 days later, so copy results you care about off the cluster or into your repo.

## 9. Standard loop

1. `ksc_check.sh` then `ksc_status.sh`.
2. `ksc_upload.sh <local repo dir> <workdir>`.
3. Pick partition(s): `ksc_submit.sh --dry-run-only <workdir> -p <part> <script>` for each candidate.
4. Submit a **short smoke job first**; read its `.out/.err` fully (`ksc_watch.sh`).
5. Fix causes from the logs, re-run the smoke job, then submit the real jobs, several variants at once within section 6 limits.
6. **Event-driven queue watching & early-failure guard (user rules 2026-11-28, updated 2026-12-01/02/04).** A job that is going to fail leaves the queue within about 5 minutes of starting, even if it asked for 10 hours, so never wait for the walltime to find out. **Do NOT run periodic 30-minute regular agent check-ups/crons to inspect `squeue` when nothing changed.** Instead, keep one **blocking one-shot queue-change watcher** running in the agent's own background command shell over existing WSL ControlMaster sockets (`ssh -O check` every host explicitly so dead WSL muxes are never silently skipped; `ssh -o BatchMode=yes -o ControlMaster=no` with one transient-blip retry; zero empty heartbeat wakeups) so it stays silent while `squeue` is unchanged and **wakes the agent ONCE the moment `squeue` status updates** (`PENDING -> RUNNING`, `RUNNING -> gone`, task failure, or SSH mux drop). Do NOT hide that watcher inside a fire-and-forget `systemd-run` unit (which exits into `journalctl` without notifying the agent), and remember a `nohup ... &` inside a one-off `wsl` call is killed when that call returns. When `squeue` updates on `PENDING -> RUNNING`, verify the job survives 10 minutes (if it leaves the queue inside 10 minutes — `FAILED early` or `ENDED EARLY (inspect)` — read the printed log tails, fix the cause, dry-run, and resubmit at once). If using `ksc_guard.sh --window 10 --tasks --workdir '/scratch/$USER/<project>' <jobids>` alongside it for passive `guard_<tag>.log` recording, treat it strictly as a passive background log writer, NOT as a 30-minute periodic agent wakeup. Meaning of lines: `PENDING` is normal (the cluster may be busy for days, no error); the 10 minutes are counted from the moment the state changes from pending to **running**; with slot-runner jobs the job survives a bad task, so `TASK-FAILED` markers matter as much (the 2 `novelty` runs of 2026-11-28 died in 15 s because their config lacked a reference data set; the job itself was fine).
7. Record job ids, partition, config and outcome in a log file in the repo.
8. When something fails, use the table below before guessing.

## 10. Failure triage

| Symptom | Cause seen | Fix |
|---|---|---|
| `sbatch: error: ... --comment=... option is required` | Old `--comment pytorch` | Use `field=...;appl=...` from `showappl` |
| `Jobs must be submitted from /scratch or /appsdata` | Submitting from `$HOME` | `cd /scratch/$USER/...` |
| `Disk quota exceeded` on `/home01` (`$HOME`) | `$HOME` (`/home01/$USER`) hard limit is only `64 GB / 100,000 files` (filled by `~/.cache`, `~/.singularity`, `~/.conda`, `~/.local`, or data) | Check `lfs quota -u "$USER" -h /home01 /scratch`; store all project files, conda envs, and `--target` wheels under `/scratch/$USER/` (`100 TB / 4M files`), and export host `SINGULARITY_CACHEDIR`/`APPTAINER_CACHEDIR`/`SINGULARITY_TMPDIR` + container `SINGULARITYENV_{XDG_CACHE_HOME,XDG_CONFIG_HOME,HF_HOME,TORCH_HOME,PIP_CACHE_DIR,MPLCONFIGDIR,WANDB_DIR,TMPDIR}` under `/scratch/$USER/{.cache,.config,.tmp}` |
| Job FAILED 0-1 s, no log | `logs/` missing; CRLF in script (`bad interpreter`); `#PBS` only; `set -u` with module/conda | `mkdir -p logs`, LF, `#SBATCH`, drop `-u` |
| `CUDA error: out of memory` right at the first GPU op, GPU already full in the job's own `nvidia-smi` | The assigned GPU was occupied by other processes (seen once in April on `cas_v100_2`) | Print `nvidia-smi` at job start; resubmit; prefer the A100 partitions |
| `cannot import name 'TransformGetItemToIndex'` | transformers 5.x with NGC torch 2.6 | Project-local transformers 4.51.3 via `pylibs` |
| `Expected all tensors to be on the same device` in a PPO trainer | `torch.tensor(a)` and CPU GAE tensors next to CUDA tensors | Create tensors on the policy device (fixed in the trainer) |
| Env var set in the sbatch script is "empty" inside python | `--cleanenv` | `SINGULARITYENV_<NAME>` |
| `git pull` fails with libldap/OpenSSL errors | conda/module environment active | `conda deactivate` / `module purge` first |
| A helper script gets empty `$1` | `bash -l` profiles overwrite positional args | Stream `set -- ...` in the script body (as the helpers do) |
| `bash script.sh` on the login node prints nothing and returns 0 | The login profile defines a shell function `bash () { /bin/bash --login; }` that ignores its arguments | Call `/bin/bash script.sh` (or `command bash`) from streamed scripts; `#!/bin/bash` shebangs and sbatch scripts are unaffected |
| `Partition a,b,c is not authorized for your group` | Comma-separated partition list | One job per partition; see `showque` |
| `requested CPU cores per node (N) exceed the allowed limit (M) for K GPU(s)` | Cores per GPU cap (A100: 8) | Request more GPUs or fewer cores |
| Queue estimate of days for a small job | Cluster saturated; V100 and other partitions were days out on 2026-11-27 while A100 1-2 GPU jobs started within hours | Use `showque` and dry runs; ask for 1-2 GPUs, not a whole node |
| Result folders or files whose names end in an invisible CR (`ls` shows `qsar_bench` but `ls results/qsar_bench` says "No such file") | A task file written on Windows has CRLF line endings, so the last argument of every line ends in CR | Write task files with LF (`open(..., newline="\n")`), end each line with ` #`, use `ksc_queue_add.sh`, run slot runner v2 (strips the CR when running a line, keeps old claim ids); rename strays with `mv "$f" "${f%$'\r'}"` |
| `showque` lists many free GPUs but every dry run says days | The free GPUs are on a DOWN node (`sinfo -N`), or the QoS caps your running jobs | `sinfo -p <part> -N -o "%N %t %E"`; wait for your own jobs to end |
| A reward variant dies in seconds with `needs one of reference_smiles / ...` | `novelty` variant without its reference set | `--set reward.novelty.reference_data_dir=data_v2/processed_live` |
| `stack_ridge: SKIPPED - needs >= 2 base methods ... found 0 ([])` | Called with `--methods stack_ridge` alone although the bases' predictions were on disk | List the base methods in the same `--methods` list (they are skipped as finished) |
| A helper started from Git Bash exits 3 / "connection lost" while the master is alive | Git Bash uses the Windows `ssh`, which has no ControlMaster; Git Bash also rewrites `/mnt/c/...` paths | Start every helper from PowerShell as `wsl -d Ubuntu-24.04 -- bash /mnt/c/.../script.sh` |
| Python code generated through a tool call fails with odd assertion errors or CR bytes | Doubled backslashes in the command text were collapsed | Avoid backslashes in generated code (`chr(10)`, `tr -d`, byte codes) or write the file with the editor tool |
| `ssh` asks for a password | No shared master | Stop; ask the human to log in |

## 11. Installing this skill for other coding agents

The folder is self-contained (`SKILL.md` + `scripts/`). Copy it to the agent's skills directory:
Claude Code `~/.claude/skills/ksc-auto`, Codex `~/.codex/skills/ksc-auto` (and the shared `~/.agents/skills/ksc-auto`), opencode `~/.config/opencode/skills/ksc-auto`, openclaw `~/.openclaw/skills/ksc-auto`, antigravity per its skills directory. The agent must be able to run `wsl` and read the scripts' path; the text above is the only knowledge it needs.

## 12. Packing many experiments into few jobs: the slot runner

Neuron caps how many jobs you may run and queue per partition group (see `showque`), but not how much one job does. `scripts/sbatch_slots.sh` turns one job with G GPUs into G worker slots (one GPU and cores/G CPUs each) that pull commands from a shared task file:

- one shell command per line; `$SLOT` and `$SLOT_CPUS` are available inside the command; order = priority;
- a task is claimed with an atomic `mkdir results/.claims/<md5 of the line>`, success leaves `results/.done/<md5>`, failure leaves `results/.failed/<md5>` (delete it to retry), and a claim whose owner job is no longer in `squeue` is taken over;
- so **any number of slot jobs can run the same task file at once**: submit slot jobs to every partition you may use, whichever starts first drains the list;
- each task's output goes to `logs/task_<md5>_<jobid>.log`;
- `--cleanenv` is handled: `SINGULARITYENV_CUDA_VISIBLE_DEVICES=<slot>`, `SINGULARITYENV_OMP_NUM_THREADS=<cores per slot>`, `SINGULARITYENV_PYTHONPATH=$PWD:$PWD/pylibs`.
- **v2 (2026-11-28) re-reads the task file before every task**, so lines appended later are picked up by jobs that are already running (v1 did too, after its first task; the old text claiming otherwise was wrong). Add lines with `ksc_queue_add.sh` (atomic); never overwrite the file in place: a reader can see it half-written, and a v1 job that sees an empty list exits for good.
- v2 also: runs the line with a trailing CR removed (the claim id is still the md5 of the line as read, so ids of running jobs stay valid); does not start a task when less than `SLOT_MIN_LEFT` s (default 1200) of walltime remain, so no task is cut in half; waits up to `SLOT_LINGER` s (default 1200) for new lines when the list is empty; takes over a claim only when `squeue` answers `Invalid job id` for its owner (a busy controller no longer causes duplicate runs).
- Keep slot shapes identical across partitions when results are compared: tasks use `$((SLOT_CPUS-1))` actors, so 8 cores per GPU everywhere gives 7 actors and the same batch per epoch on A100, V100, H100 and H200. `cas_v100nv_8` allows only 4 cores per GPU: do not use it for such runs.
- Throughput is bounded by what the scheduler starts, not by the task list: 24 slot jobs (7 partitions, `-J sq_<part>_<n>`, 8-12 h, 2-4 GPUs, 8 cores per GPU) were submitted on 2026-11-28 at 17:00; each partition holds as many as its submit limit allows.

Example: `ksc_submit.sh myproject -p cas_v100_4 --gres=gpu:2 --cpus-per-task=16 --time=08:00:00 -J sq_cv4_1 ksc/sbatch_slots.sh tasks/queue.txt`, then `ksc_guard.sh --tasks --workdir '/scratch/$USER/myproject' --window 10 <jobid>`.

Task-file hygiene that cost time: write the file with LF endings and end each line with ` #`; make every task idempotent and check that its outputs exist; put priorities first (`--top`, or `--before REGEX` to insert ahead of a low-priority block); run the whole task set once locally with tiny settings (`--epochs 1 --workers 2`) before queueing it.

Lessons from the 2026-11-28 runs (each cost hours or produced wrong numbers):
- **Never wait for a dependency inside a slot.** Two `stack_ridge` tasks looped up to 2 h waiting for their base models and blocked 2 of 4 GPU slots. Put dependent tasks later in the queue, or add them with `ksc_queue_add.sh` after the bases have finished (check `results/.done`).
- **A sweep/evaluation task must only touch finished runs.** The trainer writes `generated.csv.gz` after every epoch, so a running run already has a readable file; an evaluation sweep that ran at that moment froze a half-trained run's result for good (the sweep skipped it afterwards because the output existed). Gate on a file that exists only at the end (here `results/rl/<id>.json`).
- **Check what a tool treats as "the same invocation".** `benchmark_suite.py --methods stack_ridge` alone stacked nothing (`found 0 ([])`): the stack uses the methods named in the same `--methods` list; finished bases are skipped because their `metrics.json` exists, so list them all in the stack call.
- **Read the queue with a digest, not by eye**: write a small digest script (run it through `ksc_run.sh`, one ssh call) that groups the queue lines by kind with done/running/failed/waiting counts. The first version split labels on spaces and reported 71 finished lines as waiting: test any helper on a case whose answer you know.
- **More jobs do not mean more GPUs.** The QoS caps running jobs per partition group (aanv8 2, ehnv8 1, cv4 4, cvnv4 3, cv2 2), so ask for several GPUs per job (cores are tied to GPUs: 8 per GPU on A100/H200) and put the extra jobs in other partitions. The `cpu` partition (7 x 48 cores) was fully used by other users on 2026-11-28 (`sbatch --test-only` said 2026-12-15), so CPU-only slots were not an option.
- **`QOSMaxSubmitJobPerUserLimit` counts pending jobs.** After 24 slot jobs had been submitted, every partition refused a new (short, different) job; to submit the multi-GPU benchmark one pending slot job was cancelled (`scancel`) to free a submit slot. Keep a few submit slots free, or decide which pending job is the least valuable before filling them all. A short job (1-1.5 h) is the kind the backfill scheduler can start early, but the dry-run estimate for it can still say weeks.
- **The scheduler's estimate is pessimistic and weekends are quiet**: an H200 slot job whose estimate said 2026-12-16 started after 4 hours (2026-11-28 21:53). Queue everything early and let the guard report the start.
- **Slot jobs submitted with the old runner (v1) end by TIMEOUT in the middle of a task**: `slotq_a/b` (12 h) started their last tasks 18 s to 8 min before the limit (2026-11-29 03:24-03:32) and two runs were lost; their claims stay until `squeue` says `Invalid job id` for the owner and are then taken over by the next slot, so nothing is lost for good, only the compute. Submit slot jobs with v2 only. v2's `SLOT_MIN_LEFT` (1200 s) only protects tasks shorter than that: for a task of hours (10M-step runs took 2.5 h) set `SLOT_MIN_LEFT` to the task length for the jobs that may run it, or do not queue it on short jobs.
- **Free GPUs can exist that you may not use.** On 2026-11-29 the H200 partition had 7 free GPUs (`ksc_free_gpus.sh`) while the second H200 slot job pended with `QOSMaxJobsPerUserLimit`: the QoS allows one running job per user there, and the running job had asked for 4 of 8 GPUs. For a QoS with a low running-job cap ask for the whole node (8 GPUs, 64 cores = 8 slots) in the one job, unless the node scan shows that no node can offer that (then 4-6 GPUs starts sooner). All A100, H100 and V100 GPUs were allocated at the same time (nodes "mix" only in cores), so those slot jobs waited regardless of their size.
- **Do not write documents with Python strings that contain Windows paths**: `repo\tasks\rl_wave7.txt` in a Python string became TAB + "asks" + CR + "l_wave7.txt" (and a doubled backslash typed into a command is collapsed to one). Write markdown with the Edit/Write tools or use forward slashes, then check the file for control characters (`\x07 \t \r`).
- **A short time limit backfills, a long one waits (2026-11-29).** `sq_h200_3` (12 h, 4 GPUs) stayed `PENDING (Priority)` with start `N/A` for more than 40 minutes while `ksc_free_gpus.sh` showed 12 free H200 GPUs; its priority was only 265 (fair share of an account that has used a lot). The same job with `--time=03:00:00` (`sq_h200_4`) started within 10 seconds, although `sbatch --test-only` estimated 2026-12-28 for it: the dry-run start estimate is not a forecast, and `squeue -p <partition>` does not show other users' jobs, so "nobody is ahead of me" cannot be read from it. Rule: when free GPUs exist and a long slot job does not start, cancel it and submit the same job with 2-3 h; keep the next 2-3 h job pending behind the QoS cap (`QOSMaxJobsPerUserLimit`) so it starts when the first one ends. Every job loses its last 20 minutes (v2 starts no task when less than `SLOT_MIN_LEFT` remains) and the next job needs minutes to start, so plan about 25 minutes of reduced capacity per turn.
- **Count the running GPUs at every visit, not only the guard messages.** After `sq_h200_2` ended (13:47) the capacity fell from 6 GPUs to 2 and nothing reported it: the guard only reports STARTED / FAILED / TASK-FAILED, and the 40 minutes of lost capacity were found by the next routine check. The routine check must compare the running slot GPUs (`squeue -u $USER -t RUNNING`, the `gres` column) with what the queue needs, and replace an ended job at once.
- **Plan with measured durations.** `logs/<run>/metrics.csv` has `collect_sec` and `update_sec` for every epoch (their sum is the loop time) and `env_steps_per_sec`: a 3M-step PPO run took 33 minutes, a 300k-step run 6-20 minutes (oracle-scored rewards about 7 minutes, with the druglike mask up to 21). A 2-hour guess for the 3M run was four times too high and nearly kept a useful experiment out of the queue.
- **The short-job trick is a try, not a rule (2026-11-29 evening).** The 3 h job that started in 10 seconds at 14:28 was followed at 17:33 by an identical job that stayed `PENDING (Priority)` for more than 40 minutes with the same free H200 GPUs: whether a job starts at once depends on jobs of other users that `squeue -p` does not show, and `sbatch --test-only` kept answering with dates 3-4 weeks away for every partition (A100 2026-12-04, V100 2026-12-09, H200 2026-12-29), none of which was a forecast. So: submit the next slot job at the moment the previous one ends (a fresh submission gets an immediate start attempt; one that has waited behind the QoS cap does not), cancel and resubmit one that does not start within a few minutes, and never plan work that needs a particular number of GPUs at a particular time: queue the long tasks only when a slot job with enough walltime left is running (a task of 70 minutes started 30 minutes before the end of its slot job is cut), and keep the work that must finish ordered so that the first two lines fit on whatever is running.
- **The same task takes 2-2.6 times as long on a V100 slot as on an A100 slot, and the end of a slot job cuts it (2026-11-29 evening).** A 3M-step transformer PPO run needed 70-110 minutes on an A100 and 3.0-3.5 hours on a V100 (3.4-3.9 s per epoch against 1.3-1.8 s; the oracle reward costs more per step than the LightGBM reward). Two such tasks were claimed by a V100 slot job that had less than two hours of walltime left, a few seconds before a queue re-order would have put short lines in front: they cannot finish and start again from scratch on another slot after the job has vanished from `squeue`. Before a job's last few hours estimate each running task's end from its own log (epochs done, seconds per epoch of the last 100 epochs; a ten-line awk over `logs/<run>/metrics.csv`), count `results/.claims` per job id, and put short lines in front with `ksc_queue_move.sh` while nobody has claimed the long ones. Do not cancel the old job to save the tasks: a freed V100 allocation may go to another user's job and your pending replacement can stay `PENDING (Priority)` for a day.

**A cut run restarts from scratch unless its task line resumes it (2026-11-30).** When a slot job ends, the claim of its running task goes stale and the next slot runs the original line again; a trainer that only resumes with an explicit flag (`--resume`) then starts at epoch 0, and a 4-hour run can be cut again and again (one run was cut three times). Replace the queue line in place by a resume line: take the last complete checkpoint of the longest earlier attempt (same file size as its neighbours; the kill can truncate the newest one), add `--resume <that file>` after `--run-id`, subtract the checkpoint's epoch + 1 from `--epochs` if it counts additional epochs (check the trainer), and swap the line atomically (awk into a temp file, same line count, `mv -f`; the new line text has a new claim id, so nobody holds it). Every restart or resume appends to the run's `metrics.csv` and generated-molecule file: read the progress from the last epoch value, not from the number of rows, and take results of a cut run only from the final segment. A task whose process was killed after the training (exit 137, a `.failed` marker) but left its summary and final checkpoint needs only its evaluation: queue the part of the line after the trainer command, mark the original line done and remove the failed marker. Better, let the trainer do it: a `--resume auto` option that picks the newest loadable checkpoint and treats the epoch count as the TOTAL makes a long task line safe against cuts (a finished run then trains nothing, and the rest of the line, for example its evaluation, still runs); put it into the lines of long runs before they start, and patch lines that have not started yet with the same atomic rewrite. Memory of slot jobs on Neuron (from `sacct AllocTRES`): 74 GB for one GPU, 148 GB for two, 492 GB for four. Slots inside the same multi-GPU job **share** that node RAM: if two slots run memory-heavy post-processing or evaluation at the same time (for example holding millions of objects in RAM at once), their combined footprint can exceed the job limit and Linux OOM-kills one or both with `exit 137` (`Killed`) even when each task fits alone. Check allocations with `sacct -j <jobid> --format=JobID,State,AllocTRES%40,MaxRSS`, stream or deduplicate large post-processing instead of retaining all objects in memory, and do not clear the `.failed` marker of an explicit `--resume <path>` line that already finished training (queue an evaluation-only line instead; `--resume auto` avoids this).
