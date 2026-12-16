#!/bin/bash
# ==========================================================================
# KSC Hangang (6th-Gen, HPE Cray EX4000, x86_64 2x AMD EPYC 9745 Turin = 256 cores, 753 GB RAM):
# CPU slot runner (v3, zero-squeue event emitter + flock claims) for normal_cpu / long_cpu / hugemem
# submitted via clogin[01-04].
#
# Isolated from running aarch64 GH200 GPU jobs:
#   - Auto-detects x86_64 PyTorch Apptainer image (25.03 / 25.11 / 2.15.0-cpu)
#   - Uses $PWD/pylibs_x86_64 and optional $PWD/bin — never touches pylibs_arm64
#   - Uses separate state dirs (results/.claims_cpu, .claim_locks_cpu, .done_cpu, .failed_cpu)
#   - Writes task logs to logs/task_cpu_<id>_<jobid>.log
#   - Installs synchronous EXIT trap BEFORE fallible setup and emits JOB_START / TASK_DONE /
#     TASK_FAIL / JOB_EXIT into results/.events_mds/ & results/.events/ (0 squeue calls)
#   - Coordinates with ksc_queue_add.sh / ksc_queue_move.sh via shared flock on <taskfile>.writer.lock
#   - Passes container env via APPTAINERENV_* (not --env argv) and locks mandatory thread/cache vars
#
# CRITICAL: normal_cpu uses shared per-CPU TRES allocation (~2.97 GB / core).
# Always pass --cpus-per-task=256 (or the exact core count needed) on normal_cpu!
#
# Submit ALWAYS from clogin[01-04] (passwordless ssh clogin01 from glogin):
#   sbatch --cpus-per-task=256 --export=ALL,CPU_SLOTS=4,SLOT_LINGER=60 -p normal_cpu -J hg_cpu_1 \
#     -o /scratch/$USER/myproject/logs/hg_cpu_1_%j.out \
#     -e /scratch/$USER/myproject/logs/hg_cpu_1_%j.err \
#     ksc/sbatch_slots_hangang_cpu.sh tasks/queue_cpu.txt
# ==========================================================================
#SBATCH -J hg_cpu_slots
#SBATCH -p normal_cpu
#SBATCH --nodes=1
#SBATCH --ntasks-per-node=1
#SBATCH --cpus-per-task=256
#SBATCH --time=06:00:00
#SBATCH --comment="field=sciai;appl=pytorch"
#SBATCH -o logs/%x_%j.out
#SBATCH -e logs/%x_%j.err

set -eo pipefail

TASKFILE="${1:-}"
JOB_BOOT_EPOCH="$(date +%s)"
JOB_EXIT_EMITTED=0

emit_job_event() {
  local kind="$1" detail="${2:-}" line ev_root marker_dir ts hname hfull
  ev_root="${SLURM_SUBMIT_DIR:-$PWD}/results"
  mkdir -p "${ev_root}/.events_mds" "${ev_root}/.events" 2>/dev/null || true
  hname="$(hostname -s 2>/dev/null || hostname 2>/dev/null || echo unknown)"
  hfull="$(hostname 2>/dev/null || echo "$hname")"
  ts="$(date +%s)"
  marker_dir="${ev_root}/.events_mds/${ts}_J${SLURM_JOB_ID:-0}_H${hname}_Kcpu_E${kind}_$$_${RANDOM}"
  if ! mkdir -p "$marker_dir"; then
    echo "WARNING: failed to create event marker dir $marker_dir" >&2
  fi
  printf -v line '%s JOB=%s HOST=%s USER=%s KIND=cpu EVENT=%s %s\n' \
    "$(date '+%Y-%m-%dT%H:%M:%S%z')" "${SLURM_JOB_ID:-0}" "$hfull" "${USER:-unknown}" "$kind" "$detail"
  if ! printf '%s' "$line" >> "${ev_root}/.events/job_${SLURM_JOB_ID:-0}.log"; then
    echo "WARNING: failed to append event log for $kind" >&2
  fi
}

emit_job_exit_once() {
  local rc="${1:-0}"
  if [ "$JOB_EXIT_EMITTED" -eq 0 ]; then
    JOB_EXIT_EMITTED=1
    emit_job_event "JOB_EXIT" "exit_rc=$rc file=${TASKFILE:-unset}"
  fi
}
trap 'emit_job_exit_once "$?"' EXIT

