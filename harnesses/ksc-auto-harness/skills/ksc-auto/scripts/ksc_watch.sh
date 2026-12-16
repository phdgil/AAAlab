#!/bin/bash
# Legacy/manual fallback for a single standalone non-slot Slurm job (polls squeue every 30 min).
# PREFERRED for slot-runner and multi-host agent monitoring: use ksc_watch_events.sh (0 squeue calls),
# which watches compute-node event markers under results/.events_mds/ without querying slurmctld.
#
# Exit codes:
#   0 = job confirmed absent from queue and accounting/logs printed
#   2 = scheduler/accounting query error (squeue or sacct failed)
#   3 = SSH shared connection lost
#   4 = max_polls timeout reached while job is still in queue
#
# Usage:  ksc_watch.sh <jobid> <remote_workdir> [max_polls=48] [interval_seconds=1800]
# Host:   $KSC_HOST (default "neuron")
set -u
HOST="${KSC_HOST:-neuron}"
JOB="${1:?usage: ksc_watch.sh <jobid> <remote_workdir> [max_polls] [interval_seconds]}"
WORKDIR="${2:?remote workdir, e.g. myproject}"
MAX="${3:-48}"
INTERVAL="${4:-1800}"

[[ "$JOB" =~ ^[0-9]+(_[0-9]+)?$ ]] || { echo "invalid job id: $JOB" >&2; exit 64; }
[[ "$MAX" =~ ^[0-9]+$ ]] && [ "$((10#$MAX))" -ge 1 ] || { echo "invalid max_polls: $MAX" >&2; exit 64; }
[[ "$INTERVAL" =~ ^[0-9]+$ ]] && [ "$((10#$INTERVAL))" -ge 1 ] || { echo "invalid interval_seconds: $INTERVAL" >&2; exit 64; }
MAX=$((10#$MAX))
INTERVAL=$((10#$INTERVAL))

LEFT_QUEUE=0
for (( i=1; i<=MAX; i++ )); do
  out="$({ printf 'JOB=%q\n' "$JOB"; cat <<'EOF'
sq_out="$(squeue -h -j "$JOB" -o '%T|%R|%S' 2>&1)"
sq_rc=$?
if [ "$sq_rc" -eq 0 ]; then
  if [ -z "${sq_out//[[:space:]]/}" ]; then
    echo "GONE|"
  else
    echo "ALIVE|$(printf '%s\n' "$sq_out" | head -n 1)"
  fi
elif [ "$sq_rc" -ne 0 ] && [ "$sq_rc" -ne 124 ] && \
     printf '%s\n' "$sq_out" | awk 'NF { n++; if ($0 !~ /^[[:space:]]*(slurm_load_jobs error:[[:space:]]*)?Invalid job id specified[[:space:]]*$/) { bad=1; exit 1 } } END { exit (bad || n == 0 ? 1 : 0) }'; then
  echo "GONE|"
else
  echo "ERR|rc=$sq_rc $(printf '%s' "$sq_out" | tr '\n' ' ' | head -c 200)"
fi
EOF
  } | ssh -o BatchMode=yes -o ConnectTimeout=20 "$HOST" 'bash -l -s' 2>/dev/null)"
  rc=$?
  if [ "$rc" -ne 0 ] || [ -z "$out" ]; then
    echo "SSH_FAILED rc=$rc at $(date +%H:%M): shared connection closed"
    exit 3
  fi
  case "$out" in
    GONE\|*)
      LEFT_QUEUE=1
      break ;;
    ALIVE\|*)
      echo "$(date +%H:%M) ${out#ALIVE|}" ;;
    ERR\|*)
      echo "$(date +%H:%M) SCHEDULER_QUERY_FAILED: ${out#ERR|}" >&2
      exit 2 ;;
    *)
      echo "$(date +%H:%M) UNEXPECTED_RESPONSE: $out" >&2
      exit 2 ;;
  esac
  if [ "$i" -lt "$MAX" ]; then
    sleep "$INTERVAL"
  fi
done

if [ "$LEFT_QUEUE" -ne 1 ]; then
  echo "===== WATCH_TIMEOUT after $MAX polls at $(date +%H:%M): job $JOB is still in queue"
  exit 4
fi

echo "===== job $JOB left the queue at $(date +%H:%M)"
{
  printf 'JOB=%q\nWORKDIR=%q\n' "$JOB" "$WORKDIR"
  cat <<'EOF'
WORKDIR="${WORKDIR//\$USER/$USER}"
case "$WORKDIR" in /*) ;; *) WORKDIR="/scratch/$USER/$WORKDIR" ;; esac
sacct_rc=0
sacct -j "$JOB" -X --format=JobID,JobName%22,Partition%14,State%12,ExitCode,Elapsed,NodeList || sacct_rc=$?
for f in "$WORKDIR"/logs/*_"$JOB".out; do [ -e "$f" ] || continue; echo "---- stdout tail: $f"; tail -n 70 "$f" 2>&1; done
for f in "$WORKDIR"/logs/*_"$JOB".err; do [ -e "$f" ] || continue; echo "---- stderr tail: $f"; tail -n 40 "$f" 2>&1; done
if [ "$sacct_rc" -ne 0 ]; then
  echo "ACCOUNTING_QUERY_FAILED rc=$sacct_rc" >&2
  exit 2
fi
EOF
} | ssh -o BatchMode=yes -o ConnectTimeout=20 "$HOST" 'bash -l -s'
fin_rc=$?
if [ "$fin_rc" -eq 255 ]; then
  echo "SSH_FAILED rc=$fin_rc at $(date +%H:%M): shared connection closed during final accounting" >&2
  exit 3
elif [ "$fin_rc" -ne 0 ]; then
  exit 2
fi
exit 0
