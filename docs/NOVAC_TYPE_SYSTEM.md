# NovaC Type System

Status: **Specification, Phase 1.** Nothing in this document is
implemented yet; see [FEATURE_STATUS.md](FEATURE_STATUS.md).

Syntax is in [NOVAC_GRAMMAR.md §4](NOVAC_GRAMMAR.md#4-types). Ownership and
borrowing rules for these types are in
[NOVAC_MEMORY_MODEL.md](NOVAC_MEMORY_MODEL.md). Target-specific sizes and
alignments are in [NOVAC_ABI.md §3](NOVAC_ABI.md#3-data-layout).

## 1. Overview

NovaC is statically and nominally typed. Every expression has a type
known at compile time. There are no implicit conversions except the
lossless ones listed in §5. There is no undefined behaviour reachable
from safe code; every operation that C leaves undefined is either a
compile-time error, a defined result, or a panic (D-009, D-011).

## 2. Scalar types

### 2.1 Integers

| Type | Bits | Signed | Range |
| --- | --- | --- | --- |
| `i8` | 8 | yes | −2⁷ … 2⁷−1 |
| `i16` | 16 | yes | −2¹⁵ … 2¹⁵−1 |
| `i32` (alias `int`) | 32 | yes | −2³¹ … 2³¹−1 |
| `i64` | 64 | yes | −2⁶³ … 2⁶³−1 |
| `i128` | 128 | yes | −2¹²⁷ … 2¹²⁷−1 |
| `isize` | pointer width | yes | |
| `u8` | 8 | no | 0 … 2⁸−1 |
| `u16` | 16 | no | 0 … 2¹⁶−1 |
| `u32` | 32 | no | 0 … 2³²−1 |
| `u64` | 64 | no | 0 … 2⁶⁴−1 |
| `u128` | 128 | no | 0 … 2¹²⁸−1 |
| `usize` | pointer width | no | |

Signed integers are two's complement. `isize`/`usize` are 64-bit on every
version-1 target (D-023) but are distinct types from `i64`/`u64`: code
must not assume they are interchangeable. `i128` and `u128` (D-076) are
C's `__int128` and `unsigned __int128`: 16 bytes, aligned to 16 on every
target, with literals (and the suffixes `i128`, `u128`) up to 2¹²⁸−1.
They follow every rule below. Their division, remainder and float
conversions call libgcc or compiler-rt routines (`__divti3`, …), which a
freestanding or kernel link must supply (NOVAC_ABI.md §9); formatting
them does not. `f16` and `f128` are planned (F-806).

`usize` is the type of sizes, lengths and indices.

### 2.2 Integer operations

Arithmetic is performed **in the operand type**. Both operands of a binary
arithmetic, bitwise or comparison operator must have the **same type**.
Implicit conversions (§5.1) are *not* applied between operands (D-037):
`i32 + i64` is E4010, written `i64(a) + b`. There are no integer
promotions and no "usual arithmetic conversions". An untyped constant
operand takes the type of the other operand.

| Operation | Result |
| --- | --- |
| `a + b`, `a - b`, `a * b` | mathematically exact result if representable; otherwise **panic** |
| `a +% b`, `a -% b`, `a *% b` | result modulo 2ᴺ (two's complement wrap) |
| `a / b`, `a % b` | truncated toward zero (as C99); **panic** if `b == 0`, or if signed and `a == MIN && b == -1` |
| `-a` (signed) | **panic** if `a == MIN` |
| `-a` (unsigned) | compile error E4012 (use `0 -% a`) |
| `a << n`, `a >> n` | `n` must be an unsigned integer; **panic** if `n >= bits(a)`. `<<` discards high bits (no overflow check); signed `>>` is arithmetic, unsigned `>>` is logical |
| `~a`, `&`, `\|`, `^` | bitwise; never fail |
| `++x`, `x++`, `--x`, `x--` | as `x += 1` / `x -= 1`, including the overflow panic |

Compile-time constant expressions that would panic are compile errors
(E4040). Operators whose result depends on a width (wrapping arithmetic,
`&`, `|`, `^`, `~`, shifts) give untyped constant operands the expected
type if it is an integer type, otherwise `i32`; `+ - * / %` and
comparisons between untyped constants are evaluated exactly.

`%` is not defined for floating-point types (E4011). `&`, `|` and `^` also
apply to `bool` (without short-circuiting). The right operand of a shift
must have an unsigned integer type or be a non-negative constant (E4013).

In `controlled` and `kernel` modules, `@overflow(wrap)` on a function or
the module declaration changes `+ - * ++ -- unary-` (and the compound
assignments) to wrap (D-016), including when a typed constant expression
is folded. A function's `@overflow(trap)` restores the default inside a
wrapping module; `@overflow(wrap)` in a safe module is E6001. Division-by-zero,
`MIN / -1` and shift-amount checks are never disabled by it, nor are
conversions. **Implemented in Phase 5a-4.**

### 2.3 Floating point

| Type | Format |
| --- | --- |
| `f32` | IEEE 754 binary32 |
| `f64` | IEEE 754 binary64 |

Operations follow IEEE 754 with round-to-nearest-even; NaN and infinities
propagate; floating point never panics. The compiler does not contract
`a*b+c` into a fused multiply-add (`-ffp-contract=off` semantics,
matching LibNovaC's build) and does not reassociate, except under
`-Ofast` (see [NOVAC_COMPILER_ARCHITECTURE.md §10](NOVAC_COMPILER_ARCHITECTURE.md#10-optimisation)).
Comparison with NaN is false except `!=`.

`f16` and `f128` are planned. C's `long double` is unsupported (it is
80-bit on x86-64, 128-bit IEEE on AArch64/RISC-V Linux).

A module compiled for a target without floating-point registers
(e.g. the NovarisOS kernel, built with SSE disabled) may not use `f32`/
`f64` at all: E7010. This prevents silently emitting soft-float library
calls in a kernel.

### 2.4 `bool`

`true` or `false`. Size 1 byte; the only valid bit patterns are `0` and
`1`. No implicit conversion to or from integers: conditions must be
`bool` (`if (n)` is E4020; write `if (n != 0)`). `bool(x)` is not a
conversion; `u8(b)` converts `bool` to 0/1.

### 2.5 `void`

The type with one value and no storage. Used as a function return type and
as the type of assignment expressions (D-024). `void*` is **not** a
generic pointer: the untyped pointer type is `u8*` / `const u8*`; C's
`void*` in FFI signatures is `core.ffi.c_void*` (an opaque struct).

## 3. Compound types

### 3.1 Arrays: `T[N]`

A fixed-length sequence of `N` elements, `N` a constant expression of type
`usize`. Arrays are values: assignment and parameter passing copy (if `T`
is Copy) or move the whole array. An array does **not** decay to a
pointer. Indexing `a[i]` requires `i: usize` (integer literals adapt;
`u8`, `u16` and `u32` widen implicitly) and is bounds-checked
(NOVAC_MEMORY_MODEL.md §7); indexing a non-array is E4074. `N` must be a
constant of at least 1 (E4089).

`&a` or `&mut a` coerces to `slice<const T>` / `slice<T>`.

### 3.2 Structs

```c
struct Point { public f64 x; public f64 y; }
```

Nominal; layout as C (D-017). Struct values can be assigned, passed and
returned (they are copied); `==` is not defined on them (E4011). Fields are private to the declaring module
unless `public`. Struct values are created with initialiser lists:

```c
Point p = { .x = 1.0, .y = 2.0 };      // designated
Point q = Point{ .x = 0.0, .y = 0.0 }; // expression form
```

Positional values fill fields in order; a designator `.f =` moves to field
`f`, and positional values continue after it. Each field is initialised at
most once (E4085). An omitted field is zero, provided zero is a valid value
of its type (D-043); otherwise omitting it is E4081. `{}` zero-initialises
the whole value. `uninit` leaves it uninitialised (unsafe;
NOVAC_MEMORY_MODEL.md §5). Arrays use the same rules, with `[i] =` element
designators (constant `i`, E4082; within the length, E5040).

A struct may not contain itself by value (E4080); `struct Name;` declares
an opaque struct, which can only be used behind a pointer (E4088).
Layout attributes are `@packed` (structs only) and `@repr(C)`, which is
the default (D-017).

### 3.3 Unions

Untagged, C-compatible. All fields must be Copy and the union has no
destructor. Writing a field is safe; **reading** a field is an unsafe
operation (NOVAC_MEMORY_MODEL.md §6), because nothing records which field
was last written. An initialiser sets one field, `{.f = v}` or `{v}` for
the first field (E4087 for more), and zeroes the remaining bytes.

### 3.4 Enums

```c
enum Color : u8 { Red, Green = 4, Blue }
```

An enum has an underlying integer type (default `i32`, which matches the C
ABI on all version-1 targets). Values are the enumerators only: converting
an integer to an enum with `Color(x)` panics if `x` is not an enumerator
value. `u8(c)` converts to the underlying value. Enumerators are scoped:
`Color.Red`. `switch` over an enum must be exhaustive or have `default`
(E4071). Enums support `==` and `!=` only; arithmetic and ordering need a
conversion to the underlying type (E4011). Enumerator values are constant
expressions of the underlying type (E4082); an implicit value is the
previous one plus 1 and must fit (E4040). The underlying type must be an
integer type (E4090).
C-style "flag" enums that combine bits are not enums in NovaC: use
integer constants or a `bitset` type (planned).

### 3.5 Function types: `R fn(P...)`

Function pointers (implemented, D-049). Never null: `null` does not
convert, and nothing leaves one zero-filled. A nullable one is
`optional<R fn(P...)>`, which has pointer size (planned for Phase 6, with
`optional`, D-046). The calling convention is part of the type:
`@callconv(c) i32 fn(i32)` is distinct from `i32 fn(i32)` (D-018).
Functions convert implicitly to their function-pointer type: a NovaC
function to `R fn(P...)`, an `extern "C"` function to
`@callconv(c) R fn(P...)`. A call through a C function pointer is unsafe.
`const R fn(P...)` is an immutable pointer (a result is a value, so the
`const` applies to the pointer). Implemented (D-088):
- `R unsafe fn(P...)` points to an unsafe function; calling through it
  needs `unsafe` (E6003). A safe function pointer converts implicitly to
  the unsafe one, never back (E4001).
- `Type.method` is a value: the method with its receiver as the first
  parameter (`i32 fn(const Point&)`); a destructor is not (E5030).
- `@callconv(c) R fn(P, ...)` is a variadic C function pointer, needing at
  least one fixed parameter and the C convention (E7035); extra arguments
  follow the C promotion rules (E7033).
- Parameters and results may be references. A call through a pointer is
  assumed to return a borrow of every argument. A function cannot become
  a value if a parameter holds a reference to something holding references
  (`Holder&`), since the type cannot say which may store which (E4104).

Comparison of function pointers is not implemented yet (E4011). `ptr_cast` converts a C function
pointer to a raw pointer and, in unsafe code, back, so a C callback that
may be NULL can be held as `c_void*` until `optional` exists.

### 3.6 Raw pointers: `T*`, `const T*`

Nullable, unchecked addresses with no lifetime. Creating, copying,
comparing and converting raw pointers is safe. **Dereferencing**, pointer
arithmetic (`p + n`, `p[n]`), and converting a raw pointer to a reference
are unsafe operations (NOVAC_MEMORY_MODEL.md §6). `null` has every raw
pointer type, and its type cannot be inferred (`auto p = null` is E4001).
Comparison `<`/`>` between pointers is permitted and defined as address
comparison; `T*` and `const T*` operands meet at `const T*`.

- `p + n`, `p - n`, `p[n]`: `n` is `isize` or `usize` (an untyped
  constant is `isize`); the address moves by whole elements and wraps
  rather than being undefined. `p - q` is the element distance as
  `isize`. None of them works on `void*` or, for `p - q`, on a zero-sized
  pointee (E4011).
- `p->f` accesses a field through a pointer; `.` on a pointer is E4011
  (D-006). Writing through a `const T*` is E4004.
- `T*` converts implicitly to `const T*`; nothing else converts
  implicitly. `ptr_cast::<U*>(p)` changes the pointee (keeping `const`),
  `ptr_cast_mut` may also remove it (unsafe), `addr(p)` gives the address
  as `usize`, `ptr_from_addr::<T>(a)` makes a `T*` (unsafe). `usize(p)` is
  E4007.
- Until references arrive (Phase 5), `&x` and `&mut x` are accepted only
  where a raw pointer is expected and give `const T*` and `T*` (D-044).
  `&mut` needs a mutable place (E4004); a field of a `@packed` struct
  with alignment above 1 cannot be pointed to (E5050).

### 3.7 References: `T&`, `const T&`

Non-null, aligned, always pointing to a valid, initialised `T` for as long
as the reference is usable. References are the types of parameters
(Phase 5a-1), locals and results (5a-3, D-054); a reference can be
rebound (`r = &y;`), and writing through it is `*r = v`. References in
fields, arrays and pointers name their lifetime, `const T&'a` (Phase 5b, D-055, E5023). `*r` and `r->f` are safe. `const T&` is shared (many may coexist; the
referent cannot be mutated through it except via interior mutability, §4.4);
`T&` is exclusive. Creation: `&x` → `const T&`, `&mut x` → `T&`; where a
raw pointer is expected, `&x` is that pointer instead (D-044). Rules
for their validity are the borrow rules (NOVAC_MEMORY_MODEL.md §4).

References are *not* automatically dereferenced except:
- member access `r->field` and method calls `r->m()` (through a
  reference or pointer, `->` is always used, as in C; `.` is only for
  values — D-006);
- comparison operators are **not** applied through references: compare
  `*a == *b`.

### 3.8 Slices: `slice<T>`, `slice<const T>`; `str`

A borrowed view of a contiguous sequence: a pointer and a `usize` length.
`slice<const T>` is a shared borrow; `slice<T>` an exclusive one, with the
same rules as `const T&` and `T&`. Indexing is bounds-checked;
sub-slicing `s.sub(a, b)` checks `a <= b <= len`. `s.len` is the length.
A slice is itself a value (a pointer and a length), so its members are
accessed with `.`, consistent with D-006.

`str` is a predeclared alias for `slice<const u8>`. String literals have
type `str` and point to static, immutable storage. A `str` is expected to
hold UTF-8 but this is not enforced by the type (validation is a library
function).

**Implemented (Phase 6, D-057).** A slice has `len` (read only: assigning
it is E4004), `sub(a, b)` and `as_ptr()` (`const T*` or `T*`; any other
member is E4084). Indexing and `sub` panic with "index out of bounds",
"slice range end is out of bounds" or "slice range start is after its
end". A slice's lifetime is written as its last argument,
`slice<const T, 'a>` or `str<'a>`; like a reference's it may be elided
(D-055). A string literal outlives everything: a function with no
reference parameters returns one as `str<'static>`. The bytes of a
literal are followed by a NUL that is not counted in `len`.

Borrowing follows §3.7: the slice made from `&a` or `&mut a` holds that
loan, and a copy of a `slice<T>` reborrows it, so the original cannot be
used while the copy is (E5012). Writes through a slice are not tracked
per element; a shared reborrow of a `slice<T>` is treated as exclusive,
which can reject a read the rules would allow. Slices cannot cross a C
boundary (E7030): pass `s.as_ptr()` and `s.len`. A `static` cannot have a
slice type (E4082, as references).

## 4. Built-in generic types

These types are provided by the compiler with fixed layouts (D-008).

### 4.1 `optional<T>`

Either `none` or `some(v)`. `T` converts implicitly to `optional<T>`.
Access:

```c
optional<i32> r = find(key);
if (r is some(v)) { use(v); }      // v: i32, scoped to the then-branch
i32 x = r.unwrap();                 // panics on none
i32 y = r.or(0);
```

Layout: for `T` = reference, slice, or function pointer, `optional<T>`
has the size of `T` and represents `none` as the null pointer (the
"niche"). Otherwise it is laid out as
`struct { T value; bool present; }` with C layout. Raw pointers are already
nullable, so `optional<T*>` uses the general layout.

### 4.2 `result<T, E>`

Either `ok(v)` or `err(e)`. Layout: `struct { union { T ok; E err; } u;
bool is_err; }` with C layout. `try` (D-026) propagates `err`.

### 4.2.1 Implemented (Phase 6, D-058)

- `optional<T>` and `result<T, E>`; `T` of a result may be `void`
  (`ok()`). A value or error type with a destructor is not supported yet
  (E9001).
- `none`, `ok(v)` and `err(e)` take their type from the context (E4097);
  `some(v)` from the context or from `v`. `T` converts to `optional<T>`;
  `null` does not.
- Methods: `unwrap()` (panics "unwrapped `none`" / "unwrapped an `err`"),
  `or(d)` (`d` is always evaluated), `is_some()`, `is_none()`;
  `unwrap_err()`, `is_ok()`, `is_err()` for results. Other names: E4084.
- `x.as_ref()` (D-089) borrows the payload without moving `x`:
  `optional<const T&>` for an optional, `result<const T&, const E&>` for
  a result (a reference payload is copied, a `void` one stays `void`).
  It is a shared borrow of `x`, checked like `&x`, so
  `if (x.as_ref() is some(v))` inspects a value whose type moves.
- `x is some(v)`, `x is none`, `x is ok(v)`, `x is err(e)` (E4098). A
  binding is allowed in the condition of an `if` or `while`, also as an
  operand of `&&` (later operands see it), and is in scope in the then
  branch or loop body (E4067). Testing or unwrapping a value whose type
  moves moves it.
- `try x` in a function returning an optional (for an optional `x`) or a
  result with the same error type (for a result): on failure it returns
  `none` or the error, running deferred statements and destructors, and
  dropping the statement's temporaries (E4068). Error conversion is
  planned.
- The niche layout applies to references, slices and function pointers;
  `optional<@callconv(c) R fn(P...)>` crosses a C boundary as a pointer
  that may be NULL. Other optionals and results cannot (E7030).

### 4.3 `atomic<T>`

`T` must be an integer type, `bool`, or a raw pointer type whose size is
supported by lock-free hardware atomics on the target (1, 2, 4, 8 bytes on
all version-1 targets; RISC-V requires the `A` extension, which RV64GC
includes). Layout: same size as `T`, alignment equal to its size.

**Implemented (Phase 8, F-700, D-070)** as a library type:
`import core.sync.{atomic, Ordering};`. `T` is an integer type; `bool` is
`atomic_bool` and raw pointers `atomic_ptr<T>`. No operators: methods take
an explicit ordering (D-027):

```c
static const atomic<u64> counter = {};       // {} is the zero state
counter.fetch_add(1, Ordering.relaxed);
u64 v = counter.load(Ordering.acquire);
bool won = counter.compare_exchange(v, v + 1, Ordering.acq_rel, Ordering.acquire) is ok;
```

Methods: `load`, `store`, `swap`, `fetch_add`, `fetch_sub`, `fetch_and`,
`fetch_or`, `fetch_xor`, `compare_exchange` (`ok(previous)` when it wrote,
`err(current)` otherwise), and `get`/`set` for an owner with exclusive
access. The orderings are values of `core.sync.Ordering` (`relaxed`,
`acquire`, `release`, `acq_rel`, `seq_cst`). An ordering that does not suit
the operation (a `release` load) panics; with a constant ordering the check
folds away. The unsafe builtins underneath work on a `T*` and reject such
orderings at compile time (E4050):

```c
unsafe { u64 old = atomic_fetch_add::<u64>(p, 1, relaxed); }
fence(seq_cst);                 // safe; compiler_fence(ord) orders this thread only
```

`atomic_load`, `atomic_store`, `atomic_swap`, `atomic_fetch_add` / `_sub` /
`_and` / `_or` / `_xor` and `atomic_cas::<T>(p, expected, desired, success,
failure)` (the previous value). Planned: a non-zero constant initial value
(`= 5`), which needs constant evaluation of structs.

### 4.4 Interior mutability

core.sync's `atomic<T>`, `atomic_bool`, `atomic_ptr<T>` and `spin_lock` are
the only interior-mutable types in version 1 (D-070): they can be modified
through a `const` reference, and a `const` static holding one by value is
placed in writable memory. A struct holding one is interior-mutable too,
which is how `std.sync.mutex<T>` and `core.sync.spin_mutex<T>` are built
(D-078). Others (`cell<T>`) are library types built on unsafe code
(planned).

### 4.5 `mmio<T>`

A memory-mapped register of integer type `T`. Same layout as `T`. Only
`read()` and `write(v)`, which are volatile accesses (D-027). Obtaining an
`mmio<T>&` from an address is unsafe (`kernel` and `controlled` modes).

**Implemented (Phase 7, D-069)** as a library type, not a built-in one:
`import core.mmio.{mmio};` brings `struct mmio<T: Integer>`, whose `read`
takes `const Self&` and `write` takes `Self&`. A struct of `mmio` fields
describes a device's register block; a pointer to one comes from
`ptr_from_addr::<Regs>(address)` in unsafe code.

## 5. Conversions

### 5.1 Implicit (always lossless)

| From | To |
| --- | --- |
| `iN` | `iM`, M > N |
| `uN` | `uM`, M > N; `iM`, M > N |
| `u8`, `u16`, `u32` | `usize` (and `i8`, `i16`, `i32` → `isize`). Only types of at most 32 bits convert implicitly, so the rule would remain lossless if a 32-bit target were ever added; `u64`→`usize` needs `usize(x)` |
| `f32` | `f64` |
| untyped integer literal | any integer type that can represent its value; any float type if exactly representable |
| untyped float literal | `f32` or `f64` (rounded to nearest) |
| `T&` | `const T&`, `T*`, `const T*` |
| `const T&` | `const T*` |
| `T*` | `const T*` |
| `T[N]&` / `const T[N]&` | `slice<T>` / `slice<const T>` |
| `slice<T>` | `slice<const T>` |
| `T` | `optional<T>` |
| function | function pointer of the same signature |

Integer ↔ float, `bool` ↔ integer, signed ↔ unsigned of the same width,
and every narrowing conversion are never implicit.

### 5.2 Checked explicit: `T(x)`

For numeric `T`: converts `x` to `T` and **panics** if the value is not
representable exactly (integers), or is NaN/out of range (float → integer,
which truncates toward zero when in range). Integer → float rounds to
nearest. Enum `E(x)`: panics if not an enumerator. Constant arguments are
checked at compile time.

### 5.3 Unchecked explicit (defined, never UB)

| Function | Meaning |
| --- | --- |
| `truncate::<T>(x)` | integer → narrower integer, keep low bits |
| `bitcast::<T>(x)` | reinterpret bits; `sizeof(T) == sizeof(x)`; both types must be "plain bits" (integers, floats, arrays/structs thereof without padding); not for pointers |
| `ptr_cast::<U*>(p)` | raw pointer to raw pointer of another pointee (constness cannot be removed: use `ptr_cast_mut`, which is unsafe) |
| `addr(p)` | raw pointer → `usize` |
| `ptr_from_addr::<T>(a)` | `usize` → `T*` (exposed provenance; see NOVAC_MEMORY_MODEL.md §6.2) |
| `ptr_read::<T>(p)` | unsafe: a bitwise copy of `*p`, which keeps owning its value (D-072) |
| `ptr_write::<T>(p, v)` | unsafe: moves `v` into `*p` without dropping the old value (D-072) |

## 6. Methods and `impl`

```c
impl Point {
    f64 len(const Self& self) { return sqrt(self->x * self->x + self->y * self->y); }
    void scale(Self& self, f64 k) { self->x = self->x * k; self->y = self->y * k; }
    Self origin() { return Self{ .x = 0.0, .y = 0.0 }; }
}
```

The receiver is the first parameter named `self`, of type `Self`,
`const Self&` or `Self&`. Method call `p.len()` auto-references `p` as
needed (`&p` for `const Self&`, `&mut p` for `Self&` — the latter requires
`p` to be mutable and is a visible exclusive borrow in borrow checking).
Associated functions without `self` are called as `Point.origin()`,
and inside the impl block as `Self.origin()`. Through a reference or
pointer the call is `r->len()`; `.` on one is E4011 (D-006).

**Implemented in Phase 5a-1**; destructors in 5a-2 (D-053). Until the
borrow checker (5a-3) references were parameters only (D-047); a method
may now return a reference borrowed from its receiver (D-054).

**Destructors.** A method `void drop(Self& self)` in an inherent `impl` of
a struct is the type's destructor; any other shape, or one on a union or
enum, is E4094. It cannot be called directly (E5030): it runs when the
owner goes out of scope or is reassigned (NOVAC_MEMORY_MODEL.md §3.3).
`core.mem.drop(x)`, which consumes `x`, is planned for Phase 6. A type
with a destructor is not Copy (D-014), and neither is a type with a field
or element that is not Copy. A union field must be Copy (E4095).

## 7. Generics

```c
struct Pair<A, B> { public A first; public B second; }

T max<T: Ord>(T a, T b) { return a > b ? a : b; }

struct Ring<T, constexpr usize N> { T[N] items; usize head; }
```

- Type parameters and constant parameters (`constexpr usize N`).
- Bounds are interfaces (D-033). A generic body may use only operations
  its bounds provide; it is checked once at definition.
- Instantiation is by monomorphisation; identical instantiations across
  modules are merged by the linker (`linkonce_odr`, NOVAC_ABI.md §7).
- Generic arguments are inferred at calls; explicitly `max::<u64>(a, b)`.

**Implemented (Phase 6, D-061): generic functions.** `R f<T: I + J, U>(...)`
declares type parameters with interface bounds. The body is checked once:
a value of type `T` can be stored, passed, returned, borrowed and moved,
and its bounds' methods called (`x.m()`, `p->m()`); anything else, such as
an operator, is an error at the definition (E4011, E4084). Moves and
initialisation are checked there too: `T` is Copy only when bounded by
`Copy`, so `T y = x; return x;` is E5001 whatever the instances.

Type arguments are inferred from the arguments (an untyped literal alone
gives `i32` or `f64`), or given explicitly with `f::<A, B>(...)`; too many
or too few, or one that cannot be inferred, is E4101. Each type argument
must implement its parameter's bounds (E4100) and must not be `void` (E4104)
or hold a reference (planned). Each distinct list of type arguments is an
instance: the declaration checked again with the arguments in place of the
parameters and compiled once, with a mangled name (NOVAC_ABI.md §7). An
instance requested by an instance more than 64 levels deep is E4103. A
generic function cannot be used as a value without type arguments
(E4104); `f::<i32>` is the instance's address, a function pointer
(D-072). It cannot be `extern "C"` (E4104) or be a method (planned). A `constexpr` generic function is
validated for each instance.

**Implemented (Phase 6, D-062): generic structs and unions.**
`struct Pair<A, B> { A first; B second; }` and `union Either<T> { ... }`
declare type parameters with bounds, as functions do. The definition is
checked once with the parameters in place (a field naming an unknown type
is E3001, a parameter held by value in its own type E4080). Every use
names the type arguments: `Pair<i32, u8>`; `Pair` alone is E4101, as is
the wrong number of arguments or arguments given to a type that is not
generic. Each argument must satisfy its bounds (E4100) and must not be
`void` (E4104) or hold a reference (planned, E9001). Each distinct list of
arguments is an instance: a struct or union of its own, laid out from the
fields with the arguments in place, named `Pair<i32, u8>` in messages.
Instances are distinct types (`Pair<u8, i32>` is not `Pair<i32, u8>`) and
behave as ordinary aggregates: initialisers, `sizeof`, pointers to them
(`Node<T>* next` in `Node<T>`), optionals of them, destructors of their
fields. Type arguments of a generic function are inferred through them:
`Pair<B, A> flip<A, B>(Pair<A, B> p)` called with a `Pair<i32, u8>` gives
`A = i32, B = u8`. `impl` blocks and `impl I for` name one concrete
instance (`impl Pair<i32, i32> { ... }`); an instance whose fields are
FFI-safe may cross `extern "C"` (NOVAC_ABI.md §11.2–11.3).

**Implemented (Phase 6, D-065): generic impl blocks.**
`impl<A: B1, B> Pair<A, B> { ... }` gives methods to every instance of
`Pair`. The target is a pattern over the impl's type parameters (D-081),
each of which must appear in it (E4104): `impl<T> Pair<T, i32>` gives
methods to the instances whose second argument is `i32`,
`impl<A, B> Pair<B, A>` and `impl<T> Box<Box<T>>` work likewise.
`impl<T: Show> Show for Box<T>` makes every `Box<X>` with `X: Show`
implement `Show`.
Each method is a generic function in the impl's parameters: its body is
checked once, with `Self` = `Pair<A, B>`, and `p.m()`, `p->m()` or
`Pair::<i32, u8>.f()` on an instance instantiates it with that
instance's arguments, which must meet the impl's bounds (E4100). A
`drop` in a generic impl is the destructor of every instance: an instance
is never Copy and runs its own instance of `drop`. A method name may be
declared once across the generic and concrete impls of a type (E3002).
Instances of generic functions and methods have `linkonce_odr` linkage.

A generic type may have lifetime parameters before its type parameters
(D-077): `struct Guard<'a, T> { Cell<T>&'a c; }`, `impl<'a, T> Guard<'a,
T>`, `Guard<'a, T> lock<'a, T>(Cell<T>&'a c)`. Lifetime arguments come
first (`Guard<'a, i32>`, E4101 otherwise); a local, parameter or result
may omit them all (`Guard<i32>`), a field may not (E5023). They are
checked and then dropped: `Guard<i32>` is one instance, borrow-checked as
a struct holding references (D-055).

A method may have type parameters of its own (D-080), after the impl's:
`impl<T> Box<T> { Box<U> map<U>(const Self& self, U u) { ... } }`. The
impl's arguments come from the receiver; the method's own are inferred
from the arguments or written `b.map::<u8>(1)`.

A type argument may hold references (D-082): `id(&x)`,
`Pair<const i32&, u8>`, `id::<i32&>(&mut w)`. Each instance is
borrow-checked as concrete code, and its result borrows from every
parameter holding references.

Constant parameters (D-083), `constexpr usize N`, of an integer type or
`bool`: `usize len<T, constexpr usize N>(const T[N]& a)`,
`struct Buf<T, constexpr usize N> { T[N] items; }`. An argument is a
literal, `(expr)`, `true`/`false` or a constant's name, converted to the
parameter's type and evaluated at compile time; `Buf<i32, 3>` and
`Buf<i32, (1 + 2)>` are one instance. N is inferred from an array's
length (`len(&a)`). In the body N is a constant of its type; in the
generic definition its value is unknown, so an array length is N itself
(`T[N + 1]` is E9001) and a `T[N]` is initialised only with `{}` (E9001).
A constant given for a type parameter, or a type for a constant one, is
E4101; N used as a type is E4083.

Planned: operator interfaces.

### 7.1 Interfaces (Provisional, D-033)

```c
interface Ord { bool less(const Self& self, const Self& other); }
impl Ord for Point { bool less(const Self& self, const Self& other) { ... } }
```

Built-in capability interfaces, implemented automatically by the compiler
where applicable and not implementable by hand: `Copy` (D-014), `Send`,
`Sync` (NOVAC_MEMORY_MODEL.md §8). Operator interfaces (`Eq`, `Ord`,
`Add`, …) enable the corresponding operators on user types (§7.2).
Interface objects (dynamic dispatch) are Open (Q-09).

**Implemented (Phase 6, D-061).** An interface lists method signatures,
each with a `self` parameter (E4104; associated functions and default
bodies are planned, E9001), and no generic parameters (planned). `impl I
for T` gives T the methods, which must match the interface's with `Self`
replaced by T, and supply each one and nothing else (E4102); only a
matching implementation satisfies a bound. T is a struct, union or enum
of the module. The methods are ordinary methods of T, callable without
the interface; two interfaces with a method of the same name cannot both
be implemented for one type (E3002), nor bound one parameter (E4104).
The built-in interfaces so far are `Copy`, `Integer` (D-069), which the
integer types `i8` to `u64`, `isize` and `usize` satisfy, `Send` and
`Sync` (D-071, NOVAC_MEMORY_MODEL.md §8.2), and `Owned` (D-082), which
every type holding no references satisfies; none can be implemented by hand
(E4104). A parameter bounded by `Integer` is Copy, may be compared and
accessed with `volatile_load::<T>`/`volatile_store::<T>` and the atomic
builtins (D-070), and has the integer operators (§7.2, D-084).

### 7.2 Operator interfaces (D-084)

`core.ops` declares one interface per overloadable operator; its operands
are borrowed, so nothing is consumed:

| Interface | Method | Operators |
| --- | --- | --- |
| `Eq` | `bool eq(const Self& self, const Self& other)` | `a == b` is `a.eq(&b)`, `a != b` is `!a.eq(&b)` |
| `Ord` | `i32 cmp(const Self& self, const Self& other)` | `a < b` is `a.cmp(&b) < 0`; likewise `<=`, `>`, `>=` |
| `Add`, `Sub`, `Mul`, `Div`, `Rem` | `Self add(const Self& self, const Self& other)`, ... | `+`, `-`, `*`, `/`, `%` |
| `Neg` | `Self neg(const Self& self)` | unary `-` |

`impl ops.Add for Vec2 { ... }` gives a struct, union or enum the
operator; `T: ops.Add` gives it to a type parameter. The numeric types
satisfy these bounds without an impl, as their operators are built in
(`Rem` for integers only, `Neg` for signed integers and floats), and
`bool` and enums satisfy `Eq`; implementing one of them for such a type
is E4104. A parameter bounded by `Integer` has the arithmetic,
comparison, bitwise and shift operators and compound assignment, and an
integer constant from 0 to 127 converts to it (E4041 otherwise). An
operator a type lacks is E4011, with the interface to implement. Planned:
compound assignment (`a += b`) and mixed-type operands through `core.ops`.

## 8. Type inference

- `auto x = expr;` takes the type of `expr`. An untyped integer literal
  defaults to `i32`, an untyped float literal to `f64`; out of range is
  E4041 (no silent widening to `i64`).
- Generic arguments are inferred from call arguments and the expected
  type. Inference is local to one function body; function signatures are
  always explicit.
- `const auto` declares an immutable binding. An immutable binding must
  have an initialiser (E4065); a mutable one may be initialised later.

## 9. Constant evaluation

`constexpr` declarations, array lengths, enum values, generic constant
arguments and `@cfg` conditions are evaluated at compile time. Version 1
compile-time evaluation supports literals, arithmetic, comparisons,
logical operators, conditional expressions, `sizeof`/`alignof`/`offsetof`,
references to other `constexpr` values, and calls to functions marked
`constexpr` whose bodies use only those (no loops until Phase 6b). A panic
during constant evaluation is a compile error.

**Implemented (Phase 6, D-059).** `constexpr R f(P...) { ... }` declares a
function that is evaluated at compile time wherever every argument is a
constant (in any expression, not only constant contexts), and is an
ordinary function otherwise. Its parameters, result and locals are
integers, `bool`, floating point or enums; its body may use local
declarations with initialisers, assignments, `++`/`--`, every scalar
operator, conversions, `truncate`, `if`, `while`, `do`, `for`, `break`,
`continue`, `return` and calls to constexpr functions, including
recursive ones. Anything else is E4099 at the definition; it cannot be
`extern`, `unsafe` or a method. Loops are allowed (the "Phase 6b" note
above is superseded). Evaluation follows run-time semantics, including
`@overflow(wrap)`; a panic (overflow, division by zero, a shift or
conversion out of range) is E4040 at the call, with a note where it
happened. More than 10,000,000 steps is E4099, calls nested more than 256
deep E4040. Arrays, structs and `switch` in constexpr functions are
planned.

## 10. Type equivalence and aliases

Types are nominal for structs, unions, enums and interfaces; structural for
everything else. `typedef` introduces an alias, not a new type. An alias
defined in terms of itself is E3005, and naming something that is not a
type where a type is expected is E3006.

## 11. Diagnostics (type system)

| Code | Condition |
| --- | --- |
| E4001 | type mismatch |
| E4002 | wrong number of arguments in a call |
| E4003 | called expression is not a function |
| E4004 | assignment to an immutable binding or a non-place expression |
| E4005 | variable or parameter of type `void` |
| E4006 | expression of type `void` used as a value |
| E4007 | invalid explicit conversion (to `bool`, from `bool` to a float, to or from `void`) |
| E4008 | `return;` without a value in a function that returns a value |
| E4009 | `return` with a value in a `void` function |
| E4010 | binary operator on operands of different types |
| E4011 | operator not defined for the operand type (e.g. `%` on floats, `<` on `bool`, `!` on integers) |
| E4012 | unary `-` on unsigned operand |
| E4013 | shift amount that is not an unsigned integer or is a negative constant |
| E4020 | non-`bool` condition |
| E4030 | assignment used as a value (D-024) |
| E4040 | constant expression panics |
| E4041 | literal out of range for its type |
| E4050 | invalid memory ordering for the operation |
| E4062 | `break` or `continue` outside a loop |
| E4064 | `auto` variable without an initialiser |
| E4066 | deferred statement that declares a variable, or `return`, `break`, `continue` or `try` leaving one |
| E4067 | pattern binding outside the condition of an `if` or `while` (or under `\|\|` or `!`), or binding a value that does not exist |
| E4068 | `try` on a value that is not an optional or result, or in a function whose result cannot carry its failure |
| E4097 | `none`, `ok(...)` or `err(...)` where no optional or result type is expected |
| E4098 | `is` on a value that is not an optional or result, or a pattern of the other kind |
| E4099 | a constexpr function that uses what compile-time evaluation does not support, or an evaluation of more than 10,000,000 steps |
| E4100 | a type argument that does not implement a bound of its parameter |
| E4101 | type arguments: too many or too few, one that cannot be inferred, or given where no generic function is called |
| E4102 | `impl I for T` that lacks a method of I, has one I does not declare, or one whose signature differs |
| E4103 | generic instances nested more than 64 deep |
| E4104 | invalid generics: a bound that is not an interface, `void` as a type argument, a generic C function or function value, `impl Copy`, an interface method without `self`, two bounds declaring one method |
| E4065 | immutable variable without an initialiser |
| E4071 | `switch` over an enum without `default` does not handle every enumerator |
| E4073 | `switch` operand that is not an integer, enum or `bool` |
| E4074 | indexing a value that is not an array |
| E4075 | field access on a type without fields (or `offsetof` on one) |
| E4080 | struct or union that contains itself by value |
| E4081 | omitted initialiser member whose type has no zero value (D-043) |
| E4082 | non-constant expression where a constant is required (static initialiser, case value, enumerator value, designator) |
| E4083 | type name used as a value |
| E4084 | no field or enumerator with that name |
| E4085 | field or element initialised more than once |
| E4086 | `static` without an initialiser |
| E4087 | initialiser list that does not fit the type (too many values, wrong designator kind, list for a scalar or for `auto`) |
| E4088 | opaque type used by value |
| E4089 | array length that is not a constant of at least 1, or a type larger than 2^47 bytes |
| E9005 | initialiser lists for arrays in one module expand to more than 2^22 elements (implementation limit; `{}` has no limit) |
| E4090 | enum underlying type that is not an integer type |
| E4091 | `self` parameter outside a method, not first, or not of type `Self`, `const Self&` or `Self&` |
| E4092 | associated function (no `self`) called with method syntax `x.f()` |
| E4093 | `impl` for a type that is not a struct, union or enum of this module |
| E4094 | destructor that is not `void drop(Self& self)`, or a destructor on a union or enum |
| E4095 | union field whose type is not Copy |
| E4096 | wrong number of lifetime arguments for a type |
| W4001 | expression statement whose result is unused |
| W4002 | division by a constant zero (always panics at run time) |

E7010 (floating point on a target without an FPU, §2.3) is defined with
the other target codes in [NOVAC_ABI.md §13](NOVAC_ABI.md#13-diagnostics-abi).
