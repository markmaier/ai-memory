"""Per-function ratchet gate over reports/quality/functions.json.

  quality_gate.py check   -> exit 1 if a new hotspot appears or a baselined one gets worse
  quality_gate.py update  -> rewrite quality/baseline.json from the current report
Key = "file::function" (+ "#N" for repeated names in a file); line numbers are not used.
A metric fails only if it exceeds BOTH its threshold and its baseline value.
"""
import json, sys
from collections import Counter

REPORT, BASELINE = "reports/quality/functions.json", "quality/baseline.json"
METRICS = ("ccn", "nloc", "params")

def current():
    data = json.load(open(REPORT))
    seen, out = Counter(), {}
    for f in data["functions"]:  # already sorted by file, line
        if f["test"]:
            continue
        k = f"{f['file']}::{f['function']}"
        seen[k] += 1
        if seen[k] > 1:
            k += f"#{seen[k]}"
        out[k] = f
    return data["thresholds"], out

def main(mode):
    thr, cur = current()
    if mode == "update":
        base = {k: {m: f[m] for m in METRICS} for k, f in sorted(cur.items()) if f["flags"]}
        with open(BASELINE, "w") as fh:
            json.dump({"thresholds": thr, "functions": base}, fh, indent=1, sort_keys=True)
            fh.write("\n")
        print(f"Baseline written: {len(base)} hotspots -> {BASELINE}")
        return 0
    base = json.load(open(BASELINE))["functions"]
    fails, better = [], []
    for k, f in sorted(cur.items()):
        if not f["flags"]:
            continue
        b = base.get(k)
        if b is None:
            fails.append(f"NEW hotspot {k} (ccn={f['ccn']} nloc={f['nloc']} params={f['params']})")
            continue
        for m in METRICS:
            if f[m] > max(b[m], thr[m]):
                fails.append(f"WORSE {k}: {m} {b[m]} -> {f[m]}")
            elif f[m] < b[m]:
                better.append(f"{k}: {m} {b[m]} -> {f[m]}")
    gone = sorted(set(base) - {k for k, f in cur.items() if f["flags"]})
    for line in better:
        print("improved:", line)
    for k in gone:
        print("improved: no longer a hotspot:", k)
    if better or gone:
        print("Run `make quality-baseline` and commit to lock in the improvement.")
    for line in fails:
        print("FAIL:", line)
    print(f"quality gate: {'FAILED' if fails else 'passed'} ({len(fails)} regressions)")
    return 1 if fails else 0

if __name__ == "__main__":
    if len(sys.argv) != 2 or sys.argv[1] not in ("check", "update"):
        sys.exit("usage: quality_gate.py check|update")
    sys.exit(main(sys.argv[1]))