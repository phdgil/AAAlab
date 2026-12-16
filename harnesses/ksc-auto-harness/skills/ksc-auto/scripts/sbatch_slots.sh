#!/bin/bash
# ==========================================================================
# KSC Neuron: "slot runner" (v3, zero-squeue event emitter + flock claims).
# One Slurm job, G GPUs, G independent worker slots.
# Each slot owns one GPU and (cpus / G) cores and pulls tasks from a shared task file.
#
# Shared queue: any number of slot jobs may run the SAME task file at the same time. A task is
# claimed under results/.claims/<md5 of the line> serialized with a shared reader lock on
# <taskfile>.writer.lock (coordinating with ksc_queue_add.sh / ksc_queue_move.sh) plus a per-task
# flock lock under results/.claim_locks/<md5>. A finished task leaves results/.done/<md5>; a failed
# task leaves results/.failed/<md5> and is skipped (delete that file to retry).
#
# Zero-squeue operation & lifecycle reporting:
#  - Installs synchronous EXIT trap BEFORE fallible setup (directory creation, module load, task
#    validation, GPU check) so early startup failures still emit JOB_EXIT into results/.events_mds/.
#  - Normal claim scans execute ZERO squeue calls (occupied claims are skipped immediately).
#    Set SLOT_RECLAIM_STALE=1 ONLY on an explicit recovery job after a hard crash/SIGKILL to
#    reclaim stale claims via persistent rate-limited squeue -j verification ("Invalid job id" only).
#  - time_left() computes remaining walltime locally from SLURM_JOB_END_TIME (or SLOT_DEADLINE_EPOCH,
#    SLOT_WALLTIME_SEC, or #SBATCH --time=) with ZERO squeue calls and re-checks remaining time
#    immediately before committing any claim.
#
# Security & task-line semantics:
#  - Task files execute with the submitting user's privileges via eval; keep queues owned by your
#    account, never embed inline secrets/tokens in task lines, and chain multi-step commands with &&
#    so an intermediate failure aborts the task and marks results/.failed/<md5>.
#
# Submit:
#   ksc_submit.sh myproject -p amd_a100nv_8 --gres=gpu:2 --cpus-per-task=16 --time=08:00:00 \
#        -J run_w1 ksc/sbatch_slots.sh tasks/queue.txt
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

TASKFILE="${1:-}"
JOB_BOOT_EPOCH="$(date +%s)"
JOB_EXIT_EMITTED=0

emit_job_event() {
  local ev="$1" extra="${2:-}" line ev_root marker_dir ts hname
  ev_root="${SLURM_SUBMIT_DIR:-$PWD}/results"
  mkdir -p "${ev_root}/.events_mds" "${ev_root}/.events" 2>/dev/null || true
  hname="$(hostname -s 2>/dev/null || hostname 2>/dev/null || echo unknown)"
  ts="$(date +%s)"
  marker_dir="${ev_root}/.events_mds/${ts}_J${SLURM_JOB_ID:-0}_H${hname}_E${ev}_$$_${RANDOM}"
  if ! mkdir -p "$marker_dir"; then
    echo "WARNING: failed to create event marker dir $marker_dir" >&2
  fi
  printf -v line '%s JOB=%s HOST=%s USER=%s EVENT=%s %s\n' \
    "$(date -Is)" "${SLURM_JOB_ID:-0}" "$hname" "${USER:-unknown}" "$ev" "$extra"
  if ! printf '%s' "$line" >> "${ev_root}/.events/job_${SLURM_JOB_ID:-0}.log"; then
    echo "WARNING: failed to append event log for $ev" >&2
  fi
}

emit_job_exit_once() {
  local rc="${1:-0}"
  if [ "$JOB_EXIT_EMITTED" = "0" ]; then
    JOB_EXIT_EMITTED=1
    emit_job_event "JOB_EXIT" "exit_rc=$rc file=${TASKFILE:-unset}"
  fi
}
trap 'emit_job_exit_once "$?"' EXIT

