# License Audit - KSC Auto Harness

## Original package content

The skill text (`SKILL.md`), helper shell scripts, installers, validation script and documentation are original content of this harness, contributed to AAAlab and distributed under the repository Apache License 2.0.

## External services and software

No third-party code, binaries, container images, models, datasets or KSC documentation are bundled. User-guide and notice pages are linked, not copied.

The skill refers to, but does not redistribute:

- the KISTI KSC Neuron and Hangang systems and their user guides
- NVIDIA NGC container images (for example `nvcr.io/nvidia/pytorch`), which the cluster's `ngc/...` modules pull when a job runs
- OpenSSH, the Windows Subsystem for Linux, Slurm client commands and Singularity, used where already installed

These keep their own licenses and terms of use. NVIDIA container images are governed by NVIDIA's terms and by the licenses of the software inside them. Use of KSC systems is governed by KSC's own account and usage policies.

## Credentials and account data

No password, OTP, key file, token, account ID or job data is included. The skill never stores or handles a KSC password or OTP; a human logs in and the account ID stays in the user's own `~/.ssh/config`.
