#!/bin/bash
# Add task lines to a shared slot-runner queue file ON THE CLUSTER, atomically (build a temp file, then mv).
# Coordinates with v3 slot runners via exclusive flock on <queue>.writer.lock (runners hold shared flock
# while claiming) and uses Base64-framed payload transport so task lines cannot escape a heredoc.
#
# Usage:  ksc_queue_add.sh [--top | --before REGEX] [--remove REGEX] [--unstarted] [--cpu|--state-suffix SFX] [--dry-run] <remote_workdir> <queue_file_relative_to_workdir> <local_lines_file>
#   --top              put the new lines at the TOP of the queue (higher priority) instead of the end
#   --before PATTERN   insert the new lines just before the first queue line that matches the (awk, extended) regex PATTERN
#                      (appended at the end when nothing matches). Avoid backslashes in PATTERN.
#   --remove PATTERN   first drop the queue lines matching the (awk, extended) regex PATTERN, then add the new lines.
#   --unstarted        with --remove: drop only lines that have NOT started in EITHER GPU (results/.{done,failed,claims})
#                      or CPU (results/.{done_cpu,failed_cpu,claims_cpu}) state namespaces (and whose per-task claim lock
#                      is not held). Use it for every --remove on a live queue.
#   --cpu              alias for --state-suffix _cpu (both GPU and CPU namespaces are always checked for safety)
#   --state-suffix SFX additional runner state suffix (e.g. _cpu) to protect alongside the default namespaces
#   --dry-run          preview changes without creating or modifying the queue file
# Lines already in the queue (ignoring a trailing CR) are skipped, so the command is idempotent.
# Lines are normalised to LF. Existing lines are never rewritten (their claim ids are md5 of the line).
# Host: $KSC_HOST (default "neuron")
set -eu
HOST="${KSC_HOST:-neuron}"
TOP=0; BEFORE=""; REMOVE=""; UNSTARTED=0; DRY=0; STATE_SUFFIX=""
while :; do
  case "${1:-}" in
    --top) TOP=1; shift ;;
    --before) [ $# -ge 2 ] || { echo "--before needs a pattern" >&2; exit 64; }; BEFORE="$2"; shift 2 ;;
    --remove) [ $# -ge 2 ] || { echo "--remove needs a pattern" >&2; exit 64; }; REMOVE="$2"; shift 2 ;;
    --unstarted) UNSTARTED=1; shift ;;
    --cpu) STATE_SUFFIX="_cpu"; shift ;;
    --state-suffix) [ $# -ge 2 ] || { echo "--state-suffix needs a suffix" >&2; exit 64; }; STATE_SUFFIX="$2"; shift 2 ;;
    --dry-run) DRY=1; shift ;;
    *) break ;;
  esac
done
WORKDIR="${1:?usage: ksc_queue_add.sh [--top|--before RE] [--remove RE] [--unstarted] [--cpu] [--dry-run] <remote_workdir> <queue_file> <local_lines_file>}"
QUEUE="${2:?queue file}"
NEW="${3:?local lines file}"
[ -s "$NEW" ] || { echo "no lines in $NEW" >&2; exit 1; }
[[ "$STATE_SUFFIX" =~ ^[A-Za-z0-9_]*$ ]] || { echo "invalid --state-suffix: $STATE_SUFFIX" >&2; exit 64; }

