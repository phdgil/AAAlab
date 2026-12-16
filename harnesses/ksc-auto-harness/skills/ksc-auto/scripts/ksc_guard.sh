#!/bin/bash
# Legacy/manual early-failure guard for standalone non-slot jobs (polls squeue every 30 min by default).
# PREFERRED for slot-runner and multi-host agent monitoring: use ksc_watch_events.sh (0 squeue calls),
# which wakes immediately on compute-node JOB_START / TASK_FAIL / JOB_EXIT / QUEUE_DRAINED markers under results/.events_mds/.
#
# Usage:  ksc_guard.sh [--window MIN] [--poll SEC] [--fast SEC] [--max-hours H] [--tasks [--workdir DIR]] <jobid> [<jobid> ...]
#   --window MIN     minutes a started job must survive to count as "OK" (default 10)
#   --poll SEC       seconds between checks (default 1800 = 30 minutes)
#   --fast SEC       optional, off by default: seconds between checks while a job is inside its first WINDOW minutes
#   --max-hours H    stop watching after H hours in total (default 72)
#   --tasks          slot-runner jobs: keep running while any listed job is alive and report results/.failed* markers
#   --workdir DIR    remote project dir holding results/.failed* and logs/ (default /scratch/$USER/project)
# Exit codes:
#   0 = all listed jobs verified OK or ended normally
#   2 = at least one job failed early or scheduler query failed
#   3 = connection to cluster lost
#   4 = --max-hours timeout reached with unverified/pending jobs remaining
# Host: $KSC_HOST (default "neuron").
set -u
HOST="${KSC_HOST:-neuron}"
WINDOW=10; POLL=1800; FAST=0; MAXH=72; TASKS=0; WORKDIR='/scratch/$USER/project'
while [ $# -gt 0 ]; do
  case "$1" in
    --window) [ $# -ge 2 ] || { echo "--window requires a value" >&2; exit 64; }; WINDOW="$2"; shift 2 ;;
    --poll) [ $# -ge 2 ] || { echo "--poll requires a value" >&2; exit 64; }; POLL="$2"; shift 2 ;;
    --fast) [ $# -ge 2 ] || { echo "--fast requires a value" >&2; exit 64; }; FAST="$2"; shift 2 ;;
    --max-hours) [ $# -ge 2 ] || { echo "--max-hours requires a value" >&2; exit 64; }; MAXH="$2"; shift 2 ;;
    --tasks) TASKS=1; shift ;;
    --workdir) [ $# -ge 2 ] && [[ "$2" != -* ]] || { echo "--workdir requires a path value" >&2; exit 64; }; WORKDIR="$2"; shift 2 ;;
    --) shift; break ;;
    -*) echo "unknown option $1" >&2; exit 64 ;;
    *) break ;;
  esac
