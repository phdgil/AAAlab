#!/bin/bash
# Re-order the UNSTARTED lines of a live slot-runner queue ON THE CLUSTER: move the first N lines that match a regex to the top of the
# queue or in front of another line. Coordinates with v3 slot runners via exclusive flock on <queue>.writer.lock (runners hold shared
# flock while claiming), preserves exact line text and md5 claim ids, and never moves lines running/done/failed in GPU or CPU namespaces.
#
# Usage:  ksc_queue_move.sh [--dry-run] [--count N] [--before ANCHOR_REGEX] [--cpu|--state-suffix SFX] <remote_workdir> <queue_file> <REGEX>
#   REGEX              (awk, extended) the lines to move, e.g. '--run-id exp_fast'; avoid backslashes
#   --count N          move only the first N unstarted matching lines (default: all of them)
#   --before RE        put them in front of the first queue line that matches RE and is not itself moved (default: the top of the queue)
#   --cpu              alias for --state-suffix _cpu (both GPU and CPU namespaces are always checked for safety)
#   --state-suffix SFX additional runner state suffix (e.g. _cpu) to protect alongside the default namespaces
#   --dry-run          print what would move, leave the queue untouched
# Host: $KSC_HOST (default "neuron")
set -eu
HOST="${KSC_HOST:-neuron}"
DRY=0; COUNT=0; BEFORE=""; STATE_SUFFIX=""
while :; do
  case "${1:-}" in
    --dry-run) DRY=1; shift ;;
    --count) [ $# -ge 2 ] || { echo "--count needs a number" >&2; exit 64; }; COUNT="$2"; shift 2 ;;
    --before) [ $# -ge 2 ] || { echo "--before needs a pattern" >&2; exit 64; }; BEFORE="$2"; shift 2 ;;
    --cpu) STATE_SUFFIX="_cpu"; shift ;;
    --state-suffix) [ $# -ge 2 ] || { echo "--state-suffix needs a suffix" >&2; exit 64; }; STATE_SUFFIX="$2"; shift 2 ;;
    *) break ;;
  esac
done
WORKDIR="${1:?usage: ksc_queue_move.sh [--dry-run] [--count N] [--before RE] [--cpu] <remote_workdir> <queue_file> <REGEX>}"
QUEUE="${2:?queue file}"
PAT="${3:?regex of the lines to move}"
[[ "$COUNT" =~ ^[0-9]+$ ]] || { echo "invalid --count: $COUNT" >&2; exit 64; }
COUNT=$((10#$COUNT))
[[ "$STATE_SUFFIX" =~ ^[A-Za-z0-9_]*$ ]] || { echo "invalid --state-suffix: $STATE_SUFFIX" >&2; exit 64; }
{
  printf 'WORKDIR=%q\nQUEUE=%q\nPAT=%q\nBEFORE=%q\nCOUNT=%q\nDRY=%q\nSTATE_SUFFIX=%q\n' \
    "$WORKDIR" "$QUEUE" "$PAT" "$BEFORE" "$COUNT" "$DRY" "$STATE_SUFFIX"
  cat <<'EOF'
WORKDIR="${WORKDIR//\$USER/$USER}"
case "$WORKDIR" in /*) ;; *) WORKDIR="/scratch/$USER/$WORKDIR" ;; esac
cd "$WORKDIR" || { echo "no such directory: $WORKDIR" >&2; exit 1; }
set -eu

if ! awk -v re="$PAT" 'BEGIN { "" ~ re }' </dev/null 2>/dev/null; then
  echo "invalid REGEX: $PAT" >&2; exit 2
fi
if [ -n "$BEFORE" ]; then
  if ! awk -v re="$BEFORE" 'BEGIN { "" ~ re }' </dev/null 2>/dev/null; then
    echo "invalid --before regex: $BEFORE" >&2; exit 2
  fi
fi

[ -s "$QUEUE" ] || { echo "queue $QUEUE is missing or empty" >&2; exit 1; }
if [ "$DRY" != "1" ]; then
  exec 9>>"$QUEUE.writer.lock"
  flock -x 9
fi

T="$(mktemp -d "${TMPDIR:-/tmp}/.queue_move.XXXXXX")"
cleanup_tmp() { rm -rf "$T" 2>/dev/null || true; }
trap cleanup_tmp EXIT

task_is_started() {
  local id="$1" sfx lf
  local suffixes=("" "_cpu")
  if [ -n "$STATE_SUFFIX" ] && [ "$STATE_SUFFIX" != "_cpu" ]; then
    suffixes+=("$STATE_SUFFIX")
  fi
  for sfx in "${suffixes[@]}"; do
    if [ -e "results/.done${sfx}/${id}" ] || [ -e "results/.failed${sfx}/${id}" ] || [ -e "results/.claims${sfx}/${id}" ]; then
      return 0
    fi
    lf="results/.claim_locks${sfx}/${id}"
    if [ -e "$lf" ] && command -v flock >/dev/null 2>&1; then
      if ! ( exec 8<"$lf" && flock -n 8 ) 2>/dev/null; then
        return 0
      fi
    fi
  done
  return 1
}

: > "$T/nums"
awk '1' "$QUEUE" > "$T/src_norm"
k=0
for n in $(awk -v p="$PAT" '$0 ~ p { print NR }' "$T/src_norm"); do
  [ "$COUNT" -gt 0 ] && [ "$k" -ge "$COUNT" ] && break
  raw=$(sed -n "${n}p" "$T/src_norm")
  id=$(printf '%s' "$raw" | md5sum | cut -c1-16)
  if ! task_is_started "$id"; then
    echo "$n" >> "$T/nums"; k=$((k+1))
  fi
done
if [ "$k" -eq 0 ]; then echo "no unstarted line matches: queue unchanged"; exit 0; fi
awk -v nums="$(tr '\n' ' ' < "$T/nums")" -v before="$BEFORE" '
  BEGIN { m = split(nums, a, " "); for (i = 1; i <= m; i++) pick[a[i]] = 1 }
  { if (NR in pick) moved[++nm] = $0; else rest[++nr] = $0 }
  END {
    if (before == "") { for (i = 1; i <= nm; i++) print moved[i]; for (i = 1; i <= nr; i++) print rest[i] }
    else { done = 0
           for (i = 1; i <= nr; i++) { if (!done && rest[i] ~ before) { for (j = 1; j <= nm; j++) print moved[j]; done = 1 } print rest[i] }
           if (!done) for (j = 1; j <= nm; j++) print moved[j] }
  }' "$T/src_norm" > "$T/new"
old=$(wc -l < "$T/src_norm"); new=$(wc -l < "$T/new")
if [ "$old" != "$new" ]; then echo "line count changed ($old -> $new): queue unchanged" >&2; exit 1; fi
echo "moving $k unstarted line(s); first ones:"
for n in $(head -n 3 "$T/nums"); do sed -n "${n}p" "$T/src_norm" | cut -c1-110; done
if [ "$DRY" = "1" ]; then
  echo "DRY RUN: queue unchanged"
else
  qtmp="$(mktemp "$(dirname "$QUEUE")/.queue_move_stage.XXXXXX")"
  cp "$T/new" "$qtmp"
  mv -f "$qtmp" "$QUEUE"
  echo "queue $QUEUE re-ordered ($new lines)"
fi
EOF
} | ssh -o BatchMode=yes -o ConnectTimeout=20 "$HOST" 'bash -l -s'