cd "${SLURM_SUBMIT_DIR:?must be submitted with sbatch}"
mkdir -p logs results/.claims results/.claim_locks results/.done results/.failed results/.events_mds results/.events

command -v flock >/dev/null || { echo "slot runner requires flock" >&2; exit 1; }
[ -n "$TASKFILE" ] || { echo "usage: sbatch ksc/sbatch_slots.sh <taskfile>" >&2; exit 1; }
[ -s "$TASKFILE" ] || { echo "task file missing or empty: $TASKFILE" >&2; exit 1; }

module purge
module load ngc/pytorch:24.12-py3

# Keep all caches, configs, and temp files on /scratch/$USER (never $HOME: 64 GB / 100k-file quota).
SCRATCH_BASE="${KSC_SCRATCH_BASE:-/scratch/$USER}"
mkdir -p "$SCRATCH_BASE/.cache/huggingface" "$SCRATCH_BASE/.cache/torch" \
         "$SCRATCH_BASE/.cache/pip" "$SCRATCH_BASE/.cache/matplotlib" \
         "$SCRATCH_BASE/.cache/singularity" "$SCRATCH_BASE/.config" "$SCRATCH_BASE/.tmp"
export SINGULARITY_CACHEDIR="$SCRATCH_BASE/.cache/singularity"
export SINGULARITY_TMPDIR="$SCRATCH_BASE/.tmp"
export APPTAINER_CACHEDIR="$SCRATCH_BASE/.cache/singularity"
export APPTAINER_TMPDIR="$SCRATCH_BASE/.tmp"

# --cleanenv drops the host environment; pass what python needs as SINGULARITYENV_<NAME>.
export SINGULARITYENV_PYTHONUNBUFFERED=1
export SINGULARITYENV_PYTHONIOENCODING=utf-8
export SINGULARITYENV_XDG_CACHE_HOME="$SCRATCH_BASE/.cache"
export SINGULARITYENV_XDG_CONFIG_HOME="$SCRATCH_BASE/.config"
export SINGULARITYENV_HF_HOME="$SCRATCH_BASE/.cache/huggingface"
export SINGULARITYENV_TORCH_HOME="$SCRATCH_BASE/.cache/torch"
export SINGULARITYENV_PIP_CACHE_DIR="$SCRATCH_BASE/.cache/pip"
export SINGULARITYENV_MPLCONFIGDIR="$SCRATCH_BASE/.cache/matplotlib"
export SINGULARITYENV_WANDB_DIR="$SCRATCH_BASE/.cache"
export SINGULARITYENV_TMPDIR="$SCRATCH_BASE/.tmp"
export SINGULARITYENV_TOKENIZERS_PARALLELISM=false
export SINGULARITYENV_PYTHONPATH="$PWD:$PWD/pylibs"

G=$(nvidia-smi -L | wc -l)
[ "$G" -ge 1 ] || G=1
CPS=$(( ${SLURM_CPUS_PER_TASK:-8} / G ))
[ "$CPS" -ge 1 ] || CPS=1

