#!/bin/bash
# Read-only overview: my queue, recent accounting, scratch headroom.
# Usage: ksc_status.sh [since=YYYY-MM-DD]   Host: $KSC_HOST (default "neuron")
HOST="${KSC_HOST:-neuron}"
SINCE="${1:-$(date -d '-3 days' +%F)}"
{
  printf 'SINCE=%q\n' "$SINCE"
  cat <<'EOF'
date
echo "== queue"; squeue -u "$USER" -o "%i %P %j %T %M %R %S" </dev/null
echo "== accounting since $SINCE"
sacct -u "$USER" -S "$SINCE" -X --format=JobID,JobName%24,Partition%13,State%10,ExitCode,Elapsed,Start%19 </dev/null
echo "== scratch"; df -h /scratch | tail -1
echo "== quotas"; lfs quota -u "$USER" -h /home01 /scratch 2>/dev/null || true
EOF
} | ssh -o BatchMode=yes -o ConnectTimeout=20 "$HOST" 'bash -l -s'
