#!/usr/bin/env python3
"""NovaC benchmark suite (F-704, D-075).

Each workload is a pair: bench/<name>.nc and bench/<name>.c, the same
algorithm with the same output. Every workload is built by ncc and by each
C compiler found (clang, gcc), at the same optimisation level. The outputs
must agree; then the suite reports, per workload and compiler:

  compile   wall-clock seconds to build the executable (one build)
  size      bytes of the executable after `strip` (unstripped if no strip)
  time      the median wall-clock seconds of --reps runs (minimum also kept)
  rss       peak resident set size in KiB (the largest of the runs)

and, for ncc, its median time over clang's: NovaC keeps its overflow,
bounds and conversion checks at every level (D-016) and clang uses the
same LLVM, so the ratio is the price of the checks plus any difference in
the IR the two front ends produce.

  bench/run.py [--ncc PATH] [--opt -O2] [--reps 5] [--json FILE] [name...]
  bench/run.py --smoke      tiny sizes, one run: checks that every
                            workload builds and agrees (used by the tests)

Exit status: 0, or 1 when a build fails or outputs differ.
"""

import argparse
import json
import os
import platform
import shutil
import statistics
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)

# Workload sizes for --smoke, passed as -D to both languages.
SMOKE = {
    "sieve": ["N=1000", "REPS=2"],
    "fib": ["N=15"],
    "matmul": ["N=8", "REPS=2"],
    "mandel": ["N=20", "ITERS=20"],
    "hsort": ["N=500"],
    "fnv": ["N=1000"],
}


def workloads(names):
    found = sorted(f[:-3] for f in os.listdir(HERE)
                   if f.endswith(".nc") and os.path.exists(os.path.join(HERE, f[:-3] + ".c")))
    if names:
        missing = [n for n in names if n not in found]
        if missing:
            sys.exit("bench: no workload " + ", ".join(missing))
        return names
    return found


def compilers(ncc):
    out = [("ncc", ncc)]
    for cc in ("clang", "gcc"):
        path = shutil.which(cc)
        if path:
            out.append((cc, path))
    return out


def build(kind, path, name, opt, defines, exe):
    if kind == "ncc":
        cmd = [path, opt, os.path.join(HERE, name + ".nc"), "-o", exe]
    else:
        cmd = [path, opt, os.path.join(HERE, name + ".c"), "-o", exe]
    cmd += ["-D" + d for d in defines]
    t0 = time.perf_counter()
    proc = subprocess.run(cmd, capture_output=True, text=True)
    elapsed = time.perf_counter() - t0
    if proc.returncode != 0:
        return None, " ".join(cmd) + "\n" + proc.stderr
    return elapsed, None


def stripped_size(exe):
    strip = shutil.which("strip")
    if not strip:
        return os.path.getsize(exe)
    copy = exe + ".stripped"
    shutil.copyfile(exe, copy)
    subprocess.run([strip, copy], capture_output=True)
    return os.path.getsize(copy)


def build_memrun(tmp):
    """The launcher measuring each run (bench/memrun.c), built by a C compiler."""
    cc = shutil.which("cc") or shutil.which("clang") or shutil.which("gcc")
    if not cc:
        sys.exit("bench: a C compiler is needed for bench/memrun.c")
    exe = os.path.join(tmp, "memrun")
    subprocess.run([cc, "-O2", os.path.join(HERE, "memrun.c"), "-o", exe], check=True)
    return exe


def run_once(memrun, exe):
    """One run: (stdout, exit status, wall seconds, peak RSS in KiB)."""
    proc = subprocess.run([memrun, exe], capture_output=True, text=True)
    report = [l for l in proc.stderr.splitlines() if l.startswith("memrun ")]
    if not report:
        return proc.stdout, proc.returncode or 125, 0.0, 0
    _, secs, kib = report[-1].split()
    return proc.stdout, proc.returncode, float(secs), int(kib)


def main():
    ap = argparse.ArgumentParser(description="NovaC benchmark suite")
    ap.add_argument("--ncc", default=os.path.join(ROOT, "build", "release-cc", "ncc"))
    ap.add_argument("--opt", default="-O2")
    ap.add_argument("--reps", type=int, default=5)
    ap.add_argument("--smoke", action="store_true")
    ap.add_argument("--json")
    ap.add_argument("names", nargs="*")
    a = ap.parse_args()
    if not os.path.exists(a.ncc):
        sys.exit(f"bench: no ncc at {a.ncc} (build it, or pass --ncc)")
    reps = 1 if a.smoke else max(1, a.reps)
    tmp = tempfile.mkdtemp(prefix="nova-bench-")
    results, failures = [], []
    memrun = build_memrun(tmp)
    try:
        for name in workloads(a.names):
            defines = SMOKE.get(name, []) if a.smoke else []
            row = {"workload": name, "compilers": {}}
            expected = None
            for kind, path in compilers(a.ncc):
                exe = os.path.join(tmp, f"{name}-{kind}")
                ctime, err = build(kind, path, name, a.opt, defines, exe)
                if err:
                    failures.append(f"{name}: {kind} build failed:\n{err}")
                    continue
                runs = [run_once(memrun, exe) for _ in range(reps)]
                outs = {(r[0], r[1]) for r in runs}
                if len(outs) != 1 or runs[0][1] != 0:
                    failures.append(f"{name}: {kind} exited {runs[0][1]} or varied: {outs}")
                    continue
                if expected is None:
                    expected = runs[0][0]
                elif runs[0][0] != expected:
                    failures.append(f"{name}: {kind} printed {runs[0][0]!r}, ncc {expected!r}")
                    continue
                times = [r[2] for r in runs]
                row["compilers"][kind] = {
                    "compile_s": round(ctime, 4),
                    "size_bytes": stripped_size(exe),
                    "time_s": round(statistics.median(times), 4),
                    "min_time_s": round(min(times), 4),
                    "rss_kib": max(r[3] for r in runs),
                }
            c = row["compilers"]
            if "ncc" in c and "clang" in c and c["clang"]["time_s"] > 0:
                row["ncc_over_clang"] = round(c["ncc"]["time_s"] / c["clang"]["time_s"], 3)
            results.append(row)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)

    kinds = [k for k, _ in compilers(a.ncc)]
    print(f"opt {a.opt}, {reps} run(s) each, {platform.machine()}, {os.cpu_count()} CPUs"
          + (" (smoke sizes)" if a.smoke else ""))
    print("| workload | compiler | compile s | stripped size | median time s | min time s | peak RSS KiB |")
    print("| --- | --- | ---: | ---: | ---: | ---: | ---: |")
    for row in results:
        for k in kinds:
            m = row["compilers"].get(k)
            if m:
                print(f"| {row['workload']} | {k} | {m['compile_s']:.3f} | {m['size_bytes']} | "
                      f"{m['time_s']:.3f} | {m['min_time_s']:.3f} | {m['rss_kib']} |")
    ratios = [(r["workload"], r["ncc_over_clang"]) for r in results if "ncc_over_clang" in r]
    if ratios:
        print()
        print("ncc / clang median time: " + ", ".join(f"{w} {x:.2f}" for w, x in ratios)
              + f"; geometric mean {statistics.geometric_mean([x for _, x in ratios]):.2f}")
    if a.json:
        meta = {"opt": a.opt, "reps": reps, "machine": platform.machine(), "smoke": a.smoke}
        with open(a.json, "w") as f:
            json.dump({"meta": meta, "results": results}, f, indent=2)
    for msg in failures:
        print("FAIL " + msg, file=sys.stderr)
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