_SLOT_CACHE_SIG=""
LINES=()
IDS=()
N=0
load_tasks_cached() {
  local tf="${1:-$TASKFILE}" sig raw i
  sig=$(stat -c '%d:%i:%s:%y' "$tf" 2>/dev/null || true)
  if [ -n "$sig" ] && [ "$sig" = "$_SLOT_CACHE_SIG" ] && [ "${#LINES[@]}" -gt 0 ]; then
    return 0
  fi
  mapfile -t LINES < <(grep -v '^[[:space:]]*#' "$tf" | grep -v '^[[:space:]]*$')
  N=${#LINES[@]}
  IDS=()
  for (( i=0; i<N; i++ )); do
    raw="${LINES[$i]}"
    IDS[$i]=$(printf '%s' "$raw" | md5sum | cut -c1-16)
  done
  _SLOT_CACHE_SIG="$sig"
}

_parse_slurm_time_sec() {
  local t="$1" d=0 h=0 m=0 s=0 a b c
  [[ "$t" =~ ^[0-9]+(-[0-9]{1,2}(:[0-9]{1,2}(:[0-9]{1,2})?)?)?$ ]] || \
  [[ "$t" =~ ^[0-9]{1,2}:[0-9]{1,2}(:[0-9]{1,2})?$ ]] || return 1
  if [[ "$t" == *-* ]]; then
    d="${t%%-*}"; t="${t#*-}"
    IFS=: read -r a b c <<<"$t"
    if [ -n "${c:-}" ]; then h=$a; m=$b; s=$c
    elif [ -n "${b:-}" ]; then h=$a; m=$b; s=0
    else h=$a; m=0; s=0
    fi
  else
    IFS=: read -r a b c <<<"$t"
    if [ -n "${c:-}" ]; then h=$a; m=$b; s=$c
    elif [ -n "${b:-}" ]; then h=0; m=$a; s=$b
    else h=0; m=$a; s=0
    fi
  fi
  echo $(( 10#$d*86400 + 10#$h*3600 + 10#$m*60 + 10#$s ))
}

JOB_DEADLINE_EPOCH=""
if [[ "${SLURM_JOB_END_TIME:-}" =~ ^[0-9]+$ ]]; then
  JOB_DEADLINE_EPOCH=$((10#$SLURM_JOB_END_TIME))
elif [[ "${SLOT_DEADLINE_EPOCH:-}" =~ ^[0-9]+$ ]]; then
  JOB_DEADLINE_EPOCH=$((10#$SLOT_DEADLINE_EPOCH))
elif [[ "${SLOT_WALLTIME_SEC:-}" =~ ^[0-9]+$ ]]; then
  JOB_DEADLINE_EPOCH=$(( JOB_BOOT_EPOCH + 10#$SLOT_WALLTIME_SEC ))
elif [ -r "${BASH_SOURCE[0]}" ]; then
  _sb_time=$(awk '/^#SBATCH[[:space:]]+(--time=|-t[[:space:]]+)/ { sub(/^.*(--time=|-t[[:space:]]+)/,""); sub(/[[:space:]].*$/,""); print; exit }' "${BASH_SOURCE[0]}")
  if [ -n "${_sb_time:-}" ] && _sb_sec=$(_parse_slurm_time_sec "$_sb_time"); then
    _base_t="${SLURM_JOB_START_TIME:-$JOB_BOOT_EPOCH}"
    [[ "$_base_t" =~ ^[0-9]+$ ]] || _base_t="$JOB_BOOT_EPOCH"
    JOB_DEADLINE_EPOCH=$(( 10#$_base_t + _sb_sec ))
  fi
fi

MIN_LEFT="${SLOT_MIN_LEFT:-1200}"
LINGER="${SLOT_LINGER:-1200}"
SLOT_RECLAIM_STALE="${SLOT_RECLAIM_STALE:-0}"
SLOT_ALLOW_UNBOUNDED="${SLOT_ALLOW_UNBOUNDED:-0}"

time_left() {
  if [[ "${JOB_DEADLINE_EPOCH:-}" =~ ^[0-9]+$ ]]; then
    local rem=$(( JOB_DEADLINE_EPOCH - $(date +%s) ))
    if [ "$rem" -gt 0 ]; then echo "$rem"; else echo 0; fi
  elif [ "$SLOT_ALLOW_UNBOUNDED" = "1" ]; then
    echo 999999999
  else
    echo 0
  fi
}

slot_owner_gone() {   # Called ONLY when SLOT_RECLAIM_STALE=1; cross-slot locked throttle + unambiguous check
  local owner="$1" now prev prev_ts out rc=0 probe_file lock_file tmpf
  [[ "$owner" =~ ^[0-9]+$ ]] || return 1
  probe_file="results/.claim_locks/.owner_probe_${owner}"
  lock_file="${probe_file}.lock"
  (
    exec 7>>"$lock_file" || exit 1
    flock -w 5 -x 7 || exit 1
    now=$(date +%s)
    if [ -r "$probe_file" ] && prev="$(cat "$probe_file" 2>/dev/null)"; then
      if [[ "$prev" =~ ^dead:([0-9]+)$ ]]; then
        prev_ts="${BASH_REMATCH[1]}"
        if [ $(( now - 10#$prev_ts )) -lt 3600 ]; then
          exit 0
        fi
      elif [[ "$prev" =~ ^(alive:)?([0-9]+)$ ]]; then
        prev_ts="${BASH_REMATCH[2]}"
        if [ $(( now - 10#$prev_ts )) -lt 300 ]; then
          exit 1
        fi
      fi
    fi
    out=$(timeout 8 squeue -h -j "$owner" 2>&1) || rc=$?
    # Fail-closed check: non-zero non-timeout rc and awk confirms >=1 non-empty line, ALL matching Slurm's exact error.
    if [ "$rc" -ne 0 ] && [ "$rc" -ne 124 ] && \
       printf '%s\n' "$out" | awk 'NF { n++; if ($0 !~ /^[[:space:]]*(slurm_load_jobs error:[[:space:]]*)?Invalid job id specified[[:space:]]*$/) { bad=1; exit 1 } } END { exit (bad || n == 0 ? 1 : 0) }'; then
      if tmpf="$(mktemp "${probe_file}.tmp.XXXXXX" 2>/dev/null)"; then
        printf 'dead:%s\n' "$now" > "$tmpf" 2>/dev/null && mv -f "$tmpf" "$probe_file" 2>/dev/null || rm -f "$tmpf" 2>/dev/null || true
      fi
      exit 0
    fi
    if tmpf="$(mktemp "${probe_file}.tmp.XXXXXX" 2>/dev/null)"; then
      printf 'alive:%s\n' "$now" > "$tmpf" 2>/dev/null && mv -f "$tmpf" "$probe_file" 2>/dev/null || rm -f "$tmpf" 2>/dev/null || true
    fi
    exit 1
  )
}

slot_claim_unfinished() (
  local id="$1" raw="${2:-}" d="results/.claims/$1" owner owner2
  # Coordinate with ksc_queue_add.sh / ksc_queue_move.sh via shared reader lock on $TASKFILE.writer.lock.
  if [ -n "${TASKFILE:-}" ]; then
    exec 8>>"${TASKFILE}.writer.lock" || return 1
    flock -w 5 -s 8 || return 1
  fi
  exec 9>>"results/.claim_locks/$id" || return 1
  flock -n 9 || return 1
  [ "$(time_left)" -ge "$MIN_LEFT" ] || return 1
  # Fail closed if queue file is missing/unreadable or no longer contains this exact task line.
  if [ -n "$raw" ] && [ -n "${TASKFILE:-}" ]; then
    [ -r "$TASKFILE" ] && grep -Fqx -- "$raw" "$TASKFILE" || return 1
  fi
  [ ! -e "results/.done/$id" ] && [ ! -e "results/.failed/$id" ] || return 1
  if [ -d "$d" ]; then
    # Normal shared-queue scans execute ZERO squeue calls.
    [ "$SLOT_RECLAIM_STALE" = "1" ] || return 1
    # Require a complete, successful owner read (no || true masking partial reads).
    owner=$(cat "$d/job" 2>/dev/null) || return 1
    [[ "$owner" =~ ^[0-9]+$ ]] || return 1
    [ "$owner" != "${SLURM_JOB_ID:-0}" ] || return 1
    slot_owner_gone "$owner" || return 1
    owner2=$(cat "$d/job" 2>/dev/null) || return 1
    [ "$owner2" = "$owner" ] || return 1
    [ ! -e "results/.done/$id" ] && [ ! -e "results/.failed/$id" ] || return 1
  else
    mkdir "$d" 2>/dev/null || return 1
  fi
  # Final deadline re-check immediately before committing claim (after grep & any stale probe).
  if [ "$(time_left)" -lt "$MIN_LEFT" ]; then
    [ ! -e "$d/job" ] && rmdir "$d" 2>/dev/null || true
    return 1
  fi
  printf '%s\n' "${SLURM_JOB_ID:-0}" > "$d/job.next" && mv -f "$d/job.next" "$d/job"
)

claim() {
  [ -e "results/.done/$1" ] && return 1
  [ -e "results/.failed/$1" ] && return 1
  slot_claim_unfinished "$1" "${2:-}"
}

finish_task() {
  local id="$1" rc="$2" line="$3"
  (
    local d="results/.claims/$id" cur_owner
    exec 9>>"results/.claim_locks/$id" || exit 1
    flock -w 10 -x 9 || exit 1
    cur_owner=$(cat "$d/job" 2>/dev/null) || { echo "task $id owner file unreadable" >&2; exit 1; }
    if [ "$cur_owner" != "${SLURM_JOB_ID:-0}" ]; then
      echo "task $id ownership changed before completion" >&2
      exit 1
    fi
    if [ "$rc" -eq 0 ]; then
      touch "results/.done/$id" || exit 1
    else
      echo "$rc $line" > "results/.failed/$id" || exit 1
    fi
    rm -rf "$d"
  ) || return 1
  if [ "$rc" -eq 0 ]; then
    emit_job_event "TASK_DONE" "id=$id"
  else
    emit_job_event "TASK_FAIL" "id=$id rc=$rc"
  fi
}

load_tasks_cached "$TASKFILE"
echo "[$(date)] job=$SLURM_JOB_ID host=$(hostname) gpus=$G cpus_per_slot=$CPS tasks=$N file=$TASKFILE deadline=${JOB_DEADLINE_EPOCH:-unset} reclaim_stale=$SLOT_RECLAIM_STALE"
nvidia-smi --query-gpu=index,name,memory.used,memory.total --format=csv
emit_job_event "JOB_START" "gpus=$G slots=$G tasks=$N file=$TASKFILE"

slot_worker() {
  local s=$1 i id rc raw line found waited=0
  export SLOT=$s SLOT_CPUS=$CPS
  export SINGULARITYENV_CUDA_VISIBLE_DEVICES=$s
  export SINGULARITYENV_OMP_NUM_THREADS=$CPS
  while true; do
    if [ "$(time_left)" -lt "$MIN_LEFT" ]; then echo "[$(date +%T)] slot $s: less than ${MIN_LEFT}s of walltime left, no new task"; break; fi
    load_tasks_cached "$TASKFILE"
    found=0
    for (( i=0; i<N; i++ )); do
      if [ "$(time_left)" -lt "$MIN_LEFT" ]; then break 2; fi
      raw="${LINES[$i]}"
      id="${IDS[$i]}"   # id of the line as read (CR included) keeps old ids valid
      line="${raw%$'\r'}"
      claim "$id" "$raw" || continue
      found=1; waited=0
      echo "[$(date +%T)] slot $s task $i ($id) start: $line"
      set +e
      ( eval "$line" ) > "logs/task_${id}_${SLURM_JOB_ID}.log" 2>&1
      rc=$?
      set -e
      finish_task "$id" "$rc" "$line"
      echo "[$(date +%T)] slot $s task $i ($id) exit=$rc"
      break      # rescan from the top: the file may have changed and priority is top-first
    done
    if [ "$found" -eq 0 ]; then
      if [ "$waited" -ge "$LINGER" ]; then break; fi
      sleep 30; waited=$(( waited + 30 ))
    fi
  done
}

workers=()
for (( s=0; s<G; s++ )); do
  slot_worker "$s" &
  workers+=("$!")
done
worker_rc=0
for pid in "${workers[@]}"; do wait "$pid" || worker_rc=1; done
emit_job_exit_once "$worker_rc"
if [ "$worker_rc" -ne 0 ]; then echo "a slot worker exited abnormally" >&2; exit "$worker_rc"; fi
echo "[$(date)] slots finished (no unclaimed tasks, or walltime nearly used)"