cd "${SLURM_SUBMIT_DIR:?must be submitted with sbatch}"
mkdir -p logs results/.claims_cpu results/.claim_locks_cpu results/.done_cpu results/.failed_cpu results/.events_mds results/.events

command -v flock >/dev/null || { echo "hangang cpu slot runner requires flock" >&2; exit 1; }
[ -n "$TASKFILE" ] || { echo "usage: sbatch ksc/sbatch_slots_hangang_cpu.sh <taskfile>" >&2; exit 1; }
[ -s "$TASKFILE" ] || { echo "task file missing or empty: $TASKFILE" >&2; exit 1; }

module load apptainer/1.4.5 2>/dev/null || module load apptainer 2>/dev/null || true
APPTAINER_BIN="${APPTAINER_BIN:-$(command -v apptainer || echo /apps/common/apptainer/1.4.5/x86_64/bin/apptainer)}"
if [ -z "${APPTAINER_IMG:-}" ]; then
  for _img_cand in \
    /apps/common/kisti-container/images/pytorch-25.03-py3-x86_64.sif \
    /apps/common/kisti-container/images/pytorch-25.11-py3-ds0.19.9-x86_64.sif \
    /apps/common/kisti-container/images/pytorch-2.15.0-cpu-x86_64.sif; do
    if [ -r "$_img_cand" ]; then APPTAINER_IMG="$_img_cand"; break; fi
  done
  APPTAINER_IMG="${APPTAINER_IMG:-/apps/common/kisti-container/images/pytorch-25.11-py3-ds0.19.9-x86_64.sif}"
fi
[ -x "$APPTAINER_BIN" ] || { echo "apptainer binary missing: $APPTAINER_BIN" >&2; exit 1; }
[ -r "$APPTAINER_IMG" ] || { echo "x86_64 container image missing: $APPTAINER_IMG" >&2; exit 1; }

# Keep ALL caches/temp on /scratch/$USER (NEVER /home01/$USER)
SCRATCH_BASE="${KSC_SCRATCH_BASE:-/scratch/$USER}"
mkdir -p "$SCRATCH_BASE/.cache/huggingface" "$SCRATCH_BASE/.cache/torch" \
         "$SCRATCH_BASE/.cache/pip" "$SCRATCH_BASE/.cache/matplotlib" \
         "$SCRATCH_BASE/.cache/apptainer" "$SCRATCH_BASE/.config" "$SCRATCH_BASE/.tmp"
export APPTAINER_CACHEDIR="$SCRATCH_BASE/.cache/apptainer"
export APPTAINER_TMPDIR="$SCRATCH_BASE/.tmp"
export SINGULARITY_CACHEDIR="$APPTAINER_CACHEDIR"
export SINGULARITY_TMPDIR="$APPTAINER_TMPDIR"

export KSC_APPTAINER_BIN="$APPTAINER_BIN"
export KSC_APPTAINER_IMG="$APPTAINER_IMG"
export KSC_WORKDIR="$PWD"
export SCRATCH_BASE

