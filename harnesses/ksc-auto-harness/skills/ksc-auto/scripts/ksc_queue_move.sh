#!/bin/bash
# Re-order the UNSTARTED lines of a live slot-runner queue ON THE CLUSTER: move the first N lines that match a regex to the top of the
# queue or in front of another line. The lines keep their exact text (their claim ids are the md5 of the line), the file is replaced
# atomically (build a temp file, then mv), lines that are running, done or failed never move.
#
# Usage:  ksc_queue_move.sh [--dry-run] [--count N] [--before ANCHOR_REGEX] <remote_workdir> <queue_file> <REGEX>
#   REGEX          (awk, extended) the lines to move, e.g. '--run-id tscale3M_R-v2rich'; avoid backslashes
#   --count N      move only the first N unstarted matching lines (default: all of them)
#   --before RE    put them in front of the first queue line that matches RE and is not itself moved (default: the top of the queue)
#   --dry-run      print what would move, leave the queue untouched
# Typical uses: put short tasks in front when a slot job nears the end of its walltime (a task that outlives its job is cut and starts
# again from scratch), or put the follow-up experiment that the last result called for in front of a long backlog.
# A slot claims the first unstarted line within seconds of becoming free, so a re-order only helps lines nobody has claimed yet:
# look at results/.claims first (ksc_queue_head.sh style listing) and re-order BEFORE the slots free up.
# Host: $KSC_HOST (default "neuron")
set -eu
HOST="${KSC_HOST:-neuron}"
DRY=0; COUNT=0; BEFORE=""
while :; do
  case "${1:-}" in
    --dry-run) DRY=1; shift ;;
    --count) COUNT="${2:?--count needs a number}"; shift 2 ;;
    --before) BEFORE="${2:?--before needs a pattern}"; shift 2 ;;
    *) break ;;
  esac
done
WORKDIR="${1:?usage: ksc_queue_move.sh [--dry-run] [--count N] [--before RE] <remote_workdir> <queue_file> <REGEX>}"
QUEUE="${2:?queue file}"
PAT="${3:?regex of the lines to move}"
{
  printf 'WORKDIR=%q\nQUEUE=%q\nPAT=%q\nBEFORE=%q\nCOUNT=%q\nDRY=%q\n' "$WORKDIR" "$QUEUE" "$PAT" "$BEFORE" "$COUNT" "$DRY"
  cat <<'EOF'
case "$WORKDIR" in /*) ;; *) WORKDIR="/scratch/$USER/$WORKDIR" ;; esac
cd "$WORKDIR" || { echo "no such directory: $WORKDIR"; exit 1; }
set -eu
exec 9>>"$QUEUE.writer.lock"
flock -x 9
[ -s "$QUEUE" ] || { echo "queue $QUEUE is missing or empty"; exit 1; }
T=".queue_move.$$"
: > "$T.nums"
k=0
for n in $(awk -v p="$PAT" '$0 ~ p { print NR }' "$QUEUE"); do
  [ "$COUNT" -gt 0 ] && [ "$k" -ge "$COUNT" ] && break
  raw=$(sed -n "${n}p" "$QUEUE")
  id=$(printf '%s' "$raw" | md5sum | cut -c1-16)
  if [ ! -e "results/.done/$id" ] && [ ! -e "results/.failed/$id" ] && [ ! -e "results/.claims/$id" ]; then
    echo "$n" >> "$T.nums"; k=$((k+1))
  fi
done
if [ "$k" -eq 0 ]; then echo "no unstarted line matches: queue unchanged"; rm -f "$T.nums"; exit 0; fi
awk -v nums="$(tr '\n' ' ' < "$T.nums")" -v before="$BEFORE" '
  BEGIN { m = split(nums, a, " "); for (i = 1; i <= m; i++) pick[a[i]] = 1 }
  { if (NR in pick) moved[++nm] = $0; else rest[++nr] = $0 }
  END {
    if (before == "") { for (i = 1; i <= nm; i++) print moved[i]; for (i = 1; i <= nr; i++) print rest[i] }
    else { done = 0
           for (i = 1; i <= nr; i++) { if (!done && rest[i] ~ before) { for (j = 1; j <= nm; j++) print moved[j]; done = 1 } print rest[i] }
           if (!done) for (j = 1; j <= nm; j++) print moved[j] }
  }' "$QUEUE" > "$T.new"
old=$(wc -l < "$QUEUE"); new=$(wc -l < "$T.new")
if [ "$old" != "$new" ]; then echo "line count changed ($old -> $new): queue unchanged"; rm -f "$T.nums" "$T.new"; exit 1; fi
echo "moving $k unstarted line(s); first ones:"
for n in $(head -n 3 "$T.nums"); do sed -n "${n}p" "$QUEUE" | grep -o -- '--run-id [^ ]*' | head -1 | cut -c1-110; done
if [ "$DRY" = "1" ]; then echo "DRY RUN: queue unchanged"; else mv -f "$T.new" "$QUEUE"; echo "queue $QUEUE re-ordered ($new lines)"; fi
rm -f "$T.nums" "$T.new"
EOF
} | ssh -o BatchMode=yes -o ConnectTimeout=20 "$HOST" 'bash -l -s'
