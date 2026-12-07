#!/bin/bash
# ==========================================================================
# KSC Neuron: "slot runner". One Slurm job, G GPUs, G independent worker slots.
# Each slot owns one GPU and (cpus / G) cores and pulls tasks from a shared task file.
# Many small experiments share one queue entry, which matters because Neuron limits each user to
# a few running/submitted jobs per partition group (aanv8 2/4, cv4 4/4, ...).
#
# Shared queue: any number of slot jobs may run the SAME task file at the same time. A task is
# claimed with an atomic mkdir under results/.claims/<md5 of the line>; a finished task leaves
# results/.done/<md5>; a task whose command failed leaves results/.failed/<md5> and is skipped
# (delete that file to retry). A claim whose owner job is no longer in the queue is stale and is
# taken over, so a job killed by its time limit never blocks the rest.
#
# Task file: one shell command per line (blank lines and #comments ignored). Inside a command,
# $SLOT is the slot index and $SLOT_CPUS the cores per slot. Commands run from the submit dir.
# Order matters: slots take the first unclaimed line, so put the most important tasks first.
#
# Robustness (v2):
#  - Windows-written task files have CRLF endings. The claim id is the md5 of the line AS READ (so ids
#    stay stable for files already in use), but the command is run with the trailing CR removed.
#  - A slot does not start a task when less than SLOT_MIN_LEFT seconds (default 1200) of walltime are
#    left, so a task is never cut in half by the time limit.
#  - When no unclaimed task is left a slot waits up to SLOT_LINGER seconds (default 1200) for new lines
#    to be appended to the task file, then exits (so a job that finally gets scheduled while the queue
#    is momentarily empty is not wasted).
#  - A claim is only taken over when squeue says the owner job does not exist ("Invalid job id"); any
#    other squeue answer (controller busy, error) leaves the claim alone.
#
# Submit (short jobs start sooner than long ones, so prefer several 4-8 h jobs to one 24 h job):
#   ksc_submit.sh myproject -p amd_a100nv_8 --gres=gpu:2 --cpus-per-task=16 --time=08:00:00 \
#        -J qsar_w1 ksc/sbatch_slots.sh tasks/qsar_wave1.txt
# (the task file is the script's first argument, after the script name)
# ==========================================================================
#SBATCH -J slots
#SBATCH -p amd_a100nv_8
#SBATCH --nodes=1
#SBATCH --ntasks-per-node=1
#SBATCH --cpus-per-task=16
#SBATCH --gres=gpu:2
#SBATCH --time=08:00:00
#SBATCH --comment="field=sciai;appl=pytorch"
#SBATCH -o logs/%x_%j.out
#SBATCH -e logs/%x_%j.err

set -eo pipefail
cd "${SLURM_SUBMIT_DIR:?must be submitted with sbatch}"
mkdir -p logs results/.claims results/.done results/.failed

TASKFILE="${1:?usage: sbatch ksc/sbatch_slots.sh <taskfile>}"
[ -s "$TASKFILE" ] || { echo "task file missing or empty: $TASKFILE"; exit 1; }

module purge
module load ngc/pytorch:24.12-py3

# Keep all caches, configs, and temp files on /scratch/$USER (never $HOME: 64 GB / 100k-file quota).
mkdir -p "/scratch/$USER/.cache/huggingface" "/scratch/$USER/.cache/torch" \
         "/scratch/$USER/.cache/pip" "/scratch/$USER/.cache/matplotlib" \
         "/scratch/$USER/.cache/singularity" "/scratch/$USER/.config" "/scratch/$USER/.tmp"
export SINGULARITY_CACHEDIR="/scratch/$USER/.cache/singularity"
export SINGULARITY_TMPDIR="/scratch/$USER/.tmp"
export APPTAINER_CACHEDIR="/scratch/$USER/.cache/singularity"
export APPTAINER_TMPDIR="/scratch/$USER/.tmp"

# --cleanenv drops the host environment; pass what python needs as SINGULARITYENV_<NAME>.
export SINGULARITYENV_PYTHONUNBUFFERED=1
export SINGULARITYENV_PYTHONIOENCODING=utf-8
export SINGULARITYENV_XDG_CACHE_HOME="/scratch/$USER/.cache"
export SINGULARITYENV_XDG_CONFIG_HOME="/scratch/$USER/.config"
export SINGULARITYENV_HF_HOME="/scratch/$USER/.cache/huggingface"
export SINGULARITYENV_TORCH_HOME="/scratch/$USER/.cache/torch"
export SINGULARITYENV_PIP_CACHE_DIR="/scratch/$USER/.cache/pip"
export SINGULARITYENV_MPLCONFIGDIR="/scratch/$USER/.cache/matplotlib"
export SINGULARITYENV_WANDB_DIR="/scratch/$USER/.cache"
export SINGULARITYENV_TMPDIR="/scratch/$USER/.tmp"
export SINGULARITYENV_TOKENIZERS_PARALLELISM=false
export SINGULARITYENV_PYTHONPATH="$PWD:$PWD/pylibs"

