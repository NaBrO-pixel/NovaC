# NovaC Architectural Decision Records

Status: **Phase 1 — accepted unless marked otherwise.**

This file is append-only. A decision is never edited to mean something
different: it is *superseded* by a new record that names the old one.
Every other specification document cites decisions by ID (`D-NNN`), and
`tools/check_docs.py` verifies that every cited ID exists here.

Each record states the context, the options considered, the decision,
and its consequences. Where the original project brief proposed
something different, the record says so explicitly.

Status values: **Accepted**, **Provisional** (accepted for planning, to be
revisited before the phase that implements it), **Open** (not decided;
listed in [Outstanding questions](#outstanding-questions)).

---

## D-001 — Compiler implementation language: C11

**Status:** Accepted

**Context.** The brief requires the implementation language to be chosen
from the existing infrastructure. Phase 0 found: NovarisOS is written in
GNU C99 + NASM; LibNovaC is C11; both build with GNU Make and use Python 3
for tooling. NovaC itself had no code.

**Options.**

| Option | For | Against |
| --- | --- | --- |
| C11 + LLVM-C API | Matches both sister projects; the toolchain NovarisOS already needs; a later self-hosting path (NovaC can import C ABI); no new language in the ecosystem | Manual memory management in the compiler; LLVM-C API covers less than the C++ API; no generics in the implementation language |
| C++17 + LLVM C++ API | Full LLVM API; RAII; containers | Introduces a language used nowhere else in the ecosystem; LLVM C++ API is unstable across major versions |
| Rust + inkwell | Memory safety in the compiler itself | New language and toolchain for the ecosystem; NovaC would be bootstrapped from a different safe language, duplicating its purpose |

**Decision.** The compiler is written in **C11** (ISO C11 plus no
extensions beyond what both GCC 13 and Clang 18 accept with
`-std=c11 -Wall -Wextra -Werror`). The backend uses the **LLVM-C API**.

**Consequences.**
- The compiler uses arena allocation per compilation phase (see
  [NOVAC_COMPILER_ARCHITECTURE.md](NOVAC_COMPILER_ARCHITECTURE.md)) to keep
  manual memory management tractable.
- If a required LLVM facility has no C binding, a small C++ shim is
  permitted **only** under `src/codegen/shim/`, exporting a C interface,
  with each function justified in a comment. No C++ elsewhere.
- Self-hosting is a post-1.0 goal, not a commitment (see D-036).

## D-002 — Build system: GNU Make; test tooling in Python 3

**Status:** Accepted

**Context.** Both sister projects use GNU Make and Python 3 (standard
library only). CMake 3.28 is available but used by neither.

**Decision.** GNU Make, out-of-tree outputs under `build/`. Test runners
and documentation checks are Python 3 scripts using only the standard
library. No other build or test dependency is introduced without a new
decision record.

**Consequences.** Contributors on NovarisOS-oriented machines need nothing
new. LLVM is located with `llvm-config` (overridable via `LLVM_CONFIG`).

## D-003 — Backend: LLVM ≥ 18 via LLVM-C

**Status:** Accepted

**Decision.** Minimum supported LLVM is **18** (the version available in
the reference environment). The compiler links `libLLVM` through
`llvm-config --libs`. Optimisation uses the new pass manager through
`LLVMRunPasses` with pipeline strings (`default<O2>` etc.).

**Consequences.**
- Phase 3 requires LLVM development headers (`llvm-c/*.h`). They are not
  installed in the reference environment; installing `llvm-18-dev` (or
  equivalent) is a Phase 3 prerequisite.
- **LLVM does not perform C ABI lowering.** Like Clang, NovaC must
  classify aggregate arguments per target itself (see
  [NOVAC_ABI.md §5](NOVAC_ABI.md#5-c-calling-convention-lowering)). This is
  the largest single technical risk in C interoperability.
- LLVM major-version upgrades are deliberate events with their own
  decision record.

## D-004 — No textual preprocessor; `import` and `@cfg` replace it

**Status:** Accepted. **Deviates from the brief's example**, which used
`#include <nova/stdio.h>`.

**Context.** A C preprocessor operates on tokens before parsing. It
defeats separate compilation of modules (every importer re-parses
headers), makes diagnostics point into macro expansions, lets macros
silently change ownership-relevant code, and makes "what does this module
export" undecidable without expansion.

**Options.** (a) Full C preprocessor for compatibility. (b) A restricted
preprocessor (`#include`, `#if` only). (c) No preprocessor: modules for
sharing, attributes for conditional compilation, `constexpr` for
constants, generics and inline functions for macros.

**Decision.** (c). A line beginning with `#` is a lexical error (E1010)
whose diagnostic suggests the replacement (`import`, `@cfg`, `constexpr`).

**Consequences.**
- C headers are not textually includable. C declarations are imported by
  writing `extern "C"` declarations (Phase 4). An optional binding
  generator that reads C headers via libclang is *planned* as a separate
  tool, never a compiler dependency (see [FEATURE_STATUS.md](FEATURE_STATUS.md)).
- The brief's `#include <nova/stdio.h>` + `nova_print(...)` example
  becomes `import std.io;` + a type-checked print function (Phase 6; see
  D-026 and [NOVAC_SPEC.md §12](NOVAC_SPEC.md#12-standard-library-layering)).

## D-005 — Declarations: type-first C style, parseable without a symbol table

**Status:** Accepted

**Context.** C's declarator syntax (`int (*fp)(int)`, `int a[4]`) needs
the "lexer hack": the parser must know whether an identifier names a type.
NovaC declarations are order-independent across a module and imported
from other modules, so no symbol table exists at parse time.

**Decision.**
- Every type is written entirely **before** the declared name.
  Type constructors are postfix: `T*`, `T[N]`, `T&`, `R fn(P1, P2)`.
  C's `int a[4]` is written `i32[4] a`; C's `int (*f)(int)` is written
  `i32 fn(i32) f`.
- The parser decides between declaration and expression statements with
  the rule **"if a statement parses as a declaration, it is one"**
  (the rule D uses). `a * b;` declares `b` of type `a*`. Such
  statements have no useful expression meaning, so nothing is lost.
- Relational operators are **non-associative** (`a < b < c` is a syntax
  error), which removes the generic-argument ambiguity `a < b > c`.

**Consequences.** The grammar in [NOVAC_GRAMMAR.md](NOVAC_GRAMMAR.md) is
parseable with bounded backtracking and no semantic feedback. C-style
array declarators are rejected with a fix-it diagnostic (E2020).

## D-006 — Pointer and reference syntax

**Status:** Accepted. **Replaces the brief's proposed `borrow int*`.**

**Context.** The brief proposed `borrow int* reference = &value;`. That
spells a borrow as a qualified raw pointer, which conflates two things
with different rules (a raw pointer has no lifetime, a borrow does) and
has no way to say shared vs. exclusive.

**Decision.**

| Type | Meaning | Null? | Checked by borrow checker? |
| --- | --- | --- | --- |
| `T*` | raw pointer to mutable `T` | yes | no |
| `const T*` | raw pointer to immutable `T` | yes | no |
| `T&` | **exclusive** (mutable) borrow | never | yes |
| `const T&` | **shared** (immutable) borrow | never | yes |

Expressions: `&x` creates a shared borrow (`const T&`); `&mut x` creates
an exclusive borrow (`T&`). A borrow converts implicitly to the raw
pointer of matching constness; creating a raw pointer is safe,
dereferencing one is an unsafe operation.

The `const` placement rule is C's: `const` before the base type qualifies
the base; `const` after a `*` qualifies that pointer level; a top-level
`const` makes the binding immutable (`u8* const p`).

**Consequences.** `i32* p = &x;` is an error (shared borrow cannot become
a mutable pointer); the diagnostic suggests `&mut x`. Member access
through any pointer or reference uses `->`; `.` is for values only (C's
rule, kept).

## D-007 — Generic argument syntax

**Status:** Accepted

**Decision.** In type position: `Name<Args>` (`slice<u8>`,
`optional<i32>`). In expression position, explicit generic arguments use
`name::<Args>(...)`; they are usually inferred and omitted. Relational
operators are non-associative (D-005).

## D-008 — `optional`, `slice`, `atomic` are built-in generic types

**Status:** Accepted. **Refines the brief's `optional int`, `slice<int>`,
`atomic int`.**

**Context.** The brief mixed a qualifier style (`optional int`,
`atomic int`) with a generic style (`slice<int>`). One style is needed.
C11 `_Atomic int` also allows `counter++` to silently be a sequentially
consistent read-modify-write, hiding cost and ordering.

**Decision.** `optional<T>`, `result<T, E>`, `slice<T>` / `slice<const T>`,
`atomic<T>` and `mmio<T>` are built-in generic types with fixed layouts
(see [NOVAC_TYPE_SYSTEM.md](NOVAC_TYPE_SYSTEM.md)). `atomic<T>` has **no**
operators; every operation is a method with an explicit memory ordering.
(Amended by D-069: `mmio<T>` became a library type in `core.mmio`; by
D-070: `atomic<T>` is a library type in `core.sync`.)

## D-009 — Integer semantics: no undefined behaviour

**Status:** Accepted

**Context.** C: signed overflow is UB, operands are promoted to `int`,
shifts by ≥ width are UB, `INT_MIN / -1` is UB. Rust: overflow panics in
debug, wraps in release (two semantics). Zig: UB in ReleaseFast.

**Decision.**
- Arithmetic happens in the operand type. There are **no integer
  promotions** and no implicit signed/unsigned mixing.
- Overflow of `+ - * ++ --` and unary `-`, division by zero,
  `MIN / -1`, `MIN % -1`, and shift amounts `>=` the bit width are
  **checked errors that panic**, at every optimisation level including
  `-Ofast`.
- Wrapping arithmetic is spelled explicitly: `+%`, `-%`, `*%`, and the
  compound forms `+%=`, `-%=`, `*%=`.
- Saturating and overflow-reporting forms are library functions in
  `core.num` (Phase 6).

**Consequences.** NovaC is not assumed to match C on integer-heavy code;
check elimination by range analysis is an optimisation to be *measured*
(Phase 8), not promised. See D-016 for the only configurable aspect.

## D-010 — Conversions

**Status:** Accepted

**Decision.**
- **Implicit**: only lossless widening between integer types of the same
  signedness, unsigned→wider signed, `f32→f64`, borrow→raw pointer, `T`→
  `optional<T>`, array borrow→slice, and integer literals to any type that
  can represent the value.
- **Checked explicit**: `T(x)` converts and **panics** if the value is not
  representable (integer narrowing, sign change, float→int out of range
  or NaN).
- **Unchecked explicit** (always defined behaviour, never UB):
  `truncate::<T>(x)` (keep low bits), `bitcast::<T>(x)` (same size),
  `ptr_cast::<T*>(p)`, `addr(p)` / `ptr_from_addr::<T>(a)`.
- There is **no C-style cast** `(T)x`: it is ambiguous with
  parenthesised expressions without a symbol table (D-005). It is
  rejected with a fix-it (E2031).

## D-011 — The C-familiarity principle

**Status:** Accepted

**Decision.** *Code that looks like C either means what it means in C, or
is rejected with a diagnostic.* Documented exceptions, each of which turns
C undefined or implementation-defined behaviour into a **defined panic**,
never into a silently different result:

1. Integer overflow panics (C: UB for signed, wraps for unsigned — the
   unsigned case is a real divergence; `+%` restores C's meaning).
2. Arithmetic is performed at operand width, not promoted to `int`
   (where C would have produced a wider intermediate, NovaC panics on
   overflow instead of giving C's result).
3. Evaluation order of operands and arguments is left to right
   (C: unspecified).

Examples of rejection rather than reinterpretation: `0755` (leading-zero
octal), `(int)x` casts, implicit `switch` fallthrough, `if (x = 1)`,
`int a[4]`, `.5` float literals.

## D-012 — Three programming modes as module-level capability sets

**Status:** Accepted

**Decision.** Every module has exactly one mode: `safe` (default),
`controlled`, or `kernel`, declared by an attribute on the module
declaration: `@mode(kernel) module arch.x86_64.idt;`.

- The mode states which *unsafe operations* may appear in the module.
  It does **not** make them implicit: every unsafe operation still has
  to be inside an `unsafe { }` block or an `unsafe` function, in every
  mode.
- An `unsafe` block permits only the operations listed as unsafe in
  [NOVAC_MEMORY_MODEL.md §6](NOVAC_MEMORY_MODEL.md#6-unsafe-operations).
  Borrow checking, initialisation checking, type checking, bounds checks
  on slices and arrays, and overflow checks **continue to apply inside
  unsafe blocks**. ("Unsafe never silently disables unrelated checks.")
- The driver option `--max-mode=safe|controlled|kernel` caps the mode a
  compilation accepts, so an application build can refuse kernel modules.

**Consequences.** Guarantees per mode are tabulated in
[NOVAC_MEMORY_MODEL.md §2](NOVAC_MEMORY_MODEL.md#2-the-three-modes). A safe
module may call public, non-`unsafe` functions of controlled or kernel
modules: those modules are responsible for upholding safety at their
boundary (the "safe abstraction" model).

## D-013 — Ownership and borrow analysis runs on NovaC IR, not the AST

**Status:** Accepted. **Reorders the brief's pipeline**, which placed
ownership analysis before IR generation.

**Context.** Borrow lifetimes that end at last use (non-lexical
lifetimes), conditional moves, loops and early returns are dataflow
problems over a control-flow graph. Rust replaced its AST borrow checker
with a CFG-based one for exactly this reason.

**Decision.** Pipeline: parse → AST → name resolution → type checking →
typed AST → **lowering to NIR** (a CFG of basic blocks over typed places)
→ **initialisation, move, borrow and lifetime analysis on NIR** → NIR
cleanup → LLVM IR. Full pipeline in
[NOVAC_COMPILER_ARCHITECTURE.md](NOVAC_COMPILER_ARCHITECTURE.md).

## D-014 — Copy and move

**Status:** Provisional (revisit before Phase 5)

**Options.** (a) Rust: move by default; `Copy` only by explicit opt-in.
(b) Structural: plain-data structs are implicitly `Copy`.

**Decision.** (b). A type is **Copy** if it is a scalar, raw pointer,
shared borrow, function pointer, `slice<const T>`, array of Copy, or a
struct/union whose fields are all Copy *and* which has no destructor and
is not marked `@nocopy`. All other types **move**.

**Rationale.** C structs are passed by value constantly; requiring
annotation on every plain struct fights the C-familiarity goal. The cost
is that adding a destructor or a non-Copy field changes a type from copy
to move — which produces compile errors at every affected use, never
silent behaviour change.

## D-015 — Panics abort; no unwinding

**Status:** Accepted

**Decision.** A panic (failed check, `unwrap` of `none`, explicit
`panic(...)`) calls the panic handler, which must not return. There is no
stack unwinding and destructors are not run. Hosted builds get a default
handler (print to stderr, abort); freestanding builds must define one
(see [NOVAC_ABI.md §9](NOVAC_ABI.md#9-runtime-and-freestanding-contract)).

**Consequences.** No unwind tables are required; no personality routine;
kernel-friendly. Recoverable errors use `optional`/`result` (D-026).

## D-016 — No global switch disables safety checks

**Status:** Accepted. **Interprets the brief's "configurable safety
checks" for controlled mode.**

**Decision.** No compiler flag removes bounds, overflow, or null checks
from code that the type system treats as safe. What *is* configurable:

1. **Overflow policy, scoped:** in `controlled` and `kernel` modules,
   `@overflow(wrap)` on a function or module makes `+ - *` wrap (defined
   behaviour) instead of panicking.
2. **Unchecked operations, per call site:** unsafe intrinsics such as
   `get_unchecked`, `add_unchecked` (overflow is UB) exist and require an
   `unsafe` block.
3. **Check-failure reporting:** `-fpanic=verbose|minimal` controls how much
   location information panics carry (affects binary size, not
   semantics).

## D-017 — Default struct layout is the C layout

**Status:** Accepted

**Decision.** Structs are laid out in declaration order with the target C
ABI's alignment and padding rules, identical to `@repr(C)`. The compiler
never reorders fields. `@packed` and `@align(N)` modify layout explicitly.
Because default layout *is* C layout, `@repr(C)` is accepted but
redundant; it exists to document intent at FFI boundaries.

## D-018 — Calling conventions

**Status:** Accepted

**Decision.** Functions declared `extern "C"` follow the target's C ABI,
which is the only **stable** NovaC ABI. The ABI of ordinary NovaC
functions is unspecified and may change between compiler versions
(initially it is the C calling convention, which keeps debugging simple).
Explicit conventions are selected with `@callconv(...)`; see
[NOVAC_ABI.md §6](NOVAC_ABI.md#6-calling-conventions).

## D-019 — Module system shape

**Status:** Accepted

**Decision.**
- One source file is one module; its first declaration is
  `module a.b.c;` and must match its path relative to a source root.
- `import a.b;` makes the module available **qualified** (`b.f()`;
  `import a.b as x;` renames). `import a.b.{f, g};` imports names
  unqualified. The brief's example (`import math;` then unqualified
  `add(...)`) is written `import math.{add};` or `math.add(...)`.
- Symbols are private to their module unless declared `public`.
- **Import cycles are an error** in version 1.
- Separate compilation: each module compiles to an object file plus a
  **`.nci` interface file** (see
  [NOVAC_COMPILER_ARCHITECTURE.md §8](NOVAC_COMPILER_ARCHITECTURE.md#8-modules-and-separate-compilation)).

## D-020 — Names reserved to avoid collisions with LibNovaC

**Status:** Accepted

**Context.** Phase 0 found that LibNovaC already owns the `NOVAC_*` macro
prefix, the `novac_*` C symbol prefix, the `<novac/...>` header directory,
and the Make variable `NOVAC_CC` (which names the *C compiler used to
build LibNovaC*). NovarisOS's `Makefile.amd64` uses `NOVAC_DIR`,
`NOVAC_TEST` and `novac-force` to mean LibNovaC.

**Decision.** The NovaC project never defines or emits any of these.

| Use | NovaC name |
| --- | --- |
| Compiler driver executable | `ncc` |
| Make/environment variable naming the NovaC compiler | `NCC` |
| Compiler-internal C symbols | `nc_` prefix |
| Runtime / compiler-emitted support symbols | `__nova_` prefix |
| Mangled NovaC symbols | `_NC` prefix (see NOVAC_ABI.md §7) |
| C headers generated for C consumers of NovaC exports | `<nova/...>` |

## D-021 — Library layering: `core`, `alloc`, `std`

**Status:** Accepted

**Decision.**
- `core`: freestanding, no heap, no OS. Built-in type support, slices,
  optionals, atomics, `mmio`, intrinsics, `core.ffi` C types, formatting
  into caller-provided buffers. Always available.
- `alloc`: heap data structures, parameterised by an allocator interface.
  Requires an allocator to be provided; never assumes one exists.
- `std`: hosted facilities (files, threads, processes, time). Talks to the
  OS **only** through a `std.sys` interface. Its first implementation
  binds to a C library over the C ABI (LibNovaC on NovarisOS, glibc on
  Linux hosts). When libNova-Sys exists, `std.sys` is re-targeted to it.

**Consequences.** NovaC is not implemented as LibNovaC and does not
depend on it for anything but hosted OS access; freestanding programs
use only `core`. The language standard library is a NovaC library, not a C
library.

## D-022 — Freestanding is a target property, orthogonal to mode

**Status:** Accepted. **Refines the brief's `@kernel @no_runtime`.**

**Decision.** *Freestanding* (no OS, no `std`) is selected by the target
(`--target x86_64-unknown-none`) or `--freestanding`. *Kernel mode* is a
permission set for a module. They are independent: a kernel-mode module
can be unit-tested hosted; a freestanding embedded program can be
entirely safe-mode. `@no_runtime` is unnecessary because NovaC never
requires a runtime (D-015, NOVAC_ABI.md §9). The brief's example becomes:

```c
@mode(kernel) module kernel.entry;

@export("kernel_entry") @section(".text.entry")
extern "C" void kernel_entry() { ... }
```

## D-023 — Initial targets: 64-bit, little-endian, ELF

**Status:** Accepted

**Decision.** Supported architectures: x86-64 (baseline x86-64-v1),
AArch64 (ARMv8.0-A, little-endian), RISC-V 64 (RV64GC, `lp64d`).
Object format: ELF64 only. 32-bit targets, big-endian targets, PE/COFF and
Mach-O are unsupported.

**Consequences.** NovarisOS currently runs only on x86-64 (its legacy
i386 kernel is not a NovaC target). AArch64 and RISC-V are supported as
Linux-hosted and freestanding targets; **NovaC cannot target NovarisOS on
those architectures until NovarisOS is ported to them**, which is outside
this project.

## D-024 — Assignment is not a value; evaluation order is defined

**Status:** Accepted

**Decision.** Assignment and compound assignment are expressions of type
`void`; using one where a value is needed (`if (x = 1)`, `a = b = 0`) is a
type error (E4030). `++`/`--` exist in prefix and postfix form and yield
values. Operands, arguments and initialisers are evaluated left to right.
The comma operator does not exist; `for` headers accept comma-separated
expression lists.

## D-025 — `switch` without implicit fallthrough

**Status:** Accepted

**Decision.** Each non-empty `case` body must end in `break`, `continue`,
`return`, a call to a no-return function, or the statement `fallthrough;`.
Otherwise E2050. Consecutive labels (`case 1: case 2:`) share one body as
in C. A `switch` over an enum must be exhaustive or have `default`.

## D-026 — Errors are values; `try` propagates

**Status:** Accepted

**Decision.** No exceptions. `optional<T>` and `result<T, E>` carry
failure. `try expr` evaluates `expr`; on `none`/error it returns early
from the enclosing function with that value (converted if needed). The
postfix `?` operator used by Rust is **not** adopted: it conflicts with
C's conditional operator `a ? b : c`, which NovaC keeps.

## D-027 — Memory model; MMIO without a `volatile` qualifier

**Status:** Accepted

**Decision.** NovaC adopts the C++11/C11 memory model as implemented by
LLVM, with orderings `relaxed`, `acquire`, `release`, `acq_rel`, `seq_cst`
(no `consume`). Volatile access is expressed with `volatile_load` /
`volatile_store` intrinsics and the `mmio<T>` type, **not** a `volatile`
type qualifier, whose C semantics (which accesses are volatile through
which lvalues) are a long-standing source of bugs. `volatile` is a
reserved word whose use produces a fix-it diagnostic.

## D-028 — Inline assembly uses GCC extended syntax

**Status:** Accepted

**Decision.** `asm volatile ("template" : outputs : inputs : clobbers);`
with GCC constraint strings, mapped to LLVM inline asm. x86 templates use
AT&T syntax by default (as NovarisOS's existing GCC inline asm does);
`@asm_syntax(intel)` selects Intel. Module-level assembly and `@naked`
functions are supported in kernel mode.

## D-029 — No language-level async in version 1

**Status:** Provisional

**Decision.** `async` and `await` are reserved. Asynchronous programming
in version 1 is library-level (callbacks, readiness polling). A future
design will lower `async` functions to stackless state machines with no
mandatory executor or runtime; executors would be ordinary libraries.

## D-030 — Literals

**Status:** Accepted

**Decision.** Integer: decimal, `0x`, `0o`, `0b`, with `_` separators and
optional type suffix (`255u8`, `1_000i64`); a leading `0` followed by
digits is an error (E1020). Float: requires digits on both sides of `.`
or an exponent (`1.0`, `1e9`, `0x1.8p3`), suffixes `f32`/`f64`. Untyped
literals take their type from context, default `i32` / `f64`, and it is a
compile-time error if the value does not fit. Character literal `'a'` is
a `u8` and must be ASCII. String literal `"..."` has type `str`
(`slice<const u8>`, UTF-8, not NUL-terminated); `c"..."` has type
`const c_char*` and is NUL-terminated.

## D-031 — C's fundamental type names

**Status:** Accepted

**Decision.** `int` is a keyword alias for `i32` (fixed: 32-bit on every
target). `char`, `short`, `long`, `signed`, `unsigned` are not NovaC
types: their C sizes and signedness vary by target (e.g. `char` is signed
on x86-64 Linux but unsigned on AArch64 and RISC-V Linux; `long` is 64-bit
on LP64 but 32-bit on Windows). C interop uses `core.ffi` aliases
(`c_char`, `c_int`, `c_long`, …) whose definitions are per-target. Using
`char`/`long`/etc. produces a fix-it diagnostic (E3011).

## D-032 — Adjustments to the phase plan

**Status:** Accepted

**Context.** Reviewing the brief's roadmap found gaps: name resolution and
type checking are not assigned to any phase, but Phase 3 code generation
needs typed programs; structs, arrays and pointers are not assigned
before Phase 4 needs them for C struct layout; raw pointers would exist in
Phase 4 before the `unsafe` gate in Phase 5, creating a window where
pointer dereference compiles in safe code.

**Decision.**
- Phase 2 includes name resolution and type checking for its subset.
- Phase 4 introduces structs, enums, unions, fixed arrays, raw pointers,
  **and** `unsafe` blocks and mode checking, together. There is never a
  build in which a raw pointer can be dereferenced outside `unsafe`.
- Phase 5 adds references, ownership, borrowing, lifetimes and bounds
  checks.

## D-033 — Generics are bounded and checked at definition

**Status:** Provisional (syntax of `interface` to be revisited before Phase 6)

**Decision.** Generic functions and types are type-checked once against
their declared bounds (`T: Ord`), not re-checked per instantiation like C++
templates. Code generation is by monomorphisation. Bounds are
`interface`s. Dynamic dispatch (interface objects / vtables) is **Open**.

## D-034 — No `goto`; `defer` instead

**Status:** Provisional

**Decision.** `goto` is reserved and unsupported in version 1: jumps
across initialisations and borrows complicate every analysis, and the
dominant C use (`goto cleanup;`) is served by destructors and `defer`.
`defer stmt;` runs `stmt` when the enclosing block exits normally (not on
panic, D-015). Labelled `break`/`continue` are planned.

**Implemented in Phase 6.** Deferred statements and destructors of one
block end in reverse order of their appearance, on every exit: the end of
the block, `break`, `continue`, `fallthrough` and `return`. A returned
value is computed before they run. A deferred statement cannot declare a
variable, nor leave itself with `return`, `break` or `continue` (E4066);
it is lowered once per exit.

## D-035 — Debug information

**Status:** Provisional

**Decision.** DWARF 5 (DWARF 4 selectable) emitted through the LLVM-C
DIBuilder. Until a DWARF language code for NovaC exists, compile units
use `DW_LANG_C11` so existing debuggers display values sensibly.

## D-036 — Documentation and process

**Status:** Accepted

**Decision.** Specifications live in `docs/`. The single source of truth
for what works is [FEATURE_STATUS.md](FEATURE_STATUS.md). Decisions are
append-only. Self-hosting the compiler is a post-1.0 consideration, not a
roadmap commitment. Performance claims require reproducible benchmarks
committed with their harness (no benchmark results exist yet).

## D-037 — Implicit conversions only at coercion sites; untyped constants

**Status:** Accepted (Phase 2)

**Context.** Phase 1 contained a contradiction found while implementing
the type checker: NOVAC_TYPE_SYSTEM.md §2.2 said binary operands "must
have the same type after implicit conversion", which would make
`i32 + u8` valid (u8 widens losslessly to i32), while
NOVAC_COMPILER_ARCHITECTURE.md used `i32 + u8` as its example of error
E4010.

**Options.** (a) Widen operands implicitly to a common type (C's usual
arithmetic conversions, restricted to lossless cases). (b) Require
identical operand types; widen only where a value flows into a place of
known type.

**Decision.** (b). Implicit widening (NOVAC_TYPE_SYSTEM.md §5.1) applies
only at *coercion sites*: initialisation, assignment, function arguments
and `return`. Between the operands of a binary operator, typed operands
must have identical types (E4010). Untyped constants (unsuffixed literals
and constant expressions of them) adopt the other operand's type, or the
expected type, and are evaluated exactly; operators that depend on a width
give two untyped operands the expected integer type, otherwise `i32`.

**Consequences.** Mixed-width arithmetic is written with an explicit
conversion (`i64(a) + b`), so the width of every operation is visible in
the source. The typed AST records each implicit widening as an explicit
`implicit` node for later phases.

## D-038 — A variable may not be used in its own initialiser

**Status:** Accepted (Phase 2)

**Context.** In C a variable's scope begins at its declarator, so
`int x = x;` reads an indeterminate value (undefined behaviour). If NovaC
instead began the scope after the initialiser, `i32 x = 1; { i32 x = x; }`
would silently read the *outer* `x` — a C-looking program with a different
meaning, which D-011 forbids.

**Decision.** The scope begins at the declarator, as in C, and any use of
the variable inside its own initialiser is an error (E3003). Earlier
declarators in the same declaration are already initialised and may be
used (`i32 a = 1, b = a;`).

## D-039 — Hosted panics: a weak default handler printing with `dprintf`

**Status:** Accepted (Phase 3)

**Context.** NOVAC_ABI.md §9 requires a `__nova_panic` symbol and says
hosted programs get a default. Some code must print the message and stop
the process, but D-015 and the brief forbid a mandatory runtime library.

**Options.** (a) A runtime library linked into every program. (b) The
default handler is generated into every hosted object as a *weak*
definition: `dprintf(2, "<file>:<line>:<col>: panic: <message>\n")`, then
`abort()`.

**Decision.** (b). Both functions are standard C (glibc and LibNovaC
provide them). The format matches compiler diagnostics. A program can
replace the handler with a strong definition (Phase 4, `extern "C"` /
`@panic_handler`). Freestanding targets get no default (Phase 7).

**Consequences.** A panic ends the process with `SIGABRT`, exit status 134
in a shell. No runtime file is linked, so Q-01 (licensing of linked code)
still applies only to code generated into the program.

## D-040 — `-Ofast` does not use `nnan` or `ninf`

**Status:** Accepted (Phase 3). **Corrects NOVAC_COMPILER_ARCHITECTURE.md
§10 of Phase 1**, which listed `nnan ninf` among the `-Ofast` flags.

**Context.** Testing found that with LLVM's `nnan`, `i32(x / x)` with
`x = 0.0` no longer panicked. Under `nnan`/`ninf`, an operation producing
NaN or infinity yields *poison*, and branching on poison (as every check
does) is undefined behaviour. That would make undefined behaviour
reachable from safe code, contradicting D-009, D-016 and
NOVAC_MEMORY_MODEL.md §1.

**Decision.** `-Ofast` sets only `reassoc`, `nsz`, `arcp`, `contract` and
`afn`. These may change floating-point *results* (by rounding, the sign of
zero or approximate functions), but they never create poison.
`tests/run/panic_conv_float_nan.nc` runs at `-Ofast` as a regression test.

## D-041 — Definite initialisation is checked from Phase 3

**Status:** Accepted (Phase 3). **Moves part of F-402 from Phase 5.**

**Context.** Phase 2 accepted `i32 x; return x;` because no code was
generated. Once code is generated, that program reads an indeterminate
value: undefined behaviour from safe code.

**Decision.** The definite-initialisation analysis (E5031) runs on NIR in
Phase 3, before code generation and as part of `--check`. Move checking,
the other half of NOVAC_MEMORY_MODEL.md §5, stays in Phase 5 with
ownership.

## D-042 — Hosted linking and cross testing use the GNU toolchain and QEMU

**Status:** Accepted (Phase 3)

**Decision.** Executables are linked by the C compiler driver for the
target: `cc` on the host, and `aarch64-linux-gnu-gcc` or
`riscv64-linux-gnu-gcc` when cross-compiling. The driver supplies the C
library's start files and linker defaults (PIE, so code is generated
position-independent). `--linker=` overrides it. Cross-compiled tests run
under QEMU user-mode emulation with `QEMU_LD_PREFIX` pointing at the
cross C library. Nova Linker remains future work (NOVAC_ABI.md §8).

**Consequences.** Building cross executables needs the cross GCC packages.
Running cross tests also needs `qemu-user`. When they are missing, the
test runner reports those configurations as skipped, never as passed.

## D-043 — Omitted initialiser members are zero, when zero is a valid value

**Status:** Accepted (Phase 4)

**Context.** NOVAC_TYPE_SYSTEM.md §3.2 first required every field of an
initialiser list to be given. Definite initialisation tracks variables
whole (D-041), so a field cannot be assigned before its struct is
initialised, and an array of 4096 elements would need 4096 values or
`uninit` (unsafe). The alternatives:

1. Require every member (Rust): safe, but large arrays need `unsafe` or a
   repeat syntax NovaC does not have.
2. Zero-fill omitted members, as C does: familiar, and `{}` is a cheap way
   to initialise anything. But zero is not a valid value of every type: an
   enum may have no enumerator 0, and Phase 5 references are never null.
3. Add a repeat initialiser (`{0; 4096}`): new syntax for one case.

**Decision.** Option 2, restricted to types for which the all-zero bit
pattern is a valid value ("zeroable"): integers, floats, `bool`, raw
pointers, unions, an enum with an enumerator whose value is 0, and arrays
and structs whose members are all zeroable. Omitting a member that is not
zeroable is E4081. `{}` zero-initialises a whole value of a zeroable type.
A union initialiser sets at most one field; the rest of the union's bytes
are zero.

**Consequences.** `i32[4096] buf = {};` is safe and needs no new syntax;
C code that relies on `= {0}` translates directly. Field-by-field
initialisation after a bare declaration remains an error (E5031): write
`= {}` first.

## D-044 — Until Phase 5, `&x` is a raw pointer, and only where one is expected

**Status:** Accepted (Phase 4)

**Context.** C interoperability (Phase 4) needs addresses of locals,
fields and statics. In the final language `&x` is a reference, which
coerces to a raw pointer (NOVAC_TYPE_SYSTEM.md §5.1); references and the
borrow checker arrive in Phase 5. The alternatives:

1. Give `&x` the type `const T*` now: `auto p = &x;` would then change type
   when references arrive.
2. A separate address-of operator or builtin (`addr_of(x)`): new syntax
   that Phase 5 would make redundant.
3. Accept `&x` only where the expected type is a raw pointer
   (initialisers, assignments, arguments, returns, comparison with a
   pointer), with the result `const T*` (`&mut x`: `T*`).

**Decision.** Option 3. Every program accepted now keeps its meaning when
`&x` becomes a reference that coerces to a pointer. Elsewhere `&x` is
E9001 (Phase 5). Taking an address is safe, including of a mutable static;
dereferencing is unsafe.

**Consequences.** Pointers made this way carry no lifetime: a pointer to a
local outlives it without a diagnostic, and using it then is undefined
behaviour of the unsafe code that dereferences it, as in Rust's raw
pointers.

## D-045 — The `core.ffi` names are predeclared until modules exist

**Status:** Accepted (Phase 4)

**Context.** C interoperability needs `c_int`, `c_char`, `c_void` and the
other C types (NOVAC_SPEC.md §10: `core.ffi`), but `import` arrives in
Phase 6. The alternatives: make them keywords; predeclare them; or wait
for modules.

**Decision.** They are predeclared in every module, as aliases of the
matching NovaC integer types (`c_char` depends on the target) and an opaque
struct `c_void`. A module's own declaration of the same name takes
precedence. When `core.ffi` exists, the predeclared names become imports
of it in the prelude, so programs keep compiling.

## D-046 — Function pointer types move to Phase 6, with `optional`

**Status:** Accepted (Phase 4); superseded for non-null function pointers by D-049

**Context.** NOVAC_TYPE_SYSTEM.md §3.5 makes function pointers non-null,
with `optional<R fn(P...)>` for nullable ones, so that C callbacks that may
be NULL have a sound type. `optional` is Phase 6. Introducing non-null
function pointers now would leave nullable C callbacks unrepresentable.
Alternatively they could be nullable raw pointers now, but that would
change their meaning later.

**Decision.** Function pointer types and calls through them are
implemented in Phase 6 together with `optional`. Phase 4 C interoperability
covers direct calls in both directions. APIs that take callbacks (`qsort`,
`signal`) wait for Phase 6; `@callconv(c)` on function types moves with
them.

## D-047 — References arrive before the borrow checker, as parameters only

**Status:** Accepted (Phase 5, step 5a-1). The restriction was lifted by D-054 in 5a-3; the call-site check remains

**Context.** Methods need references (`const Self&`, `Self&`), but checking
references in general needs non-lexical liveness on NIR (D-013), which is
the largest single piece of Phase 5. Shipping references without any
check would let safe code create dangling or aliasing references.

**Decision.** Until the borrow checker exists, a reference type may only
be the type of a parameter (including `self`). Reference locals, results,
fields and assignments to reference parameters are E9001. Every reference
is then created for one call, as an argument, and lives exactly as long as
that call, so checking the arguments of each call against each other
enforces NOVAC_MEMORY_MODEL.md §4.1: an argument borrowed exclusively
conflicts with any other use of an overlapping place in the same call
(E5012), and one borrowed shared with an exclusive borrow or a write
(E5011). Borrows inside a nested call end before the outer call and count
as uses. The receiver's exclusive borrow is two-phase: reads in the other
arguments are allowed (`v.push(v.len())`). A reference to a mutable static
needs `unsafe`. A reference converts to a raw pointer of the same or more
constness.

**Consequences.** Programs written now stay valid when the restriction is
lifted. Until then, values are returned by value, and pointers stand in
for stored references (in unsafe code).

## D-048 — The kernel subset of Phase 7 comes forward, to migrate NovarisOS

**Status:** Accepted (Phase 5)

**Context.** The goal now includes migrating NovarisOS kernel code to
NovaC. The NovarisOS amd64 kernel is built with `-mcmodel=kernel
-mno-red-zone -mno-sse -mno-mmx -fno-pic -fno-builtin`, talks to devices
through port I/O and memory-mapped registers, and reports fatal errors
itself. Without a kernel target, inline assembly, volatile access and a
way to replace the panic handler, no kernel source file can be written in
NovaC. The rest of Phase 7 (`@interrupt`, `@naked`, `@section`, `mmio<T>`,
other freestanding targets) is not needed to start. The alternatives:

1. Wait for Phase 7 and keep Phase 5 order. Nothing can move until then.
2. Bring all of Phase 7 forward. This is a lot of work that the first
   modules do not need.
3. Bring forward the smallest subset that lets real kernel modules be
   ported, and test it by building and booting NovarisOS. (Recommended.)

**Decision.** Option 3. These are implemented now:

- the `x86_64-novaris-kernel` target (NOVAC_ABI.md §10.2): kernel code
  model, static relocations, no red zone, no SSE/MMX, `"no-builtins"` so
  loops never become calls to the kernel's `memcpy`, floating point
  rejected (E7010), objects only (E8007);
- GCC-style `asm` statements with AT&T templates (D-028) in
  `@mode(kernel)` modules (E6002) and unsafe code, checked operands
  (E6005);
- `volatile_load::<T>(p)` / `volatile_store::<T>(p, v)` on scalars, in
  unsafe code (D-027; `mmio<T>` stays in Phase 7);
- `@panic_handler`: a NovaC function that `__nova_panic` calls with the
  fields of `__nova_panic_info` (E3042). Without one, a kernel provides
  `__nova_panic` itself, in C or NovaC.

Porting showed that `truncate`/`bitcast` (NOVAC_TYPE_SYSTEM.md §5.3),
`@align` on statics and `@noreturn` were also needed, and they are also
implemented now. `tests/novarisos/` builds NovarisOS with ported modules
and runs its own boot test under QEMU (docs/NOVARISOS_MIGRATION.md).

**Consequences.** Phase 5 (ownership, the borrow checker) is paused, not
dropped. Kernel modules can be ported one at a time; what blocks the rest
(function pointers, bitfields, variadic definitions, the 32-bit kernel)
is listed in docs/NOVARISOS_MIGRATION.md.

## D-049 — Non-null function pointers come before `optional`

**Status:** Accepted (Phase 5, NovarisOS migration)

**Context.** D-046 deferred function pointers to Phase 6 so that nullable
C callbacks would have a sound type (`optional<R fn(P...)>`). Migrating
NovarisOS needs them now: `net` registers TCP's input routine, and
`vmspace64_reclaim_unused` takes a predicate. Neither pointer is ever
null. The alternatives:

1. Keep D-046 and restructure each callback into a direct call. This
   works for one caller and one target, but couples modules that the C
   design keeps apart, and C libraries that take callbacks (`qsort`)
   stay unusable.
2. Make function pointers nullable raw pointers now. Their meaning would
   change when `optional` arrives (D-046 rejected this).
3. Implement the non-null types of NOVAC_TYPE_SYSTEM.md §3.5 now, and
   leave only the nullable form to Phase 6. (Recommended.)

**Decision.** Option 3:

- `R fn(P...)` is a pointer to a NovaC-convention function and
  `@callconv(c) R fn(P...)` to a C-convention one; they are distinct
  types (D-018). Both are 8 bytes, never null: `null` does not convert,
  and a static, a field or an initialiser list cannot leave one
  zero-filled (E4086, E4081).
- A function name converts to its pointer type: a NovaC function to
  `R fn(P...)`, an `extern "C"` function (defined or imported) to
  `@callconv(c) R fn(P...)`. It is a constant expression, so statics can
  hold tables of functions. A static containing a union cannot (E9001):
  its bytes are emitted directly.
- `f(x)` calls through a pointer held by a variable, a parameter, a
  static or any expression; `s.f(x)` and `p->f(x)` call through a field
  when the type has no method of that name. Calling through a C pointer
  is unsafe, like calling a C function. A C pointer's parameters and
  result must be FFI-safe (E7030); a NovaC pointer cannot cross a C
  boundary.
- Not yet (E9001): pointers to unsafe NovaC functions (the type has no
  unsafe form), to methods, and variadic function types. Function
  pointers cannot be compared or converted to integers.

**Consequences.** C callbacks that are never NULL (`qsort`'s comparator,
NovarisOS's registration functions) work now. A C API whose callback may
be NULL still needs `optional<R fn(P...)>`, which stays in Phase 6 with
D-046; until then a C prototype or struct declares such a callback
`c_void*`, which may be null, and `ptr_cast` converts between `c_void*` (or
any raw pointer) and a C function pointer, as a C cast does. To a function
pointer it is unsafe: nothing checks that the address is a function, or
that it is not null.

## D-050 — `@config` constexprs take build-time values from `-D`

**Status:** Accepted (Phase 5, NovarisOS migration)

**Context.** NovarisOS sizes its network tables with
`#ifndef TCP_MAX_CONNECTIONS / #define TCP_MAX_CONNECTIONS 4`, and its
amd64 Makefile passes `-DTCP_MAX_CONNECTIONS=128` and similar to every
object. Struct layouts shared with C code depend on the values, so a
NovaC port must get the same numbers as the C objects it links with.
`@cfg` (§10, planned) selects code by boolean conditions; it does not
supply numbers. The alternatives:

1. Hard-code the values in the port. A change to the Makefile would
   silently give NovaC and C objects different layouts.
2. A restricted preprocessor (`#define` only). D-004 rejects any
   preprocessor.
3. A constexpr attribute whose value the command line can replace, with
   the C spelling `-DNAME=VALUE`. (Recommended.)

**Decision.** Option 3: `@config constexpr T NAME = default;`
(NOVAC_SPEC.md §10). Only integer and `bool` constexprs can be `@config`
(E3043); a `-D` value is parsed as an integer literal or `true`/`false`
and must fit `T` (E3043). `-D` names that no module declares are ignored,
as C ignores unused macros, so a build passes one set of flags to every
object.

**Consequences.** A Makefile passes its existing `-D` flags to `ncc`
unchanged. A `-D` name misspelt on the command line is not reported, as
in C. `@cfg` stays planned for selecting code by target and feature.

---

## D-051 — Statics imported from C

**Status:** Accepted (Phase 5, NovarisOS migration)

**Context.** NovaC could import C functions but not C data. The NovarisOS
kernel files that remain in C read data other objects define:
`kmain64.c` refers to 62 such symbols (the linked-in userland images and
their lengths, among others), `syscall64.c` to 3 and `smp64.c` to the AP
trampoline's bytes and length. A port has to reach that storage under
its C symbol. The alternatives:

1. Read the address with `asm` (`leaq sym(%rip), %0`) and convert it with
   `ptr_from_addr`. It works today, but needs `asm` (kernel mode only),
   gives up the type, and hides the dependency from the compiler.
2. An accessor function written in C for each symbol. It adds C code to
   a migration that is removing it.
3. Allow `static` declarations in `extern "C" { }` blocks: a typed
   declaration of storage C defines. (Recommended; the grammar already
   reserved the form.)

**Decision.** Option 3. `extern "C" { static T name; static const T
name; }` declares an external global under the symbol `name`, or the one
`@link_name("sym")` gives, with no initialiser (E2001). A mutable one is
accessed only in `unsafe` code (E6003), as any mutable static; a `const`
one can be read from safe code and never written (E4004). Its type must
be one C can store and NovaC read as written (E7030): an enum needs an
explicit underlying type, and a function pointer, which C may leave null,
is declared as `c_void*` and converted with `ptr_cast` after a null check.
Arrays and `@packed` structs are allowed: data has no calling convention.
A C array declared without a length (`extern const uint8_t blob[];`) is
imported as its first element, `static const u8 blob;`, and `&blob` used
as a pointer: NovaC has no unsized arrays.

**Consequences.** The compiler trusts the declaration: a type or
constness that differs from the C definition is undefined behaviour, as
in C with a wrong `extern`. The imported symbol takes part in the
duplicate-symbol check (E3002). No storage is emitted, so the object
needs the C definition at link time.

---

## D-052 — C string constexprs and `@config` strings

**Status:** Accepted (Phase 5, NovarisOS migration)

**Context.** `kmain64.c`, one of the two NovarisOS files still in C,
takes strings from the build: `#ifndef CHROME64_URL / #define
CHROME64_URL "https://..."`, set by the Makefile's Chromium targets with
`-DCHROME64_URL=\"$(CHROME_NET_URL)\"`, and `#ifdef CHROME64_PROXY` on a
string that is passed only sometimes. D-050 covers integers and `bool`
only, and constexprs of pointer type were Phase 6 (E9001). The
alternatives:

1. Hard-code the strings in the port. The Makefile targets that set them
   would silently build a kernel that ignores them.
2. A `static const c_char*` the build can override. Statics have
   storage and an address; a build value would need a link-time or
   section trick, and `-D` would mean different things for statics and
   constexprs.
3. Allow `const c_char*` constexprs whose value is a `c"..."` literal, and
   let `@config` replace the literal with a `-D` value in C's spelling.
   (Recommended.)

**Decision.** Option 3. `constexpr const c_char* NAME = c"...";` is a
constant whose uses are the literal (each use is a `c"..."` expression,
so it may initialise a static, E4082 otherwise). Under `@config`, a `-D`
value must be a double-quoted C string: the quotes are part of the value,
as the shell passes them from `-DNAME=\"text\"`. Escapes are decoded as
C does (`\n`, `\t`, `\\`, `\"`, octal, `\x`); a NUL is refused (E3043), as
in `c"..."` (E1033). C's `#ifdef` on a string macro maps to an empty
default tested with `NAME[0] != 0`.

**Consequences.** The NovarisOS Makefile's string flags reach a NovaC
`kmain64` unchanged. Other pointer, array and aggregate constexprs stay
planned for Phase 6 (E9001). A `-D` string longer than a literal could be
is not limited beyond the command line's own limit.

---

## D-053 — Moves, destructors and drop elaboration

**Status:** Accepted (Phase 5a-2).

**Context.** NOVAC_MEMORY_MODEL.md §3 requires that a value with a
destructor is destroyed exactly once, and that a moved-from place is
uninitialised. Whether a place still owns a value at a scope exit can
depend on the path taken (`if (c) consume(x);`). The compiler needs one
place where moves are checked and one where destruction is decided, and
codegen should not have to know about either.

**Alternatives.**
1. Decide destruction while lowering the AST, tracking moves in the
   lowerer. Simple, but path-dependent moves need the same dataflow the
   initialisation check already runs, done a second time on a tree.
2. Always use a runtime drop flag per owning local. Correct, but every
   destructor call pays a branch and a byte even when the answer is known.
3. **Lower a `drop <place>` statement wherever ownership may end, check
   moves on NIR with the initialisation dataflow, then elaborate each drop
   from may/must-initialised dataflow (recommended, chosen).**

**Decision.** Option 3, as in Rust's MIR:
- Lowering emits `NC_ST_DROP` at every scope exit (block end, `break`,
  `continue`, `return`, switch fall-through), before a plain assignment
  replaces a value of a type that needs dropping, and for temporaries at
  the end of their statement. Locals drop in reverse declaration order.
- The initialisation check (D-041) also tracks moves. A `COPY` operand
  of a moving type in a by-value position (the source of an assignment,
  an aggregate element, a call argument, a return value) is a move; it
  leaves the local uninitialised. Using it again is E5001, with a note at
  the move. Moving out of a field, element, static or `*p` is E5002.
  Assignment re-initialises.
- `nc_nir_elaborate_drops` then classifies each drop with a must/may
  dataflow: never initialised → removed; always initialised → an
  unconditional drop; otherwise a boolean **drop flag** local is set on
  initialisation, cleared on a move, and tested at the drop. A drop
  expands to the destructor call (if any) followed by the drops of the
  fields in declaration order; array elements are dropped in index order
  by a loop. Codegen never sees `NC_ST_DROP` (an ICE if it does).
- A destructor is `void drop(Self& self)` in a struct's inherent impl
  (E4094 for any other shape or for a union or enum). It cannot be called
  directly (E5030). A type moves if it has a destructor, is `@nocopy`, or
  has a field or element that moves. A union field must be Copy (E4095),
  because the union cannot know which member to drop.

**Consequences.** Values with destructors are destroyed exactly once on
every path, with a flag only where the path matters. `core.mem.drop`,
`replace` and `swap` need generics and arrive in Phase 6. Field-by-field
moves out of a struct local are not supported (E5002). Borrow checking
of general references is Phase 5a-3.

---

## D-054 — The borrow checker: loans, liveness and storage ends on NIR

**Status:** Accepted (Phase 5a-3).

**Context.** D-047 limited references to parameters so that every borrow
lasted one call. Locals and results of reference type need the
non-lexical rule of NOVAC_MEMORY_MODEL.md §4.2: a borrow lasts until the
last use of the reference holding it. NIR (D-013) has the control-flow
graph that rule is defined on.

**Alternatives.**
1. Lexical borrows: a borrow lasts until the end of the reference's
   scope. Simple, but rejects `const T& r = &x; use(*r); x = 2;`, which
   the memory model accepts.
2. Full region inference with outlives constraints between named regions
   (Rust's NLL). Needed once structs hold references (Phase 5b), but more
   than locals and elided results require.
3. **Loans with a forward "which loans may this reference hold" dataflow
   and a backward liveness of reference locals (recommended, chosen).**

**Decision.** Option 3, in `src/analysis/borrow.c`, after the
initialisation check (D-041) and before drop elaboration (D-053):
- A loan is made by `&x` / `&mut x` (an ADDR with a reference result), by
  copying an exclusive reference into another reference (a reborrow of
  `*r`), and by a call whose reference result borrows, under elision,
  from its one reference argument (`v.at(i)`).
- Forward, each reference local may hold the loans of what was copied
  into it; assigning a reference replaces what it holds. Backward, a
  reference is live where it may still be read. A loan is active where a
  live reference may hold it.
- Each access is checked against active loans of overlapping places:
  `s.a` and `s.b` are disjoint (union fields are not), array elements
  always overlap. Reads conflict with exclusive loans (E5012); writes and
  exclusive borrows with any (E5011 shared, E5012 exclusive); moves with
  any (E5010); shared borrows with exclusive ones (E5012).
- Lowering marks with a `DROP` the end of every local or temporary that
  was borrowed; at that point no loan of it may be active (E5020). A
  returned reference holding a loan of a local is E5021. Drop elaboration
  removes the markers of values with nothing to drop. A returned value
  that reads a borrowed place is copied before the markers.
- A method receiver's exclusive borrow is two-phase: checked when made,
  not held against the call's other arguments (`v.push(v.len())`).
- Elision (§5.1): a function returning a reference has exactly one
  reference parameter, `self` included (E5022). `&x` with no expected
  type is a reference.
- Conflicts between the arguments of one call stay in the type checker
  (D-047), which runs first.

**Consequences.** Reference locals, rebinding and methods returning
references into their receiver are safe. The loans a reference holds are
a may-set, so a reference assigned in only one branch keeps both
candidates. References in structs, arrays and pointers, explicit
lifetimes and slices remain Phase 5b / Phase 6.

---

## D-055 — Explicit lifetimes and references in structs (Phase 5b)

**Status:** Accepted (resolves Q-07).

**Context.** Elision (D-054) cannot express a function returning one of
two references, and a struct cannot hold a reference at all.

**Options.**
1. Lifetimes as part of the type: `const i32&'a` and `const i32&'b` are
   different types, unified by inference everywhere.
2. Lifetimes as annotations on signatures and struct declarations only:
   types stay lifetime-free (a reference type is the same whatever its
   lifetime), and the borrow checker reads, per function, which
   parameters its result may borrow from.
3. No syntax; infer relations across function bodies.

**Decision.** Option 2. Option 1 needs region inference and variance in
every type comparison; option 3 makes a signature depend on its body.
- Syntax (Q-07): a lifetime token `'a` (a quote and an identifier with
  no closing quote); `T&'a` / `const T&'a`; lifetime parameters among the
  generic parameters of functions, structs, unions and `impl` blocks
  (`const T&'a f<'a>(...)`, `struct View<'a>`, `impl<'a> View<'a>`);
  lifetime arguments `View<'a>`. `'static` is always in scope.
- Undeclared lifetimes are E3044; the wrong number of lifetime arguments
  is E4096; duplicates are E3002.
- A reference with an elided lifetime may be the type of a parameter, a
  local or a result, as before. In a field, array, pointer or static it
  must name a lifetime, and a field of a type with lifetime parameters
  must give them (E5023). A local may omit a type's lifetime arguments.
- A function's result may borrow from the parameters whose types name one
  of the result's lifetimes. If the result has an elided lifetime, it
  borrows from the `self` reference, or else from the one parameter that
  holds references (E5022 when there is not exactly one).
- Borrow checking (D-054) treats every local whose type holds a reference
  (a reference, or a struct or array containing one) like a reference
  local: an aggregate holds the loans of its elements, a field read
  passes on the struct's loans, `&(*r).f` the loans of r, and a call
  result the loans of the arguments it may borrow from.
- Each parameter holding references gets an *origin* on entry. A result
  that may hold the origin of a parameter it is not allowed to borrow
  from is E5024. Origins never conflict with accesses.
- A value stored through a reference (`out->p = &x`) must not borrow a
  local (E5025): the place it is stored in may outlive the function.

**Consequences.** `View<'a>`-style borrowing structs, functions choosing
between references, and methods returning references with the struct's
lifetime are checked. Lifetimes are not compared with each other (no
`'a: 'b` bounds); a result that names several lifetimes borrows from all
their parameters. Statics holding references, and lifetimes in function
pointer types, remain unsupported (E4082 / E3044).

---

## D-056 — `@cfg` is applied between parsing and semantic analysis

**Status:** Accepted (Phase 6).

**Context.** NOVAC_SPEC.md §10 requires removed code to parse but not to
be name-resolved or type-checked, and a condition to be a constant
expression over target properties and features.

**Options.** (1) Evaluate conditions in the parser. (2) A separate pass on
the AST after parsing. (3) Keep everything and skip removed items in each
later pass.

**Decision.** Option 2, `src/sema/cfg.c`. The parser does not know the
target, and option 3 would have to be repeated in every pass. The pass
removes top-level declarations, `impl` items, struct and union fields and
statements (a removed statement becomes `;`). Conditions use
`target.arch` (`"x86_64"`, `"aarch64"`, `"riscv64"`), `target.os`
(`"linux"`, `"novaris"`, `"none"`), `target.freestanding`,
`target.pointer_width`, `debug` (true at `-O0`), `feature("name")`
(`--feature=name`), literals, `==`, `!=`, `&&`, `||` and `!`; anything
else, or a condition that is not a `bool`, is E3045 and removes the item.
Only `@cfg` may precede a statement (E3041).

**Consequences.** One source can carry per-architecture or per-OS code.
Enumerators and parameters cannot be conditional; `debug` cannot yet be
overridden independently of `-O0`.

---

## D-057 — Slices are a built-in `{ptr, len}` pair with methods, not a struct

**Status:** Accepted (Phase 6).

**Context.** NOVAC_TYPE_SYSTEM.md §3.8 specifies `slice<T>`,
`slice<const T>` and `str` with bounds-checked indexing, `s.len` and
`s.sub(a, b)`, but generics do not exist yet, and a slice borrows like a
reference.

**Options.** (1) A library struct once generics exist. (2) A built-in
type kind whose members the compiler knows: `len`, `sub`, `as_ptr`.
(3) Reuse the reference type with a length field.

**Decision.** Option 2. Slices are needed before generics (strings,
buffers), and the borrow checker must see them as holding loans, which a
plain struct with a raw pointer would hide. A slice is a type kind with
two NIR fields (0: the pointer, 1: the length; LLVM `{ptr, i64}`).
`&a` coerces to a slice that keeps the reference, and its loan; a copy of
a mutable slice is a reborrow loan on the original (a `reborrow` loan,
which, like a reborrow through `*r`, never makes returning the copy an
escape). String literals become `{c"..." , len}`. `sub` copies the slice
and narrows the copy, so the result carries the same loans.

**Consequences.** Slices work without generics. Element writes through a
slice are not borrow-checked individually, and a shared reborrow of a
mutable slice is exclusive (conservative). Iteration (`for x in s`) waits
for iterators; `==` on `str` waits for the library.

---

## D-058 — `optional` and `result` are built-in variant types; `is` binds only in conditions

**Status:** Accepted (Phase 6). Completes D-046 for nullable function pointers.

**Context.** NOVAC_TYPE_SYSTEM.md §4.1–4.2 fixes the layouts of
`optional<T>` and `result<T, E>` and D-026 the meaning of `try`, but
generics and general sum types (Q-06) do not exist, and drop elaboration
tracks whole variables.

**Options.** (1) Wait for generics and write them in `core`. (2) Built-in
type kinds, with `unwrap`, `or`, `is_*` known to the compiler, like
slices (D-057). For `is` bindings: (a) anywhere, with the binding
possibly uninitialised; (b) only in `if`/`while` conditions, outside
`||` and `!`.

**Decision.** (2) and (b). In NIR an optional is `{value, present}`, or
just the value for a reference, slice or function pointer (the niche,
null meaning `none`); a result is `{ok, err, is_err}` with `ok` and
`err` at the same offset. `none` is all-zero in both layouts. A binding
is assigned in the branch where the test holds and `uninit` in the
other, so definite initialisation accepts it exactly where it is in
scope. `try` lowers to a branch that returns, with the drops of a
`return` plus the temporaries of its statement. Payloads with
destructors were rejected (E9001) until D-086, which drops the variant
that is present.

**Consequences.** Error handling works without generics, and C APIs with
nullable callbacks have a sound type. Converting one error type to
another in `try`, enum patterns and `match` remain planned.

---

## D-059 — `constexpr` functions are interpreted on the typed AST

**Status:** Accepted (Phase 6).

**Context.** NOVAC_TYPE_SYSTEM.md §9 allows calls to `constexpr`
functions in constant expressions. Constant folding in the type checker
works expression by expression and has no notion of variables or
control flow; constant contexts (array lengths, `constexpr` values) are
resolved while declarations are processed, before most bodies are
checked.

**Options.** (1) Fold by re-running the type checker on the body with
the arguments substituted. (2) An interpreter over the typed AST,
checking a callee's body on demand. (3) Lower to NIR and interpret NIR,
which would wait for whole-module lowering.

**Decision.** (2), in `src/sema/constfn.c`. A callee not checked yet is
checked on demand with a clean scope state, the caller's restored
afterwards; while a body is being checked its own calls are not folded.
The body must pass a definition check (E4099) so evaluation can only fail
by panicking or running too long. Calls are folded wherever all arguments
are constant, so the generated code does not depend on whether the
context required a constant.

**Consequences.** Lookup tables, alignment helpers and sizes can be
computed by ordinary-looking functions. Only scalars are supported now;
arrays, structs and `switch` inside constexpr functions are planned.

## D-060 — C headers are generated from the checked module

**Status:** Accepted (Phase 6).

**Context.** C code calling NovaC exports (F-802) needs declarations that
match the NovaC layout and ABI. Hand-written headers drift.

**Options.** (1) Generate from the AST after parsing. (2) Generate from
the checked module in sema, with resolved types and layouts, buffered
until every later check (initialisation, borrows) has passed. (3) A
separate tool reading `.nci` interfaces, which do not exist yet.

**Decision.** (2), in `src/sema/cheader.c`, as `--emit=c-header`. Enums
are emitted as a `typedef` of the underlying type plus `#define`d items,
not as C `enum`s, whose size is implementation-defined. Every aggregate
the API reaches is defined, including those reached only through
pointers (C callers allocate what they pass by pointer); forward
`typedef`s make pointer cycles work. Function pointer typedefs are
prefixed with the module name so that two generated headers can be
included together. `c_*` aliases keep their C spelling where the source
wrote them.

**Consequences.** One header per module; output goes to `-o` or standard
output, and the build system places it under `nova/` (D-020). Function
pointer typedef parameters use `<stdint.h>` names even where the source
wrote a `c_*` alias (same type on every supported target). Cross-module
headers (including another generated header for an imported type) wait
for modules and `.nci` files.

## D-061 — Generic functions: checked at definition, instantiated by copying the declaration

**Status:** Accepted (Phase 6); refines D-033.

**Context.** D-033 asks for bounded generics checked once at their
definition and compiled by monomorphisation. Semantic analysis annotates
the AST in place (types, constant values, bindings), and NIR lowering and
the analyses work on concrete types.

**Options.** (1) Check the body once with each type parameter as an
opaque type; instantiate by copying the parsed declaration and checking
the copy with the type arguments in place, so lowering sees only concrete
types. (2) Lower the generic body once to NIR with type parameters and
substitute types in NIR per instance: NIR would need layouts and
copy/drop decisions that depend on the arguments. (3) C++-style
templates checked only per instance: contrary to D-033.

**Decision.** (1). A type parameter is an `NC_TY_PARAM` type; its bounds'
methods are declared as methods of that type, so the ordinary method
lookup type-checks `x.m()`. The generic body is also lowered, with the
bounds' methods as body-less functions, so that initialisation, move and
borrow checks run once at the definition with `T` Copy only when bounded
by `Copy`; those functions are removed before code generation, and
instances skip those checks (any type argument is at least as permissive).
Instances are created on demand from calls, deduplicated by their type
arguments, and checked after the module's other bodies; their copies are
appended to the module so that lowering treats them as ordinary
functions, with a mangled suffix `I<type codes>E` and internal linkage.
The clone (`src/ast/clone.c`) is taken from the declaration as parsed,
before any checking.

**Consequences.** Error messages for generic bodies name `T`, not the
type arguments. Each instance is a full copy of the AST; acceptable for
the sizes expected now. Generic types, constant parameters, generic
methods, operator interfaces and type arguments holding references
build on the same mechanism and are planned; cross-module instances need
`.nci` files and `linkonce_odr` linkage.

---

## D-062 — Generic structs and unions: one aggregate per instance

**Status:** Accepted (Phase 6); extends D-061.

**Context.** D-061 instantiates generic functions by copying their
declaration. Aggregates are resolved lazily (fields on first use, with a
busy state for cycles), and NIR, the analyses and code generation work on
concrete aggregates with fixed layouts.

**Options.** (1) Each distinct list of type arguments is a new
`nc_aggregate`, created on first use from a copy of the declaration as
parsed and completed by the ordinary lazy path with the arguments bound
to the parameter names. (2) One aggregate whose field types are
substituted when a layout is needed: every consumer of an aggregate's
fields (layout, drop elaboration, C header, debug names) would need the
substitution. (3) Type-erased instances (`void*` fields): contrary to
D-033 and to C layout.

**Decision.** (1). The generic declaration itself is checked through one
instance whose arguments are its own `NC_TY_PARAM` types; that instance is
never laid out. Instances are deduplicated by their arguments, carry them
(`targs`) so that inference (`unify`) and substitution can see through
them, and get a display name (`Pair<i32, u8>`), a mangling code
(`4PairI3i322u8E`) and a C name (`Pair_i32_u8`). After instance checking,
every instance without parameters is completed, so one only named behind
a pointer still has its fields for code generation and the C header. A
generic function whose body has errors does not have its instances
checked, so each error is reported once.

**Consequences.** Each instance holds a copy of the declaration's AST.
Methods are attached to one instance at a time; `impl` over all instances
needs generic methods (planned, F-510). Lifetime parameters on generic
types and constant parameters are E9001. Two types in one header could
collide in C if a user names a struct `Pair_i32_u8` as well; accepted.

---

## D-063 — Modules: checked once per session, instances in the importer's object

**Status:** Accepted (Phase 6); implements D-019 except `.nci` files.

**Context.** D-019 fixes the module system's shape and asks for separate
compilation through `.nci` interface files. Semantic analysis annotates
one module's AST and keeps its state in a per-module `nc_sema`; NIR and
code generation work on one module at a time.

**Options.** (1) The loader parses and checks each imported module in the
same session, first, and keeps its semantic state so importers use its
results directly; `.nci` files come later as the source with the bodies
of non-generic functions removed, parsed by the same parser. (2) Serialise
each module's checked interface into a new binary or text format first:
a second representation of every declaration kind before anything could
import anything. (3) Check the whole program as one module with name
prefixes: modes, privacy and error locations would all become special
cases.

**Decision.** (1). Imports are resolved before the module's own names are
collected; a failed import stops the importer's checking so its uses do
not cascade. `m.f` is rewritten to a NAME looked up in `m`, which a local
cannot shadow (E3030). An item keeps the module that declares it (`home`):
generic instances and lazy layouts always run there, while instances
belong to the object being compiled, deduplicated per object. Lowering
declares other modules' functions and statics on first use, and every
symbol is mangled with its own module path. A module with public generic
functions makes its private functions and statics hidden instead of
internal. Linking an executable compiles each imported module found as
source; `-c` compiles only the inputs. A nested module must declare its
path, so a separately compiled object agrees with its importers.

**Consequences.** Each module is checked once per `ncc` run, but once per
run that imports it, so separate builds repeat the work for shared
modules until `.nci` files exist. Instances are duplicated across objects
(internal linkage) until `linkonce_odr` (F-512). `@cfg` and `-D` apply to
an imported module as to the input.

---

## D-064 — Interface files: the source with bodies removed, checked by a link-time hash

**Context.** F-512: a module must be importable without its source, and
objects compiled against an old version of a module must not link with a
new one (NOVAC_COMPILER_ARCHITECTURE.md §8, E8010).

**Alternatives.** (1) A structured format (signatures, layouts and
constants serialised from sema): exact, but a second reader and writer
for every declaration kind, and generic bodies still need source. (2)
Source text with bodies removed: the parser and checker already read it,
generic and `constexpr` bodies stay as written, and the file is diffable.
(3) Only public declarations: smaller, but a public generic body may call
private functions and name private types, so these must be visible to the
importer's instances. For the check: (a) a hash compared by the driver
when it links, which misses links done by other tools; (b) symbols whose
names carry the hash, so any linker refuses the mismatch.

**Decision.** (2) with every declaration kept, and (b). `--emit=nci`
writes `// NovaC interface 1` and the text of each declaration (after
`@cfg`), with non-generic, non-`constexpr` function and method bodies
replaced by `;`. The loader prefers `a/b.nc` to `a/b.nci` in each
directory. The hash is FNV-1a 64 of the text after the header, computed
the same way from a source module, so importing the source or its
interface gives the same hash. Each object defines weak
`__nova_iface_<path>_<hash>` and `__nova_module_<path>` and references
both for each direct import; `ncc` reports E8010 when only the hash
symbol is missing (another interface) and E8002 when both are (object not
linked). Methods of `impl I for T` are visible in other modules when a
public interface `I` declares them.

**Consequences.** Any change to a declaration's text, comments inside it
included, or to a generic or `constexpr` body changes the hash and needs
importers recompiled; changing another body does not. Private items'
signatures are visible in the `.nci` (not callable: privacy is still
checked). Only direct imports are checked. `public import` and shared
`linkonce_odr` instances remain planned (F-512).

---

## D-065 — Generic impl blocks: methods are generic functions in the impl's parameters

**Context.** F-510: a library type such as `Cell<T>` or `Vec<T>` needs
methods for every instance, and generic types need destructors.

**Alternatives.** (1) Instantiate the whole impl block per instance: every
method is declared and checked even when unused, and an error in one
method is reported once per instance. (2) Each method is a generic
function whose type parameters are the impl's, instantiated on first use
through an instance, with `Self` bound to that instance, exactly as D-061
instantiates functions. (3) Only allow concrete-instance impls (the D-062
state): no library containers.

**Decision.** (2). `impl<T...> Name<T...>` requires the target to name the
impl's type parameters once each, in order, so an instance's type
arguments are the method's. Method lookup on an instance that has no
concrete method of that name instantiates the generic impl's (bounds
checked at the call, E4100). A generic `drop` makes every instance non-Copy
and is instantiated for each concrete instance after the module's
instance bodies are checked. Associated functions are called as
`Name::<T>.f(...)`, the turbofish of generic calls. Instances (of
functions and methods) become `linkonce_odr` in a COMDAT group: an
instance's destructor is shared by every module of a run that drops the
type, and objects compiled separately deduplicate equal instances.

**Consequences.** Generic `impl I for T`, other target shapes, and methods
with their own type parameters stay planned (E9001). A method of a
generic impl used only inside another generic body is checked for that
body's parameters (an analysis-only instance) and never emitted.

---

## D-066 — Formatting: the compiler checks the format string, the library renders it

**Context.** D-004 removes the preprocessor and printf's unchecked `%d`;
NOVAC_SPEC.md §13.1 promises `io.println("Result: {}", result)` checked at
compile time. NovaC has no variadic functions of its own (E7035), no
macros, and generics cannot yet take a variable number of types.

**Alternatives.** (1) Variadic generics: a large type-system feature. (2)
A compiler built-in `println` that lowers to C `printf` with derived
conversion specifiers: fast to build, but ties output to libc and cannot
target a buffer or a kernel console. (3) An attribute marking library
functions whose last parameter, a fixed `core.fmt.Args` value, the compiler
builds from a literal format string and the trailing values; the library,
written in NovaC, renders it into any sink (Rust's `format_args!` shape,
without macros).

**Decision.** (3). `@format` marks a non-generic free function whose last
parameter is `core.fmt.Args`. At a call, sema parses the literal (`{}`,
`{:x}`, `{:X}`, `{:b}`, `{{`, `}}`), checks the count (at most 16) and each
value's type (integer, float, `bool`, `str`), widens the values losslessly
(`i64`, `u64`, `f64`), and replaces the trailing arguments with an `Args`
aggregate: 17 `Arg` pieces (literal text, kind, radix, value) and a count.
`core.fmt.write<W: Write>` renders pieces into a sink; `std.io` binds
standard output to the C library's `printf("%.*s")`, so NovaC and C output
interleave in order. The library sources live in `lib/` and are found
without `-I`.

**Consequences.** Every `@format` call passes a fixed-size value (about
1 KiB) by value: acceptable for printing, wasteful in hot loops. Floats use
a simple fixed six-decimal algorithm, not shortest round-trip output.
User types cannot be formatted until a `Display` interface exists, which
needs generic methods or function pointers to methods (F-515; done by
D-085). `std.io`
needs a hosted target with `printf`; freestanding code uses
`core.fmt.format` into a buffer.

---

## D-067 — `@naked` bodies are operand-free `asm`; module-level `asm` is verbatim text

**Context.** D-028 promises `@naked` functions and module-level assembly in
kernel mode. Interrupt and boot stubs need code with no compiler-generated
prologue, and some assembly (entry points, trampolines) is not part of any
function.

**Alternatives.** For `@naked`: (1) allow any statement, as old GCC did:
code that touches the stack or a parameter has no frame and silently
miscompiles; (2) Clang's rule: only `asm` statements, and they may not take
operands; (3) also allow input operands that are constants. For module
assembly: (a) a declaration `asm("...");` copied verbatim; (b) separate
`.S` files only, assembled by the driver.

**Decision.** (2) and (a). A `@naked` function's body is `asm` statements
without operands, possibly in `unsafe` blocks (E6006 otherwise); its body
is an unsafe context, it never falls off its end (no E4060: the assembly
returns), and it gets LLVM's `naked` and `noinline`. Templates are those of
other `asm` statements (`%%` for `%`, `$` literal). `@naked` applies to
free, non-generic, non-`constexpr` functions with a body, in kernel modules
(E6002); on anything else it is E3041. A module-level `asm("...");` is a
declaration of a kernel module; its text is appended to the object's
assembly as written (`%` is not special), in declaration order, and it is
not part of the module's `.nci` interface. It takes no operands and cannot
be `volatile` (E2001).

**Consequences.** Constants must be written into the template text (or come
from `@config` values in a later extension). Module assembly that switches
sections should use `.pushsection`/`.popsection`, since the compiler's own
output follows it. `.S` files are still compiled by the C toolchain, not
`ncc`.

## D-068 — Freestanding targets: static, library-free, linked by `ld.lld`

**Context.** NOVAC_ABI.md §2 lists `x86_64-unknown-none`,
`aarch64-unknown-none` and `riscv64-unknown-none` for Phase 7: bare-metal
programs, boot loaders and kernels other than NovarisOS.

**Alternatives.** Floating point: (1) keep each architecture's FPU
baseline everywhere; (2) disable FPUs everywhere (soft-float, which NovaC
rejects, E7010); (3) follow each platform's convention: x86-64 bare-metal
code is built `-mno-sse -mno-red-zone` (LLVM would otherwise use SSE even
for aggregate copies, which fault before the OS enables SSE), while
AArch64 and RISC-V bare-metal ABIs (`lp64d`, AAPCS64 with FP) assume an FPU.
Linking: (a) the cross GCC driver with `-nostdlib`, which needs a cross
toolchain per architecture; (b) `ld.lld`, which links every architecture.

**Decision.** (3) and (b). The three targets produce static, non-PIC
objects; functions get `"no-builtins"`; there is no default panic handler
(the program defines `__nova_panic`, normally with `@panic_handler`) and
no `main` wrapper or requirement. `x86_64-unknown-none` disables SSE and the
red zone like the kernel target; RISC-V uses the `medany` code model. `ncc`
links an executable with `ld.lld -static -nostdlib` (or `--linker=`),
passing `-T script` and `-e entry`. In passing, explicit-register asm
constraints (`"{a0}"`) work on every target, and x86's register letters and
flag clobbers are only applied on x86-64.

**Consequences.** Programs supply `memcpy`, `memset`, `memmove`, `memcmp`
(NOVAC_ABI.md §9) until `core` offers fallbacks. The tests run a bare
program on all three architectures (natively or under qemu-user, using
Linux system calls from `asm`); booting on bare hardware or `qemu-system`
is the program's own concern (linker script, entry stub).

## D-069 — `mmio<T>` is a library type over an `Integer` bound; `core.arch` is NovaC with `asm`

**Context.** D-008 lists `mmio<T>` among the built-in generic types, and
NOVAC_SPEC.md §12 puts `core.arch` intrinsics in `core`. Generic structs
(D-062), generic impls (D-065) and `volatile_load`/`volatile_store` (D-027)
now exist; what was missing is a way for a generic body to make a volatile
access of a `T`.

**Alternatives.** (1) A built-in `mmio<T>` type kind with compiler-defined
methods: a new type kind through sema, lowering and codegen. (2) A library
`struct mmio<T>` plus a built-in bound `Integer` that admits the integer
types and lets a bounded parameter be volatile-accessed. (3) Library types
per width (`mmio32`, …): no generics, four copies of everything.
For `core.arch`: compiler intrinsics per operation, or NovaC functions with
`asm` selected by `@cfg(target.arch)`.

**Decision.** (2), and NovaC functions with `asm`. `Integer` is a built-in
interface like `Copy` (not implementable, E4104); a parameter bounded by it
is Copy and may be the type of `volatile_load`/`volatile_store`.
`lib/core/mmio.nc` defines `struct mmio<T: Integer> { T reg; }` with
`read(const Self&)` and `write(Self&, T)`; `mmio` stops being a predeclared
name and is imported. `lib/core/arch.nc` (a kernel module) offers
`spin_hint`, `io_barrier` and `ticks` (safe, any privilege level), and the
privileged `halt`, `irq_save`, `irq_restore`, `irq_enable`, `irq_disable`
and x86-64 port I/O (`unsafe`). RISC-V interrupt control is supervisor
level (`sstatus.SIE`).

**Consequences.** `read`/`write` are ordinary inlinable calls, one volatile
access each. Arithmetic on an `Integer`-bounded parameter waited for operator
interfaces (F-510; available since D-084), so `mmio` has no `set_bits`; callers write
`r.write(r.read() | bit)`. Machine-mode RISC-V interrupt control is not in
`core.arch` (kernels add `mstatus` variants in their own `asm`).

## D-070 — Atomics are builtins with constant orderings; `atomic<T>` is a library type in `core.sync`

**Context.** D-008 lists `atomic<T>` among the built-in generic types, and
NOVAC_TYPE_SYSTEM.md §4.3 gives it methods with an explicit ordering and
compile-time rejection of invalid orderings (E4050). LLVM needs the
ordering of each atomic instruction as a constant. `mmio<T>` already moved
to the library over the `Integer` bound (D-069).

**Alternatives.** (1) A built-in `atomic<T>` type kind with
compiler-defined methods whose ordering arguments must be constants: a new
type kind through every pass. (2) Builtins `atomic_load::<T>(p, ord)`, …,
whose ordering is a keyword-like name fixed at compile time, plus a library
`atomic<T: Integer>` whose methods take an `Ordering` value and switch over
it to call the builtins. (3) Builtins only, no library type.

**Decision.** (2). The builtins are `atomic_load`, `atomic_store`,
`atomic_swap`, `atomic_fetch_{add,sub,and,or,xor}`, `atomic_cas` (unsafe:
they take a raw `T*`) and `fence`, `compiler_fence` (safe). `T` is an
integer, an `Integer`-bounded parameter or a raw pointer (arithmetic: no
pointers; E4007). The ordering is written `relaxed`, `acquire`, `release`,
`acq_rel` or `seq_cst`, alone or as the last name of a path
(`Ordering.acquire`); anything else, and any ordering that does not suit
the operation, is E4050. Accesses are naturally aligned. Each becomes one
NIR `ASSIGN` carrying the operation, so the analyses need no new
statement kind, and one LLVM atomic instruction.

`lib/core/sync.nc` defines `enum Ordering`, `atomic<T: Integer>`,
`atomic_bool` (a `u8`), `atomic_ptr<T>` and `spin_lock`. Their methods
take `const Self&`: these four are the compiler-known **interior-mutable**
types (recognised by name in `core.sync`, as `Integer` is a known bound).
Consequences in the compiler: a `const` static whose type holds one by
value is emitted writable rather than as an LLVM constant, and `= {}` (the
zero state: zero, false, null, unlocked) initialises one outside
`core.sync` although its field is private. An `Integer`-bounded parameter
now supports comparisons, which `compare_exchange` needs. `panic("msg")`
(NOVAC_SPEC.md §11) is implemented as a builtin taking a string literal,
for the library's misuse checks.

**Consequences.** With an `Ordering` value, an unsuitable ordering on a
method panics at run time instead of failing to compile: a deviation from
TYPE_SYSTEM §4.3's E4050 for methods, kept until constant parameters exist
(the builtins keep E4050). With a constant ordering the switch folds to one
instruction at `-O1` and above (`tests/codegen/sync_fold.nc`). A non-zero
static initial value (`= 5`) needs constant evaluation of structs
(planned); use `{}` and `store`. `spin_mutex<T>`, which owns its data
behind a guard, needs lifetime parameters on generic types; `spin_lock`
guards no data. Safe code reaching a `const` static of these types from
several threads waits for `Sync` (F-701). The future `noalias` emission
must not mark `const` references to interior-mutable types `readonly`.

## D-071 — `Send` and `Sync` are built-in bounds inferred from structure

**Context.** NOVAC_MEMORY_MODEL.md §8.2 specifies `Send` and `Sync` as
inferred capability interfaces with an `@unsafe_impl` escape hatch;
`std.thread.spawn` (F-702) needs `T: Send`.

**Alternatives.** (1) Built-in interfaces like `Copy`, computed from a
type's structure, with `@unsafe_impl(...)` on a declaration to assert them.
(2) Opt-in only: a type is `Send` when an `impl Send for T` exists, as for
user interfaces: every struct of scalars would need boilerplate. (3) No
marker traits: spawning requires only `Copy` arguments.

**Decision.** (1). `Send`/`Sync` are bounds handled like `Copy` and
`Integer` (not implementable, E4104 with a help pointing at
`@unsafe_impl`); the table in MEMORY_MODEL §8.2 defines them. A struct's
answer is memoised, and a struct reached again through a reference while
it is being computed is assumed to have the property (coinduction, as in
Rust). `@unsafe_impl(Send, Sync)` is allowed on structs and unions in
controlled and kernel modules (E6001 in safe ones); a generic struct's
instances inherit it, whatever the instantiating module's mode.
`core.sync.atomic_ptr<T>` asserts both.

**Consequences.** Bounds are the only enforcement point so far: statics
and `@interrupt` handlers do not yet require `Sync` (a mutable static
already needs `unsafe`). Type arguments cannot hold references yet, so the
reference rules are exercised by unit tests and struct fields.

## D-072 — `std.thread` passes one `Send` argument through raw memory; `std.sync` is futex-based

**Context.** F-702 needs threads and blocking locks on Linux. NovaC has no
closures (Q-05), and no lifetime parameters on generic types, which a
`mutex<T>` guard needs. A thread's argument of any `Send` type must reach
the new thread through `pthread_create`'s `void*`.

**Alternatives.** For spawning: (1) `spawn<T: Send>(void fn(T) f, T arg)`,
storing `f` and `arg` in a heap block that a non-generic C entry point
hands to a generic instance; (2) only `void fn()` entry points with
shared state in statics; (3) wait for closures. For blocking: futex
system calls, or the C library's `pthread_mutex_t` (whose size differs per
target and libc).

**Decision.** (1) and futexes. Three small language additions make (1)
expressible: `f::<T>` as a value (the instance's address; inside a
generic body it is only type-checked, like a call); `ptr_read::<T>(p)`
(unsafe; a bitwise copy of `*p` that the move checker does not count as a
move out of `*p`); and `ptr_write::<T>(p, v)` (unsafe; moves `v` in
without dropping the old value). The block is `{ void fn(u8*) run; void
fn(T) f; T arg; }`: the C entry point calls `run`, which is `run::<T>`.
`thread` is `@nocopy` so it is joined at most once. `spawn` panics on
failure, as Rust's does, because a `result<thread, E>` cannot yet be
unwrapped (moves out of non-Copy variant payloads are not implemented).
`mutex` is Drepper's three-state futex mutex and `condvar` a sequence
counter; both are made of core.sync atomics, so they are interior-mutable
and `Sync`, and `= {}` initialises them (D-070's rule now covers structs
built only of core.sync types).

**Consequences.** Threads work on x86-64, AArch64 and RISC-V Linux,
including under QEMU user mode. `mutex<T>`, `rwlock`, `once` and a fallible
`spawn` are planned on the language features named above. NovarisOS
userspace gets threads only with a threaded C library or libNova-Sys.

## D-073 — Full LTO inside `ncc`; PGO through LLVM's instrumentation passes

**Context.** F-703 asks for link-time optimisation and profile-guided
optimisation. ncc links through `cc` by default (D-044), whose linker may
be GNU ld, which cannot read LLVM bitcode without the LLVMgold plugin.
LLVM's C API has no ThinLTO driver; its legacy `lto.h` library would be a
new link dependency (`libLTO`).

**Alternatives.** LTO: (1) ncc writes each NovaC source as bitcode, links
the bitcode modules itself (`LLVMLinkModules2`), internalises, runs the
`lto<O>` pipeline and hands one object to the usual linker; (2) emit
bitcode objects and require `ld.lld` (or the gold plugin) to do the LTO;
(3) ThinLTO through libLTO. PGO: LLVM's IR instrumentation
(`pgo-instr-gen`, `instrprof`, `pgo-instr-use`), or sampling profiles
(AutoFDO), which need `perf` and a converter.

**Decision.** (1) for `-flto` (= `-flto=full`), and IR instrumentation for
PGO. Under `-flto` each source goes through `lto-pre-link<O>` and is kept
as bitcode; the merged module makes every defined NovaC-mangled symbol
(`_NC...`) internal, because only NovaC code, all of it in the module,
names them; C-visible names (`main`, exports, `__nova_panic`) keep their
linkage. `-flto` needs an executable (E0003 with `-c`, `-S`, `--emit=...`
or `--emit-stack-sizes`, whose report is per object). `-flto=thin` is
E9002 (planned, Phase 9). `-fprofile-generate` runs `pgo-instr-gen` and
`instrprof` ahead of the optimisation pipeline and links
`libclang_rt.profile-<arch>.a` from LLVM's installation (or
`$NOVAC_PROFILE_RT`), forcing `__llvm_profile_runtime` as clang does; the
program writes `default.profraw` or `$LLVM_PROFILE_FILE`.
`-fprofile-use=F` reads a profile merged by `llvm-profdata merge` and runs
`pgo-instr-use`; LLVM takes the file only as a process-wide option, so one
profile per ncc invocation. Profile generation is refused for freestanding
and NovarisOS targets (E0003): the runtime needs a C library and a file
system.

**Consequences.** LTO works with any linker and adds no dependency; C
objects on the command line are linked as ordinary objects and are not
optimised with the NovaC code. ThinLTO, cross-language LTO with
clang-compiled C and sampling PGO are planned. The profile runtime is a
dependency of instrumented builds only.

## D-074 — Reference parameters carry `noalias`, and `readonly` when shared

**Context.** Phase 8 lists `noalias` emission: the borrow rules
(NOVAC_MEMORY_MODEL.md §4.1) promise more than C can say, and LLVM
optimises loads and stores much better when it is told. D-070 noted the
exception: a `const` reference to an interior-mutable type may see writes.

**Alternatives.** (1) Attributes on reference parameters of NovaC-convention
functions only; (2) also scoped `noalias` metadata on loads and stores
through reference locals inside a body; (3) nothing until a formal
aliasing model (in the style of Rust's Stacked or Tree Borrows) is
written.

**Decision.** (1). A parameter of type `T&` gets `noalias nonnull`, and
`align` and `dereferenceable(sizeof T)` when `T` has a layout (not an
opaque struct; no `dereferenceable` for size 0). A `const T&` gets the same
plus `readonly`, unless `T` is interior-mutable (D-070), when it gets
neither `noalias` nor `readonly`. They are emitted at every optimisation
level, on definitions and on declarations of other modules' functions.
C-convention functions (`extern "C"`), `@naked` and `@interrupt` functions
get none: their callers are not NovaC code or not ordinary calls. The
attributes hold for the duration of the call, which is the shortest a
reference argument can live (§4.2).

**Consequences.** Breaking §4.1 through `unsafe` code (a `ref_from_ptr`
reference that aliases another live one, or a write through a raw
pointer to a place behind a live `const T&`) was already undefined
behaviour by §6.2; LLVM now acts on it, so such code can miscompile.
`tests/codegen/noalias.nc` shows the effect: with two references
`*a = *a + *b` twice loads `*b` once and stores once. The 33 NovarisOS
kernel modules pass with the attributes. (2) is planned, and needs the
borrow checker's loans to reach code generation.

## D-075 — Benchmarks are paired NovaC and C programs, timed by a launcher

**Context.** F-704 asks for a suite that compares NovaC with GCC- and
Clang-compiled C on execution time, binary size, memory, compile time and
the cost of checks. No claim about performance may be made without it
(NOVAC_COMPILER_ARCHITECTURE.md §10).

**Alternatives.** (1) A Python harness over small paired programs that
print a checksum; (2) an existing framework (hyperfine, Google Benchmark)
as a dependency; (3) only micro-benchmarks inside NovaC.

**Decision.** (1), in `bench/`. Each workload exists as `<name>.nc` and
`<name>.c`, sized by `@config` constants and `#ifndef` macros, so `-D` sets
both. `bench/run.py` builds each workload with ncc, clang and gcc at one
optimisation level and checks that the outputs agree. It reports compile
time, stripped size, median and minimum wall time over `--reps` runs, and
peak RSS. Runs are measured by `bench/memrun.c`, because a child forked
from Python inherits Python's peak RSS in `ru_maxrss`. The cost of checks
is reported as ncc's median time over clang's (the same LLVM back end).
`--smoke` runs every workload at tiny sizes and is part of the test suite.

**Consequences.** No new dependency. Recorded results (`bench/RESULTS.md`)
name the machine and are a measurement, not a guarantee. Workloads that
need a heap (NovaC has no allocator yet) and a separate "checks off"
build (none exists, by D-016) are not covered.

## D-076 — `i128` and `u128` now, `f16` and `f128` later

**Context.** F-805 lists 128-bit integers, `f16` and `f128`. The constant
evaluator held integers as a sign and a 64-bit magnitude. LLVM 18 lowers
`llvm.smul.with.overflow.i128` to compiler-rt's `__muloti4` on AArch64
and RISC-V, and libgcc, which `cc` links, does not have it. For floats,
`long double` is binary128 on AArch64 and RISC-V but 80-bit x87 on
x86-64. `f16` and `f128` arithmetic needs soft-float routines on some
targets, and their constants cannot be evaluated exactly in a host
`double`.

**Alternatives.** (1) The integers alone now, with a 128-bit host
magnitude (`unsigned __int128`, which GCC and Clang provide on every
64-bit host); (2) the integers through a portable two-word magnitude;
(3) all four types together, which needs a soft-float constant evaluator
and per-target C ABI mapping of `long double`.

**Decision.** (1). `i128`/`u128` are new primitives between `i64`/`u64`
and `isize`/`usize`: 16 bytes, aligned to 16 (as LLVM 18 and C's
`__int128` are on all three targets), passed to and from C as `__int128`.
Literals and untyped constants range up to 2¹²⁸−1. Signed checked
multiplication is emitted as `llvm.umul.with.overflow` on the magnitudes
plus a comparison with 2¹²⁷ (or 2¹²⁷−1). That never calls `__muloti4`.
`core.fmt` formats them with a long division in 32-bit limbs, so
formatting needs no 128-bit division routine. Division, remainder and
float conversions use the C runtime's `__divti3` family, which hosted
links have through libgcc. `f16` and `f128` are deferred to F-806
(Phase 9).

**Consequences.** The compiler now needs a host C compiler with
`__int128` (GCC and Clang on 64-bit hosts). Freestanding and kernel code
that divides 128-bit values must link compiler-rt or libgcc builtins.
`core.fmt.Arg` gains two fields (`wi`, `wu`), so it is 32 bytes larger.
Tests: `tests/run/int128.nc` and `tests/run/c_int128.nc` (also on AArch64
and RISC-V under QEMU), the panic tests `panic_mul_i128` and
`panic_conv_u128`, `tests/diag/int128*.nc`, `tests/codegen/int128.nc`,
and unit tests of the 128-bit constant evaluator.

---

## D-077 — Lifetime parameters on generic types are checked, not part of instances

**Status:** Accepted (Phase 6).

**Context.** `std.sync.mutex<T>` and `core.sync.spin_mutex<T>` own their
data and hand it out through a guard that borrows the lock: a
`struct guard<'a, T>`. Generic structs (D-062) rejected lifetime
parameters with E9001, and D-055 keeps types lifetime-free.

**Alternatives.** (1) Lifetime arguments as part of an instance's
identity, so `G<'a, i32>` and `G<'b, i32>` are different types: this is
D-055's rejected option 1 again, and would make instances multiply per
call site. (2) Lifetime arguments checked where they are written and then
dropped: an instance is keyed by its type arguments alone, and the borrow
checker sees through it as it sees through any struct holding references.
(3) Keep rejecting them and give the lock types raw pointers: their guards
would not be borrow-checked against the lock.

**Decision.** (2). `struct G<'a, T>`, `impl<'a, T> G<'a, T>` and generic
functions such as `G<'a, T> make<'a, T>(Cell<T>&'a c)` follow D-055's
rules:
- Lifetime arguments come first, in the order of the parameters:
  `G<'a, i32>`. Their number is checked (E4096), each must be declared
  (E3044), and one after a type argument is E4101.
- A local, parameter or result may omit all of them (`G<i32>`); a field
  must write them (E5023), as for non-generic types.
- `G<i32>` is one instance whatever its lifetimes. It holds references,
  so a call returning one borrows from the arguments its lifetimes name,
  and a local of it is borrow-checked like any reference local (D-055).
- A method of a generic impl keeps the lifetimes its target names, so a
  result of type `const T&'a` borrows from `self` as it would in a
  non-generic impl.
- A type that declares lifetime parameters counts as holding references
  even before its fields are resolved, so an instance used as a type
  argument is still rejected (type arguments holding references stay
  planned, F-510, E9001).

**Consequences.** Guards and views over generic data are borrow-checked.
This also fixes a struct whose field is a ref-holding type completed only
later (a fresh instance, or a type declared further down). Before, that
struct was not marked as holding references, so a borrow it held went
unchecked. As in D-055, a result naming the impl's lifetime `'a` borrows
from the `self` argument, not only from what `'a` refers to. That is
conservative: `r = v.item()` with `v` going out of scope before `r` is
used is E5020 even when the data outlives `v`. Tests:
`tests/run/generic_lifetimes.nc`, `tests/diag/generic_lifetimes.nc`,
`tests/diag/generic_lifetimes_flow.nc`.

---

## D-078 — `mutex<T>` and `spin_mutex<T>` own their data behind a guard

**Status:** Accepted (Phase 6, completing items deferred from Phase 8).

**Context.** D-070 and D-072 shipped `spin_lock` and `mutex` without data:
the protected data was a separate `static` reached in `unsafe` code. Since
D-077 a generic guard can borrow its lock.

**Alternatives.** (1) Keep the name `mutex` for the data-less lock and
call the data-owning one something else. (2) Rename the data-less lock
`raw_mutex` and make `mutex<T>` the data-owning one, as most languages
name them. A module cannot declare both `mutex` and `mutex<T>`.
(3) Expose the guarded lock to callers so a condvar can take it: safe
code could then unlock it while holding a `T&` into the data, which is a
data race.

**Decision.** (2) for `std.sync`. `core.sync.spin_lock` keeps its name and
`spin_mutex<T>` is added beside it.
- `mutex<T: Send>` / `spin_mutex<T: Send>` hold the lock and a private
  `T`. They are `@unsafe_impl(Sync)`: whichever thread holds the lock
  reaches the data, so `Send` data suffices, as in Rust. They are
  `@nocopy` (a copy would duplicate the data and the lock state).
- `lock(const Self&)` returns `mutex_guard<'a, T>` / `spin_guard<'a, T>`,
  borrowing the lock. Its `get(Self&)` gives `T&` and `peek(const Self&)`
  gives `const T&`, each for as long as the guard is borrowed. Its `drop`
  unlocks, so leaving the scope releases the lock. The guard is not Copy.
- `get_mut(Self&)` reaches the data without locking, through exclusive
  access to the lock itself.
- `std.sync.wait(cv, &mut g)` waits on a condvar with a guard. The raw
  lock is never exposed. (A method `cv.wait(g)` would need methods with
  their own type parameters, F-510.)
- `= {}` makes one with zeroed data where the caller could zero the data
  itself: scalars, raw pointers, and structs whose fields the caller can
  see (or that are zero-valid by construction). Otherwise it is E3032;
  `mutex::<T>.init(v)` starts from a value. The compiler knows these two
  types, as it knows core.sync's atomics (D-070).

**Consequences.** Locked data is borrow-checked: a reference into it cannot
outlive the guard (E5020, E5021), and the lock cannot be moved or
accessed exclusively while a guard exists (E5010, E5011). Code using the
data-less `mutex` must rename it to `raw_mutex` (`tests/run/threads.nc`).
Still planned: `try_lock` returning an optional guard (an optional of a
type with a destructor is E9001), `rwlock`, `once`, and sharing a
non-static lock with a spawned thread (type arguments holding references,
F-510). Tests: `tests/run/mutex_data.nc`, `tests/run/spin_mutex.nc`,
`tests/codegen/spin_mutex_kernel.nc`, `tests/diag/mutex_data*.nc`,
`tests/diag/spin_mutex.nc`.

---

## D-079 — `public import` re-exports items and modules as themselves

**Status:** Accepted (Phase 6, F-512).

**Context.** A library's facade module should present items declared in
its submodules (`import net.{tcp_open}` rather than
`import net.tcp.{open}`). The parser already accepted `public import`;
it had no effect.

**Alternatives.** (1) Re-exports as aliases: the item stays the item of
its declaring module, reachable through the facade by another path, as
Rust's `pub use` works. (2) Re-exports as copies: the facade declares
new items (wrappers, typedefs). Types would then differ by path, and
generic items could not be wrapped. (3) Glob re-exports
(`public import a.*`): a name added to `a` could then collide with one in
any importer of the facade.

**Decision.** (1), without globs.
- `public import a.b.{f, g as h};` makes `f` and `h` items of the
  importing module M for its importers: `M.f`, `import M.{h}`. They are
  the items of `a.b`, so `M.Point` and `a.b.Point` are the same type.
- `public import a.b;` and `public import a.b as x;` re-export the
  module: `M.b.f`, `M.x.T` in expressions and types, and
  `import M.{x};` binds the module name `x`.
- Re-exports chain, and they follow the rules of any import: the item
  must be public in its own module (E3032), and the name collides with
  M's declarations and other imports (E3030). Reaching a name M imports
  privately is E3032, with a help naming `public import`.
- `.nci` files keep the `public import` lines, so the re-exports are part
  of M's interface hash.
- An object records the interface hash of every module it uses through
  re-exports, transitively, as well as of the modules it imports. Linking
  it with another version of a re-exported module is E8010.

**Consequences.** Facades cost nothing at run time, since no wrappers are
generated. An importer depends on every module its imports re-export, so
a change to any of them is detected at link. Tests: `tests/run/reexports.nc`,
`tests/diag/reexports.nc`, `tests/diag/reexports_use.nc`,
`tests/diag/reexports_bad.nc`, and the `reexport_main` driver cases.

---

## D-080 — A method's own type parameters follow its impl's

**Status:** Accepted (Phase 6, part of F-510).

**Context.** `impl<T> Box<T> { Box<U> map<U>(...) }` and
`impl Acc { void add<T: Score>(...) }` were E9001. Converting methods,
visitors and `condvar`-style APIs that take a guard of any `T` need them.

**Alternatives.** (1) A method is a generic function over the impl's
parameters followed by its own. The impl's come from the receiver's type,
and its own are inferred from the arguments or written `x.m::<U>(...)`.
(2) Write the impl's and the method's parameters together at the call
(`x.m::<T, U>`). That repeats what the receiver already says. (3) Free
functions only: this leaves dot syntax and method visibility unavailable
for them.

**Decision.** (1). The instance's name is `Box<i32>.map<u8>`, and its
symbol is the owner's code, the method's name and `I...E` for its own
arguments. Explicit arguments name only the method's own parameters
(E4101 for the wrong number, or for a method that has none), and bounds
are checked per call (E4100). The method is instantiated, and its
receiver coerced, at each call; `Type.f(...)` calls an associated
function the same way. Interfaces (`.nci`) keep the bodies of these
methods, as of any generic function.

**Consequences.** Generic methods cost what generic functions cost: one
instance per distinct argument list per object. A conversion to a type
parameter (`U(x)`) is still not supported, for methods as for functions.
Tests: `tests/run/generic_methods.nc`, `tests/diag/generic_methods.nc`, and
the imported `rebox` in `tests/run/mods/geo/shapes.nc`.

---

## D-081 — Generic impl targets are patterns, for methods and interfaces

**Status:** Accepted (Phase 6, part of F-510).

**Context.** D-065 allowed `impl<T, U> Name<T, U>` only: one parameter
per argument, in order, and not for an interface (`impl<T> Show for
Box<T>`, E9001). Wrappers need "Box is Show when its content is", and
some methods exist only for some instances (`Pair<T, i32>.second()`).

**Alternatives.** (1) The target is a pattern over the impl's parameters,
matched against an instance. The parameters are bound by matching and
the impl's bounds are checked per instance. (2) Specialisation: several
impls of the same method, choosing the most specific. That needs
overlap rules. (3) Keep D-065's shape and write wrappers by hand.

**Decision.** (1), without overlap.
- `impl<A, B> Name<B, A>`, `impl<T> Name<T, i32>` and
  `impl<T> Box<Box<T>>` are allowed. Every parameter must appear in
  the target; `impl<T> Plain` and `impl<T, U> Box<T>` are E4104.
- A method of such an impl applies to an instance the target matches
  (otherwise E4084, "no method named"). A method name is still declared
  once per generic type across all its impls (E3002), so there is no
  overlap to resolve.
- `impl<T: B> I for Name<T>` (any target pattern) makes each matching
  instance whose bound arguments meet the bounds implement I, nested
  instances included (`Box<Box<N>>`). Bounds of generic functions
  (E4100) and method calls follow from that.
- A destructor applies to every instance, so it must be in an impl for
  `Name<T, ...>` in order, with no bounds beyond the type's own (E4094).

**Consequences.** Conditional interface implementations and
instance-specific methods work without specialisation. Choosing between
overlapping impls stays unsupported by design. Tests:
`tests/run/generic_iface_impls.nc`, `tests/run/impl_patterns.nc`,
`tests/diag/generic_iface_impls.nc`, `tests/diag/impl_patterns.nc`,
`tests/diag/generic_impls.nc`.

---

## D-082 — Type arguments may hold references; `Owned` bounds the rest

**Status:** Accepted (Phase 6, part of F-510).

**Context.** D-055 keeps types free of lifetimes, and D-061 to D-081
rejected a type argument holding a reference (`id(&x)`,
`Pair<const i32&, u8>`, `Cell<Guard<'a, i32>>`: E9001). Generic code
over borrowed data needs them. Lifting the restriction exposes one hole:
`std.thread.spawn<T: Send>` would accept `&local`, since a shared
reference is Send when its target is Sync, and the thread may outlive
the local.

**Alternatives.** (1) Allow the arguments; instances are checked and
borrow-checked as concrete code, so `id(&loc)` returned out of `loc`'s
function is E5021. Add a built-in bound `Owned`, "holds no references",
and require it where a value may outlive every borrow (`spawn`).
(2) Allow them, and make `spawn` a compiler special case. That leaves
user code with the same need (a thread pool, a queue between threads)
no way to state it. (3) Lifetime bounds (`T: 'static`, Rust). That needs
lifetimes in types, which D-055 rules out. (4) Keep E9001.

**Decision.** (1).
- A type argument may be any type holding references, inferred or
  explicit (`id::<i32&>(&mut w)`), for functions, generic types and
  methods.
- An instance whose type arguments hold references and whose result
  holds references borrows its result from every parameter holding
  references (the references came in through `T`, whatever the generic
  signature says). Instance bodies are borrow-checked like any function,
  so exclusivity (E5012) and dangling results (E5020, E5021) are found.
- `Owned` is built in like `Copy`, `Send` and `Sync` and cannot be
  implemented by hand (E4104). A type is Owned unless it is or contains a
  reference or slice, or is an instance of a type with lifetime
  parameters; a type parameter is Owned only when bounded by it; an
  instance of a generic type is Owned when its arguments are. A violation
  is E4100.
- `std.thread.spawn` requires `T: Send + Owned`.

**Consequences.** Scoped threads, which may borrow locals because they
are joined before the scope ends, are planned on top of this. A generic
function that forwards to `spawn` must state `Owned` too. Tests:
`tests/run/generic_ref_targs.nc`, `tests/diag/generic_ref_targs.nc`,
`tests/diag/owned_bound.nc`.

---

## D-083 — Constant generic parameters

**Status:** Accepted (Phase 6, part of F-510).

**Context.** Fixed-capacity containers and functions over arrays of any
length (`Ring<T, 16>`, `len(&a)`) need a value as a generic argument. The
parser already accepted `constexpr usize N` and `f::<4>` (E9001 in sema).

**Alternatives.** (1) Integer and bool parameters whose arguments are
constant expressions, represented as interned "value" type arguments so
that instances are deduplicated by value; in the generic definition N is
an unknown constant and `T[N]` a symbolic array type. (2) Also allow
lengths computed from N (`T[N + 1]`) in definitions: needs symbolic
expressions in types and their equality, a large addition for little
gain now. (3) Pass lengths at run time (slices): already available, but
does not give fixed-size storage.

**Decision.** (1).
- `constexpr T N` with T an integer type or `bool` (E4104 otherwise),
  on functions, methods, generic types and impls, in any order with type
  parameters.
- An argument is a literal, `(expr)`, `true`/`false` or a constant's
  name (`SIZE`, `m.SIZE`, or N of an enclosing generic body), converted
  to the parameter's type (E4001, E4041) and required constant (E4089).
  N is also inferred from an array argument's length.
- In an instance N is a constant; in the definition its value is
  unknown, `T[N]` is an array of unknown length that only N names
  (`T[N + 1]` is E9001), indexed without a bounds check of its own and
  initialised only with `{}` (E9001). The instance is checked in full, so
  `Buf<i32, 0>` reports the zero-length array there (E4089, with a note).
- Mangled as `L<type><value>E` (NOVAC_ABI.md §7).

**Consequences.** Lengths derived from N and array initialiser lists
of length N stay planned. Tests: `tests/run/const_generics.nc`
(with `tests/run/mods/fixed/ring.nc`), `tests/diag/const_generics.nc`.

---

## D-084 — Operator interfaces in core.ops

**Status:** Accepted (Phase 6, part of F-510).

**Context.** D-033 planned operator interfaces so that numeric wrappers
(fixed point, vectors, money) read like the numbers they model, and
generic code over numbers can use operators: `T: Integer` (D-069) could
be compared but not added.

**Alternatives.** (1) Interfaces declared in a library module, `core.ops`,
that the compiler recognises by module and name, with the operator a
call of the method. They are ordinary interfaces: implemented, bounded,
imported and checked by the existing machinery. (2) Compiler-built-in
interfaces with fixed signatures, like `Copy`: no declaration to read,
and every interface feature would need a built-in path. (3) Free
operator functions (`operator+`, C++): overload resolution, which NovaC
avoids. For operands: by value (Rust's `Add`) moves non-Copy operands,
so `a + a` would not compile for them; by `const Self&` it does, and a
temporary operand is borrowed in place.

**Decision.** (1), with `const Self&` operands.
- `Eq.eq`, `Ord.cmp` (negative, zero or positive), `Add.add`, `Sub.sub`,
  `Mul.mul`, `Div.div`, `Rem.rem` and `Neg.neg`; the operator is the
  call: `a + b` is `a.add(&b)`, `a < b` is `a.cmp(&b) < 0`, `a != b` is
  `!a.eq(&b)`. Both operands have the same type.
- The numeric types, and `T: Integer`, satisfy them natively and keep
  their built-in operators; so do `bool` and enums for `Eq`. Implementing
  one of these for such a type is E4104.
- `T: Integer` gains the arithmetic, bitwise and shift operators and
  compound assignment; constants 0 to 127, which every integer type
  holds, convert to it.
- Compound assignment on a user type stays E4011 (planned: it evaluates
  the place once and needs a design for that).

**Consequences.** Operator calls are ordinary calls for the move and
borrow checkers. Mixed operands (`Vec2 * f32`) and compound assignment
are planned. Tests: `tests/run/operators.nc` (with
`tests/run/mods/num/money.nc`), `tests/diag/operators.nc`,
`tests/diag/operators_borrow.nc`, `tests/diag/operators_moves.nc`.

---

## D-085 — Width specs and `core.fmt.Display`

**Status:** Accepted (Phase 6, F-515).

**Context.** D-066 formats only integers, floats, `bool` and `str`, with
no width. Tables, hex dumps and log lines need padding, and user types
(points, handles, error codes) need a way to print.

**Alternatives.** For user types: (1) a `Display` interface in `core.fmt`
whose `fmt` writes to a type-erased sink, with each argument passed as its
address and a pointer to an instance `show::<T>` that casts it back;
(2) interface objects (`dyn Display&`, Q-09), not designed yet; (3) a
generic `@format` expansion that instantiates `write` per argument list:
code growth per call site, and `Args` could no longer be one type. For
the sink: `fmt` generic over `W: Write` would need generic interface
methods; a concrete `fmt.Out` (a sink pointer and a `put` function) works
today and costs one indirect call per piece. For specs: Rust's
`[[fill]align][0][width]` is familiar and covers C's `%-8s`/`%08x`.

**Decision.** (1) with `fmt.Out`, and Rust's spec syntax without `+`,
`#`, precision or argument widths (F-522; precision and argument widths since D-089).
- `interface Display { void fmt(const Self& self, Out& out); }`;
  `fmt.put(o, ...)` is `@format`, so a `fmt` writes with checked format
  strings, nested `Display` values included.
- Each `Arg` gains `width`, `align`, `fill`, `obj` (`const u8*`) and
  `show` (`optional<void fn(const u8*, Out*)>`); kind `USER` (8).
- The compiler passes a `Display` value as `&x` (a shared borrow, checked
  like any other; never a move) and names `core.fmt.show::<T>`; a type
  parameter `T: Display` works too.
- Padding: the value is measured first (a counting sink, so `fmt` runs
  twice for padded user values), then the fill is written before, after
  or around it. The `0` flag pads a number after its sign; an explicit
  alignment wins over it.
- Interface method signatures are now resolved in the interface's own
  module (so `Out` need not be visible where `Display` is implemented),
  and methods of interface impls get external hidden linkage, since
  another module's instance (`show::<T>`) may call them.

**Consequences.** `Args` grows by about 30 bytes per piece. A padded user
value is formatted twice; `fmt` should have no side effects. Enums by
name, optionals, pointers, precision and widths from arguments are
planned (F-522), since done by D-089. Tests: `tests/run/fmt_user.nc` (with
`tests/run/mods/shape/pt.nc`), `tests/diag/format.nc`,
`tests/diag/fmt_display.nc`, `tests/diag/fmt_display_borrow.nc`,
`tests/diag/fmt_display_move.nc`.

---

## D-086 — `optional` and `result` of values with destructors; `sizeof(T)`

**Status:** Accepted (Phase 6, part of F-502 and F-507).

**Context.** D-058 rejected `optional<R>` and `result<R, E>` when `R` or
`E` has a destructor (E9001). Containers in `alloc` need them:
`Vec<T>.pop()` returns `optional<T>` for any `T`, and its storage needs
`sizeof(T)` in a generic body, which did not resolve.

**Alternatives.** (1) Drop glue that tests the tag, and an NIR rvalue
`payload(x, i)` that moves the whole optional or result `x` while
yielding one payload, so the move, borrow and drop passes, which track
whole locals, see `x` consumed; it is rewritten to a plain field read
after drop elaboration. (2) Partial moves out of fields, tracked per
field: a general feature (NOVAC_MEMORY_MODEL.md §3.2 forbids it) with far
larger reach. (3) Keep E9001 and give containers `bool pop_into(T& out)`
style APIs: awkward and still unsound for `result`.

**Decision.** (1).
- `optional<T>` needs dropping when `T` does; `result<T, E>` when either
  does. The glue drops the value of a `some`/`ok`, or the error of an
  `err`; `none` drops nothing.
- `x is some(v)`, `unwrap`, `unwrap_err`, `or` and `try` consume `x`
  when the payload they take has a destructor (E5001 on a later use, as
  for any move); an optional field is moved from only as a whole (E5002).
  `is_some()` and the like still only read the tag.
- `sizeof(T)` and `alignof(T)` name a type parameter: the instance's
  size; in the definition, which is only analysed, a placeholder.

**Consequences.** The NIR gains `NC_RV_PAYLOAD`, which exists only between
lowering and drop elaboration. Tests: `tests/run/optional_drops.nc`,
`tests/diag/optional_drops.nc`, `tests/diag/optional_result.nc`.

---

## D-087 — First `core`, `alloc` and `std` modules beyond formatting

**Status:** Accepted (Phase 6, F-507).

**Context.** D-021 layers the library as `core` (no heap, no OS),
`alloc` (heap containers over a supplied allocator) and `std` (hosted).
Only `core.fmt`, `core.sync`, `core.ops`, `std.io`, `std.thread` and
`std.sync` existed. Programs had no growable array, no heap, no way to
exit with a status, and kernels no allocator interface.

**Alternatives.** For the allocator: (1) an `Allocator` interface the
containers take as a type parameter and store by value (`Vec<T, A>`),
statically dispatched, with no global state; (2) one global allocator
that a program registers (Rust's `#[global_allocator]`): simple types,
but a kernel with several heaps (per-CPU, DMA-able) cannot choose per
container, and `alloc` would need a link-time hook; (3) interface
objects (`dyn Allocator&`, Q-09): not designed yet. Allocator methods
take `Self&`, so a `Bump` can advance; a shared heap is a small handle
type (`Heap` holds nothing). For `Vec` element access: references
(`at`, `at_mut`), borrow-checked against the `Vec`, until slices can be
made from a pointer and a length (F-523).

**Decision.** (1).
- `alloc.allocator`: `Allocator { u8* alloc(Self&, size, align); void
  free(Self&, p, size, align); }` (null: out of memory) and `Bump`, which
  needs `unsafe` to be made over caller memory.
- `alloc.vec.Vec<T, A>` and `alloc.boxed.Box<T, A>`, written in NovaC
  with `ptr_read`/`ptr_write`; elements dropped exactly once; zero-sized
  `T` never allocates; out of memory panics. `alloc` uses no C library,
  so it compiles for freestanding targets.
- `std.heap.Heap` (`malloc`/`aligned_alloc`/`free`), `std.process`
  (`exit`, `abort`), `std.time` (`monotonic_ns`, `unix_ns`).
- `core.mem` (`swap`, `replace`, `drop`, byte operations, `align_up`)
  and `core.num` (generic `min`/`max`/`clamp` over `core.ops.Ord`,
  `abs`/`gcd`/`pow` over `Integer`, `parse_u64`/`parse_i64`).

**Consequences.** Every container type names its allocator
(`Vec<i32, Heap>`); generic type aliases would shorten that (planned).
`Vec` relies on D-086 for `pop` and on `sizeof(T)`. Strings, hash maps,
files and program arguments are F-523. Tests:
`tests/run/core_mem_num.nc`, `tests/run/alloc_vec.nc`,
`tests/run/std_process.nc`, `tests/diag/alloc_lib.nc`,
`tests/diag/alloc_borrow.nc`, `tests/diag/alloc_moves.nc`.

---

## D-088 — Pointers to unsafe functions, methods and variadic C functions

**Status:** Accepted (Phase 6, F-312).

**Context.** D-049 gave NovaC function pointers but rejected as values
unsafe functions, methods and variadic C functions (E9001), and function
types could not mention references. Drivers keep tables of unsafe
handlers and C callbacks such as `printf`-style loggers; methods are
natural callbacks.

**Alternatives.** For unsafe functions: (1) a distinct type
`R unsafe fn(P...)` whose calls need `unsafe`; (2) let them become safe
pointers: unsound, since the call would then need no `unsafe`; (3) make
every function pointer call unsafe: loses the safety of D-049. For
references in function types: (a) lifetime parameters on function types
(`for<'a> R fn(T&'a)`): precise but a large addition to the type system;
(b) no lifetimes, a conservative rule at the call (the result borrows from
every argument) and a ban on parameters through which one argument's
reference could be stored into another; (c) keep rejecting references.
For methods: `Type.method` as a value versus a closure-like bound
`obj.method` (needs closures, F-511).

**Decision.** (1), (b) and `Type.method`.
- `R unsafe fn(P...)`; a safe pointer converts implicitly to the unsafe
  one. A C function pointer is already unsafe to call, so it has no
  unsafe form.
- `Type.method` (methods and associated functions) names the function;
  generic methods and destructors cannot be values (E4104, E5030).
- `@callconv(c) R fn(P, ...)` with at least one fixed parameter (E7035);
  extra arguments are checked as for a direct variadic call.
- A function whose parameter holds a reference to something holding
  references (`Holder&`, a struct with a `Holder&` field) cannot be a
  value (E4104): the type cannot state that one parameter may store
  another's reference.
- Mangling adds `U` and `V` after `F[C]`; C headers print `, ...`.

**Consequences.** Indirect calls may report borrow conflicts that a
direct call would not (the result is assumed to borrow every argument).
Comparison of function pointers remains planned. Tests:
`tests/run/fn_pointer_kinds.nc`, `tests/diag/fn_pointer_kinds.nc`,
`tests/diag/fn_pointer_borrow.nc`, `tests/diag/fn_pointers.nc`,
`tests/unit/test_types.c`.

---

## D-089 — Formatting without Display: enums, optionals, pointers, precision, `Format`

**Status:** Accepted (Phase 6, F-522).

**Context.** D-085 formats user types through `core.fmt.Display`; enums,
optionals, results and pointers still needed an impl or could not be
formatted at all, generic code could not format a `T` unless it was
bounded by `Display` (which primitives cannot implement), and floats
always printed six decimals.

**Alternatives.**
- For generic formatting: (1) a built-in bound `Format`, satisfied by
  every type `{}` accepts, checked like `Owned`; (2) let primitives
  implement `Display` through library impls: needs impls on built-in
  types, not supported; (3) check format calls in generic bodies only
  per instance: contrary to D-033/D-061.
- For optionals and results: (a) library functions `show_opt<T: Format>`
  and `show_res<T, E>` called through `Arg.show`, as for `Display`;
  (b) compiler-generated code per optional type. (a) reuses D-085; it needs
  a way to look at a payload through a reference without moving it, so
  `x.as_ref()` (`optional<const T&>`) is added rather than reference
  bindings in patterns (a larger change).
- For enums: a compiler builtin mapping a value to its name (a chain of
  comparisons, `?` for a value that is no enumerator) versus generated
  name tables; the chain needs no data layout and only runs when
  formatting.
- For widths from arguments: `{:*}` (C's `%*d`, the argument before the
  value) versus Rust's positional `{:1$}`; NovaC has no positional
  arguments, so `*`.

**Decision.** (1), (a), the builtin, `*`.
- `{:.N}` (N at most 18) and `{:.*}` set a float's digits after the
  point; `{:*}` the width; `*` arguments are unsigned integers of at most
  64 bits, evaluated before the value.
- An enum without `Display` prints its enumerator's name; a raw pointer
  prints `0x` and lower-case hexadecimal; a reference formats its target.
- `Format` cannot be implemented by an impl block (E4104).

**Consequences.** Format arguments are evaluated in order, each
placeholder's `*` arguments first. `core.fmt.Arg.width` is a `usize`.
`core.fmt` still needs floating point, so it is unavailable on
`x86_64-unknown-none` (unchanged). Tests: `tests/run/fmt_more.nc`,
`tests/diag/fmt_more.nc`, `tests/diag/fmt_more_borrow.nc`,
`tests/diag/format.nc`.

---

## D-090 — Strings, maps, files, arguments and the OS layer

**Status:** Accepted (Phase 6, F-523).

**Context.** D-087 left the rest of the library planned: slices of a
`Vec`, strings and maps in `alloc`, `std.fs`, `std.env`, `std.sys` and
`core.ffi` as a module. Maps need hashing and equality for keys that are
built-in types, which cannot have impl blocks; `std.env` needs the
arguments C's `main` receives; and D-021 wants all OS access behind
`std.sys`.

**Alternatives.**
- Hashing built-in keys: (1) let a built-in type implement an interface
  only in the module that declares it (`core.hash` implements `Hash` for
  `i32`; `core.ops` `Eq` for `str`), so each type/interface pair has one
  impl; (2) a compiler bound like `Format` with built-in hashing: needs a
  hashing operation the compiler emits for each type; (3) hashing by
  formatting the key: slow and ties hashing to `Display`. (1) is ordinary
  interface dispatch and lets users add `Hash` to their types.
- Program arguments: (a) `main`'s C wrapper, which already receives
  argc/argv, stores them in weak globals that `std.sys` reads; (b) a
  `main(argc, argv)` signature: changes every program; (c)
  `/proc/self/cmdline`: Linux only.
- Slices of a `Vec`: an unsafe builtin `slice_from_raw(p, n)` (as Rust's
  `from_raw_parts`) versus `Vec` methods implemented by the compiler.
- `String` formatting: allow generic `@format` functions (the format string
  becomes `Args` before type inference) versus a `String`-specific
  `@format` function per allocator.

**Decision.** (1), (a), `slice_from_raw`, generic `@format`.
- `alloc.string.String<A>` (bytes in a `Vec<u8, A>`), `alloc.map.Map<K,
  V, A>` (open addressing, linear probing, `K: Hash + Eq`).
- `str` gets `Eq` and `Ord` in `core.ops`, so `==` and `<` compare
  contents (they were E4011 before).
- `std.sys` binds the C library: glibc's `__errno_location` or LibNovaC's
  `__novac_errno_location` by `@cfg(target.os)`; `std.heap`,
  `std.process`, `std.time`, `std.fs` and `std.env` use it. The standard
  library may bind `__nova` symbols (E3020 elsewhere).
- `core.ffi` is a module of C string conversions; `ffi.c_int` names the
  predeclared C types (D-045), which stay predeclared.
- Private destructors get hidden external linkage, and a generic type's
  destructor instances are `weak_odr`, since drop glue in any module calls
  them.

**Consequences.** A program with an `extern "C"` `main` has no arguments
in `std.env`. Map keys passed to `get` are `const K&`, so a literal key
needs a variable. `std.io`, `std.thread` and `std.sync` still bind the C
library directly, and `std.sys` over libNova-Sys waits for it (F-524,
Q-02). Tests: `tests/run/alloc_string_map.nc`, `tests/run/std_fs_env.nc`
(also run against LibNovaC), `tests/diag/alloc_more.nc`,
`tests/diag/alloc_more_borrow.nc`.

---

## Outstanding questions

These are **Open** and need an owner decision. They do not block Phase 2.

| ID | Question | Blocks |
| --- | --- | --- |
| Q-01 | **Licensing of compiled output.** NovaC is under PolyForm Noncommercial 1.0.0. If any NovaC code (the `core` library, panic handler, compiler-emitted helpers) is linked into user programs, those programs inherit noncommercial restrictions. Should the libraries linked into user programs carry a runtime exception or a different license? Separately, LibNovaC is LGPL-2.1: statically linking NovaC programs against it carries LGPL relinking obligations. | Phase 3 (first linked output) |
| Q-02 | **libNova-Sys.** It does not exist. Where will it live (own repository?), who owns its API, and is it C-ABI (recommended, so both LibNovaC and NovaC `std` can use it)? | `std` on NovarisOS beyond the C-library binding |
| Q-03 | Accept `ncc` as the driver name (D-020)? | Phase 2 binary name |
| Q-04 | Should LibNovaC/NovarisOS rename their `NOVAC_*` build variables (e.g. to `LIBNOVAC_*`) to remove ambiguity? Outside this repository; recommended. | Nothing in NovaC |
| Q-05 | Closures / lambdas: capture semantics and whether they allocate. | Phase 6 (`std.thread` ergonomics) |
| Q-06 | General tagged unions (sum types) beyond `optional`/`result`: syntax and pattern matching. | Phase 6 |
| Q-07 | Explicit lifetime annotation syntax: resolved by D-055 (`T&'a`). | — |
| Q-08 | Package manifest and dependency fetching (a `nova.toml`?) vs. plain search paths. | Phase 6 |
| Q-09 | Interface objects / dynamic dispatch (D-033). Analysis below. | Phase 6 (F-510) |
| Q-10 | Async design (D-029). | Phase 8 |
| Q-11 | NovarisOS adoption path: recommended first step is a NovaC module compiled to an object and linked into the existing C kernel by `Makefile.amd64`. Confirm. | Phase 7 |

### Q-09 analysis: interface objects

Generic code (D-061 to D-084) covers static dispatch. Dynamic dispatch is
needed for heterogeneous collections (drivers behind one `BlockDevice`,
a list of filesystems) and to avoid code growth from many instances.
Kernels do it today with structs of function pointers (D-049), which
work but are unchecked: nothing ties the table to the type it serves.

Alternatives:
1. **Explicit `dyn` references** (recommended): `const dyn Show& s = &p;`
   is a pair of the data pointer and a pointer to a constant table of
   `p`'s `Show` methods, built at the coercion from `const Point&`.
   Calls go through the table. Only interfaces whose methods take
   `const Self&`/`Self&` and mention `Self` nowhere else are usable as
   `dyn` (object safety). Tables are `linkonce_odr` constants, one per
   (type, interface), mangled like instances. No allocation, so usable
   in kernels; `alloc` can later offer an owning `box<dyn I>`. The borrow
   checker treats a `dyn` reference as the reference it was made from.
2. **Keep function-pointer structs**: no language change, but the
   checking that interfaces give is lost, and every user writes tables
   and casts by hand.
3. **Implicit boxing (Go-style interface values)**: assigning a value to
   an interface type copies it to the heap. That needs an allocator in
   `core`, which freestanding and kernel code does not have (D-021).

Recommendation: (1). Open points for the owner: the spelling (`dyn I&`
versus `I&`), whether `dyn` references may be stored in structs (they
would carry a lifetime like any reference, D-055), and whether `Eq`/`Ord`
style interfaces with a second `Self` operand are excluded (they are not
object-safe). Until decided, F-510's interface objects stay Planned and
function-pointer structs remain the documented pattern.


## D-091 — An untyped `?:` types both of its branches

**Status:** Accepted (fix found while writing Quasar, 2026-12-13).

**Context.** `c ? 1 : 2` with a run-time condition has an untyped type
while both branches are untyped constants. When the context gave it a type
(a format argument, `auto`, the other operand of `==`), `nc_coerce` set
that type on the `?:` node only. The branches stayed untyped, and
lowering stopped with an internal error ("untyped constant reached
lowering"). Only a declaration with a numeric type worked, because
`check_cond` coerces the branches itself when it has an expected type.

**Alternatives.**
1. Coerce the branches whenever an untyped `?:` is coerced.
2. Default the branches to `i32`/`f64` in `check_cond` when the condition
   is not constant. This would reject `u64 z = (c ? 1 : 2) + y`, which works
   today.

**Decision.** (1). `nc_coerce` coerces both branches of an untyped `?:` to
the target type. Each branch must fit that type (E4041 otherwise), the same
rule `check_cond` already applies with an expected type.

**Also fixed.** `nc_session_init` did not initialise `op_ifaces[]` (D-084)
or `fmt_display` (D-085). In a module that does not load `core.ops`, an
operator on an enum read uninitialised memory. Depending on the stack
contents, `tests/diag/generics.nc`, `sema_enum.nc` and `sema_struct.nc`
crashed. Both are now set to NULL at session start.

**Tests.** `tests/run/cond_untyped.nc` and `tests/diag/cond_untyped.nc`.

## D-092 — `@thread_local` statics

**Status:** Accepted (needed by Quasar's CPU layer, 2026-12-13).

**Context.** The specification lists `@thread_local` (NOVAC_SPEC.md §9,
NOVAC_ABI.md §9.4), but the compiler rejected it with E9001. Quasar needs
per-thread state that a signal handler can reach: the guest call frame of
the interrupted thread.

**Alternatives.**
1. Lower `@thread_local` statics to ELF TLS globals and keep every other
   static rule: a mutable one is read and written in `unsafe`, like any
   mutable static.
2. Make access to a mutable `@thread_local` static safe, since no other
   thread sees the same instance. A reference to it can still be sent to
   another thread and outlive its owner, which the borrow checker does
   not track for statics, so this needs more design.
3. A library type (`std.thread.local<T>`) over `pthread_key_create`.
   Slower, and not usable from an async-signal context before its first
   use allocates.

**Decision.** (1). `@thread_local` applies to statics, takes no arguments,
and cannot be combined with `@section` (TLS data has its own sections). On
a freestanding target it is E7020. Codegen marks the global thread-local
with LLVM's default model (NOVAC_ABI.md §9.4). Access rules do not change;
(2) can be reconsidered later without breaking code.

**Tests.** `tests/run/thread_local.nc` (four threads, each with its own
copy, at -O0 and -O2), `tests/diag/thread_local.nc` (E3041 on functions,
structs, with arguments, with `@section`) and
`tests/freestanding/thread_local.nc` (E7020, through the driver cases).

## D-093 — `try` on a `result<void, E>` is a statement with an effect

**Status:** Accepted (found while writing Quasar, 2026-12-13).

**Context.** `try step();`, where `step` returns `result<void, E>`, was
warned as an unused expression (W4001). Under `-Werror` it was an error,
and code wrote `if (step() is err(e)) return err(e);` instead. The `try`
may return, and its value is `void`, so nothing is lost.

**Alternatives.**
1. Treat every `try` statement as having an effect. This would silence
   the warning for `try count();`, which drops a computed value.
2. Treat a `try` statement as having an effect only when its value is
   `void`.

**Decision.** (2). A `try` whose value is `void` (its operand is
`result<void, E>`) is not W4001. A discarded non-void value still is.

**Tests.** `tests/diag/try_void.nc`.


## D-094 — Type codes name the module that declares the type

**Status:** Accepted (found while testing Quasar's SDK, 2026-12-13).

**Context.** A struct, union or enum's type code (NOVAC_ABI.md §7) was
its name alone. Two modules may each declare a type of the same name,
e.g. `std.fs.Error` and a program's own `Error`. Instances over them, such
as `core.fmt.show::<Error>`, then had the same symbol. Instances are
`linkonce_odr`, so when two objects each made one, the linker kept one
body for both. The other type was then formatted with the wrong function:
in Quasar, an `std.fs.Error` printed as `Unknown error 65536`, and a
message length was read out of bounds and panicked. Within one object,
LLVM renamed the second definition, so the bug showed only across
objects, and only where the instance was not inlined (it appeared at
-O0).

**Alternatives.**
1. Prefix every named type's code with its module path,
   `N <module path> M`: `N3std2fsM5Error`.
2. Make instances `internal` to each object. This removes the sharing
   instances rely on (a generic type's destructor is made in one object
   and called from others, D-090) and duplicates code.
3. Reject two same-named types in one program. This breaks modularity.

**Decision.** (1). A struct, union or enum declared in a module is coded
as `N`, its module path, `M`, then its name (and `I...E` for a generic
instance's arguments, D-062). `N` was not used by any other code. A type
whose module has no path keeps the bare name. The owner of a method is
still coded without its module, since the symbol already begins with that
module's path; its type arguments are qualified.

**Consequences.** The symbols of generic instances over named types
change, so objects built by older compilers do not link with new ones;
the NovaC-native ABI is not stable (D-018).

**Tests.** `tests/run/same_type_names.nc` with `tests/run/mods/same/`:
instances made in three objects over two `Error` and two `Kind` types,
including generic functions and `Display` formatting. Before the fix,
`b.show` printed `a.Error 26984 a.Second`.

## D-095 — An `is` binding is dropped only where its pattern matched

**Status:** Accepted (found while writing Quasar's validation suite,
2026-12-13).

**Context.** `x is ok(t)` assigns `t` where the test holds and stores
`uninit` where it does not, so that the definite-initialisation check
(E5031) accepts `t` wherever the test is known to hold. Drop elaboration
treated that `uninit` store as a value, like a user's `T x = uninit;`
(NOVAC_MEMORY_MODEL.md §5). A binding whose type has a destructor was
then dropped at the end of its scope even where the pattern had not
matched. The drop ran on uninitialised storage. With a failed
`fs.read_to_string`, that crashed at -O0. Also, in
`while (next() is some(t))` each match overwrote the previous value
without dropping it, so every value but the last leaked.

**Alternatives.**
1. Do not store `uninit` on the unmatched path. E5031 then rejects
   ordinary uses inside the `if`, because the check runs on NIR.
2. Mark the compiler's `uninit` store as holding no value, so drop
   elaboration ignores it, while E5031 still sees an initialisation.
3. Give the binding a scope limited to the `then` branch. This would
   change the language's scoping rules for patterns in conditions.

**Decision.** (2). The store carries `no_value`. Drop elaboration does
not count it as giving the binding a value, and sets no drop flag for
it. The binding gets a flag, or no drop at all, as the paths require. A
user's `uninit` is unchanged. Before a match assigns the binding, any
previous value is dropped; drop elaboration removes this drop where the
binding cannot hold one.

**Tests.** `tests/run/is_binding_drop.nc` counts destructor calls on
these paths:
- a failed test that falls through;
- an `else` that returns;
- `&&` conditions;
- `optional`;
- a `while` loop;
- a moved binding;
- the `std.fs` case.

Valgrind reports no errors or leaks for the test.

## D-096 — Installation and a Debian package

**Status:** Accepted (QuasarOS integration, 2026-12-14).

**Context.** QuasarOS builds its packages with Debian's tools. A Debian
source package may only build-depend on other packages, so the Quasar
package needs NovaC as a package. NovaC had no `make install`. ncc already
looks for its library at `<bindir>/../lib/novac` (D-066), and links with
`-Wl,-rpath` to LLVM's directory, which Debian packages do not need.

**Alternatives.**
1. A `novac` Debian package built from this repository, with
   `make install`.
2. Quasar's source package builds NovaC itself from a vendored copy. That
   is two copies of the compiler, and every NovaC change would need a
   Quasar update.
3. Quasar ships a prebuilt ncc. Debian packages must build from source.

**Decision.** (1).
- `make install PREFIX=... DESTDIR=...` installs `bin/ncc`, the
  library sources under `lib/novac` and the manual page `ncc.1`
  (`docs/ncc.1`), with fixed modes, in sorted order.
- `LLVM_RPATH=` builds without the RPATH.
- `debian/` builds the `novac` package for amd64. Its build runs
  `make test` and `make install-test`. The tests call LLVM's tools by
  their unversioned names, so the build puts `/usr/lib/llvm-18/bin` first
  on `PATH`.
- The package is in `non-free`: the PolyForm Noncommercial licence is not
  DFSG-free. The maintainer address is a placeholder (`.invalid`) until
  the owner names one.

**Tests.** `make install-test` (`tests/install/run.sh`) checks:
- the installed layout and file modes;
- that two installs are identical;
- that the installed ncc, without `NOVAC_LIB`, compiles and runs a program
  using `core`, `alloc` and `std`;
- that `ncc.1` names every option that `ncc --help` lists;
- that an ncc with no library beside it, or with `NOVAC_LIB` naming an empty
  directory, fails with E3034.

The package was built in a Debian 13 chroot. Its tests, lintian's report
and its installation are recorded in QuasarOS's `quasar/packaging/README.md`.

## D-097 — A conversion of an untyped `?:` types its branches

**Status:** Accepted (fix found while writing QuasarOS Settings, 2026-12-15).

**Context.** D-091 made `nc_coerce` type both branches of an untyped `?:`.
A conversion `T(c ? 1 : 0)` with a run-time condition does not go through
`nc_coerce`: `check_convert` set `T` on the conversion node and left its
operand, and so both branches, untyped. Lowering stopped with an internal
error ("untyped constant reached lowering"). It was found with
`c_int(b ? 1 : 0)` as a variadic C argument in a GTK binding.

**Alternatives.**
1. In `check_convert`, coerce an untyped operand that is not a constant
   before converting it: integer branches to `T` (to an enum's underlying
   type for an enum), float branches to `f64`.
2. Coerce the operand to its default type (`i32`/`f64`). `i64(c ? 1 :
   5000000000)` would then be rejected, although each branch fits `i64`.

**Decision.** (1). Each branch must fit the type it is coerced to (E4041
otherwise), as in D-091. Float branches go through `f64`, so
`i32(c ? 2.75 : 1.0)` truncates at run time like `i32(f)`. A constant
operand is unchanged: it is still converted at compile time.

**Tests.** `tests/run/convert_untyped_cond.nc` (integer, float-to-integer,
integer-to-float and enum conversions, and a variadic C argument) and
`tests/diag/convert_untyped_cond.nc` (branches that do not fit `u8`, `i8`
or an enum's `u8`).

## D-098 — Unwind tables on request

**Status:** Accepted (requested by QuasarOS's Objective-C runtime,
milestone O6, 2026-12-19).

**Context.** Quasar, written in NovaC, runs x86_64 macOS programs in its
own process. An Objective-C exception raised inside one of Quasar's
Foundation methods must unwind back into the guest's frames, through the
NovaC frames between. Quasar's unwinder reads DWARF call-frame
information, but NovaC functions are `nounwind` (D-015) and LLVM emits no
`.eh_frame` entries for them: the frames cannot be walked.

**Alternatives.**
1. An option that adds LLVM's `uwtable(async)` attribute to every
   function: exact CFI, nothing else changes (functions stay `nounwind`,
   panics still abort).
2. Unwind tables always on. Every object grows (about 5% of text) for
   programs that never need them, and freestanding and kernel code would
   carry `.eh_frame` sections they have to discard.
3. Frame pointers only (`"frame-pointer"="all"`). A walker could follow
   `rbp`, but would not know where callee-saved registers were stored, so
   a frame above could not be resumed.

**Decision.** (1): `-funwind-tables`, with `-fno-unwind-tables` (the
default) to turn it off. It also applies to the default panic handler.
NovaC's own semantics do not change: an unwinder that walks through NovaC
frames discards them, and no NovaC cleanup (drop) runs for them.

**Tests.** `tests/codegen/unwind_tables.nc` (the attribute on internal and
`extern "C"` functions) and `tests/codegen/unwind_tables_off.nc` (absent
by default). Quasar's exception tests unwind through NovaC frames built
with the option.
