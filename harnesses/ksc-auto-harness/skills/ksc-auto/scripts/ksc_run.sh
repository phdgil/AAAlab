#!/bin/bash
# Run a local bash script on the cluster login node through the shared SSH connection.
# No password or OTP is ever needed here; the human logs in once (see SKILL.md).
#
# Usage:  ksc_run.sh <local-script.sh> [args...]
# Host:   $KSC_HOST (ssh alias, default "neuron")
#
# The arguments are injected as `set -- ...` at the top of the streamed script. Do NOT pass them on
# the ssh command line: `bash -l` sources the site login profiles first and on Neuron those overwrite
# $1, $2 ..., so command-line arguments silently arrive empty. Commands inside the script that may
# read stdin (sbatch, ssh, python without a file) must be given </dev/null, otherwise they swallow
# the rest of the script.
set -u
HOST="${KSC_HOST:-neuron}"
SCRIPT="${1:?usage: ksc_run.sh <local-script.sh> [args...]}"
shift
{
  if [ "$#" -gt 0 ]; then printf 'set -- '; printf '%q ' "$@"; printf '\n'; fi
  cat "$SCRIPT"
} | ssh -o BatchMode=yes -o ConnectTimeout=20 "$HOST" 'bash -l -s'
