# NovaC

NovaC is a C-derived systems programming language being designed for the
NovarisOS ecosystem. It aims to combine C-like syntax and hardware control
with compile-time ownership and borrow checking, LLVM-based native code
generation, C ABI interoperability, and freestanding compilation for
kernels and drivers. It has no garbage collector and requires no runtime.

> **Project status: Phases 0–5, 7 and 8 complete; Phase 6 has open items.**
> `ncc` compiles NovaC to native executables and objects for x86-64,
> AArch64 and RISC-V 64 Linux, to freestanding targets, and to objects for
> the NovarisOS kernel, through LLVM 18. The language has ownership,
> moves, destructors and a borrow checker; references with lifetimes;
> generics, modules and interface files; slices, `optional`/`result`,
> checked formatting; atomics, `Send`/`Sync` and threads; and `i128`/`u128`.
> Every integer overflow, division by zero, oversized shift, out-of-range
> conversion and out-of-bounds index panics instead of being undefined.
> [docs/FEATURE_STATUS.md](docs/FEATURE_STATUS.md) is the authoritative
> record of what works and what is planned.

## What exists today

| Implemented | Where |
| --- | --- |
| Phase 0 investigation of NovarisOS and LibNovaC | [docs/NOVARISOS_INTEGRATION.md](docs/NOVARISOS_INTEGRATION.md) |
| Phase 1 language specification | [docs/](docs/) |
| Phase 2 front end: lexer, parser, name resolution, type checker, diagnostics | [src/](src/), tests in [tests/](tests/) |
| Phase 3 back end: NIR with explicit checks, initialisation analysis, LLVM code generation, linking, cross-compilation, debug line tables | [src/nir/](src/nir/), [src/codegen/](src/codegen/) |
| Phase 4: aggregates, enums, `switch`, raw pointers, modes and `unsafe`, `extern "C"` with per-target C ABI lowering, the `x86_64-novaris` target | [src/target/abi.c](src/target/abi.c), conformance tests in [tests/abi/](tests/abi/) |
| Phase 5: references, ownership, destructors, the non-lexical borrow checker, explicit lifetimes, `@overflow` | [docs/NOVAC_MEMORY_MODEL.md](docs/NOVAC_MEMORY_MODEL.md) |
| Phase 6 (in part): `defer`, `@cfg`, slices and `str`, `optional`/`result`, generics (with lifetime parameters), modules and `.nci` interfaces, the first `core`/`std` modules, checked formatting, C headers | [lib/](lib/) |
| Phase 7: freestanding targets, `@interrupt`, `@naked`, `asm`, `@section`, `mmio<T>`, stack probes; 33 NovarisOS kernel modules in NovaC | [tests/novarisos/](tests/novarisos/) |
| Phase 8: atomics and `core.sync`, `Send`/`Sync`, `std.thread`/`std.sync` (locks owning their data), LTO and PGO, `noalias`, `i128`/`u128`, the benchmark suite | [bench/](bench/) |
| Documentation consistency checker | `tools/check_docs.py` (`make check-docs`) |

Not implemented yet: what [docs/FEATURE_STATUS.md](docs/FEATURE_STATUS.md)
lists as planned, among them Phase 6's `public import`, the rest of the
generics list, `alloc` and most of `std`, and formatting of user types,
and later closures, `f16`/`f128`, ThinLTO, JSON diagnostics and
reproducible builds. Constructs the front end recognises
but cannot compile yet are rejected with error E9001 or E9002, naming the
phase that will implement them.

Next: Phase 6's open items, then **Phase 9**, the stable release.
See [docs/NOVAC_ROADMAP.md](docs/NOVAC_ROADMAP.md).

## Trying it

```bash
make
```

```bash
build/release-cc/ncc -O2 examples/phase2.nc -o phase2 && ./phase2; echo $?
```

```bash
build/release-cc/ncc --target=aarch64-linux-gnu examples/phase2.nc -o phase2-arm64
```

```bash
build/release-cc/ncc -O2 examples/phase4.nc -o phase4 && ./phase4
```

For NovarisOS, build LibNovaC (`make lib` in its checkout) and link
against it; the result is a static executable that also runs on x86-64
Linux:

```bash
build/release-cc/ncc --target=x86_64-novaris --libnovac=<libnovac>/build/target examples/phase4.nc -o phase4
```

`--dump-tokens`, `--dump-ast`, `--emit=typed`, `--emit=nir` and
`--emit=llvm-ir` show each stage. A failed run-time check stops the
program with its location:

```text
overflow.nc:2:32: panic: integer overflow in '+'
```

A program with mistakes gets diagnostics such as:

```text
demo.nc:3:12: error[E4010]: operands of '+' have different types 'i32' and 'u8'
   3 |     return a + b;
     |            ^~~~~
      = help: convert the other operand explicitly with `i32(...)`; operands are not converted implicitly (D-037)
```

## A taste of the designed language

*Not yet compilable: slices, `import` and formatting belong to later phases.*

```c
module demo;
import std.io;

u32 sum(slice<const u32> xs) {          // shared borrow; indexing is bounds-checked
    u32 total = 0;
    for (usize i = 0; i < xs.len; i++) {
        total += xs[i];                  // panics on overflow, never undefined behaviour
    }
    return total;
}

int main(void) {
    u32[4] values = { 1, 2, 3, 4 };
    io.println("sum = {}", sum(&values)); // format string checked at compile time
    return 0;
}
```

## Documentation

| Document | Contents |
| --- | --- |
| [NOVAC_SPEC.md](docs/NOVAC_SPEC.md) | language overview, declarations, statements, attributes, examples |
| [NOVAC_GRAMMAR.md](docs/NOVAC_GRAMMAR.md) | normative syntax (EBNF) |
| [NOVAC_TYPE_SYSTEM.md](docs/NOVAC_TYPE_SYSTEM.md) | types, integer semantics, conversions, generics |
| [NOVAC_MEMORY_MODEL.md](docs/NOVAC_MEMORY_MODEL.md) | safe / controlled / kernel modes, ownership, borrowing, unsafe, concurrency |
| [NOVAC_ABI.md](docs/NOVAC_ABI.md) | targets, data layout, calling conventions, C interop, NovarisOS specifics |
| [NOVAC_COMPILER_ARCHITECTURE.md](docs/NOVAC_COMPILER_ARCHITECTURE.md) | compiler pipeline and subsystems |
| [NOVAC_ROADMAP.md](docs/NOVAC_ROADMAP.md) | phases, exit criteria, Phase 2 plan |
| [NOVAC_DECISIONS.md](docs/NOVAC_DECISIONS.md) | architectural decision records, open questions |
| [FEATURE_STATUS.md](docs/FEATURE_STATUS.md) | implemented / planned / open / unsupported |
| [NOVARISOS_INTEGRATION.md](docs/NOVARISOS_INTEGRATION.md) | Phase 0 report, integration requirements, risks |
| [NOVARISOS_MIGRATION.md](docs/NOVARISOS_MIGRATION.md) | Porting the NovarisOS kernel to NovaC: verified modules, how to port, what remains |

## The NovarisOS ecosystem

NovaC is one of several separate projects:

- **NovaC** (this repository) — the language, its compiler (`ncc`, planned)
  and its own libraries (`core`, `alloc`, `std`, planned).
- **[LibNovaC](https://github.com/NaBrO-pixel/LibNovaC)** — the C standard
  library for NovarisOS. NovaC is not LibNovaC; hosted NovaC programs on
  NovarisOS will call LibNovaC through the C ABI.
- **[NovarisOS](https://github.com/NaBrO-pixel/NovarisOS)** — the
  operating system (x86-64).
- **libNova-Sys**, **Nova Runtime**, **Nova Linker** — planned ecosystem
  components that do not exist yet. NovaC is designed not to depend on
  them.

## Building and testing

Requirements: a C11 compiler (GCC ≥ 13 or Clang ≥ 18), GNU Make, Python 3,
and LLVM 18 with development files (e.g. `llvm-18-dev`). Cross-compiled
executables need the cross GCC toolchains (`gcc-aarch64-linux-gnu`,
`gcc-riscv64-linux-gnu`); running them in the tests needs `qemu-user`.
Missing cross tools make the tests skip, and report, those targets.

| Command | What it does |
| --- | --- |
| `make` | build `build/release-<cc>/ncc` |
| `make test` | build with AddressSanitizer and UndefinedBehaviorSanitizer, run unit tests, all compiler tests, the runner self-test and the documentation checks |
| `make test-all` | `make test` with both GCC and Clang |
| `make fuzz-run FUZZ_SECONDS=1800` | fuzz the front end (Clang with libFuzzer runtime, e.g. `libclang-rt-18-dev`) |
| `make check-docs` | documentation consistency checks only |
| `make install PREFIX=/usr/local` | install `ncc` and its library (`lib/novac`); `DESTDIR` for staging |
| `make install-test` | install into a scratch directory and check the installed compiler |
| `dpkg-buildpackage -b` | build the `novac` Debian package (Debian 13; runs `make test`) |

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Changes are recorded in
[CHANGELOG.md](CHANGELOG.md).

## License

PolyForm Noncommercial License 1.0.0 — see [LICENSE](LICENSE). How this
applies to programs compiled with NovaC is an open question (Q-01 in
[NOVAC_DECISIONS.md](docs/NOVAC_DECISIONS.md#outstanding-questions)).