python() {
  (
    local py_path="${SINGULARITYENV_PYTHONPATH:-${APPTAINERENV_PYTHONPATH:-$KSC_WORKDIR:$KSC_WORKDIR/pylibs_x86_64}}"
    local omp_thr="${SLOT_OMP_THREADS:-4}"
    local k key
    for k in $(compgen -e SINGULARITYENV_ 2>/dev/null || true); do
      key="${k#SINGULARITYENV_}"
      case "$key" in
        CUDA_VISIBLE_DEVICES|SLOT|SLOT_GPU|SLOT_CPUS|OMP_NUM_THREADS|OPENBLAS_NUM_THREADS|MKL_NUM_THREADS|NUMEXPR_NUM_THREADS|PYTHONUNBUFFERED|PYTHONIOENCODING|PYTHONPATH|PATH|LD_LIBRARY_PATH|XDG_CACHE_HOME|XDG_CONFIG_HOME|HF_HOME|TORCH_HOME|PIP_CACHE_DIR|MPLCONFIGDIR|WANDB_DIR|TMPDIR|TOKENIZERS_PARALLELISM|HOME)
          continue ;;
      esac
      export "APPTAINERENV_${key}=${!k}"
    done
    export APPTAINERENV_CUDA_VISIBLE_DEVICES=""
    export APPTAINERENV_SLOT="${SLOT:-0}"
    export APPTAINERENV_SLOT_CPUS="${SLOT_CPUS:-64}"
    export APPTAINERENV_OMP_NUM_THREADS="${omp_thr}"
    export APPTAINERENV_OPENBLAS_NUM_THREADS="1"
    export APPTAINERENV_MKL_NUM_THREADS="1"
    export APPTAINERENV_NUMEXPR_NUM_THREADS="1"
    export APPTAINERENV_PYTHONUNBUFFERED="1"
    export APPTAINERENV_PYTHONIOENCODING="utf-8"
    export APPTAINERENV_PYTHONPATH="${py_path}"
    export APPTAINERENV_PATH="${KSC_WORKDIR}/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
    export APPTAINERENV_LD_LIBRARY_PATH="${KSC_WORKDIR}/lib_cuda12_x86_64:/usr/local/cuda/lib64:/usr/local/cuda/targets/x86_64-linux/lib"
    export APPTAINERENV_XDG_CACHE_HOME="$SCRATCH_BASE/.cache"
    export APPTAINERENV_XDG_CONFIG_HOME="$SCRATCH_BASE/.config"
    export APPTAINERENV_HF_HOME="$SCRATCH_BASE/.cache/huggingface"
    export APPTAINERENV_TORCH_HOME="$SCRATCH_BASE/.cache/torch"
    export APPTAINERENV_PIP_CACHE_DIR="$SCRATCH_BASE/.cache/pip"
    export APPTAINERENV_MPLCONFIGDIR="$SCRATCH_BASE/.cache/matplotlib"
    export APPTAINERENV_WANDB_DIR="$SCRATCH_BASE/.cache"
    export APPTAINERENV_TMPDIR="$SCRATCH_BASE/.tmp"
    export APPTAINERENV_TOKENIZERS_PARALLELISM="false"
    exec "$KSC_APPTAINER_BIN" exec --cleanenv \
      --bind "$SCRATCH_BASE:$SCRATCH_BASE" \
      "$KSC_APPTAINER_IMG" python3 "$@"
  )
}
python3() {
  python "$@"
}
export -f python python3

TOTAL_CPUS="${SLURM_CPUS_PER_TASK:-${SLURM_CPUS_ON_NODE:-256}}"
CPU_SLOTS="${CPU_SLOTS:-4}"
[ "$CPU_SLOTS" -ge 1 ] 2>/dev/null || CPU_SLOTS=4
CPS=$(( TOTAL_CPUS / CPU_SLOTS ))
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

MIN_LEFT="${SLOT_MIN_LEFT:-600}"
LINGER="${SLOT_LINGER:-60}"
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

slot_owner_gone() {
  local owner="$1" now prev prev_ts out rc=0 probe_file lock_file tmpf
  [[ "$owner" =~ ^[0-9]+$ ]] || return 1
  probe_file="results/.claim_locks_cpu/.owner_probe_${owner}"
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
  local id="$1" raw="${2:-}" d="results/.claims_cpu/$1" owner owner2
  if [ -n "${TASKFILE:-}" ]; then
    exec 8>>"${TASKFILE}.writer.lock" || return 1
    flock -w 5 -s 8 || return 1
  fi
  exec 9>>"results/.claim_locks_cpu/$id" || return 1
  flock -n 9 || return 1
  [ "$(time_left)" -ge "$MIN_LEFT" ] || return 1
  if [ -n "$raw" ] && [ -n "${TASKFILE:-}" ]; then
    [ -r "$TASKFILE" ] && grep -Fqx -- "$raw" "$TASKFILE" || return 1
  fi
  [ ! -e "results/.done_cpu/$id" ] && [ ! -e "results/.failed_cpu/$id" ] || return 1
  if [ -d "$d" ]; then
    [ "$SLOT_RECLAIM_STALE" = "1" ] || return 1
    owner=$(cat "$d/job" 2>/dev/null) || return 1
    [[ "$owner" =~ ^[0-9]+$ ]] || return 1
    [ "$owner" != "${SLURM_JOB_ID:-0}" ] || return 1
    slot_owner_gone "$owner" || return 1
    owner2=$(cat "$d/job" 2>/dev/null) || return 1
    [ "$owner2" = "$owner" ] || return 1
    [ ! -e "results/.done_cpu/$id" ] && [ ! -e "results/.failed_cpu/$id" ] || return 1
  else
    mkdir "$d" 2>/dev/null || return 1
  fi
  if [ "$(time_left)" -lt "$MIN_LEFT" ]; then
    [ ! -e "$d/job" ] && rmdir "$d" 2>/dev/null || true
    return 1
  fi
  printf '%s\n' "${SLURM_JOB_ID:-0}" > "$d/job.next" && mv -f "$d/job.next" "$d/job"
)