# Framed Base64 payload (CR stripped + trailing LF guaranteed); fail closed on read error.
set -o pipefail
NEW_CLEAN="$(tr -d '\r' < "$NEW")"
NEW_B64="$(printf '%s\n' "$NEW_CLEAN" | base64 -w0)"
{
  printf 'WORKDIR=%q\nQUEUE=%q\nTOP=%q\nBEFORE=%q\nREMOVE=%q\nUNSTARTED=%q\nDRY=%q\nSTATE_SUFFIX=%q\nNEW_B64=%q\n' \
    "$WORKDIR" "$QUEUE" "$TOP" "$BEFORE" "$REMOVE" "$UNSTARTED" "$DRY" "$STATE_SUFFIX" "$NEW_B64"
  cat <<'EOF'
WORKDIR="${WORKDIR//\$USER/$USER}"
case "$WORKDIR" in /*) ;; *) WORKDIR="/scratch/$USER/$WORKDIR" ;; esac
cd "$WORKDIR" || { echo "no such directory: $WORKDIR" >&2; exit 1; }
set -eu

# Validate awk regexes up front so malformed patterns fail closed instead of silently non-matching.
if [ -n "$REMOVE" ]; then
  if ! awk -v re="$REMOVE" 'BEGIN { "" ~ re }' </dev/null 2>/dev/null; then
    echo "invalid --remove regex: $REMOVE" >&2; exit 2
  fi
fi
if [ -n "$BEFORE" ]; then
  if ! awk -v re="$BEFORE" 'BEGIN { "" ~ re }' </dev/null 2>/dev/null; then
    echo "invalid --before regex: $BEFORE" >&2; exit 2
  fi
fi

T="$(mktemp -d "${TMPDIR:-/tmp}/.queue_add.XXXXXX")"
cleanup_tmp() { rm -rf "$T" 2>/dev/null || true; }
trap cleanup_tmp EXIT

if [ "$DRY" != "1" ]; then
  mkdir -p "$(dirname "$QUEUE")"
  # Exclusive lock coordinates both concurrent editors and v3 slot-runner claimers (which take shared flock -s).
  exec 9>>"$QUEUE.writer.lock"
  flock -x 9
  [ -e "$QUEUE" ] || : > "$QUEUE"
  SRC_Q="$QUEUE"
else
  if [ -e "$QUEUE" ]; then
    SRC_Q="$QUEUE"
  else
    : > "$T/empty_queue"
    SRC_Q="$T/empty_queue"
  fi
fi

printf '%s' "$NEW_B64" | base64 -d > "$T/in"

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

: > "$T/gone"
# Normalize trailing LF once so wc -l, read, and awk never skew or concatenate on unterminated final lines.
awk '1' "$SRC_Q" > "$T/src_norm"
if [ -n "$REMOVE" ] && [ "$UNSTARTED" = "1" ]; then
  : > "$T/base"
  while IFS= read -r raw || [ -n "$raw" ]; do
    m_rc=0
    printf '%s\n' "$raw" | awk -v rm="$REMOVE" '{ exit ($0 ~ rm ? 0 : 1) }' || m_rc=$?
    if [ "$m_rc" -eq 0 ]; then
      id=$(printf '%s' "$raw" | md5sum | cut -c1-16)
      if task_is_started "$id"; then printf '%s\n' "$raw" >> "$T/base"
      else printf '%s\n' "$raw" >> "$T/gone"; fi
    elif [ "$m_rc" -eq 1 ]; then
      printf '%s\n' "$raw" >> "$T/base"
    else
      echo "regex evaluation error ($m_rc)" >&2; exit 2
    fi
  done < "$T/src_norm"
elif [ -n "$REMOVE" ]; then
  awk -v rm="$REMOVE" -v gone="$T/gone" '$0 !~ rm { print } $0 ~ rm { print > gone }' "$T/src_norm" > "$T/base"
else
  cp "$T/src_norm" "$T/base"
fi

removed=$(( $(wc -l < "$T/src_norm") - $(wc -l < "$T/base") ))
awk 'FILENAME==ARGV[1] { l=$0; sub(/\r$/,"",l); seen[l]=1; next }
     { l=$0; sub(/\r$/,"",l); if (l!="" && l !~ /^[ \t]*#/ && !(l in seen)) { print l; seen[l]=1 } }' "$T/base" "$T/in" > "$T/add"
n=$(wc -l < "$T/add")
if [ "$n" -gt 0 ] || [ "$removed" -gt 0 ]; then
  if [ "$TOP" = "1" ]; then cat "$T/add" "$T/base" > "$T/new"
  elif [ -n "$BEFORE" ]; then
    awk -v pat="$BEFORE" 'FILENAME==ARGV[1] { add[++na]=$0; next }
         !done && $0 ~ pat { for (i=1;i<=na;i++) print add[i]; done=1 }
         { print }
         END { if (!done) for (i=1;i<=na;i++) print add[i] }' "$T/add" "$T/base" > "$T/new"
  else cat "$T/base" "$T/add" > "$T/new"; fi
  if [ "$DRY" = "1" ]; then
    echo "DRY RUN: would add $n, remove $removed; queue unchanged. First removed lines:"
    head -3 "$T/gone" | cut -c1-200
  else
    # Stage temp file in queue's directory so mv is an atomic same-filesystem rename.
    qtmp="$(mktemp "$(dirname "$QUEUE")/.queue_add_stage.XXXXXX")"
    cp "$T/new" "$qtmp"
    mv -f "$qtmp" "$QUEUE"
  fi
fi
final_n=$([ -e "$QUEUE" ] && awk '1' "$QUEUE" | wc -l || echo 0)
echo "added $n new line(s), removed $removed, $QUEUE now has $final_n lines (top=$TOP before=${BEFORE:-none})"
EOF
} | ssh -o BatchMode=yes -o ConnectTimeout=20 "$HOST" 'bash -l -s'
