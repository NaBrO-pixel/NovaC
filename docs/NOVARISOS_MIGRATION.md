# Migrating NovarisOS to NovaC

This document records what has been verified about moving the NovarisOS
amd64 kernel from C to NovaC, how to port a module, and what still stands
in the way of the rest. The decision behind it is D-048; the target is
specified in NOVAC_ABI.md §10.2.

## 1. Status

**Verified.** Thirty-three kernel modules, every C file of the amd64 kernel, have been ported to NovaC. NovarisOS
builds with them in place of their C originals and passes its own amd64
test. That test boots the kernel under QEMU, runs the kernel's bring-up
self-checks and compares the guest's output with the same programs run on
Linux. Results:

| Module | C lines | NovaC file | What it exercises |
| --- | --- | --- | --- |
| `serial64` | 66 | `tests/novarisos/kernel/serial64.nc` | port I/O through `asm`, C strings, the console every other module reports on |
| `pmm64` | 485 | `tests/novarisos/kernel/pmm64.nc` | the physical frame allocator: packed Multiboot structures, bitmaps behind raw pointers, mutable statics |
| `kheap64` | 228 | `tests/novarisos/kernel/kheap64.nc` | the kernel heap: intrusive linked lists, pointer arithmetic over headers, calls into C (`paging64_map`) |
| `clock64` | 36 | `tests/novarisos/kernel/clock64.nc` | the tick counter written from the timer interrupt: `volatile_load`/`volatile_store` |
| `pci` | 139 | `tests/novarisos/kernel/pci.nc` | PCI configuration space: `inl`/`outl`, `truncate`, a static table handed to C by pointer |
| `rtc` | 122 | `tests/novarisos/kernel/rtc.nc` | the CMOS clock: port I/O, BCD, civil-date arithmetic with explicit wrapping |
| `initrd64` | 127 | `tests/novarisos/kernel/initrd64.nc` | the initrd archive: packed headers read through the direct map, fixed-width names |
| `gdt64` | 179 | `tests/novarisos/kernel/gdt64.nc` | per-CPU GDTs and TSSs: two-dimensional static tables, `@align(16)` IST stacks, `str` |
| `kstring` | 233 | `tests/novarisos/kernel/kstring.nc` | the string and memory routines every C file calls: `rep movsq`/`stosq`, `divl` |
| `vmspace64` | 698 | `tests/novarisos/kernel/vmspace64.nc` | address spaces and copy-on-write fork: a C function pointer parameter (D-049), a `goto` restructured into a helper, `volatile_store` |
| `net` | 676 | `tests/novarisos/kernel/net.nc` | Ethernet, ARP, IPv4, ICMP, UDP and the loopback: packed wire headers, `@config` sizes set by `-D` (D-050), a nullable C callback held as `c_void*` and called after `ptr_cast`, a registered C function pointer (D-049) |
| `tcp` | 1,062 | `tests/novarisos/kernel/tcp.nc` | TCP with a send window, Reno congestion control and reassembly: sequence arithmetic that wraps (`+%`, `bitcast::<i32>`), a C enum as `c_int` constants, `extern "C"` functions handed to C as function pointers |
| `pe64` | 461 | `tests/novarisos/kernel/pe64.nc` | the PE32+ and DLL loader: eight `goto done` become early returns, CR3 switches in `asm`, thunks written as machine code |
| `idt64` | 361 | `tests/novarisos/kernel/idt64.nc` | the IDT, PIC remap and interrupt dispatch: a table of nullable C handlers as `c_void*`, the assembly entry stubs' addresses taken from their names |
| `paging64` | 282 | `tests/novarisos/kernel/paging64.nc` | four-level paging through a recursive PML4 slot: page tables reached through addresses built with `ptr_from_addr`, `invlpg` |
| `elf64` | 208 | `tests/novarisos/kernel/elf64.nc` | the ELF loader for every user program in the test: a loop that breaks out with an error code becomes a function, so CR3 is restored on every path |
| `fb64` | 189 | `tests/novarisos/kernel/fb64.nc` | the linear framebuffer through the uncacheable MMIO window, `/dev/fb0` |
| `sock64` | 182 | `tests/novarisos/kernel/sock64.nc` | Unix-domain sockets: connection queues of crossed pipes |
| `win32_64` | 168 | `tests/novarisos/kernel/win32_64.nc` | the Win32 calls a PE makes through its thunks, `LoadLibraryA` from the initrd |
| `rtl8139_64` | 228 | `tests/novarisos/kernel/rtl8139_64.nc` | the network card: page-aligned DMA buffers in the image, the receive ring read with `volatile_load`, `rtl_send` installed as the device's C callback |
| `dhcp` | 238 | `tests/novarisos/kernel/dhcp.nc` | the DHCP client: a bounded walk over options an outsider chose |
| `proc64` | 241 | `tests/novarisos/kernel/proc64.nc` | the process table that the C syscall layer reads directly: `proc64_t` (215,136 bytes) has the C layout, checked field by field |
| `pipe64` | 281 | `tests/novarisos/kernel/pipe64.nc` | pipes and descriptors in flight: the rings under pipe(2), socketpair and Unix sockets |
| `wmdev64` | 296 | `tests/novarisos/kernel/wmdev64.nc` | `/dev/wm`, window surfaces built from page frames and blitted to the framebuffer |
| `input64` | 358 | `tests/novarisos/kernel/input64.nc` | the PS/2 keyboard and mouse: scancode translation, event rings, IRQ handlers registered with `idt64` as C function pointers |
| `smp64` | 513 | `tests/novarisos/kernel/smp64.nc` | the APs and the big kernel lock: `xchg` in `asm`, the trampoline blob's bytes and length imported as C data (D-051), the exported `smp64_active`/`smp64_cpu` read with `volatile_load` |
| `uspace64` | 910 | `tests/novarisos/kernel/uspace64.nc` | user address space: demand paging, `mmap`/`brk`, copy-on-write, the initial stack and aux vector; lengths a program chose rounded with `+%` |
| `ramfs64` | 961 | `tests/novarisos/kernel/ramfs64.nc` | the root filesystem: a heap node table, path walking with symlinks, files grown in page frames |
| `sched64` | 976 | `tests/novarisos/kernel/sched64.nc` | the scheduler: `task64_t` with its FXSAVE area 16-byte aligned (checked at compile time and at boot), `@config` slice length, futex and deadline waits, resume through the assembly stub as `@noreturn` |
| `signal64` | 878 | `tests/novarisos/kernel/signal64.nc` | signals: per-process handler tables, per-thread masks and alternate stacks, kill/tgkill pending sets, the Linux x86-64 signal frame (its offsets and sizes checked at compile time), FXSAVE/FXRSTOR in `asm` |
| `inet64` | 1,061 | `tests/novarisos/kernel/inet64.nc` | AF_INET sockets: the pump between pipes and TCP, UDP, interface ioctls and `/proc/net`; the clock C's network stack calls (`pit_get_ticks`); sched64's volatile `sched64_external_wakers` imported as data (D-051) |
| `syscall64` | 7,223 | `tests/novarisos/kernel/syscall64.nc` | the Linux system call layer every user program in the test goes through: C's 3,900-line `switch` split into handler functions over ranges of its 134 cases, descriptor passing over `SCM_RIGHTS`, futexes, `poll`/`pselect6`, `execve`, the `KUSER_SHARED_DATA` watch, `@config` C strings for its trace settings (D-052) |
| `kmain64` | 5,512 | `tests/novarisos/kernel/kmain64.nc` | `kernel_main` and the 378 bring-up checks: split into stage functions (bring-up, processes, network, late, Wine), the fault and timer handlers, `@config` build flags including the Chrome URL strings, both `goto`s rewritten as early exits, label-address arithmetic in `asm` |

