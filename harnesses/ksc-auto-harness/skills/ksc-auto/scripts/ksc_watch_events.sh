#!/usr/bin/env bash
# Zero-squeue, compute-node event-driven KSC job watcher.
#
# Replaces periodic squeue polling completely:
#   - ZERO squeue / sacct / slurmctld RPC calls while waiting.
#   - ZERO remote writes on /scratch (strictly read-only remote Python reader).
#   - Enforces ControlMaster-only multiplexing via -o ControlMaster=no -o ProxyCommand=false
#     (zero fresh TCP transport or auth fallback if a master socket drops).
#   - Framed stdin JSON config transport and file-based local JSON handling (zero MAX_ARG_STRLEN
#     command-line limit) with lossless epoch-based watermark cursor compaction in EVENT_CURSOR_FILE.
#   - Strict nested cursor schema validation (malformed cursor fails closed with exit 2) and
#     filtered-workdir cursor merging (omitted projects keep their saved cursor state).
#   - Persists per-host initialization boundary (--init-cursor) atomically only after all hosts
#     and EVENT_OUT_FILE delivery succeed.
#   - Refreshes workdir discovery every 20-30s sweep and distinguishes missing dirs vs transient
#     filesystem OSErrors (never false QUEUE_DRAINED on permission errors).
#   - Exits once on the highest-priority event: TASK_FAIL / JOB_EXIT > JOB_START (when
#     WAKE_ON_JOB_START=1) > DONE_MILESTONE > QUEUE_DRAINED (two clean sweeps, ~40-60s);
#     exit 3 on SSH loss, exit 2 on remote/cursor/delivery error.
#
# Usage:
#   KSC_HOSTS="hangang neuron" KSC_WORKDIRS="myproject" bash scripts/ksc_watch_events.sh
#   bash scripts/ksc_watch_events.sh --init-cursor   # snapshot fresh boundary before submit
#   bash scripts/ksc_watch_events.sh --reset-cursor  # clear saved local cursor and watch
#
# Environment variables:
#   KSC_HOSTS             Space-separated SSH host aliases (fallback: WATCH_HOSTS, KSC_HOST, "neuron")
#   KSC_WORKDIRS          Optional space/comma-separated project dirs under /scratch/$USER/
#                         (full paths starting with / are used as-is; if omitted, auto-discovers
#                         top-level /scratch/$USER/*/results directories on each host)
#   WAKE_ON_JOB_START     1 (default) to wake on JOB_START for early-failure log checks, 0 to skip
#   WAKE_ON_DONE_DELTA    Wake after N new TASK_DONE markers (default 0 = disabled)
#   KSC_WATCH_SINCE_EPOCH Optional Unix epoch; for an unseen workdir without a cursor, replay any
#                         marker whose leading <epoch>_ is >= KSC_WATCH_SINCE_EPOCH (default 0)
#   EVENT_CURSOR_FILE     Local JSON cursor file (default: ${XDG_CACHE_HOME:-$HOME/.cache}/ksc-auto/event_cursor.json)
#   EVENT_OUT_FILE        Optional local file path to atomically write the emitted event line
set -uo pipefail

INIT_CURSOR_ONLY=0
RESET_CURSOR="${KSC_CURSOR_RESET:-0}"
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) sed -n '2,37p' "$0"; exit 0 ;;
    --init-cursor) INIT_CURSOR_ONLY=1; shift ;;
    --reset-cursor) RESET_CURSOR=1; shift ;;
    *) echo "unknown option: $1" >&2; exit 64 ;;
  esac
done

WATCH_HOSTS="${KSC_HOSTS:-${WATCH_HOSTS:-${KSC_HOST:-neuron}}}"
WATCH_WORKDIRS="${KSC_WORKDIRS:-${KSC_WORKDIR:-}}"
WAKE_ON_JOB_START="${WAKE_ON_JOB_START:-1}"
WAKE_ON_DONE_DELTA="${WAKE_ON_DONE_DELTA:-0}"
WATCH_SINCE_EPOCH="${KSC_WATCH_SINCE_EPOCH:-0}"
EVENT_CURSOR_FILE="${EVENT_CURSOR_FILE:-${XDG_CACHE_HOME:-$HOME/.cache}/ksc-auto/event_cursor.json}"
EVENT_OUT_FILE="${EVENT_OUT_FILE:-}"

