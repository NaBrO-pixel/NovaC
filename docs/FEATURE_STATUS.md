# NovaC Feature Status

This is the **single source of truth** for what NovaC can do (D-036). If a
feature is not listed as **Implemented** here, it does not work, whatever
other documents describe.

Status vocabulary (checked by `tools/check_docs.py`):

| Status | Meaning |
| --- | --- |
| Implemented | works, and has tests in this repository (the Reference column names them) |
| Planned | specified; scheduled for the named phase; no code exists |
| Open | design not decided (see the question in NOVAC_DECISIONS.md) |
| Unsupported | deliberately not part of NovaC, or out of scope for version 1 |

Last updated: Phase 5 (step 5a-1).

## Implemented

| ID | Feature | Status | Phase | Reference |
| --- | --- | --- | --- | --- |
| F-001 | Phase 1 specification documents | Implemented | 1 | `docs/` |
| F-002 | Documentation consistency checker (also checks the implementation's keywords and diagnostic codes against the docs) | Implemented | 1 | `tools/check_docs.py`, `make check-docs` |
| F-100 | `ncc` driver: `--check`, `--dump-tokens`, `--dump-ast`, `--emit=typed`, `-Werror`, `--error-limit`, `--max-mode=` (Phase 4b), `-l`/`-L` and object or library inputs passed to the linker (Phase 4c), linking objects alone and `--module-path`/`-I` (Phase 6); later-phase options rejected (E9002) | Implemented | 2 | `tests/driver/`, `DRIVER_CASES` in `tests/run_tests.py` |
| F-101 | Diagnostics engine with codes, source excerpts, notes, help, error limit | Implemented | 2 | `tests/unit/test_diag.c`, every test in `tests/diag/` |
| F-102 | Lexer for the complete token set, `--dump-tokens` | Implemented | 2 | `tests/lex/`, `tests/diag/lex_*.nc`, `tests/unit/test_lexer.c` |
| F-103 | Parser and AST for the [P2] subset with error recovery, `--dump-ast`; the full expression and type grammar is parsed; later-phase declarations and statements are recognised and rejected (E9001) | Implemented | 2 | `tests/parse/`, `tests/diag/parse_*.nc` |
| F-104 | Name resolution within one module (functions in any order, block scopes, shadowing, self-initialiser check) | Implemented | 2 | `tests/sema/scopes_calls.nc`, `tests/diag/sema_undeclared.nc`, `sema_redefinition.nc`, `sema_self_init.nc` |
| F-105 | Type checking of primitive types: untyped constants, operators, implicit widening at coercion sites, checked conversions `T(x)`, constant folding with overflow detection, return-path analysis | Implemented | 2 | `tests/sema/`, `tests/diag/sema_*.nc`, `tests/unit/test_consteval.c` |
| F-106 | Test runner: golden files, inline diagnostic expectations, driver cases, runner self-test | Implemented | 2 | `tests/run_tests.py`, `tests/selftest/` |
| F-107 | libFuzzer harness for the front end (through NIR lowering and analysis since Phase 3) | Implemented | 2 | `tests/fuzz/`, `make fuzz-run` |
| F-200 | NIR: lowering with explicit check asserts, verifier, `--emit=nir` | Implemented | 3 | `src/nir/`, `tests/nir/` |
| F-201 | LLVM IR generation; object, assembly, bitcode and LLVM IR output | Implemented | 3 | `src/codegen/`, `tests/codegen/`, driver cases |
| F-202 | Checked integer arithmetic, division, shifts and conversions (panics) | Implemented | 3 | `tests/run/panic_*.nc` (one per check) |
| F-203 | Optimisation levels `-O0`…`-Ofast` (`-Ofast` without `nnan`/`ninf`, D-040) | Implemented | 3 | every `tests/run/` test runs at each level |
| F-204 | Hosted executables on x86_64-linux-gnu (linked by `cc`, D-042) | Implemented | 3 | `tests/run/` |
| F-205 | Cross-compilation for AArch64 and RISC-V 64 (objects and executables) | Implemented | 3 | `tests/run/` under QEMU, `tests/codegen/target_*.nc` |
| F-206 | DWARF 5 line tables (`-g`) | Implemented | 3 | `tests/codegen/debug_info.nc`, `-O2 -g` run configuration |
| F-207 | Hosted default panic handler (weak, `dprintf` + `abort`), `-fpanic=minimal` | Implemented | 3 | `tests/run/panic_*.nc`, `tests/codegen/linkage_mangling.nc` |
| F-208 | Definite initialisation of local variables (E5031; moved from F-402, D-041) | Implemented | 3 | `tests/diag/init_uninitialised.nc`, `tests/diag/init_partial.nc` |
| F-300 | Structs (C layout, `@packed`, `@repr(C)`, opaque declarations), unions (initialise and write; reads need `unsafe`, F-302), enums with underlying types and checked conversions, arrays with bounds-checked indexing, `typedef`, `constexpr`, immutable `static const`, initialiser lists and struct literals with zero fill (D-043), `sizeof`/`alignof`/`offsetof`, character literals, `switch` with case lists, `fallthrough` and exhaustiveness (D-025) | Implemented | 4 | `tests/run/{structs,arrays,enums_switch,statics,layout,big_arrays,aggregate_arg_loop}.nc`, `tests/run/panic_{index,index_write,enum_convert,enum_range}.nc`, `tests/diag/sema_{struct,enum,array,init,switch,static,attrs,limits}.nc`, `tests/parse/aggregates.nc`, `tests/sema/aggregates.nc`, `tests/nir/places.nc`, `tests/codegen/aggregates.nc` |

| F-301 | Raw pointers `T*` / `const T*`, `null`, `&x` / `&mut x` where a pointer is expected (D-044), dereference, `->`, indexing and arithmetic through pointers, comparisons, `addr`, `ptr_cast`, `ptr_cast_mut`, `ptr_from_addr` | Implemented | 4 | `tests/run/pointers.nc`, `tests/diag/pointers.nc`, `tests/diag/init_pointer.nc`, `tests/parse/pointers.nc`, `tests/nir/pointers.nc`, `tests/codegen/pointers.nc` |
| F-302 | `@mode(...)` (safe, controlled, kernel), `unsafe` blocks and functions, E6001/E6003 for every unsafe operation of NOVAC_MEMORY_MODEL.md §6.1 implemented so far (pointer access and arithmetic, unsafe calls, union reads, mutable statics, `uninit`, `ptr_cast_mut`, `ptr_from_addr`), `--max-mode=` (E6004). E6002 for `asm` outside a kernel-mode module. Planned: W6010 | Implemented | 4 | `tests/run/unsafe_features.nc`, `tests/diag/unsafe_ops.nc`, `tests/diag/unsafe_safe_module.nc`, `--max-mode` cases in `tests/run_tests.py` |
| F-303 | `extern "C"` imports (blocks and single declarations, variadic calls with explicit promotions) and exports, `@link_name`, `@export` on functions and statics, `c"..."` strings, predeclared `core.ffi` types (D-045), FFI-safety checks (E7030, E7033-E7035) | Implemented | 4 | `tests/run/libc.nc`, `tests/run/c_callbacks.nc`, `tests/diag/ffi.nc`, `tests/diag/parse_extern_block.nc`, `tests/diag/lex_cstring_nul.nc`, `tests/parse/extern.nc`, `tests/nir/extern.nc` |
| F-304 | C ABI lowering for x86-64 System V, AArch64 AAPCS64 and RISC-V LP64D: extension attributes, eightbyte classification, HFAs, FP-pair flattening, byval and sret, register exhaustion | Implemented | 4 | `src/target/abi.c`, `tests/codegen/c_abi_{x86_64,aarch64,riscv64}.nc` |
| F-305 | ABI conformance tests against Clang, both directions, on all three Linux targets | Implemented | 4 | `tests/abi/` (generated by `tests/abi/gen.py`) |
| F-306 | `x86_64-novaris` target: static non-PIE executables linked with `ld` against LibNovaC (`--libnovac=`, `NOVAC_LIBNOVAC`, E8006). Verified on the Linux host; not yet run inside NovarisOS | Implemented | 4 | `tests/run/` and `tests/abi/` with `NOVAC_LIBNOVAC` (`make test LIBNOVAC_SRC=...`), the E8006 driver case |
| F-307 | Non-null function pointer types `R fn(P...)` and `@callconv(c) R fn(P...)` (D-049): functions as values and in static initialisers, calls through variables, expressions and fields (`s.f(x)`, `p->f(x)`), C callbacks; calls through C pointers are unsafe | Implemented | 5 | `tests/run/fn_pointers.nc`, `tests/diag/fn_pointers.nc`, `tests/parse/fn_types.nc`, `tests/codegen/fn_pointers.nc` |
| F-308 | `@config constexpr` values set with `-DNAME=VALUE` (D-050, E3043) | Implemented | 5 | `tests/run/config_defines.nc`, `tests/diag/config.nc` |
| F-310 | C string constexprs, `constexpr const c_char* N = c"...";`, and `@config` C strings set with `-DNAME=\"text\"` (D-052, E3043, E4082). Other pointer and aggregate constexprs remain Phase 6 (E9001) | Implemented | 5 | `tests/run/config_strings.nc`, `tests/diag/config.nc` |
| F-309 | Statics imported from C: `static` declarations in `extern "C" { }` blocks, with `@link_name` (D-051, E2001, E7030) | Implemented | 5 | `tests/run/c_statics.nc`, `tests/diag/extern_static.nc`, `tests/diag/parse_extern_block.nc`, `tests/codegen/extern_static.nc` |
| F-601 | `x86_64-novaris-kernel` target (D-048): kernel code model, static relocations, no red zone, no SSE/MMX, `"no-builtins"`, floating point rejected (E7010), objects only (E8007), `__nova_panic` left to the kernel | Implemented | 5 (D-048) | `tests/codegen/kernel_target.nc`, `tests/diag/kernel_float.nc`, the E8007 driver case, `tests/novarisos/` (D-048) |
| F-602 | `asm` statements (D-028): GCC constraints, AT&T templates, named operands, `volatile`, clobbers; kernel-mode modules only (E6002), unsafe (E6003), checked operands (E6005) | Implemented | 5 (D-048) | `tests/parse/asm.nc`, `tests/diag/kernel_asm.nc`, `tests/diag/asm_not_kernel.nc`, `tests/codegen/kernel_target.nc`, `tests/novarisos/` |
| F-604 | `volatile_load::<T>(p)`, `volatile_store::<T>(p, v)` on scalars, unsafe (D-027) | Implemented | 5 (D-048) | `tests/run/volatile_access.nc`, `tests/diag/volatile.nc`, `tests/codegen/kernel_target.nc` |
| F-605 | `@panic_handler` (NOVAC_ABI.md §9.1, E3042) | Implemented | 5 (D-048) | `tests/run/panic_handler.nc`, `tests/codegen/panic_handler.nc`, `tests/diag/panic_handler{,_sig}.nc` |
| F-609 | `truncate::<T>(x)` and `bitcast::<T>(x)` between integers and floats (NOVAC_TYPE_SYSTEM.md §5.3); `bitcast` of arrays and structs is planned | Implemented | 5 (D-048) | `tests/run/bits_conversions.nc`, `tests/diag/bits_conversions.nc` |
| F-610 | `@align(N)` on statics (on structs and fields: planned), `@noreturn` on functions and imports (E4061) | Implemented | 5 (D-048) | `tests/codegen/align.nc`, `tests/diag/align.nc`, `tests/run/noreturn.nc`, `tests/codegen/noreturn.nc`, `tests/diag/noreturn.nc` |
| F-611 | NovarisOS migration harness: kernel modules ported to NovaC are built into NovarisOS, which must pass its own amd64 boot test (`make novarisos-test`) | Implemented | 5 (D-048) | `tests/novarisos/`, docs/NOVARISOS_MIGRATION.md |
| F-406 | `impl` blocks, methods with `Self` / `const Self&` / `Self&` receivers and auto-referencing, associated functions, `Self` (destructors: F-401) | Implemented | 5 | `tests/run/methods.nc`, `tests/diag/methods.nc`, `tests/parse/impl.nc`, `tests/nir/methods.nc`, `tests/codegen/methods.nc` |
| F-805 | `i128` and `u128`: literals and constants to 2¹²⁸−1, checked arithmetic without `__muloti4`, formatting, `__int128` at the C ABI on all three targets (D-076) | Implemented | 8 | `tests/run/int128.nc`, `tests/run/c_int128.nc`, `tests/run/panic_mul_i128.nc`, `tests/run/panic_conv_u128.nc`, `tests/diag/int128.nc`, `tests/diag/int128_literal.nc`, `tests/codegen/int128.nc`, `tests/unit/test_consteval.c` |
| F-704 | Benchmark suite: six paired NovaC/C workloads built by ncc, clang and gcc; time, stripped size, peak RSS, compile time, ncc/clang ratio (D-075) | Implemented | 8 | `bench/run.py --smoke` in the driver cases of `tests/run_tests.py`; `bench/RESULTS.md` |
| F-409 | References `T&` / `const T&` as parameters, `&x` / `&mut x` arguments, `*r`, `r->f`, reference-to-pointer conversion, and the call-site borrow check (E5011, E5012) of D-047; general references follow with F-400 | Implemented | 5 | `tests/run/methods.nc`, `tests/diag/borrow_call.nc` |
| F-400 | References as locals and results, rebinding, and the non-lexical borrow checker on NIR: loans, reborrows, two-phase receiver borrows, moves and writes while borrowed (E5010, E5011, E5012), locals and temporaries outliving their storage (E5020), returned references to locals (E5021); D-054. Slices: Phase 6 | Implemented | 5 | `tests/run/borrows.nc`, `tests/diag/borrows.nc`, `tests/diag/borrows_flow.nc` |
| F-403 | Lifetime elision: a returned reference borrows from the one reference parameter (E5022 otherwise) | Implemented | 5 | `tests/diag/borrow_elision.nc` |
| F-404 | Explicit lifetimes `T&'a` on functions, structs and `impl` blocks; references in structs and arrays; results borrowing from the parameters their lifetimes name (D-055; E3044, E4096, E5023, E5024, E5025). Reference statics are not supported | Implemented | 5 | `tests/run/lifetimes.nc`, `tests/diag/lifetimes.nc`, `tests/diag/lifetimes_flow.nc` |
| F-401 | Ownership, moves (E5001, E5002), destructors (E4094, E5030), drop flags, temporaries, `@nocopy`, Copy-only union fields (E4095); D-053. `core.mem.drop` / `replace` / `swap`: F-507 | Implemented | 5 | `tests/run/drops.nc`, `tests/diag/drops.nc`, `tests/diag/moves.nc` |
| F-402 | Initialisation of moved-from places (locals: F-208): a moved local is uninitialised until assigned | Implemented | 5 | `tests/diag/moves.nc` |
| F-405 | Bounds checks on array indexing, with elimination: a constant index is checked at compile time (E5040), a loop bounded by the length loses its run-time check at -O2. Slices: Phase 6 | Implemented | 5 | `tests/run/panic_index.nc`, `tests/run/panic_index_write.nc`, `tests/codegen/bounds_elim.nc` |
| F-502 | `optional<T>`, `result<T, E>`, `is` patterns with bindings, `try`, `unwrap`/`or`; nullable C callbacks `optional<@callconv(c) R fn(P...)>`; payloads with destructors (D-058, D-086; E4067, E4068, E4097, E4098, E5001, E5002) | Implemented | 6 | `tests/run/optional_result.nc`, `tests/run/optional_drops.nc`, `tests/diag/optional_drops.nc`, `tests/run/try_drops.nc`, `tests/run/optional_callback.nc`, `tests/diag/optional_result.nc`, `tests/diag/optional_borrow.nc` |
| F-504 | `constexpr` functions: scalar locals, loops, recursion, evaluated wherever the arguments are constant (D-059; E4040, E4099). Arrays, structs and `switch` inside them: planned | Implemented | 6 | `tests/run/constexpr_fns.nc`, `tests/diag/constexpr_fns.nc` |
| F-503 | Slices and `str`: checked indexing, `len`, `sub`, `as_ptr`, string literals, borrow-checked (D-057) | Implemented | 6 | `tests/run/slices.nc`, `tests/diag/slices.nc`, `tests/diag/slices_borrow.nc` |
| F-506 | `defer`: run at every exit of the block, last first, with destructors (D-034, E4066) | Implemented | 6 | `tests/run/defer.nc`, `tests/diag/defer.nc` |
| F-505 | `@cfg(cond)` on declarations, `impl` items, fields and statements; `--feature=name` (D-056, E3045) | Implemented | 6 | `tests/run/cfg.nc`, `tests/diag/cfg.nc` |
| F-802 | C header generation for exports (`--emit=c-header`, D-060) | Implemented | 6 | `tests/run/c_header.{nc,c}` (`// C-HEADER:`), `DRIVER_CASES` |
| F-501 | Generic functions (type parameters with interface bounds, inference, `f::<T>`, monomorphised instances) and interfaces (`interface`, `impl I for T`, `Copy` bound), checked at the definition (D-061; E4100–E4104) | Implemented | 6 | `tests/run/generics.nc`, `tests/diag/generics.nc`, `tests/diag/generics_moves.nc` |
| F-509 | Generic structs and unions: type parameters with bounds, instances as distinct aggregates, inference through instances, instances in C headers (D-062; E4100, E4101, E4104) | Implemented | 6 | `tests/run/generic_structs.nc`, `tests/diag/generic_structs.nc` |
| F-500 | Modules and imports from source (D-019, D-063): `import a.b;`, `as`, `.{x, y as z}`, qualified types, values, enumerators, interfaces and generics of other modules, private items and fields (E3030–E3034), `--module-path`/`-I`, compiling imported modules into an executable, separate compilation with `-c` and linking objects | Implemented | 6 | `tests/run/modules.nc`, `tests/diag/modules.nc`, `tests/diag/modules_use.nc`, `tests/diag/parse_imports.nc`, `tests/parse/imports.nc`, module cases in `tests/run_tests.py` |
| F-517 | Methods with type parameters of their own, on concrete and generic impls: inferred or `x.m::<U>(...)`, bounds checked per call, associated functions, across modules (D-080; E4100, E4101) | Implemented | 6 | `tests/run/generic_methods.nc`, `tests/diag/generic_methods.nc` |
| F-518 | Generic impl targets as patterns (`Name<B, A>`, `Name<T, i32>`, `Box<Box<T>>`) and generic `impl<T: B> I for Name<T>` blocks, checked per instance (D-081; E4084, E4094, E4100, E4104) | Implemented | 6 | `tests/run/generic_iface_impls.nc`, `tests/run/impl_patterns.nc`, `tests/diag/generic_iface_impls.nc`, `tests/diag/impl_patterns.nc` |
| F-519 | Type arguments holding references (`id(&x)`, `Pair<const i32&, u8>`, `id::<i32&>(&mut w)`), borrow-checked per instance; the built-in `Owned` bound, required by `std.thread.spawn` (D-082; E4100, E4104, E5012, E5021) | Implemented | 6 | `tests/run/generic_ref_targs.nc`, `tests/diag/generic_ref_targs.nc`, `tests/diag/owned_bound.nc` |
| F-520 | Constant generic parameters (`constexpr usize N`) on functions, methods, generic types and impls; arguments as literals, `(expr)`, bools or constants, inferred from array lengths; `T[N]` in definitions (D-083; E4083, E4089, E4101, E4104). Planned: lengths computed from N, list initialisers of `T[N]` | Implemented | 6 | `tests/run/const_generics.nc`, `tests/diag/const_generics.nc` |
| F-521 | Operator interfaces in `core.ops` (`Eq`, `Ord`, `Add`, `Sub`, `Mul`, `Div`, `Rem`, `Neg`) on structs, unions, enums and bounded type parameters; numeric types satisfy them natively; operators and compound assignment on `T: Integer` (D-084; E4011, E4041, E4104). Planned: compound assignment and mixed operands through `core.ops` | Implemented | 6 | `tests/run/operators.nc`, `tests/diag/operators.nc`, `tests/diag/operators_borrow.nc`, `tests/diag/operators_moves.nc` |
| F-515 | Width, fill and alignment in format strings (`{:>8}`, `{:*^9}`, `{:08x}`, `{:<5}`); user types formatted through `core.fmt.Display` (structs, unions, enums, generic impls, bounded type parameters, across modules), by shared borrow (D-085; E4102, E4110, E4112, E5001, E5012). F-522: done | Implemented | 6 | `tests/run/fmt_user.nc`, `tests/diag/format.nc`, `tests/diag/fmt_display.nc`, `tests/diag/fmt_display_borrow.nc`, `tests/diag/fmt_display_move.nc` |
| F-507 | Library modules beyond `core.fmt`/`std.io` (D-021, D-087): `core.mem` (`swap`, `replace`, `drop`, byte `copy`/`fill`/`equal`, `align_up`), `core.num` (`min`/`max`/`clamp`, `abs`/`gcd`/`pow`, integer parsing), `alloc` (the `Allocator` interface, `Bump`, `Vec<T, A>`, `Box<T, A>`, freestanding), `std.heap`, `std.process`, `std.time` (E4100, E5001, E5011, E5012, E6003). F-523: done | Implemented | 6 | `tests/run/core_mem_num.nc`, `tests/run/alloc_vec.nc`, `tests/run/std_process.nc`, `tests/diag/alloc_lib.nc`, `tests/diag/alloc_borrow.nc`, `tests/diag/alloc_moves.nc` |
| F-312 | `R unsafe fn(P...)`, methods as values (`Type.method`), variadic C function pointer types, references in function types (D-088; E4001, E4104, E5030, E6003, E7033, E7035). Comparison of function pointers stays planned | Implemented | 6 | NOVAC_TYPE_SYSTEM.md §3.5, D-088; tests/run/fn_pointer_kinds.nc, tests/diag/fn_pointer_kinds.nc, tests/diag/fn_pointer_borrow.nc, tests/diag/fn_pointers.nc |
| F-522 | Formatting without a `Display` impl (D-089): enums by name, optionals and results, raw pointers, references; float precision (`{:.3}`); width and precision from an argument (`{:*}`, `{:.*}`); the built-in `Format` bound; `x.as_ref()` on optionals and results (E4100, E4104, E4110, E4111, E4112, E5011, E5020, E5021) | Implemented | 6 | `tests/run/fmt_more.nc`, `tests/diag/fmt_more.nc`, `tests/diag/fmt_more_borrow.nc`, `tests/diag/format.nc` |
| F-523 | Library remainder (D-090): `core.ffi` as a module (`ffi.c_int`, C string conversions), `core.hash`, `str` `==`/`<` by contents, `slice_from_raw` and `Vec.as_slice`/`as_mut_slice`, `alloc.string.String`, `alloc.map.Map`, `std.sys`, `std.env` (program arguments), `std.fs`; generic `@format` functions (`fmt.write_to`); interface impls for built-in types in the interface's module (E4001, E4002, E4093, E4100, E5011, E5012, E6003). Planned: F-524 | Implemented | 6 | `tests/run/alloc_string_map.nc`, `tests/run/std_fs_env.nc`, `tests/diag/alloc_more.nc`, `tests/diag/alloc_more_borrow.nc` |
| F-516 | Lifetime parameters on generic types: `struct G<'a, T>`, `impl<'a, T> G<'a, T>`, generic functions with lifetime and type parameters, elision outside fields, borrow checking through instances (D-077; E3044, E4096, E4101, E5023) | Implemented | 6 | `tests/run/generic_lifetimes.nc`, `tests/diag/generic_lifetimes.nc`, `tests/diag/generic_lifetimes_flow.nc` |
| F-512 | `public import` re-exports of items and modules, chained, in `.nci` interfaces and in the interface hashes objects record (D-079; E3030, E3032, E8010) | Implemented | 6 | `tests/run/reexports.nc`, `tests/diag/reexports.nc`, `tests/diag/reexports_use.nc`, `tests/diag/reexports_bad.nc`, `tests/driver/reexport_main.nc` |
| F-513 | `.nci` interface files (D-064): `--emit=nci`, importing a module from its interface alone (E3035), the interface hash symbols and E8010 at link, interface methods visible with their public interface | Implemented | 6 | `tests/driver/nci_main.nc` and the interface cases in `tests/run_tests.py`, `tests/diag/modules_use.nc`, `tests/run/modules.nc` |
| F-514 | Generic impl blocks (D-065): `impl<T: B> Name<T>` methods instantiated per instance, `Name::<T>.f()`, generic destructors, `linkonce_odr` instances | Implemented | 6 | `tests/run/generic_impls.nc`, `tests/diag/generic_impls.nc`, `tests/run/modules.nc` |
| F-508 | Compile-time-checked formatting (D-066): `@format` functions, `{}`/`{:x}`/`{:X}`/`{:b}` (E4110–E4112); the first library modules `core.fmt` (`write`, `format` into buffers, `formatted_len`) and `std.io` (`print`, `println`, `eprintln`), found without `-I` | Implemented | 6 | `tests/run/format.nc`, `tests/diag/format.nc`, `examples/hello.nc` |
| F-608 | `@section(".s")` on functions and statics (controlled or kernel modules), `@used` (kept through `llvm.used`); E3041 for misuse, E6001 in a safe module | Implemented | 7 | `tests/codegen/section_used.nc`, `tests/diag/section_used.nc`, `tests/diag/section_args.nc` |
| F-606 | `@naked` functions (bodies of operand-free `asm`, E6006) and module-level `asm("...");` in kernel modules (D-067) | Implemented | 7 | `tests/run/naked_asm.nc`, `tests/codegen/naked_asm.nc`, `tests/diag/naked_asm.nc`, `tests/diag/naked_not_kernel.nc`, `tests/diag/module_asm_syntax.nc` |
| F-603 | `@interrupt`: `x86_intrcc` handlers with the frame byval and an optional error code on x86-64, `@interrupt(machine)` and `@interrupt(supervisor)` on RISC-V, E7040 on AArch64; signatures checked (E7041), direct calls rejected (E7042). Restricting handlers to `Sync` statics waits for `Sync` (F-701) | Implemented | 7 | `tests/codegen/interrupt_x86.nc`, `tests/codegen/interrupt_riscv.nc`, `tests/diag/interrupt_x86.nc`, `tests/diag/interrupt_riscv.nc`, `tests/diag/interrupt_aarch64.nc`, `tests/diag/interrupt_not_kernel.nc` |
| F-600 | Freestanding targets `x86_64-unknown-none`, `aarch64-unknown-none`, `riscv64-unknown-none` (D-068): static non-PIC code, no default panic handler or `main`, executables linked by `ld.lld` with `-T`/`-e`; explicit-register asm constraints on every target | Implemented | 7 | `tests/freestanding/bare.nc` (run on all three via `tests/run_tests.py` driver cases), `tests/codegen/freestanding_x86.nc`, `tests/codegen/asm_regs_riscv.nc`, `tests/diag/freestanding_float.nc` |
| F-607 | `mmio<T>` in `core.mmio` (volatile `read`/`write`, layout of `T`) over the built-in `Integer` bound; `core.arch`: `spin_hint`, `io_barrier`, `ticks`, `halt`, `irq_save`/`irq_restore`/`irq_enable`/`irq_disable`, x86-64 port I/O, for all three architectures (D-069) | Implemented | 7 | `tests/run/mmio_arch.nc` (run on all three), `tests/diag/mmio_integer.nc`, `tests/driver/arch_all.nc` with `lib/core/arch.nc` assembled for every target |
| F-804 | `-fstack-probes` (x86-64, AArch64; E7051 on RISC-V), `--emit-stack-sizes` (each function's frame from LLVM), `--max-stack=N` (E7050) | Implemented | 7 | `tests/driver/stack_sizes.nc` with driver cases in `tests/run_tests.py`, `tests/codegen/stack_probes.nc` |
| F-807 | `-funwind-tables` / `-fno-unwind-tables` (default off): LLVM `uwtable(async)` on every function, so `.eh_frame` describes NovaC frames for other code's unwinders; NovaC itself still never unwinds (D-015, D-098) | Implemented | 7 | `tests/codegen/unwind_tables.nc`, `tests/codegen/unwind_tables_off.nc` |
| F-410 | `@overflow(wrap)` and `@overflow(trap)` on a function or module of a controlled or kernel module: `+ - *`, compound assignment, `++ --` and unary `-` wrap, also in constant folding; division and shift checks remain (D-016, E6001 in a safe module) | Implemented | 5 | `tests/run/overflow_wrap.nc`, `tests/run/panic_overflow_trap.nc`, `tests/run/panic_overflow_wrap_div.nc`, `tests/diag/overflow_attr.nc` |
| F-700 | Atomic builtins with compile-time orderings (E4050) and fences; `core.sync`: `Ordering`, `atomic<T>`, `atomic_bool`, `atomic_ptr<T>`, `spin_lock` (interior-mutable, D-070), `spin_mutex<T>` with a guard (D-078); `panic("msg")`. Planned: non-zero constant initial values | Implemented | 8 | `tests/run/atomics.nc`, `tests/run/sync_threads.nc`, `tests/run/panic_explicit.nc`, `tests/codegen/atomics.nc`, `tests/codegen/sync_fold.nc`, `tests/codegen/sync_static.nc`, `tests/diag/atomics.nc`, `tests/diag/sync_types.nc`, `tests/run/spin_mutex.nc`, `tests/codegen/spin_mutex_kernel.nc`, `tests/diag/spin_mutex.nc` |
| F-701 | Built-in `Send` and `Sync` bounds inferred structurally; `@unsafe_impl(Send, Sync)`; E4100/E4104/E6001. Planned: `Sync` required of statics and interrupt-handler state | Implemented | 8 | `tests/diag/send_sync.nc`, `tests/diag/unsafe_impl_safe.nc`, `tests/unit/test_types.c` |
| F-702 | `std.thread` (`spawn` with a `Send + Owned` argument, `join`, `yield_now`, `sleep_ms`) and `std.sync` (`raw_mutex`, `condvar` on futexes; `mutex<T>` owning its data behind a guard, D-078) on Linux; `ptr_read`/`ptr_write`; `f::<T>` as a function value (D-072). Planned: `try_lock` with a guard, `rwlock`, `once`, fallible spawn, NovarisOS | Implemented | 8 | `tests/run/threads.nc`, `tests/run/mutex_data.nc`, `tests/diag/mutex_data.nc`, `tests/diag/mutex_data_flow.nc`, `tests/diag/mutex_data_moves.nc`, `tests/run/ptr_read_write.nc`, `tests/diag/threads.nc`, `tests/diag/thread_join_twice.nc` |
| F-703 | `-flto` (full LTO of a program's NovaC code inside ncc, NovaC symbols internalised), `-fprofile-generate` and `-fprofile-use=<file>` with LLVM's IR instrumentation (D-073). Planned: `-flto=thin`, cross-language LTO, sampling PGO | Implemented | 8 | driver cases in `tests/run_tests.py` (`tests/driver/lto_main.nc`, `tests/driver/pgo.nc`), every run test also built with `-O2 -flto` |
| F-705 | `noalias`, `nonnull`, `align`, `dereferenceable` on `T&` parameters, plus `readonly` on `const T&` unless interior-mutable (D-074). Planned: scoped alias metadata inside function bodies | Implemented | 8 | `tests/codegen/noalias.nc`, `tests/codegen/noalias_O0.nc`, `tests/codegen/methods.nc` |
Programs in the Phase 2 language subset, plus the aggregate types, enums
and `switch` of F-300, the pointers and unsafe code of F-301 and F-302,
calls to and from C (F-303 to F-305), and static NovarisOS executables
against LibNovaC (F-306), compile to native executables for x86-64, AArch64
and RISC-V 64 Linux.

Known limitations (each is a later phase's feature, not a defect):

- `public import` re-exports (F-512) and `linkonce_odr` instances (F-514) were planned here; both are now implemented.
- Pointers made with `&x` carry no lifetime (D-044). References cannot be
  stored in fields, arrays or pointers until explicit lifetimes (Phase 5b).
- Generic structs, `static` locals, constexprs of aggregate type, and
  every construct of a later phase are rejected with E9001 naming the
  phase.
- No C interoperability yet (Phase 4): programs cannot call C functions
  or print; they communicate only through their exit status and panics.

## Planned

| ID | Feature | Status | Phase | Reference |
| --- | --- | --- | --- | --- |
| F-510 | Interface objects (dynamic dispatch; Q-09) (lifetime parameters on generic types: F-516) | Planned | 6 | NOVAC_TYPE_SYSTEM.md §7 |
| F-524 | `std.sys` over libNova-Sys instead of the C library (waits for libNova-Sys, Q-02); `std.io`, `std.thread` and `std.sync` still bind the C library directly | Planned | 6 | D-021, D-090 |

| F-800 | JSON diagnostics | Planned | 9 | NOVAC_COMPILER_ARCHITECTURE.md §6 |
| F-801 | Reproducible builds | Planned | 9 | NOVAC_ROADMAP.md Phase 9 |
| F-803 | C header binding generator (separate tool, libclang) | Planned | 9 | D-004 |
| F-806 | `f16` and `f128` (soft-float routines, exact constant evaluation, per-target `long double` mapping; D-076) | Planned | 9 | NOVAC_TYPE_SYSTEM.md §2.1 |

## Open

| ID | Feature | Status | Phase | Reference |
| --- | --- | --- | --- | --- |
| F-900 | Closures / lambdas | Open | 6 | Q-05 |
| F-901 | General tagged unions and pattern matching | Open | 6 | Q-06 |
| F-902 | Interface objects / dynamic dispatch | Open | 6 | Q-09 |
| F-903 | Package manifest and dependency management | Open | 6 | Q-08 |
| F-904 | Language-level async | Open | 8 | D-029, Q-10 |
| F-905 | Runtime/library licensing for compiled programs | Open | 3 | Q-01 |

## Unsupported

| ID | Feature | Status | Phase | Reference |
| --- | --- | --- | --- | --- |
| F-950 | C source compatibility (compiling C code) | Unsupported | — | NOVAC_ABI.md §1 |
| F-951 | C preprocessor, `#include`, macros | Unsupported | — | D-004 |
| F-952 | Garbage collection | Unsupported | — | NOVAC_MEMORY_MODEL.md §1 |
| F-953 | Exceptions and stack unwinding | Unsupported | — | D-015 |
| F-954 | 32-bit targets, big-endian targets | Unsupported | — | D-023 |
| F-955 | PE/COFF and Mach-O output | Unsupported | — | D-023 |
| F-956 | NovarisOS on AArch64 / RISC-V (no such OS port exists) | Unsupported | — | D-023 |
| F-957 | Implicit integer promotions, undefined overflow | Unsupported | — | D-009 |
| F-958 | C-style casts, declarator syntax, leading-zero octal | Unsupported | — | D-005, D-010, D-030 |
| F-959 | `char`/`short`/`long`/`unsigned` type names | Unsupported | — | D-031 |
| F-960 | `goto` | Unsupported | — | D-034 |
| F-961 | Function overloading | Unsupported | — | NOVAC_SPEC.md §6.1 |
| F-962 | Bitfields, flexible array members, `long double`, `va_list`, defining variadic functions | Unsupported | — | NOVAC_ABI.md §11.4 |
| F-963 | `volatile` type qualifier | Unsupported | — | D-027 |
| F-964 | C++ interoperability | Unsupported | — | NOVAC_ABI.md §1 |
