#!/bin/bash
# Where are free GPUs and cores right now? One line per GPU node: partition, state, cores and GPUs allocated/total.
# Read-only (scontrol). Run it through the shared connection:  ksc_run.sh ksc_free_gpus.sh
#
# Why it exists: `sinfo` shows "mix" for a node with idle cores but all GPUs allocated, and a pending job whose estimate says
# "Priority" gives no hint whether any GPU is free. A slot job needs BOTH (1 GPU + 8 cores per slot), so look for nodes where
# gpu alloc < total AND cpu alloc leaves 8 cores per free GPU. Partitions you may not use (knpa, koni, robot, nims, nmsc, ...)
# are listed too; ignore them (sbatch refuses them). If GPUs are free in a partition but the job stays pending with reason
# QOSMaxJobsPerUserLimit, the per-user running-job cap of that QoS is the limit: ask for more GPUs in that one job next time.
echo "== node partition state cpu(alloc/total) gpu(alloc/total)"
scontrol show node -o </dev/null 2>/dev/null | awk '
{
  n=""; st=""; cpuA=0; cpuT=0; gA=0; gT=0; part=""
  for (i=1;i<=NF;i++) {
    if ($i ~ /^NodeName=/) { split($i,a,"="); n=a[2] }
    if ($i ~ /^State=/) { split($i,a,"="); st=a[2] }
    if ($i ~ /^Partitions=/) { split($i,a,"="); part=a[2] }
    if ($i ~ /^CPUAlloc=/) { split($i,a,"="); cpuA=a[2] }
    if ($i ~ /^CPUTot=/) { split($i,a,"="); cpuT=a[2] }
    if ($i ~ /^CfgTRES=/) { if (match($i,/gres\/gpu=[0-9]+/)) { s=substr($i,RSTART,RLENGTH); split(s,b,"="); gT=b[2] } }
    if ($i ~ /^AllocTRES=/) { if (match($i,/gres\/gpu=[0-9]+/)) { s=substr($i,RSTART,RLENGTH); split(s,b,"="); gA=b[2] } }
  }
  if (gT>0) printf "%s %s %s cpu=%d/%d gpu=%d/%d\n", n, part, st, cpuA, cpuT, gA, gT
}' | sort -k2,2 -k1,1
date '+now %T'
