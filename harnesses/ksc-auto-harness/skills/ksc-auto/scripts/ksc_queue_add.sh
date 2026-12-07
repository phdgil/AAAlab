#!/bin/bash
# Add task lines to a shared slot-runner queue file ON THE CLUSTER, atomically (build a temp file, then mv).
# Slot jobs re-read the queue while running, so tasks can be appended at any time; an in-place overwrite
# (e.g. a tar upload of tasks/) could be read half-written, and an old-style slot job that sees an
# empty list would exit for good.
#
# Usage:  ksc_queue_add.sh [--top | --before REGEX] [--remove REGEX] <remote_workdir> <queue_file_relative_to_workdir> <local_lines_file>
#   --top            put the new lines at the TOP of the queue (higher priority) instead of the end
#   --before PATTERN insert the new lines just before the first queue line that matches the (awk, extended) regex PATTERN
#                    (appended at the end when nothing matches). Avoid backslashes in PATTERN.
#   --remove PATTERN first drop the queue lines matching the (awk, extended) regex PATTERN, then add the new lines. Use it to
#                    replace lines that have NOT started yet; never remove lines that are running or done (their markers stay,
#                    but the line is gone). Removed lines do not count as duplicates of the new ones.
#   --unstarted      with --remove: drop only lines that have NOT started (no results/.done, .failed or .claims marker for the md5 of
#                    the line); lines that are running or finished stay. Use it for every --remove on a live queue.
#   --dry-run        build the new queue, print what would change (counts, first removed lines), leave the queue untouched
# Lines already in the queue (ignoring a trailing CR) are skipped, so the command is idempotent.
# Lines are normalised to LF. Existing lines are never rewritten (their claim ids are md5 of the line).
# Host: $KSC_HOST (default "neuron")
set -eu
HOST="${KSC_HOST:-neuron}"
TOP=0; BEFORE=""; REMOVE=""; UNSTARTED=0; DRY=0
while :; do
  case "${1:-}" in
    --top) TOP=1; shift ;;
    --before) BEFORE="${2:?--before needs a pattern}"; shift 2 ;;
    --remove) REMOVE="${2:?--remove needs a pattern}"; shift 2 ;;
    --unstarted) UNSTARTED=1; shift ;;
    --dry-run) DRY=1; shift ;;
    *) break ;;
  esac
done
WORKDIR="${1:?usage: ksc_queue_add.sh [--top|--before RE] [--remove RE] <remote_workdir> <queue_file> <local_lines_file>}"
QUEUE="${2:?queue file}"
NEW="${3:?local lines file}"
[ -s "$NEW" ] || { echo "no lines in $NEW" >&2; exit 1; }
{
  printf 'WORKDIR=%q\nQUEUE=%q\nTOP=%q\nBEFORE=%q\nREMOVE=%q\nUNSTARTED=%q\nDRY=%q\n' "$WORKDIR" "$QUEUE" "$TOP" "$BEFORE" "$REMOVE" "$UNSTARTED" "$DRY"
  cat <<'EOF'
case "$WORKDIR" in /*) ;; *) WORKDIR="/scratch/$USER/$WORKDIR" ;; esac
cd "$WORKDIR" || { echo "no such directory: $WORKDIR"; exit 1; }
set -eu
mkdir -p "$(dirname "$QUEUE")"
# All editors lock the same stable inode while reading and replacing this queue.
exec 9>>"$QUEUE.writer.lock"
flock -x 9
[ -e "$QUEUE" ] || : > "$QUEUE"
T=".queue_add.$$"
cat > "$T.in" <<'__KSC_LINES__'
EOF
  tr -d '\r' < "$NEW"
  echo "__KSC_LINES__"
  cat <<'EOF'
: > "$T.gone"
if [ -n "$REMOVE" ] && [ "$UNSTARTED" = "1" ]; then
  : > "$T.base"
  while IFS= read -r raw || [ -n "$raw" ]; do
    if printf '%s' "$raw" | awk -v rm="$REMOVE" '{ exit !($0 ~ rm) }'; then
      id=$(printf '%s' "$raw" | md5sum | cut -c1-16)
      if [ -e "results/.done/$id" ] || [ -e "results/.failed/$id" ] || [ -e "results/.claims/$id" ]; then printf '%s\n' "$raw" >> "$T.base"
      else printf '%s\n' "$raw" >> "$T.gone"; fi
    else printf '%s\n' "$raw" >> "$T.base"; fi
  done < "$QUEUE"
elif [ -n "$REMOVE" ]; then awk -v rm="$REMOVE" '$0 !~ rm { print } $0 ~ rm { print > "'"$T.gone"'" }' "$QUEUE" > "$T.base"
else cp "$QUEUE" "$T.base"; fi
removed=$(( $(wc -l < "$QUEUE") - $(wc -l < "$T.base") ))
awk 'FILENAME==ARGV[1] { l=$0; sub(/\r$/,"",l); seen[l]=1; next }
     { l=$0; sub(/\r$/,"",l); if (l!="" && l !~ /^[ \t]*#/ && !(l in seen)) { print l; seen[l]=1 } }' "$T.base" "$T.in" > "$T.add"
n=$(wc -l < "$T.add")
if [ "$n" -gt 0 ] || [ "$removed" -gt 0 ]; then
  if [ "$TOP" = "1" ]; then cat "$T.add" "$T.base" > "$T.new"
  elif [ -n "$BEFORE" ]; then
    awk -v pat="$BEFORE" 'FILENAME==ARGV[1] { add[++na]=$0; next }
         !done && $0 ~ pat { for (i=1;i<=na;i++) print add[i]; done=1 }
         { print }
         END { if (!done) for (i=1;i<=na;i++) print add[i] }' "$T.add" "$T.base" > "$T.new"
  else cat "$T.base" "$T.add" > "$T.new"; fi
  if [ "$DRY" = "1" ]; then echo "DRY RUN: would add $n, remove $removed; queue unchanged. First removed lines:"; head -3 "$T.gone" | cut -c1-200
  else mv -f "$T.new" "$QUEUE"; fi              # atomic replace: readers keep the old or see the new file
fi
rm -f "$T.in" "$T.add" "$T.new" "$T.base" "$T.gone"
echo "added $n new line(s), removed $removed, $QUEUE now has $(wc -l < "$QUEUE") lines (top=$TOP before=${BEFORE:-none})"
EOF
} | ssh -o BatchMode=yes -o ConnectTimeout=20 "$HOST" 'bash -l -s'
