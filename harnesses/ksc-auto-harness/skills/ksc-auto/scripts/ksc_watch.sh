#!/bin/bash
# Poll one Slurm job every 30 minutes (default up to 24 h; user decision 2026-11-28: jobs run for hours, so frequent
# checks only load the login node). For the early-failure test after a job starts use ksc_guard.sh. When it leaves the queue print the
# accounting line and the tails of its logs. Read-only: never submits or cancels anything.
# If the shared SSH connection is gone it stops with exit code 3 (do not try to log in yourself).
#
# Usage:  ksc_watch.sh <jobid> <remote_workdir> [max_polls=48] [interval_seconds=1800]
# Host:   $KSC_HOST (default "neuron")
HOST="${KSC_HOST:-neuron}"
JOB="${1:?usage: ksc_watch.sh <jobid> <remote_workdir> [max_polls]}"
WORKDIR="${2:?remote workdir, e.g. myproject}"
MAX="${3:-48}"
INTERVAL="${4:-1800}"
case "$WORKDIR" in /*) ;; *) WORKDIR="/scratch/\$USER/$WORKDIR" ;; esac
for i in $(seq 1 "$MAX"); do
  st=$(ssh -o BatchMode=yes -o ConnectTimeout=20 "$HOST" "squeue -h -j $JOB -o '%T|%R|%S' 2>/dev/null; true")
  rc=$?
  if [ $rc -ne 0 ]; then echo "SSH_FAILED rc=$rc at $(date +%H:%M): shared connection closed"; exit 3; fi
  if [ -z "$st" ]; then break; fi
  echo "$(date +%H:%M) $st"
  sleep "$INTERVAL"
done
echo "===== job $JOB left the queue at $(date +%H:%M)"
ssh -o BatchMode=yes -o ConnectTimeout=20 "$HOST" 'bash -l -s' <<EOF
sacct -j $JOB -X --format=JobID,JobName%22,Partition%14,State%12,ExitCode,Elapsed,NodeList
for f in $WORKDIR/logs/*_$JOB.out; do echo "---- stdout tail: \$f"; tail -n 70 "\$f" 2>&1; done
for f in $WORKDIR/logs/*_$JOB.err; do echo "---- stderr tail: \$f"; tail -n 40 "\$f" 2>&1; done
EOF
