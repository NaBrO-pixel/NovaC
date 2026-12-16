#include "target/target.h"

#include <string.h>

static const nc_target targets[] = {
    /* Hosted Linux (Phase 3). Baselines from D-023. */
    {"x86_64-linux-gnu", "x86_64-unknown-linux-gnu", "x86-64", "", "", "x86_64-linux-gnu-", "qemu-x86_64",
     "/usr/x86_64-linux-gnu", true, 3, NC_CABI_SYSV_X86_64, true, true, false, false, false},
    {"aarch64-linux-gnu", "aarch64-unknown-linux-gnu", "generic", "+v8a", "", "aarch64-linux-gnu-", "qemu-aarch64",
     "/usr/aarch64-linux-gnu", true, 3, NC_CABI_AAPCS64, false, true, false, false, false},
    {"riscv64-linux-gnu", "riscv64-unknown-linux-gnu", "generic-rv64", "+m,+a,+f,+d,+c", "lp64d",
     "riscv64-linux-gnu-", "qemu-riscv64", "/usr/riscv64-linux-gnu", true, 3, NC_CABI_LP64D, false, true, false, false, false},
    /* NovarisOS userspace (Phase 4): the Linux syscall ABI, static and
     * non-PIE against LibNovaC (NOVAC_ABI.md §10.1). It runs on an x86-64
     * Linux host too, so it needs no emulator there. */
    {"x86_64-novaris", "x86_64-unknown-linux-gnu", "x86-64", "", "", "", NULL, NULL, true, 4, NC_CABI_SYSV_X86_64, true,
     true, true, false, false},
    /* The NovarisOS kernel (NOVAC_ABI.md §10.2): objects linked into the C
     * kernel by Makefile.amd64, with its -mcmodel=kernel -mno-red-zone
     * -mno-sse -mno-mmx -fno-pic -fno-builtin. */
    {"x86_64-novaris-kernel", "x86_64-unknown-none-elf", "x86-64",
     "-mmx,-sse,-sse2,-sse3,-ssse3,-sse4.1,-sse4.2,-avx,-avx2,-avx512f,+soft-float", "", "", NULL, NULL, true, 4,
     NC_CABI_SYSV_X86_64, true, true, false, true, true},
    /* Freestanding (Phase 7, D-068): static, non-PIC ELF objects and
     * programs with no C library. x86-64 follows the kernel convention (no
     * SSE, no red zone); AArch64 and RISC-V keep their FPUs, which the
     * program must enable before using them. qemu-user runs the tests'
     * static programs, which make Linux system calls themselves. */
    {"x86_64-unknown-none", "x86_64-unknown-none-elf", "x86-64",
     "-mmx,-sse,-sse2,-sse3,-ssse3,-sse4.1,-sse4.2,-avx,-avx2,-avx512f,+soft-float", "", "", NULL, NULL, true, 7,
     NC_CABI_SYSV_X86_64, true, true, false, false, true},
    {"aarch64-unknown-none", "aarch64-unknown-none-elf", "generic", "+v8a", "", "", "qemu-aarch64", NULL, true, 7,
     NC_CABI_AAPCS64, false, true, false, false, false},
    {"riscv64-unknown-none", "riscv64-unknown-none-elf", "generic-rv64", "+m,+a,+f,+d,+c", "lp64d", "", "qemu-riscv64",
     NULL, true, 7, NC_CABI_LP64D, false, true, false, false, false},
};

const nc_target *nc_target_find(const char *name)
{
    for (size_t i = 0; i < sizeof targets / sizeof targets[0]; i++)
        if (strcmp(targets[i].name, name) == 0) return &targets[i];
    return NULL;
}

const nc_target *nc_target_host(void)
{
#if defined(__x86_64__)
    return &targets[0];
#elif defined(__aarch64__)
    return &targets[1];
#elif defined(__riscv) && __riscv_xlen == 64
    return &targets[2];
#else
    return &targets[0]; /* not a supported host; cross-compile with --target */
#endif
}

bool nc_target_freestanding(const nc_target *t)
{
    return t->kernel || strstr(t->name, "-none") != NULL;
}

bool nc_target_is_host(const nc_target *t)
{
    return t == nc_target_host();
}

const char *nc_target_list(void)
{
    return "x86_64-linux-gnu, aarch64-linux-gnu, riscv64-linux-gnu, x86_64-novaris, x86_64-novaris-kernel, "
           "x86_64-unknown-none, aarch64-unknown-none, riscv64-unknown-none";
}
