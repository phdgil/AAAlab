---
name: ksc-auto
description: Use the KISTI KSC supercomputers (Neuron and Hangang) from a Windows PC with WSL. Covers the OTP login that only a human can do, reusing that login for unattended work, the mandatory sbatch rules, container quirks, dry-run before submit, zero-squeue compute-node event watching, uploading code, and a symptom-to-cause table for failed jobs. Trigger on KSC, KISTI, Neuron, Hangang, Nurion, 슈퍼컴퓨터, sbatch, squeue, Slurm job submission or monitoring.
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
4. **Check ONCE on compute-node events — NEVER poll `squeue` on a timer (updated 2026-12-16).** Inspect every job right after it starts (`JOB_START`, section 9 step 6) because errors show within minutes. Do **NOT** wake the agent on a 30-minute timer OR poll `squeue` in a loop (KISTI enforces Slurm RPC rate limits and excessive polling risks throttling/blocking). Instead, compute-node slot runners (`scripts/sbatch_slots.sh`, `scripts/sbatch_slots_hangang.sh`, `scripts/sbatch_slots_hangang_cpu.sh`) install an early synchronous `EXIT` trap before fallible setup and emit `JOB_START` / `TASK_DONE` / `TASK_FAIL` / `JOB_EXIT` markers into `/scratch/$USER/<proj>/results/.events_mds/` (plus synchronous log lines into `results/.events/job_<jobid>.log`), and a **single blocking one-shot zero-`squeue` event watcher** (`scripts/ksc_watch_events.sh`, `squeue_calls=0`, strictly read-only on `/scratch`) runs over existing WSL OpenSSH ControlMaster sockets (`-o ControlMaster=no -o ProxyCommand=false`, forbidding any direct transport fallback if a master drops) using a lossless watermark cursor in `EVENT_CURSOR_FILE`. It stays silent while jobs run and wakes within one `20–30s` local `/scratch` sweep on `TASK_FAIL`, `JOB_EXIT`, `JOB_START` (`WAKE_ON_JOB_START=1` default), `DONE_MILESTONE`, or disconnect (`exit 3`), and within two consecutive clean sweeps (`~40–60s`) on `QUEUE_DRAINED`. Call `squeue` / `sacct` (`ksc_status.sh`) **only once on demand** at submission planning or after `ksc_watch_events.sh` wakes on a real event.
5. **Be economical with the model's own tokens** (the next agent may have lower usage limits): let scripts do the watching and waiting, keep a log file of job ids and outcomes (`run_log.md`), read logs only when an event says something happened, and do not re-read large outputs.
6. **Keep the handoff files current** while working, not only at the end: the agent that takes over (another tool, another account) may start at any moment.
7. **Full-quota parallel submission policy (configurable to your authorized accounts and SRU/budget policy).** When throughput is the priority and your allocation permits paid queues, submit all independent parallelizable work up to per-user / per-partition queue limits rather than throttling artificially:
   - Fill all authorized accounts and eligible high-speed + backfill GPU/CPU partitions up to their scheduler limits:
     - **Hangang (`normal`, `4× NVIDIA GH200` + `288` Grace cores/node)**: up to **`10` concurrent running / `20` submitted jobs per account**.
     - **Neuron**: paid high-speed queues (`amd_h200nv_8` `1/2`, `amd_h100_2` `1/2`, `amd_a100nv_8` `2/4`, `amd_a100_4` `1/2`) alongside free V100 queues (`cas_v100nv_8` `3/6`, `cas_v100nv_4` `3/6`, `cas_v100_4` `4/6`, `cas_v100_2` `2/4`).
   - Route the heaviest workloads to `amd_h200nv_8` (`8× H200` on Neuron CLI), MyKSC 3.0 `gpufat`, or dedicated unshared Hangang `GH200` (`SLOTS_PER_GPU=1`, full `72` Grace cores + `96 GB` HBM3 class [`~97,871 MiB` usable] per task) nodes while setting `SLOT_LINGER=60` so surplus slot jobs self-drain automatically once the shared queue empties.
