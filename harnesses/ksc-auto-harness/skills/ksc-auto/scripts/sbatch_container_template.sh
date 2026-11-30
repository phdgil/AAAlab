#!/bin/bash
# Template: one GPU job inside the site NGC PyTorch container on Neuron (verified 2026-11-27).
# Copy, edit the marked lines, then:  ksc_submit.sh <remote_workdir> ksc/this_script.sh
#
# Rules this template encodes (each one was a real failure before):
#  - --comment="field=<field>;appl=<program>" is mandatory (list: run `showappl` on the login node).
#  - Submit from a directory under /scratch/$USER; logs/ must exist before submission.
#  - No `set -u` (module and conda init scripts read unset variables), no #PBS lines.
#  - `module load ngc/pytorch:24.12-py3` turns python/pip into `singularity run --cleanenv ...`,
#    which DROPS the host environment. Export what python needs as SINGULARITYENV_<NAME>.
#  - Do not set CUDA_VISIBLE_DEVICES: --gres=gpu:N lets Slurm assign the GPUs.
#SBATCH -J EDIT_job_name
#SBATCH -p amd_a100nv_8              # EDIT: see the partition table in SKILL.md
#SBATCH --nodes=1
#SBATCH --ntasks-per-node=1
#SBATCH --cpus-per-task=8            # EDIT
#SBATCH --gres=gpu:1                 # EDIT
#SBATCH --time=02:00:00              # EDIT: max 2-00:00:00 on every Neuron partition
#SBATCH --comment="field=sciai;appl=pytorch"
#SBATCH -o logs/%x_%j.out
#SBATCH -e logs/%x_%j.err

set -eo pipefail
cd "${SLURM_SUBMIT_DIR:?must be submitted with sbatch}"
mkdir -p logs results

module purge
module load ngc/pytorch:24.12-py3

export SINGULARITYENV_OMP_NUM_THREADS="${SLURM_CPUS_PER_TASK:-8}"
export SINGULARITYENV_PYTHONUNBUFFERED=1
export SINGULARITYENV_HF_HOME="/scratch/$USER/.cache/huggingface"
# Project-local packages (e.g. transformers 4.x built into ./pylibs by `pip install --target pylibs ...`).
if [ -d "$PWD/pylibs" ]; then export SINGULARITYENV_PYTHONPATH="$PWD/pylibs"; fi

echo "[$(date)] job=$SLURM_JOB_ID host=$(hostname)"
nvidia-smi --query-gpu=index,name,memory.used,memory.total --format=csv

python EDIT_your_script.py   # EDIT
echo "[$(date)] exit=$?"