The memory allocators are not peripheral. Every page table, process and
kernel heap allocation in the test goes through the NovaC `pmm64` and
`kheap64`.

The run used NovarisOS commit `7656729`, QEMU 8 without KVM, and the
`x86_64-novaris-kernel` target at `-O2`. It produced all 31 `PASS` lines,
no `FAIL`, no NovaC panic, and none of the kernel's own 378 bring-up
checks printed `NOVARIS64: FAIL` (`run.sh` now fails if one does: those
checks carry on after a failure, so a failure need not cost a `PASS`
line). Every exported symbol of each NovaC object
matches the C object it replaces, with five additions: `net_no_tcp` (in
`net`), `tcp_receive` (in `tcp`), `rtl_send` (in `rtl8139_64`) and
`input64_keyboard_irq` and `input64_mouse_irq` (in `input64`) are
global, all but the first static in C, because a C-convention function pointer
can only name an `extern "C"` function; `smp64_ap_timer_irq` and
`smp64_kick_irq` (in `smp64`) are global for the same reason, as are
`kmain64`'s interrupt handlers, named `kmain64_*_irq`. `syscall64` and
`kmain64` define their own copy of `phys64_to_virt`, a `static inline` in
`paging64.h` that the C file inlines, and `kmain64` its own `outb`. The NovaC
objects additionally reference `__nova_panic`, provided by
`tests/novarisos/support/nova_panic64.nc`, and `sched64` references
`memcpy` and `memset` (`kmain64` `memset`), which LLVM emits for its large struct copies and
clears. The C kernel defines neither (it is built with `-fno-builtin` and
calls `kmemcpy`), so `tests/novarisos/support/nova_mem64.nc` provides
them, plus `memmove` and `memcmp`, with `rep movsb`/`stosb`. `run.sh`
links every file in `support/`.

