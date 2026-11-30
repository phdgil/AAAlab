#!/bin/bash
# Copy a local directory to the cluster scratch area with tar over the shared SSH connection
# (no OTP needed). CRLF line endings in *.sh/*.py/*.yaml/*.yml are normalised to LF on the
# remote copy because Windows checkouts often contain CRLF and that breaks bash scripts.
#
# Usage:  ksc_upload.sh <local_dir> <remote_dir>
#   remote_dir is relative to /scratch/$USER (or absolute under /scratch or /appsdata).
# Env:    KSC_UPLOAD_EXCLUDE="./logs ./tasks/queue.txt"  extra tar --exclude patterns (space separated).
#         Exclude a live slot-runner queue file: overwriting it in place can be read half-written
#         (append with ksc_queue_add.sh instead).
# Host:   $KSC_HOST (default "neuron")
set -eu
HOST="${KSC_HOST:-neuron}"
SRC="${1:?usage: ksc_upload.sh <local_dir> <remote_dir>}"
DST="${2:?usage: ksc_upload.sh <local_dir> <remote_dir>}"
case "$DST" in
  /*) ;;
  *) DST="$(ssh -o BatchMode=yes "$HOST" 'echo /scratch/$USER')/$DST" ;;
esac
ssh -o BatchMode=yes "$HOST" "mkdir -p '$DST'"
EXCL=(); for e in ${KSC_UPLOAD_EXCLUDE:-}; do EXCL+=("--exclude=$e"); done   # e.g. KSC_UPLOAD_EXCLUDE="./logs ./tasks/queue.txt"
tar czf - -C "$SRC" --exclude=.git --exclude=__pycache__ --exclude='*.pyc' "${EXCL[@]}" . \
  | ssh -o BatchMode=yes "$HOST" "tar xzf - -C '$DST'"
ssh -o BatchMode=yes "$HOST" "find '$DST' -type f \( -name '*.sh' -o -name '*.py' -o -name '*.yaml' -o -name '*.yml' \) -exec sed -i 's/\r\$//' {} + ; echo uploaded to '$DST'"