# Strict local input validation (reject octal ambiguity, bad flags, leading '-' hosts)
[[ "$WAKE_ON_JOB_START" =~ ^[01]$ ]] || { echo "invalid WAKE_ON_JOB_START (expected 0 or 1): $WAKE_ON_JOB_START" >&2; exit 64; }
[[ "$WAKE_ON_DONE_DELTA" =~ ^[0-9]+$ ]] || { echo "invalid WAKE_ON_DONE_DELTA (expected integer >= 0): $WAKE_ON_DONE_DELTA" >&2; exit 64; }
[[ "$WATCH_SINCE_EPOCH" =~ ^[0-9]+$ ]] || { echo "invalid KSC_WATCH_SINCE_EPOCH (expected integer >= 0): $WATCH_SINCE_EPOCH" >&2; exit 64; }
[[ "$RESET_CURSOR" =~ ^[01]$ ]] || { echo "invalid KSC_CURSOR_RESET (expected 0 or 1): $RESET_CURSOR" >&2; exit 64; }
WAKE_ON_DONE_DELTA=$((10#$WAKE_ON_DONE_DELTA))
WATCH_SINCE_EPOCH=$((10#$WATCH_SINCE_EPOCH))

HOST_LIST=()
for h in $WATCH_HOSTS; do
  [[ "$h" =~ ^[A-Za-z0-9_][A-Za-z0-9._@-]*$ ]] || { echo "invalid SSH host alias: $h" >&2; exit 64; }
  HOST_LIST+=("$h")
done
[ "${#HOST_LIST[@]}" -gt 0 ] || { echo "no hosts specified in KSC_HOSTS" >&2; exit 64; }
command -v python3 >/dev/null 2>&1 || { echo "local python3 is required" >&2; exit 2; }

# Reject delimiter/whitespace-only KSC_WORKDIRS using the exact same Python tokenizer as remote/cursor logic.
if [ -n "$WATCH_WORKDIRS" ]; then
  if ! python3 -c 'import re, sys; sys.exit(0 if any(t for t in re.split(r"[\s,]+", sys.argv[1].strip()) if t) else 1)' "$WATCH_WORKDIRS"; then
    echo "invalid KSC_WORKDIRS (contains only delimiters/whitespace): $WATCH_WORKDIRS" >&2
    exit 64
  fi
fi

if [ "$RESET_CURSOR" = "1" ] && [ -n "$EVENT_CURSOR_FILE" ]; then
  rm -f "$EVENT_CURSOR_FILE" || { echo "ERROR: failed to reset cursor file $EVENT_CURSOR_FILE" >&2; exit 2; }
fi

# Strict nested schema validator: fail closed with exit 2 on any malformed cursor structure.
if [ -n "$EVENT_CURSOR_FILE" ] && [ -e "$EVENT_CURSOR_FILE" ]; then
  if ! python3 - "$EVENT_CURSOR_FILE" <<'PY'
import json, sys

def is_int(v):
    return isinstance(v, int) and not isinstance(v, bool)

p = sys.argv[1]
try:
    obj = json.loads(open(p, "r", encoding="utf-8").read())
except Exception as exc:
    sys.stderr.write(f"ERROR: invalid cursor JSON {p}: {exc}\n")
    sys.exit(2)
if not isinstance(obj, dict):
    sys.stderr.write(f"ERROR: cursor root must be object in {p}\n")
    sys.exit(2)
for host, hval in obj.items():
    if not isinstance(host, str) or not isinstance(hval, dict):
        sys.stderr.write(f"ERROR: cursor entry for host {host!r} must be object\n")
        sys.exit(2)
    if "_host_init_epoch" in hval and not is_int(hval["_host_init_epoch"]):
        sys.stderr.write(f"ERROR: _host_init_epoch for {host!r} must be int\n")
        sys.exit(2)
    wds = hval.get("workdirs", {})
    if not isinstance(wds, dict):
        sys.stderr.write(f"ERROR: workdirs for {host!r} must be object\n")
        sys.exit(2)
    for wd, wval in wds.items():
        if not isinstance(wd, str) or not isinstance(wval, dict):
            sys.stderr.write(f"ERROR: workdir state for {host!r}:{wd!r} must be object\n")
            sys.exit(2)
        for ik in ("wm_epoch", "base_fg", "base_fc", "base_cg", "base_cc"):
            if ik in wval and not is_int(wval[ik]):
                sys.stderr.write(f"ERROR: {ik} for {host!r}:{wd!r} must be int\n")
                sys.exit(2)
        if "ack_above" in wval:
            aa = wval["ack_above"]
            if not isinstance(aa, list) or not all(isinstance(x, str) for x in aa):
                sys.stderr.write(f"ERROR: ack_above for {host!r}:{wd!r} must be list of strings\n")
                sys.exit(2)
PY
  then
    exit 2
  fi
fi

write_event_out() {
  local payload="$1" dir tmp
  [ -n "$EVENT_OUT_FILE" ] || return 0
  if [ -d "$EVENT_OUT_FILE" ]; then
    echo "ERROR: EVENT_OUT_FILE is an existing directory: $EVENT_OUT_FILE" >&2
    return 1
  fi
  dir="$(dirname "$EVENT_OUT_FILE")"
  mkdir -p "$dir" || { echo "ERROR: failed to create EVENT_OUT_FILE dir: $dir" >&2; return 1; }
  tmp="$(mktemp "${dir}/.ksc_event.XXXXXX")" || { echo "ERROR: failed to create temp file in $dir" >&2; return 1; }
  if ! printf '%s\n' "$payload" > "$tmp" || ! mv -f "$tmp" "$EVENT_OUT_FILE"; then
    rm -f "$tmp" 2>/dev/null || true
    echo "ERROR: failed to write EVENT_OUT_FILE: $EVENT_OUT_FILE" >&2
    return 1
  fi
  return 0
}

emit_and_exit() {
  local payload="$1" code="${2:-0}"
  if ! write_event_out "$payload"; then
    exit 2
  fi
  printf '%s\n' "$payload"
  exit "$code"
}

# Preflight: ensure all ControlMaster sockets are alive (zero auth attempts)
DOWN_LIST=""
for h in "${HOST_LIST[@]}"; do
  if ! ssh -n -O check "$h" >/dev/null 2>&1; then
    DOWN_LIST="${DOWN_LIST} ${h}"
  fi
done
if [ -n "$DOWN_LIST" ]; then
  emit_and_exit "EVENT=SSH_CONNECTION_LOST hosts=[${DOWN_LIST# }] at $(date '+%Y-%m-%d %H:%M:%S')" 3
fi

TMP_DIR="$(mktemp -d)" || { echo "ERROR: mktemp -d failed" >&2; exit 2; }
PIDS=()
CLEANED_UP=0
cleanup() {
  if [ "$CLEANED_UP" = "1" ]; then return 0; fi
  CLEANED_UP=1
  local p
  for p in "${PIDS[@]:-}"; do
    pkill -P "$p" 2>/dev/null || true
    kill "$p" 2>/dev/null || true
  done
  for p in "${PIDS[@]:-}"; do
    wait "$p" 2>/dev/null || true
  done
  rm -rf "$TMP_DIR" 2>/dev/null || true
}
trap 'cleanup' EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

REMOTE_PY='
import json, os, random, re, sys, threading, time

# Framed stdin config: read exactly one JSON line before spawning EOF watcher thread.
cfg_line = sys.stdin.readline()
if not cfg_line:
    sys.stderr.write("missing framed config line on stdin\n")
    sys.exit(2)
cfg = json.loads(cfg_line)

def _stdin_eof_exit():
    try:
        while True:
            chunk = os.read(0, 64)
            if not chunk:
                break
    except Exception:
        pass
    os._exit(0)

threading.Thread(target=_stdin_eof_exit, daemon=True).start()

done_target = int(cfg.get("done_target", 0))
wake_job_start = bool(cfg.get("wake_job_start", 1))
since_epoch = int(cfg.get("since_epoch", 0))
raw_wds = str(cfg.get("workdirs", ""))
init_only = bool(cfg.get("init_only", False))
saved_host = cfg.get("cursor")
if saved_host is None:
    saved_host = {}
if not isinstance(saved_host, dict):
    sys.stderr.write("malformed host cursor object\n")
    sys.exit(2)
host_init_epoch = int(saved_host.get("_host_init_epoch", 0))
saved_wds = saved_host.get("workdirs", {})
if not isinstance(saved_wds, dict):
    sys.stderr.write("malformed workdirs cursor object\n")
    sys.exit(2)
poll_min = float(cfg.get("poll_min_sec", 20.0))
poll_jitter = float(cfg.get("poll_jitter_sec", 10.0))

user = os.environ.get("USER", "")
scratch_root = os.path.normpath(f"/scratch/{user}") if user else ""

def _list_dir(d):
    try:
        return ("ok", os.listdir(d))
    except (FileNotFoundError, NotADirectoryError):
        return ("missing", [])
    except OSError as exc:
        return ("err", str(exc))

def _marker_epoch(name):
    m = re.match(r"^(\d+)_", name)
    return int(m.group(1)) if m else 0

def _tree_label(wd):
    if scratch_root and (wd == scratch_root or wd.startswith(scratch_root + os.sep)):
        rel = os.path.relpath(wd, scratch_root)
        return rel if rel != "." else os.path.basename(wd)
    return wd

def _is_acked(st, name):
    ep = _marker_epoch(name)
    if ep > 0 and ep <= st["wm_epoch"]:
        return True
    return name in st["ack_above"]

def _compact_cursor(wm_epoch, ack_above, current_mds_sorted, safe_past_epoch):
    """Advance wm_epoch losslessly ONLY across completed past epochs (<= safe_past_epoch)
    where EVERY on-disk marker in that epoch is acknowledged.
    Guarantees a same-second JOB_EXIT arriving after JOB_START is never shadowed."""
    above = set(ack_above)
    # Group on-disk markers with epoch > wm_epoch by numeric epoch.
    by_ep = {}
    for name in current_mds_sorted:
        ep = _marker_epoch(name)
        if ep <= 0 or ep <= wm_epoch:
            continue
        by_ep.setdefault(ep, []).append(name)
    for ep in sorted(by_ep.keys()):
        if ep > safe_past_epoch:
            break
        if all(n in above for n in by_ep[ep]):
            wm_epoch = ep
        else:
            break
    # Retain only acknowledged markers with ep == 0 or ep > wm_epoch.
    remaining = sorted(n for n in above if (_marker_epoch(n) == 0 or _marker_epoch(n) > wm_epoch))
    return wm_epoch, remaining

explicit_wds = []
if raw_wds.strip():
    for tok in re.split(r"[\s,]+", raw_wds.strip()):
        if not tok:
            continue
        p = tok if tok.startswith("/") else (os.path.join(scratch_root, tok) if scratch_root else tok)
        explicit_wds.append(os.path.normpath(p))

state = {}
disc_errors = []

def _init_wd(wd, first_sweep):
    if wd in state:
        return
    res = os.path.join(wd, "results")
    mds_dir = os.path.join(res, ".events_mds")
    fg_dir = os.path.join(res, ".failed")
    fc_dir = os.path.join(res, ".failed_cpu")
    cg_dir = os.path.join(res, ".claims")
    cc_dir = os.path.join(res, ".claims_cpu")

    mds_st, mds_ent = _list_dir(mds_dir)
    fg_st, fg_ent = _list_dir(fg_dir)
    fc_st, fc_ent = _list_dir(fc_dir)
    cg_st, cg_ent = _list_dir(cg_dir)
    cc_st, cc_ent = _list_dir(cc_dir)
    for dname, st_code, ent in ((mds_dir, mds_st, mds_ent), (fg_dir, fg_st, fg_ent), (fc_dir, fc_st, fc_ent), (cg_dir, cg_st, cg_ent), (cc_dir, cc_st, cc_ent)):
        if st_code == "err":
            disc_errors.append(f"{dname}:{ent}")

    cur = None if init_only else saved_wds.get(wd)
    effective_cutoff = since_epoch if since_epoch > 0 else host_init_epoch
    now_ep = int(time.time())
    safe_past = max(0, now_ep - 300)

    if cur is not None:
        wm_epoch = int(cur.get("wm_epoch", 0))
        ack_above = set(cur.get("ack_above", []))
        base_fg = int(cur.get("base_fg", 0))
        base_fc = int(cur.get("base_fc", 0))
        base_cg = max(int(cur.get("base_cg", 0)), len(cg_ent) if cg_st == "ok" else 0)
        base_cc = max(int(cur.get("base_cc", 0)), len(cc_ent) if cc_st == "ok" else 0)
    elif init_only:
        cur_sorted = sorted(mds_ent) if mds_st == "ok" else []
        wm_epoch, ack_list = _compact_cursor(0, set(cur_sorted), cur_sorted, safe_past)
        ack_above = set(ack_list)
        base_fg = len(fg_ent) if fg_st == "ok" else 0
        base_fc = len(fc_ent) if fc_st == "ok" else 0
        base_cg = len(cg_ent) if cg_st == "ok" else 0
        base_cc = len(cc_ent) if cc_st == "ok" else 0
    elif effective_cutoff > 0 or not first_sweep:
        # Unseen project with an explicit host/submit cutoff OR appearing after startup:
        # acknowledge only strictly older markers (< effective_cutoff) so post-cutoff markers replay.
        cur_sorted = sorted(mds_ent) if mds_st == "ok" else []
        older = {n for n in cur_sorted if effective_cutoff > 0 and 0 < _marker_epoch(n) < effective_cutoff}
        wm_epoch, ack_list = _compact_cursor(0, older, cur_sorted, min(safe_past, effective_cutoff - 1) if effective_cutoff > 0 else 0)
        ack_above = set(ack_list)
        base_fg = len(fg_ent) if (fg_st == "ok" and first_sweep and effective_cutoff > 0) else 0
        base_fc = len(fc_ent) if (fc_st == "ok" and first_sweep and effective_cutoff > 0) else 0
        base_cg = len(cg_ent) if cg_st == "ok" else 0
        base_cc = len(cc_ent) if cc_st == "ok" else 0
    else:
        cur_sorted = sorted(mds_ent) if mds_st == "ok" else []
        wm_epoch, ack_list = _compact_cursor(0, set(cur_sorted), cur_sorted, safe_past)
        ack_above = set(ack_list)
        base_fg = len(fg_ent) if fg_st == "ok" else 0
        base_fc = len(fc_ent) if fc_st == "ok" else 0
        base_cg = len(cg_ent) if cg_st == "ok" else 0
        base_cc = len(cc_ent) if cc_st == "ok" else 0

    state[wd] = {
        "tree": _tree_label(wd),
        "mds": mds_dir,
        "fg": fg_dir,
        "fc": fc_dir,
        "cg": cg_dir,
        "cc": cc_dir,
        "wm_epoch": wm_epoch,
        "ack_above": ack_above,
        "base_fg": base_fg,
        "base_fc": base_fc,
        "base_cg": base_cg,
        "base_cc": base_cc,
        "z_g": 0,
        "z_c": 0,
    }

def _discover(first_sweep):
    cands = list(explicit_wds)
    if not explicit_wds and scratch_root:
        st, names = _list_dir(scratch_root)
        if st == "err":
            disc_errors.append(f"{scratch_root}:{names}")
        elif st == "ok":
            for name in sorted(names):
                if name.startswith("."):
                    continue
                cand = os.path.normpath(os.path.join(scratch_root, name))
                res_st, res_ent = _list_dir(os.path.join(cand, "results"))
                if res_st == "err":
                    disc_errors.append(f"{cand}/results:{res_ent}")
                elif res_st == "ok":
                    cands.append(cand)
    for wd in cands:
        _init_wd(wd, first_sweep)

def _snapshot_baselines(ack_updates=None, host_epoch_override=None):
    now_ep = int(time.time())
    safe_past = max(0, now_ep - 300)
    wds_out = {}
    for wd, st in state.items():
        wm_ep = st["wm_epoch"]
        above = set(st["ack_above"])
        bfg = st["base_fg"]
        bfc = st["base_fc"]
        bcg = st["base_cg"]
        bcc = st["base_cc"]
        if ack_updates and wd in ack_updates:
            upd = ack_updates[wd]
            above.update(upd.get("ack_mds_add", []))
            if "base_fg" in upd:
                bfg = upd["base_fg"]
            if "base_fc" in upd:
                bfc = upd["base_fc"]
            if "base_cg" in upd:
                bcg = upd["base_cg"]
            if "base_cc" in upd:
                bcc = upd["base_cc"]
        mds_st, mds_ent = _list_dir(st["mds"])
        cur_sorted = sorted(mds_ent) if mds_st == "ok" else []
        wm_c, above_c = _compact_cursor(wm_ep, above, cur_sorted, safe_past)
        wds_out[wd] = {
            "wm_epoch": wm_c,
            "ack_above": above_c,
            "base_fg": bfg,
            "base_fc": bfc,
            "base_cg": bcg,
            "base_cc": bcc,
        }
    if host_epoch_override is not None:
        h_ep = host_epoch_override
    elif explicit_wds:
        h_ep = host_init_epoch
    else:
        h_ep = host_init_epoch or now_ep
    return {
        "_host_init_epoch": h_ep,
        "workdirs": wds_out,
    }

def _emit(payload):
    sys.stdout.write("KSC_EVENT_JSON:" + json.dumps(payload, separators=(",", ":")) + "\n")
    sys.stdout.flush()
    os._exit(0)

_discover(first_sweep=True)

if init_only:
    if disc_errors:
        sys.stderr.write("cursor init encountered directory errors: " + "; ".join(disc_errors[:5]) + "\n")
        sys.exit(2)
    now_ep = int(time.time())
    _emit({
        "event": "CURSOR_INITIALIZED",
        "priority": 9,
        "text": f"EVENT=CURSOR_INITIALIZED workdirs={len(state)} epoch={now_ep}",
        "baselines": _snapshot_baselines(host_epoch_override=(None if explicit_wds else now_ep)),
    })

done_seen = 0
first_pass = True

while True:
    if not first_pass:
        time.sleep(poll_min + (random.uniform(0.0, poll_jitter) if poll_jitter > 0 else 0.0))
        _discover(first_sweep=False)
    first_pass = False

    pending_starts = []
    pending_dones = []

    # Priority 1: terminal/failure markers (.events_mds) and .failed* increases
    for wd in sorted(state.keys()):
        st = state[wd]
        tree = st["tree"]

        mds_st, mds_ent = _list_dir(st["mds"])
        if mds_st == "ok":
            for name in sorted(mds_ent):
                if _is_acked(st, name):
                    continue
                if "_ETASK_FAIL_" in name or "_EJOB_EXIT_" in name:
                    upd = {"ack_mds_add": [name]}
                    if "_ETASK_FAIL_" in name:
                        fg_st, fg_ent = _list_dir(st["fg"])
                        fc_st, fc_ent = _list_dir(st["fc"])
                        if fg_st == "ok":
                            upd["base_fg"] = max(st["base_fg"], len(fg_ent))
                        if fc_st == "ok":
                            upd["base_fc"] = max(st["base_fc"], len(fc_ent))
                    _emit({
                        "event": "MDS_MARKER",
                        "priority": 1,
                        "wd": wd,
                        "tree": tree,
                        "marker": name,
                        "text": f"EVENT=MDS_MARKER tree={tree} marker={name}",
                        "baselines": _snapshot_baselines({wd: upd}),
                    })
                elif "_EJOB_START_" in name:
                    pending_starts.append((wd, st, name))
                elif "_ETASK_DONE_" in name:
                    pending_dones.append((wd, st, name))

        fg_st, fg_ent = _list_dir(st["fg"])
        fc_st, fc_ent = _list_dir(st["fc"])
        cur_fg = len(fg_ent) if fg_st == "ok" else None
        cur_fc = len(fc_ent) if fc_st == "ok" else None
        if (cur_fg is not None and cur_fg > st["base_fg"]) or (cur_fc is not None and cur_fc > st["base_fc"]):
            bfg, bfc = st["base_fg"], st["base_fc"]
            nfg = cur_fg if cur_fg is not None else bfg
            nfc = cur_fc if cur_fc is not None else bfc
            _emit({
                "event": "TASK_FAIL",
                "priority": 1,
                "wd": wd,
                "tree": tree,
                "text": f"EVENT=TASK_FAIL tree={tree} failed_gpu={bfg}->{nfg} failed_cpu={bfc}->{nfc}",
                "baselines": _snapshot_baselines({wd: {"base_fg": nfg, "base_fc": nfc}}),
            })

    # Priority 2: JOB_START (when enabled)
    if wake_job_start and pending_starts:
        wd, st, name = pending_starts[0]
        tree = st["tree"]
        _emit({
            "event": "JOB_START",
            "priority": 2,
            "wd": wd,
            "tree": tree,
            "marker": name,
            "text": f"EVENT=JOB_START tree={tree} marker={name}",
            "baselines": _snapshot_baselines({wd: {"ack_mds_add": [name]}}),
        })

    # Priority 3: TASK_DONE milestone
    if pending_dones:
        for wd, st, name in pending_dones:
            st["ack_above"].add(name)
            done_seen += 1
            if done_target > 0 and done_seen >= done_target:
                tree = st["tree"]
                _emit({
                    "event": "DONE_MILESTONE",
                    "priority": 3,
                    "wd": wd,
                    "tree": tree,
                    "marker": name,
                    "text": f"EVENT=DONE_MILESTONE tree={tree} count={done_seen} last={name}",
                    "baselines": _snapshot_baselines(),
                })

    # Priority 4: QUEUE_DRAINED (strictly on two consecutive clean "ok" zero-claim reads; NEVER on "err"/"missing")
    for wd in sorted(state.keys()):
        st = state[wd]
        tree = st["tree"]
        cg_st, cg_ent = _list_dir(st["cg"])
        if cg_st == "ok":
            cur_cg = len(cg_ent)
            if cur_cg > st["base_cg"]:
                st["base_cg"] = cur_cg
            if st["base_cg"] > 0:
                if cur_cg == 0:
                    st["z_g"] += 1
                    if st["z_g"] >= 2:
                        bcg = st["base_cg"]
                        _emit({
                            "event": "QUEUE_DRAINED",
                            "priority": 4,
                            "wd": wd,
                            "tree": tree,
                            "text": f"EVENT=QUEUE_DRAINED tree={tree} kind=gpu claims={bcg}->0",
                            "baselines": _snapshot_baselines({wd: {"base_cg": 0}}),
                        })
                else:
                    st["z_g"] = 0
        else:
            st["z_g"] = 0

        cc_st, cc_ent = _list_dir(st["cc"])
        if cc_st == "ok":
            cur_cc = len(cc_ent)
            if cur_cc > st["base_cc"]:
                st["base_cc"] = cur_cc
            if st["base_cc"] > 0:
                if cur_cc == 0:
                    st["z_c"] += 1
                    if st["z_c"] >= 2:
                        bcc = st["base_cc"]
                        _emit({
                            "event": "QUEUE_DRAINED",
                            "priority": 4,
                            "wd": wd,
                            "tree": tree,
                            "text": f"EVENT=QUEUE_DRAINED tree={tree} kind=cpu claims_cpu={bcc}->0",
                            "baselines": _snapshot_baselines({wd: {"base_cc": 0}}),
                        })
                else:
                    st["z_c"] = 0
        else:
            st["z_c"] = 0
'

REMOTE_PY_B64="$(printf '%s' "$REMOTE_PY" | base64 -w0)"

make_host_cfg_file() {
  local host="$1" out_file="$2"
  python3 - "$host" "$EVENT_CURSOR_FILE" "$WAKE_ON_DONE_DELTA" "$WAKE_ON_JOB_START" "$WATCH_SINCE_EPOCH" "$WATCH_WORKDIRS" "$INIT_CURSOR_ONLY" "$out_file" <<'PY'
import json, os, sys
host, cpath, done_d, wake_s, since_e, wds, init_o, out_f = sys.argv[1:9]
cursor = {}
if cpath and os.path.exists(cpath):
    all_c = json.loads(open(cpath, "r", encoding="utf-8").read())
    if not isinstance(all_c, dict):
        raise ValueError("cursor root must be dict")
    if host in all_c:
        hval = all_c[host]
        if not isinstance(hval, dict):
            raise ValueError(f"cursor entry for {host!r} must be dict")
        cursor = hval
cfg = {
    "done_target": int(done_d),
    "wake_job_start": int(wake_s),
    "since_epoch": int(since_e),
    "workdirs": wds,
    "init_only": (init_o == "1"),
    "cursor": cursor,
}
with open(out_f, "w", encoding="utf-8") as fh:
    fh.write(json.dumps(cfg, separators=(",", ":")) + "\n")
PY
}

# Atomically merge one or more host:json_file pairs into EVENT_CURSOR_FILE (reads JSON from files, never argv).
save_cursor_files() {
  [ -n "$EVENT_CURSOR_FILE" ] || return 0
  python3 - "$EVENT_CURSOR_FILE" "$INIT_CURSOR_ONLY" "$WATCH_WORKDIRS" "$@" <<'PY'
import json, os, re, sys, tempfile

def is_nonneg_int(v):
    return isinstance(v, int) and not isinstance(v, bool) and v >= 0

def validate_baselines(baselines, label):
    if not isinstance(baselines, dict):
        raise ValueError(f"missing baselines dict for {label}")
    if "_host_init_epoch" not in baselines or not is_nonneg_int(baselines["_host_init_epoch"]):
        raise ValueError(f"invalid _host_init_epoch for {label}")
    wds = baselines.get("workdirs")
    if not isinstance(wds, dict):
        raise ValueError(f"missing baselines.workdirs dict for {label}")
    for wd, wval in wds.items():
        if not isinstance(wd, str) or not wd or not isinstance(wval, dict):
            raise ValueError(f"invalid workdir state for {label}:{wd!r}")
        for ik in ("wm_epoch", "base_fg", "base_fc", "base_cg", "base_cc"):
            if ik not in wval or not is_nonneg_int(wval[ik]):
                raise ValueError(f"invalid {ik} for {label}:{wd!r}")
        if "ack_above" not in wval:
            raise ValueError(f"missing ack_above for {label}:{wd!r}")
        aa = wval["ack_above"]
        if not isinstance(aa, list) or not all(isinstance(x, str) for x in aa):
            raise ValueError(f"invalid ack_above for {label}:{wd!r}")
    return wds

cpath = sys.argv[1]
is_init = (sys.argv[2] == "1")
wd_tokens = [tok for tok in re.split(r"[\s,]+", sys.argv[3].strip()) if tok]
is_filtered = bool(wd_tokens)
pairs = sys.argv[4:]
data = {}
if os.path.exists(cpath):
    loaded = json.loads(open(cpath, "r", encoding="utf-8").read())
    if not isinstance(loaded, dict):
        raise ValueError("cursor root must be dict")
    data = loaded
for spec in pairs:
    host, jpath = spec.split(":", 1)
    obj = json.load(open(jpath, "r", encoding="utf-8"))
    if not isinstance(obj, dict):
        raise ValueError(f"response for {host!r} must be dict")
    if is_init and obj.get("event") != "CURSOR_INITIALIZED":
        raise ValueError(f"unexpected init event {obj.get('event')!r} for {host!r}")
    baselines = obj.get("baselines")
    new_wds = validate_baselines(baselines, repr(host))
    prev_h = data.get(host)
    if prev_h is not None and not isinstance(prev_h, dict):
        raise ValueError(f"cursor entry for {host!r} must be dict")
    if is_init or prev_h is None:
        merged_wds = dict(new_wds)
        # Preserve workdirs outside a filtered --init-cursor subset if prev_h existed.
        if isinstance(prev_h, dict) and isinstance(prev_h.get("workdirs"), dict):
            preserved = dict(prev_h["workdirs"])
            preserved.update(new_wds)
            merged_wds = preserved
    else:
        prev_wds = prev_h.get("workdirs", {})
        if not isinstance(prev_wds, dict):
            raise ValueError(f"workdirs for {host!r} must be dict")
        merged_wds = dict(prev_wds)
        merged_wds.update(new_wds)
    if is_filtered:
        # Filtered watch/init must never raise host-wide _host_init_epoch over unseen workdirs.
        host_ep = int(prev_h.get("_host_init_epoch", 0)) if isinstance(prev_h, dict) else 0
    else:
        host_ep = int(baselines.get("_host_init_epoch", 0))
    data[host] = {
        "_host_init_epoch": host_ep,
        "workdirs": merged_wds,
    }
cdir = os.path.dirname(os.path.abspath(cpath))
os.makedirs(cdir, exist_ok=True)
fd, tmp = tempfile.mkstemp(prefix=".ksc_cursor.", dir=cdir)
try:
    with os.fdopen(fd, "w", encoding="utf-8") as fh:
        json.dump(data, fh, separators=(",", ":"))
    os.replace(tmp, cpath)
finally:
    if os.path.exists(tmp):
        try:
            os.unlink(tmp)
        except OSError:
            pass
PY
}

echo "WATCH_JOB_EVENTS_STARTED $(date '+%Y-%m-%d %H:%M:%S') hosts=[${HOST_LIST[*]}] workdirs=[${WATCH_WORKDIRS:-auto}] wake_start=$WAKE_ON_JOB_START done_delta=$WAKE_ON_DONE_DELTA squeue_calls=0"

watch_one_host() {
  local h="$1" rc err_msg keep_pid fifo cfg_file out_file jfile prio
  fifo="$TMP_DIR/in_${h}"
  cfg_file="$TMP_DIR/cfg_${h}.json"
  out_file="$TMP_DIR/out_${h}.txt"
  jfile="$TMP_DIR/json_${h}"
  if ! mkfifo "$fifo" 2>"$TMP_DIR/err_${h}"; then
    printf '2|9|WATCH_HOST=%s EVENT=WATCHER_INTERNAL_ERROR err=[mkfifo failed]\n' "$h" > "$TMP_DIR/hit_${h}"
    return 2
  fi
  if ! make_host_cfg_file "$h" "$cfg_file" 2>"$TMP_DIR/err_${h}"; then
    rm -f "$fifo" 2>/dev/null || true
    err_msg="$(tr '\n' ' ' < "$TMP_DIR/err_${h}" 2>/dev/null | head -c 240)"
    printf '2|9|WATCH_HOST=%s EVENT=WATCHER_CURSOR_ERROR err=[%s]\n' "$h" "$err_msg" > "$TMP_DIR/hit_${h}"
    return 2
  fi
  # Stream framed JSON config line from file (zero argv size limit) then hold FIFO open for EOF-exit.
  ( cat "$cfg_file"; exec sleep 2147483647 ) > "$fifo" 2>/dev/null &
  keep_pid=$!
  # ControlMaster-only SSH: ProxyCommand=false forbids any direct TCP fallback if master dropped.
  ssh -o BatchMode=yes \
      -o ControlMaster=no \
      -o ProxyCommand=false \
      -o PasswordAuthentication=no \
      -o KbdInteractiveAuthentication=no \
      -o PubkeyAuthentication=no \
      -o GSSAPIAuthentication=no \
      -o HostbasedAuthentication=no \
      -o PreferredAuthentications=none \
      -o ServerAliveInterval=60 "$h" \
    "python3 -u -c \"import base64; exec(base64.b64decode('${REMOTE_PY_B64}').decode('utf-8'))\"" \
    < "$fifo" > "$out_file" 2>"$TMP_DIR/err_${h}"
  rc=$?
  kill "$keep_pid" 2>/dev/null || true
  wait "$keep_pid" 2>/dev/null || true
  rm -f "$fifo" 2>/dev/null || true
  if [ "$rc" -eq 0 ] && [ -s "$out_file" ] && grep -q '^KSC_EVENT_JSON:' "$out_file"; then
    local p_rc=0
    prio="$(python3 - "$out_file" "$jfile" "$INIT_CURSOR_ONLY" <<'PY'
import json, sys

def is_nonneg_int(v):
    return isinstance(v, int) and not isinstance(v, bool) and v >= 0

raw = open(sys.argv[1], "r", encoding="utf-8").readline()
init_only = (sys.argv[3] == "1")
if not raw.startswith("KSC_EVENT_JSON:"):
    sys.exit(2)
body = raw[len("KSC_EVENT_JSON:"):].strip()
obj = json.loads(body)
if not isinstance(obj, dict):
    sys.exit(2)
if not isinstance(obj.get("event"), str) or not obj["event"]:
    sys.exit(2)
if not isinstance(obj.get("text"), str) or not obj["text"]:
    sys.exit(2)
baselines = obj.get("baselines")
if not isinstance(baselines, dict):
    sys.exit(2)
if "_host_init_epoch" not in baselines or not is_nonneg_int(baselines["_host_init_epoch"]):
    sys.exit(2)
wds = baselines.get("workdirs")
if not isinstance(wds, dict):
    sys.exit(2)
for wd, wval in wds.items():
    if not isinstance(wd, str) or not wd or not isinstance(wval, dict):
        sys.exit(2)
    for ik in ("wm_epoch", "base_fg", "base_fc", "base_cg", "base_cc"):
        if ik not in wval or not is_nonneg_int(wval[ik]):
            sys.exit(2)
    if "ack_above" not in wval:
        sys.exit(2)
    aa = wval["ack_above"]
    if not isinstance(aa, list) or not all(isinstance(x, str) for x in aa):
        sys.exit(2)
if init_only and obj["event"] != "CURSOR_INITIALIZED":
    sys.exit(2)
prio = obj.get("priority", 5)
if not is_nonneg_int(prio):
    sys.exit(2)
with open(sys.argv[2], "w", encoding="utf-8") as fh:
    fh.write(body + "\n")
print(prio)
PY
)" || p_rc=$?
    if [ "$p_rc" -ne 0 ] || ! [[ "$prio" =~ ^[0-9]+$ ]]; then
      printf '2|0|WATCH_HOST=%s EVENT=WATCHER_PARSE_ERROR\n' "$h" > "$TMP_DIR/hit_${h}"
      return 2
    fi
    printf '0|%s|%s\n' "$prio" "$h" > "$TMP_DIR/hit_${h}"
    return 0
  elif [ "$rc" -eq 255 ]; then
    err_msg="$(tr '\n' ' ' < "$TMP_DIR/err_${h}" 2>/dev/null | head -c 240)"
    printf '3|0|WATCH_HOST=%s EVENT=SSH_CONNECTION_LOST rc=%s err=[%s] at %s\n' "$h" "$rc" "$err_msg" "$(date '+%Y-%m-%d %H:%M:%S')" > "$TMP_DIR/hit_${h}"
    return 3
  else
    err_msg="$(tr '\n' ' ' < "$TMP_DIR/err_${h}" 2>/dev/null | head -c 240)"
    printf '2|0|WATCH_HOST=%s EVENT=WATCHER_REMOTE_ERROR rc=%s err=[%s] at %s\n' "$h" "$rc" "$err_msg" "$(date '+%Y-%m-%d %H:%M:%S')" > "$TMP_DIR/hit_${h}"
    return 2
  fi
}

if [ "$INIT_CURSOR_ONLY" = "1" ]; then
  # Run init workers in background tracked by PIDS so INT/TERM terminates immediately.
  for h in "${HOST_LIST[@]}"; do
    watch_one_host "$h" &
    PIDS+=("$!")
  done
  rc_any=0
  for p in "${PIDS[@]}"; do
    wait "$p" || rc_any=$?
  done
  SAVE_ARGS=()
  for h in "${HOST_LIST[@]}"; do
    if [ -s "$TMP_DIR/json_${h}" ]; then
      SAVE_ARGS+=("${h}:${TMP_DIR}/json_${h}")
    else
      [ -s "$TMP_DIR/hit_${h}" ] && cat "$TMP_DIR/hit_${h}" >&2
      [ "$rc_any" -eq 0 ] && rc_any=2
    fi
  done
  # Fail closed: do NOT commit any partial cursor if any host failed!
  if [ "$rc_any" -ne 0 ]; then
    emit_and_exit "EVENT=CURSOR_INIT_FAILED rc=$rc_any at $(date '+%Y-%m-%d %H:%M:%S')" "$rc_any"
  fi
  INIT_LINE="EVENT=CURSOR_INITIALIZED hosts=[${HOST_LIST[*]}] cursor=$EVENT_CURSOR_FILE"
  # Deliver output FIRST; only persist cursor after primary delivery succeeds!
  if [ -n "$EVENT_OUT_FILE" ]; then
    if ! write_event_out "$INIT_LINE"; then
      exit 2
    fi
    if ! save_cursor_files "${SAVE_ARGS[@]}"; then
      echo "EVENT=CURSOR_WRITE_ERROR" >&2
      exit 2
    fi
    printf '%s\n' "$INIT_LINE" || true
  else
    if ! printf '%s\n' "$INIT_LINE"; then
      echo "EVENT=CURSOR_STDOUT_ERROR" >&2
      exit 2
    fi
    if ! save_cursor_files "${SAVE_ARGS[@]}"; then
      echo "EVENT=CURSOR_WRITE_ERROR" >&2
      exit 2
    fi
  fi
  exit 0
fi

for h in "${HOST_LIST[@]}"; do
  watch_one_host "$h" &
  PIDS+=("$!")
done

wait_rc=0
wait -n "${PIDS[@]}" || wait_rc=$?

# Pick the highest-priority (lowest numeric priority) hit across all hosts that finished.
BEST_FILE=""
BEST_PRIO=999
for f in "$TMP_DIR"/hit_*; do
  [ -s "$f" ] || continue
  line="$(cat "$f")"
  rest1="${line#*|}"
  prio="${rest1%%|*}"
  [[ "$prio" =~ ^[0-9]+$ ]] || prio=99
  if [ "$prio" -lt "$BEST_PRIO" ]; then
    BEST_PRIO="$prio"
    BEST_FILE="$f"
  fi
done

if [ -z "$BEST_FILE" ]; then
  emit_and_exit "EVENT=WATCHER_EXITED_EMPTY wait_rc=$wait_rc at $(date '+%Y-%m-%d %H:%M:%S')" 2
fi

HIT_LINE="$(cat "$BEST_FILE")"
HIT_CODE="${HIT_LINE%%|*}"
HIT_TMP="${HIT_LINE#*|}"
HIT_REST="${HIT_TMP#*|}"

if [ "$HIT_CODE" = "0" ] && [ -s "$TMP_DIR/json_${HIT_REST}" ]; then
  WIN_HOST="$HIT_REST"
  WIN_JFILE="$TMP_DIR/json_${WIN_HOST}"
  WIN_TEXT="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1], encoding="utf-8"))["text"])' "$WIN_JFILE" 2>/dev/null || true)"
  [ -n "$WIN_TEXT" ] || emit_and_exit "WATCH_HOST=$WIN_HOST EVENT=WATCHER_PARSE_ERROR" 2
  FINAL_LINE="WATCH_HOST=$WIN_HOST $WIN_TEXT"
  # Deliver output FIRST; only acknowledge cursor after primary delivery succeeds!
  if [ -n "$EVENT_OUT_FILE" ]; then
    if ! write_event_out "$FINAL_LINE"; then
      exit 2
    fi
    if ! save_cursor_files "${WIN_HOST}:${WIN_JFILE}"; then
      echo "WATCH_HOST=$WIN_HOST EVENT=WATCHER_CURSOR_WRITE_ERROR" >&2
      exit 2
    fi
    printf '%s\n' "$FINAL_LINE" || true
  else
    if ! printf '%s\n' "$FINAL_LINE"; then
      echo "WATCH_HOST=$WIN_HOST EVENT=WATCHER_STDOUT_ERROR" >&2
      exit 2
    fi
    if ! save_cursor_files "${WIN_HOST}:${WIN_JFILE}"; then
      echo "WATCH_HOST=$WIN_HOST EVENT=WATCHER_CURSOR_WRITE_ERROR" >&2
      exit 2
    fi
  fi
  exit 0
fi

emit_and_exit "$HIT_REST" "${HIT_CODE:-2}"