done
[ $# -ge 1 ] || { sed -n '2,20p' "$0"; exit 64; }
[[ "$WINDOW" =~ ^[0-9]+$ ]] || { echo "invalid --window: $WINDOW" >&2; exit 64; }
[[ "$POLL" =~ ^[0-9]+$ ]] && [ "$((10#$POLL))" -ge 1 ] || { echo "invalid --poll: $POLL" >&2; exit 64; }
[[ "$FAST" =~ ^[0-9]+$ ]] || { echo "invalid --fast: $FAST" >&2; exit 64; }
[[ "$MAXH" =~ ^[0-9]+$ ]] && [ "$((10#$MAXH))" -ge 1 ] || { echo "invalid --max-hours: $MAXH" >&2; exit 64; }

# Normalize decimal values explicitly so leading zeros (e.g. 08) never trigger octal arithmetic errors.
WINDOW=$((10#$WINDOW))
POLL=$((10#$POLL))
FAST=$((10#$FAST))
MAXH=$((10#$MAXH))

# Deduplicate job IDs so LEFT matches unique tracked jobs cleanly.
JOBS=()
declare -A _SEEN_JOB=()
for j in "$@"; do
  [[ "$j" =~ ^[0-9]+(_[0-9]+)?$ ]] || { echo "invalid job id: $j" >&2; exit 64; }
  if [ -z "${_SEEN_JOB[$j]:-}" ]; then
    _SEEN_JOB[$j]=1
    JOBS+=("$j")
  fi
done

remote() {   # stream a script to the login node (one ssh session per call)
  { printf 'JOBS=('; printf '%q ' "${JOBS[@]}"; printf ')\nWORKDIR=%q\nTASKS=%q\n' "$WORKDIR" "$TASKS"; cat; } \
    | ssh -o BatchMode=yes -o ConnectTimeout=20 "$HOST" 'bash -l -s' 2>/dev/null
}

poll() {   # Q|job|state|used|node   A|job|state|exit|elapsed|node|name|workdir|start   F|marker id|first line   T|ok or T|err|...
  remote <<'EOF'
WORKDIR="${WORKDIR//\$USER/$USER}"
case "$WORKDIR" in /*) ;; *) WORKDIR="/scratch/$USER/$WORKDIR" ;; esac
q="$(squeue -h -u "$USER" -o "%i|%T|%M|%N" </dev/null 2>&1)"
sq_rc=$?
if [ "$sq_rc" -ne 0 ]; then
  echo "T|err|squeue rc=$sq_rc $(printf '%s' "$q" | tr '\n' ' ' | head -c 160)"
  exit 0
fi
miss=()
for j in "${JOBS[@]}"; do
  s=$(printf '%s\n' "$q" | grep "^$j|" | head -1 || true)
  if [ -n "$s" ]; then echo "Q|$s"; else miss+=("$j"); fi
done
if [ "${#miss[@]}" -gt 0 ]; then
  ac="$(sacct -j "$(IFS=,; echo "${miss[*]}")" -X -n -P -o JobID,State,ExitCode,Elapsed,NodeList,JobName,WorkDir,Start </dev/null 2>&1)"
  ac_rc=$?
  if [ "$ac_rc" -ne 0 ]; then
    echo "T|err|sacct rc=$ac_rc $(printf '%s' "$ac" | tr '\n' ' ' | head -c 160)"
    exit 0
  fi
  [ -n "$ac" ] && printf '%s\n' "$ac" | sed 's/^/A|/'
fi
if [ "$TASKS" = "1" ] && [ -d "$WORKDIR" ]; then
  for ns in gpu cpu; do
    dir="$WORKDIR/results/.failed"
    [ "$ns" = "cpu" ] && dir="$WORKDIR/results/.failed_cpu"
    [ -d "$dir" ] || continue
    for f in "$dir"/*; do
      [ -e "$f" ] || continue
      echo "F|${ns}:$(basename "$f")|$(head -1 "$f" | cut -c1-150)"
    done
  done
fi
echo "T|ok"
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
declare -i FAILED=0 LEFT=${#JOBS[@]} POLLNO=0 TIMED_OUT=0
NOW() { date +%H:%M:%S; }
for j in "${JOBS[@]}"; do STATE[$j]=pending; done
T0=$(date +%s)
DEADLINE=$(( T0 + MAXH * 3600 ))

show_logs() {   # $1 job  $2 workdir  $3 number of lines
  { printf 'J=%q W=%q N=%q\n' "$1" "$2" "$3"; cat <<'EOF3'
W="${W//\$USER/$USER}"
case "$W" in /*) ;; *) W="/scratch/$USER/$W" ;; esac
cd "$W" 2>/dev/null || exit 0
for f in logs/*_"$J".err logs/*_"$J".out; do
  [ -s "$f" ] && { echo "---- $W/$f (last $N lines)"; grep -v -E '^(Copyright|All rights|Various|This container|By pulling|https://developer|NVIDIA Release|PyTorch Version|=+$|== PyTorch|$)' "$f" | tail -n "$N" | cut -c1-240; }
done
EOF3
  } | ssh -o BatchMode=yes -o ConnectTimeout=20 "$HOST" 'bash -l -s' 2>/dev/null
}

show_task_log() {   # $1 ns:failed-marker-id
  local ns="${1%%:*}" id="${1#*:}"
  { printf 'NS=%q ID=%q WORKDIR=%q\n' "$ns" "$id" "$WORKDIR"; cat <<'EOF2'
WORKDIR="${WORKDIR//\$USER/$USER}"
case "$WORKDIR" in /*) ;; *) WORKDIR="/scratch/$USER/$WORKDIR" ;; esac
cd "$WORKDIR" 2>/dev/null || exit 0
if [ "$NS" = "cpu" ]; then
  lg=$(ls -t logs/task_cpu_${ID}_*.log 2>/dev/null | head -1)
else
  lg=$(ls -t logs/task_${ID}_*.log 2>/dev/null | head -1)
fi
[ -n "$lg" ] && tail -n 8 "$lg" | cut -c1-220
EOF2
  } | ssh -o BatchMode=yes -o ConnectTimeout=20 "$HOST" 'bash -l -s' 2>/dev/null
}

while true; do
  OUT=$(poll) || OUT=""
  case "$OUT" in
    *"T|err|"*)
      err_line="$(printf '%s\n' "$OUT" | grep '^T|err|' | head -1)"
      echo "$(NOW) * scheduler query failed on $HOST: ${err_line#T|err|}" >&2
      exit 2 ;;
    *"T|ok"*) ;;
    *)
      echo "$(NOW) * no answer from $HOST (connection lost?)"
      exit 3 ;;
  esac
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
  now_s=$(date +%s)
  rem_s=$(( DEADLINE - now_s ))
  if [ "$rem_s" -le 0 ]; then
    TIMED_OUT=1
    for j in "${JOBS[@]}"; do
      [ "${STATE[$j]}" != "done" ] && echo "$(NOW) $j UNVERIFIED (${STATE[$j]}) after $MAXH h timeout"
    done
    break
  fi
  if [ "$fast" -eq 1 ] && [ "$FAST" -gt 0 ]; then nap=$FAST; else nap=$POLL; fi
  [ "$nap" -gt "$rem_s" ] && nap=$rem_s
  sleep "$nap"
done
[ "$FAILED" -gt 0 ] && exit 2
[ "$TIMED_OUT" -gt 0 ] && exit 4
exit 0
