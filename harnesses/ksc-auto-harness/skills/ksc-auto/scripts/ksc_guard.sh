#!/bin/bash
# Early-failure guard. A job that is going to fail almost always fails within ~5 minutes of starting
# (bad path, missing module, python error), so do not wait for the walltime: watch the first minutes
# after the job STARTS (pending -> running) and react at once.
#
# Usage:  ksc_guard.sh [--window MIN] [--poll SEC] [--fast SEC] [--max-hours H] [--tasks [--workdir DIR]] <jobid> [<jobid> ...]
#   --window MIN     minutes a started job must survive to count as "OK" (default 10)
#   --poll SEC       seconds between checks (default 1800 = 30 minutes; user decision 2026-11-28: most jobs run for
#                    hours, so frequent checks are excessive load on the login node)
#   --fast SEC       optional, off by default: seconds between checks while a job is inside its first WINDOW minutes
#   --max-hours H    stop watching after H hours in total (default 72)
#   --tasks          slot-runner jobs: keep running while any listed job is alive and also report tasks that
#                    fail inside a running job (results/.failed markers that appear after the guard started)
#   --workdir DIR    remote project dir holding results/.failed and logs/ (default /scratch/$USER/project)
# Cost: every check is ONE ssh session (one squeue query for all jobs, plus sacct only for jobs that left the
# queue, plus the failed-task list). A late check classifies a job as well as a prompt one: the 10-minute test uses
# Slurm's own run time (squeue) or the recorded Start/End/State (sacct), so a job that started and left the queue
# within 10 minutes is flagged at the next check whenever that happens. Only the delay until you hear about it grows.
# Output: one line per event, easy to stream into a monitor:
#   <time> <job> STARTED on <node>
#   <time> <job> OK survived <MIN> min (still RUNNING)
#   <time> <job> FAILED early: <state> exit=<code> after <elapsed>   (followed by the job's log tails)
#   <time> <job> ENDED EARLY (inspect): COMPLETED ...                 (left the queue inside the window)
#   <time> <job> ENDED COMPLETED ...                                  (finished normally after the window)
#   <time> TASK-FAILED <id>: <command>                                (only with --tasks, followed by the log tail)
# Exit code: 0 all jobs OK/ended normally, 2 at least one failed early, 3 connection to the cluster lost.
# Pending jobs are NOT errors: the cluster may be busy for hours or days. Only a job that started and
# then left the queue (or whose state is FAILED/CANCELLED/TIMEOUT/OOM/NODE_FAIL) is reported as failed.
# Host: $KSC_HOST (default "neuron").
set -u
HOST="${KSC_HOST:-neuron}"
WINDOW=10; POLL=1800; FAST=0; MAXH=72; TASKS=0; WORKDIR='/scratch/$USER/project'
while [ $# -gt 0 ]; do
  case "$1" in
    --window) WINDOW="$2"; shift 2 ;;
    --poll) POLL="$2"; shift 2 ;;
    --fast) FAST="$2"; shift 2 ;;
    --max-hours) MAXH="$2"; shift 2 ;;
    --tasks) TASKS=1; shift ;;
    --workdir) WORKDIR="$2"; shift 2 ;;
    --) shift; break ;;
    -*) echo "unknown option $1" >&2; exit 64 ;;
    *) break ;;
  esac