8. **Dynamic queue-condition dual-cluster routing & evacuation (configurable per project policy).** Compare live queue velocity (`R` vs `PD`, idle nodes in `sinfo`, `showque` EST) across Hangang (`normal` `4× GH200` + `normal_cpu`/`long_cpu` `256`-core `x86_64` AMD Turin via passwordless `clogin01`) and Neuron (`H200`/`H100`/`A100`/0-SRU `V100` + `bigmem`/`cpu`). Whenever Hangang has idle nodes (`0s` start), prioritize primary and checkpoint-resumable heavy workloads onto Hangang first, and keep authorized Neuron accounts productive with non-overlapping parallel work when Neuron starts promptly; if Neuron jobs sit `PENDING` while Hangang queues are empty/idle and project policy allows migration, transfer unfinished inputs/checkpoints to Hangang and cancel superseded Neuron `PENDING` jobs.

## 1. Which system to use (updated 2026-12-14)

| System | Status | Scheduler |
|---|---|---|
| Nurion (5th) | **Shut down** (service ended 2026-10-31, all access blocked 2026-11-10 22:00). Nurion `/home01` migrated to Hangang `/home01/$USER/nurion_home01`. | PBS |
| Neuron (5th) | **In service (`x86_64`).** Login nodes `glogin01-03` (`neuron.ksc.re.kr`). Paid `H200`/`H100`/`A100` + free `V100` (`48h` max). Use for `x86_64`-only workloads (e.g. Vina/gnina docking), checkpoint-resident follow-ups, and extra parallel `H200`/`H100`/`A100`/`V100` capacity. | Slurm |
| Hangang (6th, `hangang.ksc.re.kr`, `hangang-cpu.ksc.re.kr`, `hangang-dm.ksc.re.kr`) | **Official service started 2026-12-14 10:00 KST (`aarch64` Arm Grace + `4× NVIDIA GH200`).** Primary mass-parallel GPU engine: `normal` has `1,458` `4× GH200` nodes (`288` Grace cores, `849 GB` RAM, `24h` max; `10` running / `20` submitted per account; omit `--cpus-per-task` and `--mem` on single-node `normal`, export `OPENBLAS_NUM_THREADS=1`). Hangang's `20` `gpufat` (`8× H200`) nodes are MyKSC 3.0 web-portal-only (`my.ksc.re.kr`, rejected on SSH CLI `sbatch`). | Slurm |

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
| `ksc_watch_events.sh [--init-cursor\|--reset-cursor]` | **Primary zero-`squeue` multi-host event watcher** (`squeue_calls=0`, strictly read-only on `/scratch`): watches compute-node markers (`results/.events_mds/`, `.failed*`, `.claims*`) over ControlMaster-only SSH (`KSC_HOSTS`, optional `KSC_WORKDIRS`, `WAKE_ON_JOB_START=1`, `WAKE_ON_DONE_DELTA`, `KSC_WATCH_SINCE_EPOCH`, local cursor `EVENT_CURSOR_FILE`) and exits once on `TASK_FAIL`, `JOB_EXIT`, `JOB_START`, `QUEUE_DRAINED`, `DONE_MILESTONE`, `SSH_CONNECTION_LOST` (exit 3), or remote/internal error (exit 2) |
| `ksc_watch.sh <jobid> <workdir> [max_polls] [interval_s]` | Manual legacy fallback for a single standalone non-slot Slurm job (polls `squeue` every 30 min; exit 2 on scheduler error, 3 on SSH loss, 4 on poll timeout). Do **not** use in agent loops; prefer `ksc_watch_events.sh` |
| `ksc_run.sh <script.sh> [args]` | Run any local bash script on the login node |
| `ksc_guard.sh [--window 10] <jobid>...` | Manual legacy fallback for standalone non-slot jobs without `.events_mds` markers (polls `squeue` every 30 min; exit 2 on failure/scheduler error, 3 on SSH loss, 4 on timeout). Do **not** use for slot-runner monitoring; use `ksc_watch_events.sh` (`0` `squeue` calls) |
| `ksc_queue_add.sh [--top\|--before REGEX] [--remove REGEX [--unstarted]] [--cpu] [--dry-run] <workdir> <queue file> <local lines file>` | Add task lines to a live slot-runner queue **atomically** (temp file + `mv`), CR stripped, duplicates skipped. `--remove REGEX --unstarted` protects lines started in **both** GPU (`results/.{done,failed,claims}`) and CPU (`results/.{done_cpu,failed_cpu,claims_cpu}`) namespaces (including held `.claim_locks*` locks); `--dry-run` previews changes first. Never overwrite a queue file in place |
| `ksc_queue_move.sh [--dry-run] [--count N] [--before ANCHOR_REGEX] [--cpu] <workdir> <queue file> <REGEX>` | **Re-order the unstarted lines** of a live queue atomically (preserving exact line text and md5 claim ids); lines running, done, or failed in **either** GPU or CPU state namespaces (or holding a claim lock) never move |
| `ksc_free_gpus.sh` | Free GPUs and cores per node (read-only `scontrol`), run it with `ksc_run.sh`. Shows where a slot (1 GPU + 8 cores) could start right now; `sinfo` "mix" often means idle cores but no free GPU |
| `sbatch_slots.sh` | Neuron GPU slot runner v3 (`flock` claims, `0` `squeue` calls during normal scans, local deadline `time_left()`, early synchronous `.events_mds` emitter; section 12). Copy into the project's `ksc/` directory |
| `sbatch_slots_hangang.sh` | Hangang `normal` (`aarch64` `4× GH200` `96 GB` HBM3 class, `SLOTS_PER_GPU=3`) slot runner v3 with `25.03`/`25.11` Apptainer auto-detect, `APPTAINERENV_` env isolation, `flock` claims, and `.events_mds` emitter |
| `sbatch_slots_hangang_cpu.sh` | Hangang `normal_cpu` (`x86_64` `256`-core AMD Turin, `--cpus-per-task=256`, `CPU_SLOTS=4`, logs in `logs/task_cpu_<id>_<jobid>.log`) slot runner v3 with `25.03`/`25.11` x86_64 Apptainer auto-detect, `APPTAINERENV_` env isolation, and `.events_mds` emitter |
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

