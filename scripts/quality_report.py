"""Turn lizard CSV into a ranked Markdown summary + JSON. Deterministic: no timestamps."""
import csv, json, sys
from collections import defaultdict

CCN_MAX, NLOC_MAX, PARAM_MAX, TOP = 10, 60, 5, 20
src, out, version = sys.argv[1], sys.argv[2], sys.argv[3]

def is_test(path):
    return "/tests/" in "/" + path or "/test_" in "/" + path or path.endswith((".test.ts", ".test.tsx", ".spec.ts"))

def group(path):
    if path.startswith("server/dashboard/"):
        return "server/dashboard/src"
    if path.startswith("mcp/"):
        return "mcp/src"
    return "server"

funcs = []
with open(src, newline="") as fh:
    for r in csv.reader(fh):
        nloc, ccn, _tok, params, _len, _loc, path, name, _long, start, end = r[:11]
        funcs.append({
            "file": path, "function": name, "line": int(start), "end_line": int(end),
            "nloc": int(nloc), "ccn": int(ccn), "params": int(params),
            "test": is_test(path), "group": group(path),
        })
funcs.sort(key=lambda f: (f["file"], f["line"], f["function"]))

def flags(f):
    out_ = []
    if f["ccn"] > CCN_MAX: out_.append(f"CCN>{CCN_MAX}")
    if f["nloc"] > NLOC_MAX: out_.append(f"NLOC>{NLOC_MAX}")
    if f["params"] > PARAM_MAX: out_.append(f"params>{PARAM_MAX}")
    return out_

for f in funcs:
    f["flags"] = flags(f)
with open(f"{out}/functions.json", "w") as fh:
    json.dump({"tool": f"lizard=={version}",
               "thresholds": {"ccn": CCN_MAX, "nloc": NLOC_MAX, "params": PARAM_MAX},
               "functions": funcs}, fh, indent=1, sort_keys=True)
    fh.write("\n")

prod = [f for f in funcs if not f["test"]]
hot = [f for f in prod if f["flags"]]
rank = sorted(prod, key=lambda f: (-f["ccn"], -f["nloc"], f["file"], f["line"]))[:TOP]

L = [f"# Code quality report", "",
     f"Tool: lizard=={version}. Scope: server/, mcp/src/, server/dashboard/src/. "
     f"Hotspot = CCN>{CCN_MAX} or NLOC>{NLOC_MAX} or params>{PARAM_MAX}. Tests excluded from ranking.", "",
     "## Totals by area", "",
     "| Area | Kind | Functions | NLOC | Avg CCN | Hotspots |", "|---|---|---:|---:|---:|---:|"]
agg = defaultdict(list)
for f in funcs:
    agg[(f["group"], "tests" if f["test"] else "code")].append(f)
for (g, k), fs in sorted(agg.items()):
    n = len(fs)
    L.append(f"| {g} | {k} | {n} | {sum(x['nloc'] for x in fs)} | "
             f"{sum(x['ccn'] for x in fs)/n:.2f} | {sum(1 for x in fs if x['flags'] and k=='code')} |")
L += ["", f"Hotspots: {len(hot)} of {len(prod)} non-test functions.", "",
      f"## Top {TOP} by cyclomatic complexity", "",
      "| # | CCN | NLOC | Params | Function | Location | Flags |", "|--:|--:|--:|--:|---|---|---|"]
for i, f in enumerate(rank, 1):
    L.append(f"| {i} | {f['ccn']} | {f['nloc']} | {f['params']} | `{f['function']}` | "
             f"{f['file']}:{f['line']} | {', '.join(f['flags'])} |")
with open(f"{out}/summary.md", "w") as fh:
    fh.write("\n".join(L) + "\n")