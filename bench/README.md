# Benchmarks

The Phase 8 benchmark suite (F-704, D-075). It compares NovaC against C
compiled by Clang and GCC: execution time, binary size, peak memory and
compile time.

```bash
python3 bench/run.py                       # build/release-cc/ncc, -O2, 5 runs each
```

```bash
python3 bench/run.py --opt -O3 --reps 9 --json results.json sieve matmul
```

```bash
python3 bench/run.py --smoke               # tiny sizes, one run: the test suite's check
```

Each workload is a pair of programs, `<name>.nc` and `<name>.c`, with the
same algorithm, the same data and the same output. The sizes are
`@config` constants in NovaC and `#ifndef` macros in C, so `-DN=...` sets
both. The harness builds every workload with `ncc` and with each of
`clang` and `gcc` that is installed, all at one optimisation level. It
fails if the programs' outputs differ. Each program runs through
`memrun.c`, a small launcher. Linux carries a parent's peak RSS into a
child's `ru_maxrss` across fork and exec, so a program started directly
from Python would report at least Python's size.

| Workload | What it exercises |
| --- | --- |
| `sieve` | array indexing in tight loops (bounds checks) |
| `fib` | recursive calls, checked addition |
| `matmul` | nested loops over two-dimensional `f64` arrays |
| `mandel` | `f64` arithmetic and branches |
| `hsort` | heap sort through a `slice<u32>`: data-dependent indexing |
| `fnv` | wrapping `u64` multiplication (`*%`), no checks to pay for |

**What the numbers mean.** NovaC keeps overflow, bounds and conversion
checks at every optimisation level (D-016). Clang uses the same LLVM 18
back end, so ncc's time divided by clang's is the cost of those checks,
plus any difference between the IR the two front ends produce. The C
versions use static arrays; the NovaC ones use local arrays, because
mutable statics need `unsafe`. Binary sizes are measured after `strip`.
The NovaC programs carry the panic handler and `std.io`'s formatting.

## Results

See [RESULTS.md](RESULTS.md) for the last recorded run and the machine it
ran on. The numbers come from one machine and are not a general claim
about NovaC's performance.