## 6. Hangang & Neuron partitions and per-user limits (verified 2026-12-14)

**Hangang (`hangang.ksc.re.kr` / `hangang-cpu.ksc.re.kr`, verified live 2026-12-14/16)**:
- `normal` (`4× GH200`, `288` Grace cores, `849 GB` RAM, `1,458` nodes, `24h` max): **`10` running / `20` submitted per user** (`normal_gpu` QoS; multi-node jobs allowed). Submit from `glogin[01-04]`, omit `--cpus-per-task` and `--mem` on single-node `normal`, and set `OPENBLAS_NUM_THREADS=1`, `MKL_NUM_THREADS=1`, `NUMEXPR_NUM_THREADS=1` inside Apptainer containers. `scripts/sbatch_slots_hangang.sh` auto-detects `/apps/common/kisti-container/images/kisti-pytorch-25.03-gh200-r1-aarch64.sif` and falls back to `/apps/common/kisti-container/images/pytorch-25.11-py3-ds0.19.9-aarch64.sif` (note: KISTI's `25.11` image omits optional extras such as `torch-geometric`; install pure-Python extras with `pip install --no-deps --target /scratch/$USER/<proj>/pylibs_arm64 ...`).
- `natStr` (`626` `4× GH200` nodes, `24h`): `10` running / `20` submitted.
- CPU partitions (submit from `clogin[01-04]` via passwordless `ssh clogin01` from `glogin`, **NEVER** pass `--gres=gpu`): `normal_cpu` (`646` nodes × `256` cores, `753 GB` RAM, `24h`, `10/20` per user), `long_cpu` (`80` nodes, `60h`, `5/5`), `hugemem` (`2` nodes × `48 TB`, `24h`, `1/2`). **CRITICAL (`normal_cpu` vs `normal` GPU)**: Unlike `normal` (GPU) which allocates a whole node automatically when `--cpus-per-task` is omitted, **`normal_cpu` uses shared per-CPU TRES allocation (`2,974 MB / core`)** — omitting `--cpus-per-task` allocates only `1` core + `2.97 GB` RAM and causes immediate OOM kills! Always pass **`--cpus-per-task=256`** (or the exact core count needed, e.g. `128`/`256`) explicitly on `normal_cpu`, and set `OPENBLAS_NUM_THREADS=1`, `MKL_NUM_THREADS=1`, `NUMEXPR_NUM_THREADS=1` inside `pytorch-25.03-py3-x86_64.sif` / `pytorch-25.11-py3-ds0.19.9-x86_64.sif` (`scripts/sbatch_slots_hangang_cpu.sh` auto-detects both).
- `gpufat` (`20` nodes × `8× NVIDIA H200` + `64` EPYC cores): MyKSC 3.0 web-portal service-app partition only (`sbatch -p gpufat` from `glogin` is rejected with `this partition's access list is unavailable`). Use Neuron `amd_h200nv_8` (`8× H200` NVLink) and Hangang `normal` `SLOTS_PER_GPU=1` (exclusive full-power `GH200` + `72` Grace cores/task) for CLI heavy-job benchmarks.
- Apply Section 0b Rules #7 and #8 according to your authorized accounts and budget policy (`SLOT_LINGER=60` for clean self-drain).

**Neuron (`neuron.ksc.re.kr`, all 2-day max)**: `cas_v100_2` (V100 x2/node, 2 nodes), `cas_v100_4` (V100 x4, 11 nodes), `cas_v100nv_4`, `cas_v100nv_8`, `amd_a100_4`, `amd_a100nv_8` (A100 80 GB x8/node, 8 nodes, 64 CPUs), `amd_h100_2`, `amd_h200nv_8` (H200 x8), `gh200_1` (GH200, ARM), `cpu` (48 cores/node, 7 nodes), `bigmem`. Dedicated partitions (`nmsc`, `koni`, ...) belong to other groups.

QoS limits per user (running / submitted): `cv2` 2/4 GPU 6, `cv4` 4/6 GPU 60, `cvnv4` 3/6 GPU 16, `cvnv8` 3/6 GPU 40, `aanv8` 2/4 GPU 112, `ehnv8` 1/2 GPU 40, `gh1` 6/12 GPU 2, `skl` 6/12, `bigmem` 12/20. Show them with `sacctmgr -n -P show qos format=name,maxwall,maxjobspu,maxsubmitjobspu,maxtrespu`. One job may span many GPUs/nodes inside these totals.

Other users' jobs are hidden from `squeue`. The QoS limits count **running jobs**, not GPUs, so a few big multi-GPU jobs beat many small ones.

Verified 2026-11-28: partition -> QoS (running/submitted, GPU cap) -> cores per GPU you can ask for: `amd_a100nv_8` aanv8 2/4, 8; `cas_v100_4` cv4 4/6, 10; `cas_v100nv_4` cvnv4 3/6, 10; `cas_v100nv_8` cvnv8 3/6, 4; `cas_v100_2` cv2 2/4, 16; `amd_a100_4` aa4 1/2, 16; `amd_h100_2` ah2 1/2, 24; `amd_h200nv_8` ehnv8 1/2, 8; `cpu` skl 6/12; `bigmem` 12/20; `gh200_1` is ARM (container and wheels here are x86: skip). In the `showque` table the `Run/SubLimit` column shows what is **still available** to you, not the limit (it showed `0/2` while two jobs of mine were running on a 2/4 QoS).

**`showque` can list free GPUs on a node that is DOWN** (8 "free" GPUs on `gpu37`, which `sinfo -p amd_a100nv_8 -N -o "%N %t %E"` showed as `down* Not responding`). Check `sinfo` before believing free capacity. The `sbatch --test-only` estimate is the better guide, and it is pessimistic: it assumes every running job uses its full walltime.

**Weekends are quiet** (user observation 2026-11-28, Korean time): few people submit on Saturday and Sunday and many jobs on Monday. Jobs that are already queued start first, so submit follow-up work early in the weekend and on every partition you are allowed to use, as slot-runner jobs that read a shared queue file (section 12); tasks can still be added to that file later.

**`showque`** (on the login node) prints, for your account: every authorized queue with its running/submitted limits (live QoS values vary over time — e.g. `cas_v100_4` was `4/4` on 2026-11-27 and `4/6` on 2026-11-28+; always confirm with `showque` or `sacctmgr`), your own pending jobs with their estimated start, and a free-capacity table (free GPUs and cores per node right now). Pipe it to a file before parsing it (`head` kills it with SIGPIPE) and strip colour codes (`sed 's/\x1b\[[0-9;]*m//g'`). A comma-separated partition list (`-p a,b,c`) is **rejected** ("not authorized for your group"); submit one job per partition instead.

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
4. Snapshot the event cursor (`ksc_watch_events.sh --init-cursor` or record `KSC_WATCH_SINCE_EPOCH=$(date +%s)`), submit a **short smoke job first** using the slot runner (for short `<25`-minute smoke jobs, lower `SLOT_MIN_LEFT`, e.g. `--export=ALL,SLOT_MIN_LEFT=60,SLOT_LINGER=30`, so the runner does not skip the smoke task under its default `1200s` GPU / `600s` CPU safety margin), wait for its `JOB_EXIT` / `TASK_FAIL` via `ksc_watch_events.sh` (`0` `squeue` calls), and read its `logs/*_<jobid>.{out,err}` and `logs/task*_<jobid>.log` fully (use `ksc_watch.sh` only as a manual fallback for a standalone non-slot script).
5. Fix causes from the logs, re-run the smoke job, then submit the real jobs, several variants at once within section 6 limits.
6. **Zero-`squeue` compute-node event watching & early-failure verification (upgraded 2026-12-16).** A job that is going to fail almost always fails within about 5 minutes of starting, even if it asked for 10 hours, so never wait for the walltime to find out — **and NEVER poll `squeue` in a loop or on a periodic timer** (KISTI enforces Slurm RPC rate limits on `slurmctld`). Apply this 3-tier monitoring protocol identically across Hangang and Neuron:
   - **Tier 1 — Continuous waiting (`0` `squeue` calls)**: Snapshot the cursor before submitting (`ksc_watch_events.sh --init-cursor` or pass `KSC_WATCH_SINCE_EPOCH=<submit_epoch>`), then keep one blocking `scripts/ksc_watch_events.sh` process running in the agent's own background command shell (`KSC_HOSTS="hangang neuron"`, optional `KSC_WORKDIRS="myproject"`). It preflights every host with `ssh -n -O check`, enforces ControlMaster-only SSH (`-o ControlMaster=no -o ProxyCommand=false`), passes framed JSON config on stdin to one read-only Python reader per host (dynamically discovering new `results/` directories and distinguishing missing dirs from transient `OSError`), persists a lossless watermark cursor in `EVENT_CURSOR_FILE` only after validated delivery (so simultaneous or in-between events replay on the next call), and exits once within a `20–30s` sweep on highest-priority `TASK_FAIL`/`JOB_EXIT` > `JOB_START` (`WAKE_ON_JOB_START=1`) > `DONE_MILESTONE` (or within two clean sweeps, `~40–60s`, for `QUEUE_DRAINED`), `SSH_CONNECTION_LOST` (`exit 3`), or remote/cursor/delivery error (`exit 2`). Do NOT detach it into a fire-and-forget `systemd-run` unit, and remember a `nohup ... &` inside a one-off `wsl` call is killed when that call returns.
   - **Tier 2 — Early-failure verification (`<10` min after `JOB_START`)**: When `ksc_watch_events.sh` wakes on `JOB_START` (or `TASK_FAIL` / early `JOB_EXIT`), inspect `logs/*_<jobid>.{out,err}` and `logs/task_<id>_<jobid>.log` (GPU) or `logs/task_cpu_<id>_<jobid>.log` (CPU) directly via filesystem reads (`0` `squeue` calls). Then re-arm `ksc_watch_events.sh` (with `WAKE_ON_JOB_START=0` once all jobs have started if you only want terminal/failure wakeups). Note: user-space `EXIT` traps catch script/setup/worker exits synchronously, while hard `SIGKILL` / node power-loss cannot execute traps — inspect those via on-demand `ksc_status.sh` if a cluster outage occurs and recover stale claims with an explicit `SLOT_RECLAIM_STALE=1` job.
   - **Tier 3 — On-demand snapshot (`ksc_status.sh`)**: Run `squeue` / `sacct` (`scripts/ksc_status.sh`) **only once on demand** when planning submissions or after `ksc_watch_events.sh` wakes on a real terminal event. Legacy `ksc_guard.sh` / `ksc_watch.sh` (`30`-min interval) are strictly manual fallbacks for standalone non-slot scripts that do not emit `.events_mds` markers.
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
| Result folders or files whose names end in an invisible CR (`ls` shows `out_dir` but `ls results/out_dir` says "No such file") | A task file written on Windows has CRLF line endings, so the last argument of every line ends in CR | Write task files with LF (`open(..., newline="\n")`), end each line with ` #`, use `ksc_queue_add.sh`, run slot runner v3 (strips the CR when running a line, keeps raw-line claim ids); rename strays with `mv "$f" "${f%$'\r'}"` |
| `showque` lists many free GPUs but every dry run says days | The free GPUs are on a DOWN node (`sinfo -N`), or the QoS caps your running jobs | `sinfo -p <part> -N -o "%N %t %E"`; wait for your own jobs to end |
| A job script dies immediately due to missing reference dataset argument | Required config path/flag omitted in task line | Verify all required input paths in a short smoke test first |
| A multi-stage script skips earlier stages or reports `found 0` | Downstream stage invoked without listing required upstream artifacts or stages | Pass the full required stage/input list or verify upstream outputs exist before queueing |
| A helper started from Git Bash exits 3 / "connection lost" while the master is alive | Git Bash uses the Windows `ssh`, which has no ControlMaster; Git Bash also rewrites `/mnt/c/...` paths | Start every helper from PowerShell as `wsl -d Ubuntu-24.04 -- bash /mnt/c/.../script.sh` |
| Python code generated through a tool call fails with odd assertion errors or CR bytes | Doubled backslashes in the command text were collapsed | Avoid backslashes in generated code (`chr(10)`, `tr -d`, byte codes) or write the file with the editor tool |
| `ssh` asks for a password | No shared master | Stop; ask the human to log in |

## 11. Installing this skill for other coding agents

The folder is self-contained (`SKILL.md` + `scripts/`). Copy it to the agent's skills directory:
Claude Code `~/.claude/skills/ksc-auto`, Codex `~/.codex/skills/ksc-auto` (and the shared `~/.agents/skills/ksc-auto`), opencode `~/.config/opencode/skills/ksc-auto`, openclaw `~/.openclaw/skills/ksc-auto`, antigravity per its skills directory. The agent must be able to run `wsl` and read the scripts' path; the text above is the only knowledge it needs.

## 12. Packing many experiments into few jobs: the slot runner

Neuron caps how many jobs you may run and queue per partition group (see `showque`), but not how much one job does. `scripts/sbatch_slots.sh` turns one job with G GPUs into G worker slots (one GPU and cores/G CPUs each) that pull commands from a shared task file:

- one trusted shell command per line (`eval` runs with your user privileges — keep task files owned by your account, **never** embed inline secrets/tokens in task lines, and chain multi-step commands with `&&` so an earlier command failure aborts the line and records `results/.failed/<md5>` instead of being masked by a later successful command); `$SLOT` and `$SLOT_CPUS` are available inside the command; order = priority;
- a task is claimed under `results/.claims/<md5 of the line>` (or `results/.claims_cpu/<md5>` for CPU slots) serialized with a per-task `flock` lock (`results/.claim_locks/<md5>`); success leaves `results/.done/<md5>`, failure leaves `results/.failed/<md5>` (delete it to retry). **Normal shared-queue scans execute `0` `squeue` calls** (occupied claims are skipped immediately; unreadable owner files are never hijacked). After a hard crash or `SIGKILL`, submit a recovery job with `SLOT_RECLAIM_STALE=1` to reclaim stale claims via rate-limited `squeue -j` verification requiring an explicit `Invalid job id` reply;
- **v3 zero-`squeue` event emitter & Hangang runners (2026-12-16)**: `scripts/sbatch_slots.sh` (Neuron GPU), `scripts/sbatch_slots_hangang.sh` (Hangang `4× GH200`, `SLOTS_PER_GPU=3` default), and `scripts/sbatch_slots_hangang_cpu.sh` (Hangang `normal_cpu` `256`-core `x86_64`, separate `results/.claims_cpu`/`.done_cpu`/`.failed_cpu`) install an early synchronous `EXIT` trap before fallible setup, compute `time_left()` locally from `$SLURM_JOB_END_TIME` (falling back locally to `SLOT_DEADLINE_EPOCH`, `SLOT_WALLTIME_SEC`, or `#SBATCH --time=`, and conservatively returning `0` if no local deadline is known — **`0` `squeue` calls**), refresh task queues via inode + nanosecond mtime (`stat -c '%d:%i:%s:%y'`), and emit synchronous `JOB_START`, `TASK_DONE`, `TASK_FAIL`, and `JOB_EXIT` markers into `results/.events_mds/` + `results/.events/job_<jobid>.log` for `scripts/ksc_watch_events.sh`;
- so **any number of slot jobs can run the same task file at once**: submit slot jobs to every partition you may use, whichever starts first drains the list;
- each task's output goes to `logs/task_<md5>_<jobid>.log` (GPU runners) or `logs/task_cpu_<md5>_<jobid>.log` (Hangang CPU runner);
- `--cleanenv` is handled safely: Neuron sets `SINGULARITYENV_*`; Hangang GPU/CPU runners pass container variables via `APPTAINERENV_*` in a subshell (never exposing values in `--env` `argv`) and lock mandatory thread/cache variables (`OPENBLAS_NUM_THREADS=1`, `OMP_NUM_THREADS`, `/scratch/$USER` caches) against accidental override;
- **v3 re-reads the task file automatically on any atomic replacement** (using inode + size + nanosecond timestamp signature). Add or reorder lines atomically with `ksc_queue_add.sh` / `ksc_queue_move.sh` (both protect GPU and CPU state namespaces); never overwrite a live queue file in place;
- v3 strips any trailing CR before execution (preserving raw-line `md5sum` claim IDs), stops starting new tasks when less than `SLOT_MIN_LEFT` s remain (default `1200` s GPU / `600` s CPU), and waits up to `SLOT_LINGER` s (`1200` s Neuron / `60` s Hangang) for new lines before exiting cleanly.
- Keep slot shapes identical across partitions when results are compared: tasks use `$((SLOT_CPUS-1))` actors, so 8 cores per GPU everywhere gives 7 actors and the same batch per epoch on A100, V100, H100 and H200. `cas_v100nv_8` allows only 4 cores per GPU: do not use it for such runs.
- Throughput is bounded by what the scheduler starts, not by the task list: 24 slot jobs (7 partitions, `-J sq_<part>_<n>`, 8-12 h, 2-4 GPUs, 8 cores per GPU) were submitted on 2026-11-28 at 17:00; each partition holds as many as its submit limit allows.

Example: `ksc_submit.sh myproject -p cas_v100_4 --gres=gpu:2 --cpus-per-task=16 --time=08:00:00 -J sq_cv4_1 ksc/sbatch_slots.sh tasks/queue.txt` (or on Hangang: `KSC_HOST=hangang ksc_submit.sh myproject -p normal --nodes=1 --gres=gpu:4 --time=08:00:00 -J hg_1 ksc/sbatch_slots_hangang.sh tasks/queue.txt`), then watch with `KSC_HOSTS="hangang neuron" KSC_WORKDIRS="myproject" bash scripts/ksc_watch_events.sh`.

Task-file hygiene that cost time: write the file with LF endings and end each line with ` #`; make every task idempotent and check that its outputs exist; put priorities first (`--top`, or `--before REGEX` to insert ahead of a low-priority block); run the whole task set once locally with tiny settings (`--epochs 1 --workers 2`) before queueing it.

Lessons from the 2026-11-28 runs (each cost hours or produced wrong numbers):
- **Never wait for a dependency inside a slot.** Dependent tasks looping inside a slot block GPUs while waiting for upstream outputs. Put dependent tasks later in the queue, or add them with `ksc_queue_add.sh` after upstream jobs finish (check `results/.done`).
- **A post-processing/evaluation task must only touch finished runs.** If a trainer writes incremental output files after every epoch, an evaluation task that starts prematurely reads a half-trained artifact. Gate downstream tasks on a terminal artifact written only upon completion.
- **Check what a multi-stage CLI treats as "the same invocation".** Verify whether a stage runner expects upstream stage names or artifact paths explicitly before queuing standalone follow-up stages.
- **Read the queue with a digest, not by eye**: write a small digest script (run it through `ksc_run.sh`, one ssh call) that groups the queue lines by kind with done/running/failed/waiting counts, and test it on a case whose answer you know.
- **More jobs do not mean more GPUs.** The QoS caps running jobs per partition group (`aanv8` 2, `ehnv8` 1, `cv4` 4, `cvnv4` 3, `cv2` 2), so ask for several GPUs per job (cores are tied to GPUs: 8 per GPU on A100/H200) and put extra jobs in other partitions.
- **`QOSMaxSubmitJobPerUserLimit` counts pending jobs.** Keep a few submit slots free, or decide which pending job is least valuable before filling them all. A short job (1–1.5 h) can backfill early even when dry-run estimates show weeks.
- **The scheduler's estimate is pessimistic and weekends are quiet**: queue everything early and let `ksc_watch_events.sh` wake you on `JOB_START`.
- **Slot jobs submitted with the old runner (v1) ended by TIMEOUT in the middle of a task**: submit slot jobs with **v3** only (`SLOT_MIN_LEFT` protects tasks shorter than that — for multi-hour tasks, set `SLOT_MIN_LEFT` to the expected task duration, and if a job is hard-killed by `SIGKILL`, submit a recovery job with `SLOT_RECLAIM_STALE=1` to reclaim its stale claims). Note that if you override `#SBATCH --time=` on the command line on a cluster that does not export `SLURM_JOB_END_TIME`, also pass `SLOT_WALLTIME_SEC` so the local deadline matches your override.
- **Free GPUs can exist that you may not use.** If a QoS allows only one running job per user (`amd_h200nv_8` 1/2), ask for the whole node (8 GPUs) in that job unless node availability forces a smaller request.
- **Do not write documents with Python strings that contain Windows paths**: backslashes in Python strings turn into escape sequences (`\t`, `\r`). Use forward slashes or raw strings and verify files contain no stray control bytes.
- **A short time limit can backfill when a long one waits.** When free GPUs exist and a long slot job stays `PENDING (Priority)`, consider testing a shorter walltime (2–3 h), keeping in mind every job stops starting new tasks during its final `SLOT_MIN_LEFT` window.
- **Check running GPU capacity on every `JOB_EXIT` / `QUEUE_DRAINED` wakeup.** After a slot job finishes (`JOB_EXIT`), check remaining unclaimed tasks and active allocations once via `ksc_status.sh` (`squeue` on demand, not on a polling timer) and submit replacement capacity if work remains.
- **Plan with measured durations.** Estimate per-task runtime from your own logs (`metrics.csv` or task logs) rather than guessing; V100 GPUs are typically ~2–2.6× slower than A100 GPUs for comparable workloads. Before a job nears its final hours, check active claims and move short unstarted lines ahead with `ksc_queue_move.sh` (which coordinates with v3 runners via `<queue>.writer.lock`).

**A cut run restarts from scratch unless its task line resumes it.** When a slot job is hard-killed mid-task (`SIGKILL` / walltime timeout), its claim remains under `results/.claims/` until explicitly recovered by a job running with `SLOT_RECLAIM_STALE=1` (normal v3 scans execute `0` `squeue` calls and skip occupied claims). Always design long training commands with `--resume auto` (picking the newest loadable checkpoint and treating `--epochs` as the total budget) so resumed or recovered tasks never discard prior work. On Neuron, multi-GPU slot jobs share node RAM (`sacct AllocTRES`: ~74 GB for 1 GPU, ~148 GB for 2, ~492 GB for 4): if concurrent slots run memory-heavy post-processing simultaneously, Linux OOM-kills with `exit 137` (`Killed`). Check allocations with `sacct -j <jobid> --format=JobID,State,AllocTRES%40,MaxRSS`, stream large post-processing, and never clear a `.failed` marker on an explicit `--resume <path>` line that already finished training.
