#!/bin/bash
# Is the shared SSH connection (opened by the human with OTP) still alive?
# Exit 0 = alive, 2 = not alive (stop and ask the human to log in again).
HOST="${KSC_HOST:-neuron}"
if ssh -O check "$HOST" 2>&1 | grep -q "Master running"; then
  ssh -o BatchMode=yes -o ConnectTimeout=20 "$HOST" 'echo "connected as $(whoami) on $(hostname) at $(date +%F\ %T)"'
  exit 0
fi
echo "NO SHARED CONNECTION to $HOST. Do not try to log in yourself (OTP). Ask the human to run: wsl -d Ubuntu-24.04 ssh $HOST" >&2
exit 2
