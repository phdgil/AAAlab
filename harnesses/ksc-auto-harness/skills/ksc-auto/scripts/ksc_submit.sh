#!/bin/bash
# Dry-run (sbatch --test-only: validates the script and prints the estimated start, creates no job)
# and then submit only if the dry run succeeded. Always run from a directory under /scratch/$USER:
# Neuron rejects any other path.
#
# Usage:  ksc_submit.sh [--dry-run-only] <remote_workdir> <sbatch args...> <script.sh>
# Example: ksc_submit.sh myproject -p amd_a100nv_8 -J smoke ksc/sbatch_test_gpu.sh
#          (the batch script must be the LAST argument)
# Host:   $KSC_HOST (default "neuron")
set -u
HOST="${KSC_HOST:-neuron}"
DRY_ONLY=0
if [ "${1:-}" = "--dry-run-only" ]; then DRY_ONLY=1; shift; fi
WORKDIR="${1:?usage: ksc_submit.sh [--dry-run-only] <remote_workdir> <sbatch args...> <script.sh>}"
shift
[ "$#" -ge 1 ] || { echo "no batch script given" >&2; exit 1; }
{
  # Values are embedded in the streamed script (see ksc_run.sh for why not as ssh arguments).
  printf 'WORKDIR=%q\nDRY_ONLY=%q\n' "$WORKDIR" "$DRY_ONLY"
  printf 'ARGS=('; printf '%q ' "$@"; printf ')\n'
  cat <<'EOF'
case "$WORKDIR" in /*) ;; *) WORKDIR="/scratch/$USER/$WORKDIR" ;; esac
cd "$WORKDIR" || { echo "no such directory: $WORKDIR"; exit 1; }
SCRIPT="${ARGS[${#ARGS[@]}-1]}"
[ -s "$SCRIPT" ] || { echo "batch script missing or empty: $WORKDIR/$SCRIPT"; exit 1; }
mkdir -p logs   # Slurm does not create the -o/-e directory; a missing one fails the job within 1 s
echo "== dry run (no job is created)"
if ! OUT=$(sbatch --test-only "${ARGS[@]}" </dev/null 2>&1); then
  echo "$OUT"; echo "dry run FAILED, nothing submitted"; exit 1
fi
echo "$OUT" | tail -2
[ "$DRY_ONLY" = "1" ] && exit 0
echo "== submit"
sbatch "${ARGS[@]}" </dev/null
squeue -u "$USER" -o "%i %P %j %T %R %S" </dev/null
EOF
} | ssh -o BatchMode=yes -o ConnectTimeout=20 "$HOST" 'bash -l -s'
