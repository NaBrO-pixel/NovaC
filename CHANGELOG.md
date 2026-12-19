# Changelog

All notable changes to NovaC are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/). NovaC has no
released versions yet.

## [Unreleased]

### Added — `-funwind-tables` (D-098)

- `-funwind-tables` gives every function LLVM's `uwtable(async)`, so
  `.eh_frame` describes NovaC frames for other code's unwinders (Quasar's
  Objective-C exceptions). Off by default (`-fno-unwind-tables`); NovaC
  itself still never unwinds.

### Fixed — conversions of an untyped `?:` (D-097)

- `T(c ? 1 : 0)` with a run-time condition no longer stops with an
  internal error ("untyped constant reached lowering"). Integer branches
  take `T` (an enum's underlying type), float branches `f64`; a branch
  that does not fit is E4041.

### Added — `make install` and a Debian package (D-096)

- `make install PREFIX=/usr DESTDIR=...` installs `bin/ncc` and the
  library in `lib/novac`, where ncc finds it without `NOVAC_LIB`.
  `make install-test` checks an install.
- `LLVM_RPATH=` links ncc without an RPATH, for distribution packages.
- `debian/` builds the `novac` package (Debian 13, amd64, `non-free`).
- `ncc(1)`, a manual page (`docs/ncc.1`), installed by `make install`;
  `make install-test` checks that it names every option of `ncc --help`.

### Fixed — drops of `is` bindings (D-095)

- A binding such as `t` in `if (r is ok(t))` is no longer dropped where
  the pattern did not match (a crash at -O0 for types with destructors,
  such as `String`).
- In `while (x is some(t))`, each previous value is now dropped when the
  next match replaces it, instead of leaking.

### Fixed — instances over same-named types from different modules (D-094)

- A struct, union or enum's type code in mangled names now includes its
  module (`N3std2fsM5Error`). Generic instances over two types of the same
  name, such as `core.fmt.show` for `std.fs.Error` and a program's own
  `Error`, no longer share one symbol, so the linker no longer replaces
  one with the other. Symbols of instances over named types change.

### Fixed — `try` on `result<void, E>` as a statement (D-093)

- `try step();` no longer warns W4001 when `step` returns
  `result<void, E>`. Dropping a non-void value with `try` still warns.

### Added — `@thread_local` statics (D-092)

- `@thread_local static T x = init;` gives each thread its own instance
  (ELF TLS). Mutable ones are accessed in `unsafe`, like other mutable
  statics. E7020 on freestanding targets; E3041 with `@section`.

### Fixed — untyped `?:` and session start (D-091)

- `c ? 1 : 2` with a run-time condition no longer stops with an internal
  error when the context gives it a type (a format argument, `auto`, an
  operator's other operand): both branches take that type.
- The session's operator and `Display` interface pointers start as NULL.
  An enum operator in a module that does not load `core.ops` no longer
  reads uninitialised memory.

### Added — strings, maps, files and arguments (Phase 6, F-523, D-090)

- `alloc.string.String<A>` and `alloc.map.Map<K, V, A>`; `core.hash`.
- `std.fs` (files), `std.env` (command-line arguments) and `std.sys`, the
  OS layer `std.heap`, `std.process`, `std.time`, `std.fs` and `std.env`
  now use.
- `core.ffi` as a module: `ffi.c_int`, `ffi.to_str`, `ffi.to_cstr`.
- `slice_from_raw(p, n)`; `Vec.as_slice()` and `as_mut_slice()`.
- `str` compares by contents with `==`, `!=`, `<` and the rest.
- Generic `@format` functions, such as `core.fmt.write_to<W: Write>`.
- An interface can be implemented for built-in types in its own module.

### Fixed

- A `str` literal containing `\x00` was cut at the NUL.
- The destructor of a type with a private `drop` was not linkable from
  other modules; a generic type's destructor instance could be discarded
  by the optimiser in the module that made it.

### Added — formatting without Display (Phase 6, F-522, D-089)

- `{}` formats enums by name, optionals (`some(v)`, `none`), results,
  raw pointers (`0x...`) and references.
- Float precision `{:.3}`; width and precision from arguments (`{:*}`,
  `{:.*}`).
- The built-in `Format` bound, so generic code can format a `T`.
- `x.as_ref()` on optionals and results borrows the payload.

### Added — more function pointer kinds (Phase 6, F-312, D-088)

- `R unsafe fn(P...)`, with implicit conversion from safe pointers.
- Methods and associated functions as values (`Point.len`).
- Variadic C function pointer types `@callconv(c) R fn(P, ...)`.
- References in function pointer parameters and results; calls through
  pointers borrow conservatively from every argument.

### Added — library modules (Phase 6, F-507, D-087)

- `alloc`: the `Allocator` interface, `Bump`, `Vec<T, A>`, `Box<T, A>`.
- `std.heap.Heap`, `std.process.exit`/`abort`, `std.time`.
- `core.mem` (`swap`, `replace`, `drop`, byte operations) and `core.num`
  (`min`, `max`, `clamp`, `abs`, `gcd`, `pow`, integer parsing).

### Added — optionals and results of values with destructors (Phase 6, D-086)

- `optional<R>` and `result<R, E>` where `R` or `E` has a destructor (was
  E9001): the present payload is dropped; `is`, `unwrap`, `or` and `try`
  move it out.
- `sizeof(T)` and `alignof(T)` for type parameters.

### Added — width specs and user types in format strings (Phase 6, F-515, D-085)

- `{:>8}`, `{:<5}`, `{:*^9}`, `{:08x}`: width, fill and alignment.
- `impl fmt.Display for T { void fmt(const Self& self, fmt.Out& o) {...} }`
  makes `T` formattable with `{}`; `fmt.put(o, ...)` writes inside it.

### Fixed

- Interface method signatures resolve names in the interface's module.
- Methods of interface impls link when another module's generic instance
  calls them.

### Added — operator interfaces (Phase 6, F-521, D-084)

- `core.ops`: `impl ops.Add for Vec2 { ... }` makes `a + b` call
  `a.add(&b)`; likewise `Eq`, `Ord`, `Sub`, `Mul`, `Div`, `Rem`, `Neg`.
- Arithmetic, bitwise and shift operators on `T: Integer`.

### Added — constant generic parameters (Phase 6, F-520, D-083)

- `constexpr usize N` on functions, methods, generic types and impls:
  `len<T, constexpr usize N>(const T[N]& a)`, `Buf<i32, 4>`,
  `times::<3>(x)`, `flag::<true>()`.

### Added — type arguments holding references (Phase 6, F-519, D-082)

- `id(&x)`, `Pair<const i32&, u8>`, `id::<i32&>(&mut w)`, borrow-checked
  per instance.
- The built-in bound `Owned` (holds no references).

### Changed

- `std.thread.spawn` requires its argument type to be `Owned`, so a
  thread cannot be handed a borrow of a local it might outlive.

### Added — generic impl patterns and interface impls (Phase 6, F-518, D-081)

- `impl<T: Show> Show for Box<T>`, `impl<T> Pair<T, i32>`,
  `impl<A, B> Pair<B, A>`, `impl<T> Box<Box<T>>`.

### Added — generic methods (Phase 6, F-517, D-080)

- Methods with type parameters of their own, on concrete and generic
  impls: `b.map(x)`, `b.map::<u8>(1)`, `Acc.from(&x)`.

### Added — `public import` re-exports (Phase 6, F-512, D-079)

- `public import a.b.{f}` and `public import a.b as x` make items and
  modules reachable through the importing module, chained, in `.nci`
  interfaces, and covered by the link-time interface check.

### Added — locks owning their data (F-700, F-702, D-078)

- `std.sync.mutex<T>` and `core.sync.spin_mutex<T>`, reached through a
  guard that unlocks when dropped; `std.sync.wait(cv, &mut guard)`.

### Changed

- `std.sync.mutex` (the lock guarding no data) is renamed `raw_mutex`;
  `mutex<T>` is the data-owning lock. Rename imports and declarations.

### Added — lifetime parameters on generic types (Phase 6, F-516, D-077)

- `struct G<'a, T>`, `impl<'a, T> G<'a, T>` and generic functions with
  both lifetime and type parameters, borrow-checked through instances.

### Fixed

- A struct whose field's type was completed only after the struct (a
  generic instance, or a type declared further down) was not marked as
  holding references, so borrows it held went unchecked.

### Added — `i128` and `u128` (Phase 8, F-805, D-076)

- 128-bit integer types with literals up to 2¹²⁸−1, the `i128`/`u128`
  suffixes, checked and wrapping arithmetic, formatting, and C's
  `__int128` at the C ABI.

### Fixed

- The default panic handler now flushes stdio before aborting, so output
  printed before a panic is no longer lost when stdout is a pipe or file.

- `--linker=lld` ran LLVM's generic `lld` dispatcher, which refuses to
  link; it now means `ld.lld` for freestanding and LibNovaC links and the
  C compiler driver with `-fuse-ld=lld` for hosted ones.

### Added — benchmark suite (Phase 8, F-704, D-075)

- `bench/run.py` builds six paired NovaC and C workloads with ncc, clang
  and gcc, checks that they agree, and reports time, size, peak memory
  and compile time.

### Added — aliasing attributes (Phase 8, F-705, D-074)

- Reference parameters are `noalias nonnull` with their alignment and
  size; `const T&` is also `readonly`, except for interior-mutable types.

### Added — LTO and PGO (Phase 8, F-703, D-073)

- `-flto`: the program's NovaC code optimised as one module, with NovaC
  symbols made internal; works with any linker.
- `-fprofile-generate` (links LLVM's profile runtime) and
  `-fprofile-use=<file>` for a profile merged by `llvm-profdata merge`.

### Added — `std.thread` and `std.sync` (Phase 8, F-702, D-072)

- `thread.spawn(f, arg)` with a `Send` argument, `thread.join(t)`,
  `yield_now`, `sleep_ms`, on Linux.
- `std.sync.mutex` and `condvar`, on futexes; `static const mutex m = {};`.
- `ptr_read::<T>(p)` and `ptr_write::<T>(p, v)`; `f::<T>` names an instance
  of a generic function as a function pointer.

### Added — `Send` and `Sync` (Phase 8, F-701, D-071)

- Built-in bounds `T: Send` and `T: Sync`, inferred from a type's fields;
  raw pointers are neither.
- `@unsafe_impl(Send, Sync)` asserts them for a struct or union in a
  controlled or kernel module.

### Added — atomics and `core.sync` (Phase 8, F-700, D-070)

- Builtins `atomic_load`, `atomic_store`, `atomic_swap`,
  `atomic_fetch_{add,sub,and,or,xor}` and `atomic_cas` on raw pointers,
  with orderings fixed at compile time (E4050), and the safe `fence` and
  `compiler_fence`.
- `import core.sync.{atomic, atomic_bool, atomic_ptr, spin_lock, Ordering};`:
  interior-mutable types whose methods take `const Self&`; `= {}`
  initialises them, and `const` statics of them are writable.
- `panic("message")`.

### Fixed

- A panic inside a generic function from another module reported the
  instantiating module's file name with the other file's line.

### Added — stack probes and stack-size reports (Phase 7, F-804)

- `-fstack-probes`: inline probing of large frames (x86-64, AArch64).
- `--emit-stack-sizes` prints each function's frame size;
  `--max-stack=N` rejects larger frames (E7050).

### Added — `mmio<T>` and `core.arch` (Phase 7, F-607, D-069)

- `import core.mmio.{mmio};`: device registers with volatile `read()` and
  `write(v)`, the layout of their integer type.
- `core.arch`: `spin_hint`, `io_barrier`, `ticks`, and the privileged
  `halt`, interrupt control and x86-64 port I/O, on all three
  architectures.
- The built-in bound `Integer`.

### Added — freestanding targets (Phase 7, F-600, D-068)

- `--target=x86_64-unknown-none`, `aarch64-unknown-none` and
  `riscv64-unknown-none`: static, library-free code; executables are
  linked by `ld.lld`. `-T script` and `-e entry` reach the linker.

### Fixed

- `asm` constraints naming a register (`"{a0}"`, `"{x8}"`) were rewritten
  as x86 registers on AArch64 and RISC-V, and x86 flag clobbers were added
  on every target.

### Added — `@interrupt` (Phase 7, F-603)

- x86-64: `@interrupt void h(const Frame& f)` and `(const Frame& f, u64
  error)` compile to `x86_intrcc` handlers ending in `iretq`.
- RISC-V: `@interrupt`, `@interrupt(machine)`, `@interrupt(supervisor)`
  (returning with `mret`/`sret`). AArch64 rejects `@interrupt` (E7040).

### Added — `@naked` and module-level `asm` (Phase 7, F-606, D-067)

- `@naked` functions of kernel modules: the body is `asm` statements
  without operands (E6006), compiled with no prologue or epilogue.
- `asm("...");` as a declaration of a kernel module: the text is copied
  into the object's assembly.

### Added — `@section` and `@used` (Phase 7, F-608)

- `@section(".name")` places a function or static of a controlled or
  kernel module in a named section; `@used` keeps it even when nothing
  references it (it is added to `llvm.used`).

### Added — checked formatting and the first library modules (Phase 6, D-066)

- `import std.io; io.println("x = {}, y = {:x}", x, y);`: the format string
  is checked at compile time (E4110–E4112). `core.fmt.format` writes into a
  caller's buffer; `core.fmt.write` into any `Write` sink.
- `@format` marks functions whose last parameter, a `core.fmt.Args`, is
  built at each call from the format string.
- The library (`lib/core`, `lib/std`) is found without `-I` (`$NOVAC_LIB`
  overrides it).

### Added — generic impl blocks (Phase 6, D-065)

- `impl<T: B> Name<T> { ... }`: methods and associated functions of every
  instance of a generic type, instantiated on use (`c.get()`,
  `Cell::<i32>.new(5)`), and a generic `drop` that runs for each instance.
- Instances of generic functions and methods have `linkonce_odr` linkage.

### Added — interface files (Phase 6, D-064)

- `ncc --emit=nci` writes a module's interface: its declarations with the
  bodies of non-generic, non-`constexpr` functions removed. An import finds
  `a/b.nci` where `a/b.nc` is absent; a file without the interface header is
  E3035.
- Objects define and reference interface-hash symbols, so linking an object
  compiled against another version of a module's interface fails with E8010
  (a module whose object is missing is E8002, with the linker's messages).

### Fixed

- Methods of `impl I for T` could not be called from another module even
  when the interface `I` is public.

### Added — modules and imports (Phase 6, D-063)

- `import a.b;`, `import a.b as x;` and `import a.b.{f, g as h};`, with
  qualified functions, types, enumerators, constants, statics, interfaces,
  methods and generic functions and types of other modules.
- Private items and fields (E3032), name collisions (E3030), cycles
  (E3031), module files that name another module (E3033) and missing
  modules (E3034).
- `--module-path <dir>` / `-I<dir>`; linking compiles every imported
  module found as source; `ncc a.o b.o -o prog` links objects alone.

### Added — generic structs and unions (Phase 6, D-062)

- `struct Pair<A, B> { A first; B second; }` and generic unions, with
  bounded type parameters; every use names its type arguments
  (`Pair<i32, u8>`), and each list of arguments is a distinct aggregate.
- Type arguments of generic functions are inferred through instances;
  `impl` blocks and `impl I for` on a concrete instance.
- `--emit=c-header` names instances `Pair_i32_u8`; FFI-safe instances may
  cross `extern "C"`.

### Fixed

- An error in a generic function's body is reported once, not once more
  per instance.
- A type with type arguments that is not generic is E4101, and an unknown
  one E3001, instead of "generic types are not implemented" (E9001).

### Added — generic functions and interfaces (Phase 6, D-061)

- `R f<T: I + Copy>(...)`: type parameters with interface bounds, checked
  once at the definition (moves too), inferred at calls or given with
  `f::<T>(...)`, compiled once per list of type arguments.
- `interface I { R m(const Self& self, ...); }` and `impl I for T`, checked
  against the interface; the built-in `Copy` bound.
- New diagnostics E4100–E4104.

### Fixed

- `x.is_some()`, `is_none()`, `is_ok()` and `is_err()` no longer move a
  non-Copy `x`.
- The note on E5001 points at the first move, not at the use.

### Added — C headers for exports (Phase 6, D-060)

- `ncc --emit=c-header` writes a C (and C++) header declaring a module's
  exported functions and statics with every struct, union, enum and
  function pointer type they reach. Written to `-o` or standard output,
  only when the module passes every check.
- Test runner: `// C-HEADER: name.h` compiles a run test's C half against
  the generated header with `-Wall -Wextra -pedantic -Werror`.

### Added — `constexpr` functions (Phase 6, D-059)

- `constexpr R f(P...)`: evaluated at compile time wherever all arguments
  are constant (array lengths, `constexpr` values, any expression), an
  ordinary function otherwise. Scalar locals, loops, recursion; panics are
  compile errors (E4040); unsupported constructs are E4099.

### Added — `optional`, `result`, `is` and `try` (Phase 6, D-058)

- `optional<T>`, `result<T, E>` (`result<void, E>` too), `none`,
  `some(v)`, `ok(v)`, `err(e)`; `T` converts to `optional<T>`.
- `unwrap`, `unwrap_err`, `or`, `is_some`/`is_none`/`is_ok`/`is_err`.
- `x is some(v)` / `none` / `ok(v)` / `err(e)`, binding in `if` and
  `while` conditions (also across `&&`).
- `try x` returns `none` or the error early, running defers and
  destructors.
- Niche layout for optional references, slices and function pointers;
  nullable C callbacks as `optional<@callconv(c) R fn(P...)>`.

### Added — slices and `str` (Phase 6, D-057)

- `slice<T>`, `slice<const T>` and `str` (`slice<const u8>`); string
  literals have type `str`. `&a` and `&mut a` coerce from arrays, and
  `slice<T>` to `slice<const T>`.
- `s[i]` (checked), `s.len`, `s.sub(a, b)` (checked), `s.as_ptr()`;
  lifetimes as `slice<const T, 'a>` and `str<'static>`.
- The borrow checker follows slices: escapes (E5021), conflicts with the
  viewed array (E5011/E5012) and reborrows of mutable slices.

### Added — `@cfg` conditional compilation (Phase 6, D-056)

- `@cfg(cond)` keeps or removes a declaration, `impl` item, field or
  statement; conditions over `target.arch`, `target.os`,
  `target.freestanding`, `target.pointer_width`, `debug` and
  `feature("name")`, set with the new `--feature=name` option (E3045).

### Added — `defer` (Phase 6, D-034)

- `defer stmt;` runs `stmt` at every exit of the enclosing block, in
  reverse order together with destructors; E4066 for a deferred
  declaration or a `return`, `break` or `continue` leaving one.

### Added — explicit lifetimes and references in structs (Phase 5b, D-055)

- Lifetime syntax `const T&'a`, lifetime parameters on functions, structs,
  unions and `impl` blocks (`View<'a>`, `impl<'a> View<'a>`), `'static`.
- A result borrows from the parameters whose types name one of its
  lifetimes; returning anything else is E5024. Elision now also covers a
  struct parameter that holds references.
- Structs and arrays can hold references; the borrow checker follows the
  loans through aggregates, field reads and calls. Storing a borrowed
  local through a reference is E5025.
- New diagnostics E3044, E4096, E5023 (which replaces E9001 for references
  in fields, arrays and pointers), E5024, E5025.

### Added — `@overflow` and bounds-check elimination (Phase 5a-4)

- `@overflow(wrap)` on a function or module (controlled and kernel
  modules; E6001 in a safe one) makes `+ - *`, compound assignment,
  `++ --` and unary `-` wrap, also in constant folding; `@overflow(trap)`
  restores the default for one function. Division and shift checks stay.
- A codegen test shows a constant index and a loop bounded by the array
  length have no run-time bounds check at -O2.
- Fixed: `nc_session_init` left `defines`/`ndefines` unset (found by
  fuzzing). A 30-minute fuzz run then completed with no findings.

### Added — the borrow checker (D-054)

- References can be local variables and results, and can be rebound
  (`r = &y;`). `&x` with no expected type is a `const T&`.
- A non-lexical borrow checker on NIR: a borrow lasts until the last use
  of the reference holding it. Moving, writing or borrowing a borrowed
  place is E5010 / E5011 / E5012; a local or temporary that ends while a
  reference to it is still used is E5020; returning a reference to a local
  is E5021. Method receivers' exclusive borrows are two-phase.
- Lifetime elision: a returned reference borrows from the one reference
  parameter, `self` included; any other count is E5022.

### Added — ownership: moves and destructors (D-053)

- `void drop(Self& self)` in a struct's impl is its destructor (E4094 for
  other shapes), run once when the owner leaves scope (reverse order of
  declaration), before reassignment, and at the end of the statement for
  temporaries; then fields in order, array elements in index order.
  Calling it directly is E5030.
- Types with a destructor, `@nocopy` types and aggregates containing them
  move: by-value use moves, later use is E5001, moving out of a field,
  element, static or `*p` is E5002. Union fields must be Copy (E4095).
- Drop elaboration on NIR inserts runtime drop flags only where a move is
  conditional.

### Added — C string constexprs (D-052)

- `constexpr const c_char* NAME = c"...";`, and with `@config` its value
  set by `-DNAME=\"text\"` as a C build passes a string macro (C escapes
  decoded; E3043 for a value that is not a quoted string or holds a NUL).

### Added — statics imported from C (D-051)

- `extern "C" { static T name; static const T name; }` declares data C
  defines, under its C symbol or `@link_name`'s. No initialiser (E2001);
  mutable ones are accessed in `unsafe` code; the type must be one C can
  share (E7030).

### Added — build-time constants (D-050)

- `@config constexpr T NAME = default;` takes its value from
  `-DNAME=VALUE`; unknown `-D` names are ignored, as in C (E3043).

### Added — function pointers (D-049)

- Non-null function pointer types `R fn(P...)` and
  `@callconv(c) R fn(P...)`. Functions convert to them and may initialise
  statics; calls go through variables, expressions and fields
  (`s.f(x)`, `p->f(x)`); calls through C pointers are unsafe. C callbacks
  such as `qsort`'s comparator work. Nullable ones wait for `optional`
  (D-046); until then a nullable C callback is held as `c_void*`, and
  `ptr_cast` converts between it and a C function pointer (unsafe
  towards the function pointer).

### Added — kernel support for NovarisOS (D-048)

- `--target=x86_64-novaris-kernel`: objects for the NovarisOS amd64 kernel
  link (kernel code model, static relocations, no red zone, no SSE/MMX,
  `"no-builtins"`); floating point is E7010 and executables E8007.
- `asm` statements with GCC constraints and AT&T templates in
  `@mode(kernel)` modules (E6002, E6005).
- `volatile_load::<T>(p)` and `volatile_store::<T>(p, v)`.
- `@panic_handler` (E3042).
- `truncate::<T>(x)` and `bitcast::<T>(x)` for integers and floats.
- `@align(N)` on statics; `@noreturn` on functions and imports (E4061).
- `tests/novarisos/` and `make novarisos-test`: NovarisOS built with its
  serial driver, physical memory manager, kernel heap, clock, PCI, RTC,
  initrd, GDT, string, address-space, network-stack (Ethernet to TCP,
  DHCP, RTL8139), IDT, paging, ELF and PE loader, framebuffer, socket,
  pipe, process-table, window-device, Win32, PS/2 input, SMP, user
  address-space, root-filesystem, scheduler, signal, socket and
  system-call modules, and `kmain64` with its 378 bring-up checks (33 in
  all, the whole amd64 kernel's C) ported
  to NovaC passes its own amd64 boot test (all 31 checks).
  `tests/novarisos/support/nova_mem64.nc` provides the `memcpy`/`memset`
  LLVM emits, which the kernel does not define.
  docs/NOVARISOS_MIGRATION.md is the porting guide.

### Fixed

- `ptr_cast` and the other pointer builtins left a stale field in the
  syntax tree that a later pass could read.

### Added — Phase 5a-1: references, impl blocks and methods

- `impl` blocks with methods (`Self self`, `const Self& self`,
  `Self& self`) and associated functions, `Self`, method calls with
  auto-referencing (two-phase for `Self&`), `r->m()`, mangling as
  `Type.method`.
- References `T&` / `const T&` as parameters (D-047): `&x` / `&mut x`
  arguments, safe `*r` and `r->f`, conversion to raw pointers, and a
  call-site borrow check (E5011, E5012). References to mutable statics
  need `unsafe`.
- Diagnostics E4091, E4092, E4093.

### Added — Phase 4d: NovarisOS userspace target

- `--target=x86_64-novaris`: static, non-PIE executables linked with `ld`
  against LibNovaC's `crt0.o` and `libNovaC.a` (`--libnovac=` or
  `NOVAC_LIBNOVAC`; E8006 when missing).
- `make test LIBNOVAC_SRC=<checkout>` builds LibNovaC out of tree and runs
  `tests/run` and `tests/abi` for the target on the Linux host.
- `examples/phase4.nc`.

### Verified — Phase 4

- Fuzzing of commit `38e5d0d` (the complete Phase 4 front end, through NIR
  lowering and analysis): 8,822,252 inputs in 30 minutes, no crash, leak,
  timeout or sanitizer report. Each step was also fuzzed for 10 minutes
  (4a: 2,418,971 inputs; 4b: 2,754,551; 4c: 2,758,770), all clean.

### Added — Phase 4c: C interoperability

- `extern "C"` imports (blocks and single declarations) and exports,
  `@link_name`, `@export` on functions and statics, variadic calls with
  explicit promotions, `c"..."` strings, predeclared `core.ffi` types
  (D-045), and FFI-safety checks (E7030, E7033, E7034, E7035, E1033).
- C calling-convention lowering for x86-64 System V, AArch64 and RISC-V
  LP64D (`src/target/abi.c`), calibrated against Clang 18.
- `tests/abi/`: generated conformance tests calling between NovaC and
  Clang-compiled C in both directions, on all three targets.
- The test runner's `// STDOUT:` and `// C-SOURCE:` directives; the driver
  passes `-l`, `-L` and `.o`/`.a`/`.so` inputs to the linker.
- Function pointer types move to Phase 6 with `optional` (D-046).

### Fixed during Phase 4c

- The scratch slot for an aggregate passed in pieces was 16 bytes, but an
  AArch64 HFA of four doubles is 32: found by the conformance tests.

### Added — Phase 4b: raw pointers, `unsafe` and modes

- Raw pointers `T*` and `const T*`, `null`, dereference, `->`, indexing
  and arithmetic through pointers (wrapping), pointer differences,
  comparisons, and `addr`, `ptr_cast`, `ptr_cast_mut`, `ptr_from_addr`.
- `&x` / `&mut x` give raw pointers where a pointer is expected (D-044);
  pointers into `@packed` structs are rejected (E5050).
- `@mode(safe|controlled|kernel)` on the module, `unsafe { }` blocks and
  `unsafe` functions; every unsafe operation outside an unsafe context is
  E6003, unsafe code in a safe module E6001. Union reads, mutable statics
  and `uninit` work in unsafe code.
- `--max-mode=` (E6004).
- NIR: dereference projections, address-of, pointer offset and
  difference rvalues, pointer casts, `uninit` operands.

### Added — Phase 4a: aggregates, enums and `switch`

- Structs (C layout, `@packed`, `@repr(C)`, opaque `struct Name;`), unions,
  enums with an underlying integer type, fixed arrays `T[N]`, `typedef`,
  `constexpr`, `static const`, character literals, `sizeof`, `alignof`,
  `offsetof`. Module-level declarations may appear in any order; cycles
  are detected (E3005, E4080).
- Initialiser lists and struct literals with positional and designated
  members; omitted members are zero when zero is a valid value (D-043).
- `switch` with case lists, `default`, `fallthrough`, exhaustiveness for
  enums and `bool`, and the D-025 fallthrough rule (E2050, E2051).
- Run-time checks: array indices (`index out of bounds`) and integer to
  enum conversions (`value is not an enumerator of 'E'`).
- NIR places with field and element projections, aggregate values,
  `switch` terminators and statics; the LLVM layout of every aggregate is
  verified against the computed one.
- Attributes are checked: unknown ones are E3040, misapplied ones E3041.
- Diagnostics E2051, E3005, E3006, E3041, E4071, E4073 to E4075, E4080
  to E4090, E9005.
- NovaC's internal calling convention passes structs, unions and arrays
  by address and returns them through a hidden pointer; aggregate copies
  and zeroing use `memcpy`/`memset` (NOVAC_ABI.md §6).
- Implementation limits: objects of at most 2^47 bytes (E4089), and at
  most 2^22 array elements expanded by initialiser lists per module (E9005).

### Fixed during Phase 4a

- Accesses to fields inside `@packed` structs were emitted with the
  field's natural alignment. They now use alignment 1.
- A program passing a 200 KB struct by value crashed the compiler in LLVM
  instruction selection after a minute; aggregates are now passed
  indirectly (`tests/run/big_arrays.nc`).
- The fuzz build did not track header dependencies, so a stale harness
  object could be linked against changed structures.

### Added — Phase 3: native compilation

- NIR (`src/nir/`): lowering of the checked AST to a control-flow graph in
  which every run-time check is an explicit `assert`; verifier; `--emit=nir`.
- Definite-initialisation analysis on NIR (E5031), brought forward from
  Phase 5 because generated code must not read indeterminate values (D-041).
- LLVM back end (`src/codegen/`, LLVM 18 through the C API): checked
  arithmetic with the overflow intrinsics, a panic call per failing check,
  a weak hosted panic handler (D-039), a C `main` wrapper, symbol mangling
  per NOVAC_ABI.md §7, DWARF 5 line tables (`-g`), and optimisation levels
  `-O0` to `-Ofast`.
- Outputs: executables (default), `-c`, `-S`, `--emit=llvm-ir`,
  `--emit=llvm-bc`; targets `x86_64-linux-gnu`, `aarch64-linux-gnu` and
  `riscv64-linux-gnu` (`--target=`, `-mcpu=`, `-mattr=`); `--linker=`;
  `-fpanic=minimal`.
- Diagnostics E8001 to E8005.
- Tests: `tests/run/` executes programs natively at seven configurations
  and under QEMU for AArch64 and RISC-V; `tests/nir/` golden NIR;
  `tests/codegen/` LLVM IR checks.

### Verified

- Fuzzing of commit `d3a3935` through NIR lowering and analysis:
  8,029,243 inputs in 30 minutes, no crash, leak, timeout or sanitizer
  report.

### Fixed during Phase 3

- `-Ofast` used `nnan`/`ninf`, which made a NaN conversion check
  ineffective (undefined behaviour from safe code). It now uses only flags
  that cannot create poison (D-040).
- The initialisation analysis treated `while (true)` as able to exit at
  its condition; constant branches now have one successor.


### Added — Phase 2: compiler front end

- `ncc`, the compiler driver (C11, GNU Make; D-001, D-002) with `--check`,
  `--dump-tokens`, `--dump-ast`, `--emit=typed`, `-Werror` and
  `--error-limit`. Documented options of later phases are rejected with
  E9002, and the default action (code generation) with E9003.
- Lexer for the complete NovaC token set, including all literal forms,
  escapes, and C-ism diagnostics (`#include`, leading-zero octal, `.5`).
- Parser for the Phase 2 subset with error recovery; the full expression
  and type grammar is parsed, and later-phase declarations and statements
  are recognised and rejected (E9001).
- Name resolution and type checking of primitive types: untyped constants,
  exact constant folding with overflow detection, implicit widening at
  coercion sites only, checked conversions, return-path analysis.
- Diagnostics with stable codes, source excerpts, notes and help.
- Tests: C unit tests; golden and inline-expectation tests run by
  `tests/run_tests.py` with a self-test; libFuzzer harness. `make test`
  builds with ASan and UBSan; `make test-all` uses GCC and Clang.
- `tools/check_docs.py` now also checks that the keywords in
  `src/lex/token.h` and every diagnostic code used in `src/` and `tests/`
  are defined in the specification.

### Verified

- Fuzzing (`make fuzz-run FUZZ_SECONDS=1800`) of commit `1ab9c6c`:
  9,732,975 inputs in 30 minutes, no crash, leak, timeout or sanitizer
  report.

### Fixed during Phase 2 review

- A very long operator chain (`a + a + ...`, 200,000 terms) built a
  left-deep syntax tree that overflowed the stack in later stages, although
  every syntactic nesting limit was respected. The depth limit (E9004, now
  1000 levels) counts operator, postfix and type-suffix chains;
  `tests/regress/long_operator_chain.nc`, `long_postfix_chain.nc`.

### Changed — specification, while implementing Phase 2

- D-037: implicit conversions apply only at coercion sites, never between
  the operands of a binary operator (resolves a Phase 1 contradiction).
- D-038: a variable used in its own initialiser is an error (E3003).
- NOVAC_GRAMMAR.md: `>>`/`>>=` are lexed as joint `>` tokens; struct
  literal lookahead; new lexical codes E1002, E1003, E1024, E1025, E1031,
  E1032, E2060, E9004.
- NOVAC_TYPE_SYSTEM.md: `%` is integer-only; `&`/`|`/`^` apply to `bool`;
  width rules for untyped constants; new codes E4005–E4009, E4011, E4013,
  E4062, E4064, E4065, W4001, W4002.
- NOVAC_COMPILER_ARCHITECTURE.md: `session/` module, stage gating, test
  and fuzzing layout, codes E0005 and E9003.

### Added — Phases 0 and 1

- Phase 0 report on NovarisOS and LibNovaC integration
  (`docs/NOVARISOS_INTEGRATION.md`).
- Phase 1 specification: `NOVAC_SPEC.md`, `NOVAC_GRAMMAR.md`,
  `NOVAC_TYPE_SYSTEM.md`, `NOVAC_MEMORY_MODEL.md`, `NOVAC_ABI.md`,
  `NOVAC_COMPILER_ARCHITECTURE.md`, `NOVAC_ROADMAP.md`,
  `NOVAC_DECISIONS.md` (36 decision records, 11 open questions), and
  `FEATURE_STATUS.md`.
- `tools/check_docs.py` and `make check-docs`: documentation consistency
  checks.
- `README.md`, `CONTRIBUTING.md`, `.gitignore`, `Makefile`.

### Changed

- Renamed `Liscense.md` to `LICENSE` (content unchanged).
