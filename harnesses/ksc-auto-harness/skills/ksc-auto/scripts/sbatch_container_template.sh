#!/bin/bash
# Template: one GPU job inside the site NGC PyTorch container on Neuron (verified 2026-11-27).
# Copy, edit the marked lines, then:  ksc_submit.sh <remote_workdir> ksc/this_script.sh
#
# Rules this template encodes (each one was a real failure before):
#  - --comment="field=<field>;appl=<program>" is mandatory (list: run `showappl` on the login node).
#  - Submit from a directory under /scratch/$USER; logs/ must exist before submission.
#  - Store ALL files, checkpoints, and caches under /scratch/$USER (100 TB / 4M files),
#    NEVER in $HOME (/home01/$USER has a tight 64 GB / 100,000-file quota).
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

# Keep all caches, configs, and temp files on /scratch/$USER (never $HOME: 64 GB / 100k-file quota).
mkdir -p "/scratch/$USER/.cache/huggingface" "/scratch/$USER/.cache/torch" \
         "/scratch/$USER/.cache/pip" "/scratch/$USER/.cache/matplotlib" \
         "/scratch/$USER/.cache/singularity" "/scratch/$USER/.config" "/scratch/$USER/.tmp"
export SINGULARITY_CACHEDIR="/scratch/$USER/.cache/singularity"
export SINGULARITY_TMPDIR="/scratch/$USER/.tmp"
export APPTAINER_CACHEDIR="/scratch/$USER/.cache/singularity"
export APPTAINER_TMPDIR="/scratch/$USER/.tmp"

export SINGULARITYENV_OMP_NUM_THREADS="${SLURM_CPUS_PER_TASK:-8}"
export SINGULARITYENV_PYTHONUNBUFFERED=1
export SINGULARITYENV_PYTHONIOENCODING=utf-8
export SINGULARITYENV_XDG_CACHE_HOME="/scratch/$USER/.cache"
export SINGULARITYENV_XDG_CONFIG_HOME="/scratch/$USER/.config"
export SINGULARITYENV_HF_HOME="/scratch/$USER/.cache/huggingface"
export SINGULARITYENV_TORCH_HOME="/scratch/$USER/.cache/torch"
export SINGULARITYENV_PIP_CACHE_DIR="/scratch/$USER/.cache/pip"
export SINGULARITYENV_MPLCONFIGDIR="/scratch/$USER/.cache/matplotlib"
export SINGULARITYENV_WANDB_DIR="/scratch/$USER/.cache"
export SINGULARITYENV_TMPDIR="/scratch/$USER/.tmp"
# Project-local packages (e.g. transformers 4.x built into ./pylibs by `pip install --target pylibs ...`).
if [ -d "$PWD/pylibs" ]; then export SINGULARITYENV_PYTHONPATH="$PWD/pylibs"; fi

echo "[$(date)] job=$SLURM_JOB_ID host=$(hostname)"
nvidia-smi --query-gpu=index,name,memory.used,memory.total --format=csv

python EDIT_your_script.py   # EDIT
echo "[$(date)] exit=$?"