done
[ $# -ge 1 ] || { sed -n '2,32p' "$0"; exit 64; }
JOBS=("$@")

remote() {   # stream a script to the login node (one ssh session per call)
  { printf 'JOBS=('; printf '%q ' "${JOBS[@]}"; printf ')\nWORKDIR=%q\nTASKS=%q\n' "$WORKDIR" "$TASKS"; cat; } \
    | ssh -o BatchMode=yes -o ConnectTimeout=20 "$HOST" 'bash -l -s' 2>/dev/null
}

poll() {   # Q|job|state|used|node   A|job|state|exit|elapsed|node|name|workdir|start   F|marker id|first line
  remote <<'EOF'
q=$(squeue -h -u "$USER" -o "%i|%T|%M|%N" </dev/null 2>/dev/null)
miss=()
for j in "${JOBS[@]}"; do
  s=$(printf '%s\n' "$q" | grep "^$j|" | head -1)
  if [ -n "$s" ]; then echo "Q|$s"; else miss+=("$j"); fi
done
if [ "${#miss[@]}" -gt 0 ]; then
  sacct -j "$(IFS=,; echo "${miss[*]}")" -X -n -P -o JobID,State,ExitCode,Elapsed,NodeList,JobName,WorkDir,Start </dev/null 2>/dev/null | sed 's/^/A|/'
fi
echo "T|ok"
if [ "$TASKS" = "1" ]; then
  cd "$(eval echo "$WORKDIR")" 2>/dev/null && for f in results/.failed/*; do
    [ -e "$f" ] || continue
    echo "F|$(basename "$f")|$(head -1 "$f" | cut -c1-150)"
  done
fi
EOF
}

secs() {   # "1-02:03:04" | "1:17:09" | "0:12" -> seconds
  local t="$1" d=0 h=0 m=0 s=0 a b c
  [[ "$t" == *-* ]] && { d=${t%%-*}; t=${t#*-}; }
  IFS=: read -r a b c <<<"$t"
  if [ -n "${c:-}" ]; then h=$a; m=$b; s=$c; else m=${a:-0}; s=${b:-0}; fi
  echo $(( 10#$d*86400 + 10#$h*3600 + 10#$m*60 + 10#${s%%.*} ))
}

declare -A STATE      # pending | running | done
declare -A SEEN_FAIL  # slot-runner failure markers already known (those present at the first check are not reported)
declare -i FAILED=0 LEFT=${#JOBS[@]} POLLNO=0
NOW() { date +%H:%M:%S; }
for j in "${JOBS[@]}"; do STATE[$j]=pending; done
T0=$(date +%s)
over() { [ $(( $(date +%s) - T0 )) -gt $(( MAXH * 3600 )) ]; }

show_logs() {   # $1 job  $2 workdir  $3 number of lines
  { printf 'J=%q W=%q N=%q\n' "$1" "$2" "$3"; cat <<'EOF3'
cd "$W" 2>/dev/null || exit 0
for f in logs/*_"$J".err logs/*_"$J".out; do
  [ -s "$f" ] && { echo "---- $W/$f (last $N lines)"; grep -v -E '^(Copyright|All rights|Various|This container|By pulling|https://developer|NVIDIA Release|PyTorch Version|=+$|== PyTorch|$)' "$f" | tail -n "$N" | cut -c1-240; }
done
EOF3
  } | ssh -o BatchMode=yes -o ConnectTimeout=20 "$HOST" 'bash -l -s' 2>/dev/null
}

show_task_log() {   # $1 failed-marker id
  { printf 'ID=%q WORKDIR=%q\n' "$1" "$WORKDIR"; cat <<'EOF2'
cd "$(eval echo "$WORKDIR")" 2>/dev/null || exit 0
lg=$(ls -t logs/task_${ID}_*.log 2>/dev/null | head -1)
[ -n "$lg" ] && tail -n 8 "$lg" | cut -c1-220
EOF2
  } | ssh -o BatchMode=yes -o ConnectTimeout=20 "$HOST" 'bash -l -s' 2>/dev/null
}

while true; do
  OUT=$(poll) || OUT=""
  case "$OUT" in *"T|ok"*) ;; *) echo "$(NOW) * no answer from $HOST (connection lost?)"; exit 3 ;; esac
  alive=0; fast=0
  while IFS='|' read -r kind a b c d e f g h; do
    case "$kind" in
      Q)  # a=job b=state c=used d=node
        alive=$((alive+1))
        [ "${STATE[$a]:-done}" = "done" ] && continue
        if [ "$b" = "RUNNING" ]; then
          if [ "${STATE[$a]}" = "pending" ]; then STATE[$a]=running; echo "$(NOW) $a STARTED on $d"; fi
          if [ "$(secs "$c")" -ge $(( WINDOW * 60 )) ]; then
            echo "$(NOW) $a OK survived $WINDOW min (still RUNNING)"; STATE[$a]=done; LEFT=$((LEFT-1))
          else fast=1
          fi
        fi ;;
      A)  # a=job b=state c=exit d=elapsed e=node f=name g=workdir h=start
        [ "${STATE[$a]:-done}" = "done" ] && continue
        st="${b%% *}"
        case "$st" in
          ""|PENDING|RUNNING|COMPLETING|CONFIGURING|REQUEUED|SUSPENDED) continue ;;   # sacct not caught up yet
          COMPLETED)
            STATE[$a]=done; LEFT=$((LEFT-1))
            if [ "$(secs "$d")" -lt $(( WINDOW * 60 )) ]; then
              echo "$(NOW) $a ENDED EARLY (inspect): $st exit=$c after $d on $e (job $f)"; show_logs "$a" "$g" 12
            else
              echo "$(NOW) $a ENDED $st exit=$c after $d"
            fi ;;
          *)
            STATE[$a]=done; LEFT=$((LEFT-1)); FAILED=$((FAILED+1))
            echo "$(NOW) $a FAILED early: $st exit=$c after $d on $e (job $f)"; show_logs "$a" "$g" 25 ;;
        esac ;;
      F)  # a=marker id b=first line of the marker
        [ -n "${SEEN_FAIL[$a]:-}" ] && continue
        SEEN_FAIL[$a]=1
        if [ "$POLLNO" -gt 0 ]; then echo "$(NOW) TASK-FAILED $a: $b"; show_task_log "$a"; fi ;;
    esac
  done <<<"$OUT"
  POLLNO=$((POLLNO+1))
  if [ "$LEFT" -le 0 ] && { [ "$TASKS" != "1" ] || [ "$alive" -eq 0 ]; }; then
    [ "$TASKS" = "1" ] && echo "$(NOW) no listed job is queued or running any more"
    break
  fi
  if over; then
    for j in "${JOBS[@]}"; do [ "${STATE[$j]}" = "pending" ] && echo "$(NOW) $j STILL-PENDING after $MAXH h (not an error)"; done
    break
  fi
  if [ "$fast" -eq 1 ] && [ "$FAST" -gt 0 ]; then sleep "$FAST"; else sleep "$POLL"; fi
done
[ "$FAILED" -gt 0 ] && exit 2
exit 0
