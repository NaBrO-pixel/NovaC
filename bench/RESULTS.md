# Benchmark results

Recorded on 2026-12-11 with `python3 bench/run.py --reps 5` (D-075), using
the release `ncc` of the commit that adds this file. The machine was a
cloud container with an Intel Xeon at 2.10 GHz and 4 CPUs, running
Ubuntu 24.04, Clang 18.1.3 and GCC 13.3.0. Such a machine is noisy: a
difference under about 5 % is within the run-to-run variation seen
here. These are measurements of these six programs on this machine,
not a general claim.

| workload | compiler | compile s | stripped size | median time s | min time s | peak RSS KiB |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| fib | ncc | 0.237 | 22672 | 0.494 | 0.483 | 1520 |
| fib | clang | 0.086 | 14520 | 0.247 | 0.233 | 1640 |
| fib | gcc | 0.066 | 14472 | 0.129 | 0.116 | 1640 |
| fnv | ncc | 0.247 | 22672 | 0.456 | 0.437 | 1520 |
| fnv | clang | 0.076 | 14520 | 0.437 | 0.433 | 1640 |
| fnv | gcc | 0.060 | 14472 | 0.439 | 0.434 | 1640 |
| hsort | ncc | 0.259 | 22672 | 0.168 | 0.158 | 5488 |
| hsort | clang | 0.110 | 14528 | 0.160 | 0.145 | 5608 |
| hsort | gcc | 0.068 | 14472 | 0.165 | 0.157 | 5608 |
| mandel | ncc | 0.216 | 22672 | 0.239 | 0.233 | 1520 |
| mandel | clang | 0.094 | 14520 | 0.233 | 0.226 | 1640 |
| mandel | gcc | 0.058 | 14472 | 0.236 | 0.229 | 1640 |
| matmul | ncc | 0.221 | 22672 | 0.149 | 0.119 | 2544 |
| matmul | clang | 0.093 | 14528 | 0.137 | 0.121 | 2664 |
| matmul | gcc | 0.092 | 14472 | 0.160 | 0.150 | 2664 |
| sieve | ncc | 0.274 | 22672 | 0.568 | 0.499 | 3568 |
| sieve | clang | 0.088 | 14528 | 0.420 | 0.411 | 3688 |
| sieve | gcc | 0.051 | 14472 | 0.403 | 0.392 | 3688 |

ncc / clang median time: fib 2.00, fnv 1.04, hsort 1.04, mandel 1.03, matmul 1.09, sieve 1.35; geometric mean 1.22

## Reading them

- **Checks cost little where the optimiser can prove them.** `mandel`,
  `matmul`, `hsort` and `fnv` run within 10 % of Clang. In `matmul` and
  `hsort` the loop bounds prove most indices in range; `fnv` uses
  wrapping operators and has no checks.
- **`sieve`: 1.35×.** The inner loop `j += i` keeps an overflow check
  on `j` and a bounds check on `composite[j]` that LLVM cannot remove,
  because it cannot prove that `j + i` neither overflows nor passes `N`.
- **`fib`: 2.0×.** Clang and GCC turn one of the two recursive calls
  into a loop that accumulates the sum. In NovaC each addition can
  panic, and the panic must happen in program order (D-016). That blocks
  the reassociation, so both calls stay. GCC goes further still.
- **Size.** NovaC executables are about 8 KiB larger. They contain the
  default panic handler and `std.io`'s formatting; C's `printf` lives in
  the shared C library.
- **Peak RSS** is the same within about 120 KiB, in NovaC's favour: the
  C programs load the same C library and also use `printf`.
- **Compile time.** ncc takes about 0.15 s longer than Clang. It parses
  and checks `std.io` and `core.fmt` from source for every program, and
  it then runs the same C compiler driver to link.

## Planned

Workloads that allocate (once NovaC has an allocator), threaded workloads
(`std.thread`), and a comparison at `-O3` and with `-flto` (D-073).