Two runs printed a slow 2MB guest download: `71746 ms` (25 modules) and
`621306 ms` (26 modules, with `smp64`), where the C kernel printed 41 ms.
The NovarisOS test prints this rate without asserting it. Re-runs with the
same objects printed 44 ms and, with all 29 modules, 55 ms, so neither
slow run reproduced. Their cause is not known; the test runs QEMU without
KVM on a shared host.

The test detects breakage. With `pmm64_alloc_frame` changed so that it
never marks a frame used, the kernel faults repeatedly and `run.sh` fails.

With `kmain64` the amd64 kernel has no C files left; the assembly stubs
in §4 remain. The 32-bit kernel cannot be ported, because NovaC has no
32-bit target (D-023).

## 2. Running it

```bash
make novarisos-test NOVARISOS_SRC=../novarisos
```

This calls `tests/novarisos/run.sh <checkout> <ncc>`, which:

1. copies the checkout to a temporary directory (`NOVARISOS_WORK` to
   choose it) and never modifies the original;
2. deletes `kernel/X.c` for each `tests/novarisos/kernel/X.nc`, so the C
   version cannot be linked by mistake;
3. writes `novac.mk`, which compiles each module with
   `ncc --target=x86_64-novaris-kernel -O2 -c` to the same `build64/X.o`
   and adds `nova_panic64.o` to the kernel link;
4. runs `make -f Makefile.amd64 -f novac.mk test`;
5. fails unless `make` succeeds, at least `MIN_PASS` (31) `PASS` lines
   appear, every NovaC object was built by `ncc`, and the guest's serial
   log contains no NovaC panic.

It needs the NovarisOS build dependencies: GCC, NASM, binutils, GRUB
(`grub-pc-bin`, `xorriso`, `mtools`), `qemu-system-x86` and MinGW-w64.
A run takes about 8 minutes without KVM.

## 3. Porting a module

### 3.1 The boundary

A ported module keeps the C module's symbols. Exported functions are
`extern "C"` with a body, and functions it calls in C are `extern "C"`
declarations without one. Calling those is unsafe. Types shared with C
headers are re-declared in the module with the same layout. NovaC uses C
layout by default; use `@packed` where the header has
`__attribute__((packed))`.

Until modules and C header import exist (Phase 6), these re-declarations
are maintained by hand. The harness guards against layout mismatches
only through behaviour. When porting a module whose structures cross the
boundary, check the layout against the header: same field order and
types, and `sizeof` and `offsetof`.

### 3.2 Mapping

| C in NovarisOS | NovaC |
| --- | --- |
| `uint8_t`…`uint64_t`, `int32_t`, `size_t` | `u8`…`u64`, `i32`, `usize` |
| `int` in a C signature, `char` | `c_int`, `c_char` (D-045) |
| `void*` | `c_void*` |
| `#define N 0x3F8` | `constexpr u16 N = 0x3F8;` |
| `static T x;` (module level) | `static T x = 0;` (an initialiser is required; access is unsafe) |
| `static T x;` inside a function | a module-level `static` (local statics are E9001) |
| `__attribute__((aligned(4096)))` on a static | `@align(4096) static ...` |
| `__attribute__((packed))` | `@packed struct` |
| `__attribute__((noreturn))` | `@noreturn` (checked: E4061) |
| `static inline` helpers from `io.h` | private functions with `asm volatile (...)`; the same GCC constraints work |
| `volatile T x` and accesses to it | a plain `T` accessed with `volatile_load::<T>(&x)` / `volatile_store::<T>(&mut x, v)` |
| `(uint8_t)x` that drops high bits | `truncate::<u8>(x)` |
| `(uint8_t)c` from `char`, `(int32_t)u` of the same width | `bitcast::<u8>(c)` |
| `(uint64_t)x` that widens | `u64(x)`, which is checked and never fails for widening |
| `(T*)addr` | `ptr_from_addr::<T>(addr)` |
| `(T*)p` | `ptr_cast::<T*>(p)` |
| `"text"` passed to C | `c"text"` (`const c_char*`) |
| `'\n'` compared with a `char` | `bitcast::<u8>(c) == '\n'`, because character literals are `u8` |
| `x++` that may wrap | `x +% 1`. Plain `+ - *` panic on overflow, as do `--` at 0 and `f-- > stop` loops |
| `if (p)` | `if (p != null)`; conditions are `bool` |
| `__builtin_offsetof` | `offsetof(T, f)` |
| `_Static_assert(cond, "...")` | `constexpr u64 NAME = 1 / (cond ? 1 : 0);`, which fails to compile (E4040) when `cond` is false |
| `extern const uint8_t blob[]; extern uint64_t n;` (C data defined elsewhere) | `extern "C" { static const u8 blob; static const u64 n; }` (D-051); take `&blob` for the array's address |
| a C global another C file declares `extern` | `@export("name") static T name = 0;` |
| `T a[N][M]` | `T[M][N] a`, indexed `a[i][j]` as in C |
| a `void` function passed by name where C wants a function pointer | an `extern "C"` function (it is then global) |