G=$(nvidia-smi -L | wc -l)
[ "$G" -ge 1 ] || G=1
CPS=$(( ${SLURM_CPUS_PER_TASK:-8} / G ))
load_tasks() {   # re-read the task file so tasks appended while the job runs are picked up
  mapfile -t LINES < <(grep -v '^[[:space:]]*#' "$TASKFILE" | grep -v '^[[:space:]]*$')
  N=${#LINES[@]}
}
load_tasks
echo "[$(date)] job=$SLURM_JOB_ID host=$(hostname) gpus=$G cpus_per_slot=$CPS tasks=$N file=$TASKFILE"
nvidia-smi --query-gpu=index,name,memory.used,memory.total --format=csv

MIN_LEFT="${SLOT_MIN_LEFT:-1200}"
LINGER="${SLOT_LINGER:-1200}"

time_left() {   # seconds of walltime left for this job (a huge number when it cannot be determined)
  local t d=0 h=0 m=0 s=0 a b c
  t=$(squeue -h -j "$SLURM_JOB_ID" -o %L 2>/dev/null | head -1)
  case "$t" in ""|*[!0-9:-]*) echo 999999999; return ;; esac
  [[ "$t" == *-* ]] && { d=${t%%-*}; t=${t#*-}; }
  IFS=: read -r a b c <<<"$t"
  if [ -n "${c:-}" ]; then h=$a; m=$b; s=$c; else m=${a:-0}; s=${b:-0}; fi
  echo $(( 10#$d*86400 + 10#$h*3600 + 10#$m*60 + 10#$s ))
}

owner_gone() {   # $1 = job id. True only when Slurm positively says the job does not exist any more.
  local out
  out=$(squeue -h -j "$1" 2>&1) || true
  case "$out" in *"Invalid job id"*) return 0 ;; esac
  return 1
}

claim() {   # $1 = task id (md5). Return 0 when this slot now owns the task.
  local d="results/.claims/$1" owner
  [ -e "results/.done/$1" ] && return 1
  [ -e "results/.failed/$1" ] && return 1
  if mkdir "$d" 2>/dev/null; then echo "$SLURM_JOB_ID" > "$d/job"; return 0; fi
  owner=$(cat "$d/job" 2>/dev/null || true)
  if [ -z "$owner" ] || ! owner_gone "$owner"; then
    [ -n "$owner" ] && return 1
    sleep 2; owner=$(cat "$d/job" 2>/dev/null || true); [ -n "$owner" ] && return 1   # claim being written
  fi
  rm -rf "$d"                                   # stale claim: its job is gone
  if mkdir "$d" 2>/dev/null; then echo "$SLURM_JOB_ID" > "$d/job"; return 0; fi
  return 1
}

slot_worker() {
  local s=$1 i id rc raw line found waited=0
  export SLOT=$s SLOT_CPUS=$CPS
  export SINGULARITYENV_CUDA_VISIBLE_DEVICES=$s
  export SINGULARITYENV_OMP_NUM_THREADS=$CPS
  while true; do
    if [ "$(time_left)" -lt "$MIN_LEFT" ]; then echo "[$(date +%T)] slot $s: less than ${MIN_LEFT}s of walltime left, no new task"; break; fi
    load_tasks
    found=0
    for (( i=0; i<N; i++ )); do
      raw="${LINES[$i]}"
      id=$(printf '%s' "$raw" | md5sum | cut -c1-16)   # id of the line as read (CR included) keeps old ids valid
      line="${raw%$'\r'}"
      claim "$id" || continue
      found=1; waited=0
      echo "[$(date +%T)] slot $s task $i ($id) start: $line"
      set +e
      ( eval "$line" ) > "logs/task_${id}_${SLURM_JOB_ID}.log" 2>&1
      rc=$?
      set -e
      if [ "$rc" -eq 0 ]; then touch "results/.done/$id"; else echo "$rc $line" > "results/.failed/$id"; fi
      rm -rf "results/.claims/$id"
      echo "[$(date +%T)] slot $s task $i ($id) exit=$rc"
      break      # rescan from the top: the file may have changed and priority is top-first
    done
    if [ "$found" -eq 0 ]; then
      if [ "$waited" -ge "$LINGER" ]; then break; fi
      sleep 30; waited=$(( waited + 30 ))
    fi
  done
}

for (( s=0; s<G; s++ )); do slot_worker "$s" & done
wait
echo "[$(date)] slots finished (no unclaimed tasks, or walltime nearly used)"