claim() {
  [ -e "results/.done_cpu/$1" ] && return 1
  [ -e "results/.failed_cpu/$1" ] && return 1
  slot_claim_unfinished "$1" "${2:-}"
}

finish_task() {
  local id="$1" rc="$2" line="$3"
  (
    local d="results/.claims_cpu/$id" cur_owner
    exec 9>>"results/.claim_locks_cpu/$id" || exit 1
    flock -w 10 -x 9 || exit 1
    cur_owner=$(cat "$d/job" 2>/dev/null) || { echo "task $id owner file unreadable" >&2; exit 1; }
    if [ "$cur_owner" != "${SLURM_JOB_ID:-0}" ]; then
      echo "task $id ownership changed before completion" >&2
      exit 1
    fi
    if [ "$rc" -eq 0 ]; then
      touch "results/.done_cpu/$id" || exit 1
    else
      echo "$rc $line" > "results/.failed_cpu/$id" || exit 1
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
echo "[$(date)] hangang_cpu job=$SLURM_JOB_ID host=$(hostname) arch=$(uname -m) cpus=$TOTAL_CPUS slots=$CPU_SLOTS cps=$CPS tasks=$N file=$TASKFILE deadline=${JOB_DEADLINE_EPOCH:-unset} reclaim_stale=$SLOT_RECLAIM_STALE"
emit_job_event "JOB_START" "cpus=$TOTAL_CPUS slots=$CPU_SLOTS tasks=$N file=$TASKFILE"

slot_worker() {
  local s=$1 i id rc raw line found waited=0
  export SLOT=$s SLOT_CPUS=$CPS
  if [ "$s" -gt 0 ]; then sleep "$s"; fi
  while true; do
    if [ "$(time_left)" -lt "$MIN_LEFT" ]; then echo "[$(date +%T)] cpu slot $s: less than ${MIN_LEFT}s left, stopping"; break; fi
    load_tasks_cached "$TASKFILE"
    found=0
    for (( i=0; i<N; i++ )); do
      if [ "$(time_left)" -lt "$MIN_LEFT" ]; then break 2; fi
      raw="${LINES[$i]}"
      id="${IDS[$i]}"
      line="${raw%$'\r'}"
      claim "$id" "$raw" || continue
      found=1; waited=0
      echo "[$(date +%T)] cpu slot $s ($CPS cores) task $i ($id) start: $line"
      set +e
      ( eval "$line" ) > "logs/task_cpu_${id}_${SLURM_JOB_ID}.log" 2>&1
      rc=$?
      set -e
      finish_task "$id" "$rc" "$line"
      echo "[$(date +%T)] cpu slot $s ($CPS cores) task $i ($id) exit=$rc"
      break
    done
    if [ "$found" -eq 0 ]; then
      if [ "$waited" -ge "$LINGER" ]; then break; fi
      sleep 30; waited=$(( waited + 30 ))
    fi
  done
}

workers=()
for (( s=0; s<CPU_SLOTS; s++ )); do
  slot_worker "$s" &
  workers+=("$!")
done
worker_rc=0
for pid in "${workers[@]}"; do wait "$pid" || worker_rc=1; done
emit_job_exit_once "$worker_rc"
if [ "$worker_rc" -ne 0 ]; then echo "a hangang cpu slot worker exited abnormally" >&2; exit "$worker_rc"; fi
echo "[$(date)] hangang cpu slots finished (no unclaimed tasks, or walltime nearly used)"