### 3.3 Checks that remain

NovaC keeps checks C does not have: overflow, array bounds and
conversions. A failed check calls `__nova_panic`. In the kernel,
`nova_panic64.nc` (`@panic_handler`) prints the file, line and message
on COM1 and halts. The ported modules keep every check; none was disabled
to make the test pass. Where C relied on unsigned wraparound (the
downward frame scan in `pmm64`), the NovaC version is written so the
value cannot wrap.

## 4. The rest of the kernel

Counts are from the 33 C files in `Makefile.amd64`'s `OBJS`.

| Needs | Files | Approach |
| --- | --- | --- |
| Nothing beyond §3 | `input64`, `smp64`, `uspace64`, `ramfs64` and `signal64` (done) | port as in §3 |
| `#if` on build flags | `kmain64`, `kstring`, `net`, `tcp`, `sched64`, `inet64` and `syscall64` (done) | Implemented for values (D-050): `#ifndef X / #define X default` is `@config constexpr T X = default;`, set by the same `-D` flag, and `#if X` is an ordinary `if` on the constant. Conditional declarations need `@cfg` (Phase 6, F-505). String macros such as `-DCHROME64_URL=\"...\"` are `@config constexpr const c_char*` (D-052); `#ifdef` on one is an empty default, `c""`, tested with `NAME[0] != 0` |
| Function pointers | `net`, `tcp`, `idt64`, `vmspace64` and `pmm64` (done) | Implemented (D-049): `int (*f)(uint64_t)` from C is `@callconv(c) c_int fn(u64)`; a pointer only NovaC code uses can be `i32 fn(u64)`. They are never null. A C variable that starts NULL and is set later by registration gets a non-null default function (`net`'s `tcp_input`). A struct field C may leave NULL is `c_void*`, converted with `ptr_cast` after the null check (`netdev_t.send`) |
| `goto` | `kmain64` (2), `pe64` (8), `vmspace64` (3) and `syscall64` (1), all done | `goto` is excluded (D-034). Every one found so far jumps forward to a shared exit: an early `return` when the exit does nothing on that path (`pe64`), a helper function when it does (`vmspace64`). `defer` (Phase 6) will cover cleanup paths |
| Size | `kmain64` (5,512 lines) and `syscall64` (7,223), both done | port last, function by function. A function of thousands of lines splits: `syscall64`'s dispatch by ranges of its `switch` cases into handler functions tried in order, `kernel_main` into one function per stage |

These stay in assembly: `boot64.s` (32-bit entry), `isr64.s` and
`syscall64.s` (interrupt and syscall entry stubs), `ap_blob.s` (the
real-mode AP trampoline), and the userland test programs linked in as
`*_blob` objects. `@naked` and `@interrupt` (Phase 7, F-603 and F-606)
would let the stubs move. The trampoline starts in 16-bit mode and has
no NovaC equivalent.

Recommended order: processes and
filesystems, and `syscall64` and `kmain64` last. Add each module to
`tests/novarisos/kernel/` and run `make novarisos-test`.

## 5. What NovaC added for this

D-048 brought these forward from Phase 7. Each has its own tests in
`tests/`:

- `--target=x86_64-novaris-kernel` (F-601);
- `asm` statements (F-602, D-028);
- `volatile_load` / `volatile_store` (F-604);
- `@panic_handler` (F-605).

These Phase 4 and Phase 6 items were also implemented for porting:

- `truncate::<T>` and `bitcast::<T>` for scalars (NOVAC_TYPE_SYSTEM.md §5.3);
- `@align(N)` on statics;
- `@noreturn`.
