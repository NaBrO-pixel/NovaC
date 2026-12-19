/* NIR -> LLVM IR, optimisation and emission (NOVAC_COMPILER_ARCHITECTURE.md
 * §9.4, §10).
 *
 * Every NIR local becomes an `alloca` in the entry block; LLVM's mem2reg
 * promotes them at -O1 and above. Integer arithmetic that NovaC checks uses
 * the llvm.*.with.overflow intrinsics; failed asserts branch to a call of
 * the noreturn `__nova_panic` with a static description of the site
 * (NOVAC_ABI.md §9.1). All functions are `nounwind` (D-015). */
#define _POSIX_C_SOURCE 200809L /* strdup, basename, dirname */
#include "codegen/codegen.h"
#include "support/vec.h"

#include "sema/consteval.h"
#include "target/abi.h"

#include <llvm-c/Analysis.h>
#include <llvm-c/BitReader.h>
#include <llvm-c/BitWriter.h>
#include <llvm-c/Linker.h>
#include <llvm-c/Support.h>
#include <llvm-c/Comdat.h>
#include <llvm-c/Core.h>
#include <llvm-c/DebugInfo.h>
#include <llvm-c/Target.h>
#include <llvm-c/TargetMachine.h>
#include <llvm-c/Transforms/PassBuilder.h>

#include <libgen.h>
#include <stdlib.h>
#include <string.h>

/* A function's stack frame, from LLVM's warn-stack-size diagnostic (F-804). */
typedef struct frame_size {
    char *name;
    unsigned long long bytes;
} frame_size;

typedef struct cg {
    NC_VEC(frame_size) frames; /* --emit-stack-sizes, --max-stack */
    NC_VEC(LLVMValueRef) used; /* globals for llvm.used: @used items, interface references */
    nc_session *s;
    const nc_nir_module *m;
    const nc_codegen_options *o;
    LLVMContextRef ctx;
    LLVMModuleRef mod;
    LLVMBuilderRef b;
    LLVMTypeRef ptr_ty, i32_ty, i64_ty;
    LLVMValueRef *fn_vals;
    LLVMTypeRef *fn_tys;
    LLVMValueRef panic_fn;
    LLVMTypeRef panic_ty, info_ty;
    LLVMValueRef file_str; /* source file name for panic info */
    size_t file_len;
    /* debug info */
    LLVMDIBuilderRef di;
    LLVMMetadataRef di_file, di_cu, di_scope;
    /* current function */
    const nc_nir_fn *f;
    LLVMValueRef fv;
    LLVMValueRef *allocas;
    LLVMBasicBlockRef *bbs;
    LLVMBuilderRef entry_b; /* adds allocas to the entry block, so loops do not grow the stack */
    /* aggregates and statics */
    LLVMTargetDataRef td;
    const nc_aggregate **agg_keys;
    LLVMTypeRef *agg_types;
    uint32_t naggs, cap_aggs;
    LLVMValueRef *static_vals;
    nc_abi_fn *abis;          /* per function: the C ABI lowering of extern "C" functions */
    const nc_abi_fn *cur_abi; /* the current function's, if it is extern "C" */
} cg;

void nc_codegen_init(void)
{
    static bool done; /* process-wide LLVM state; initialisation is idempotent */
    if (done) return;
    LLVMInitializeAllTargetInfos();
    LLVMInitializeAllTargets();
    LLVMInitializeAllTargetMCs();
    LLVMInitializeAllAsmPrinters();
    LLVMInitializeAllAsmParsers();
    done = true;
}

void nc_codegen_llvm_version(char *buf, size_t n)
{
    unsigned major, minor, patch;
    LLVMGetVersion(&major, &minor, &patch);
    snprintf(buf, n, "%u.%u.%u", major, minor, patch);
}

/* ---- types and names --------------------------------------------------------------- */

static LLVMTypeRef llvm_type(cg *g, const nc_type *t);

/* A struct's or union's named LLVM type. A union is `{ [size/align x iA] }`
 * with A its alignment in bits, so LLVM gives it the computed size and
 * alignment; fields are accessed through the union's address. The layout
 * LLVM computes must equal the one NovaC computed (NOVAC_ABI.md §4). */
static LLVMTypeRef aggregate_type(cg *g, const nc_aggregate *agg)
{
    for (uint32_t i = 0; i < g->naggs; i++)
        if (g->agg_keys[i] == agg) return g->agg_types[i];
    char name[300];
    snprintf(name, sizeof name, "%s.%s", agg->is_union ? "union" : "struct", agg->type->name); /* "Pair<i32, u8>" for an instance */
    LLVMTypeRef ty = LLVMStructCreateNamed(g->ctx, name);
    if (g->naggs == g->cap_aggs) {
        g->cap_aggs = g->cap_aggs ? g->cap_aggs * 2 : 8;
        g->agg_keys = nc_xrealloc(g->agg_keys, g->cap_aggs * sizeof *g->agg_keys);
        g->agg_types = nc_xrealloc(g->agg_types, g->cap_aggs * sizeof *g->agg_types);
    }
    g->agg_keys[g->naggs] = agg;
    g->agg_types[g->naggs++] = ty;
    if (agg->is_union) {
        LLVMTypeRef unit = LLVMIntTypeInContext(g->ctx, (unsigned)(agg->align * 8));
        LLVMTypeRef body = LLVMArrayType2(unit, agg->size / agg->align);
        LLVMStructSetBody(ty, &body, 1, 0);
    } else {
        LLVMTypeRef *fields = nc_xcalloc(agg->nfields ? agg->nfields : 1, sizeof *fields);
        for (uint32_t i = 0; i < agg->nfields; i++) fields[i] = llvm_type(g, agg->fields[i].type);
        LLVMStructSetBody(ty, fields, agg->nfields, agg->packed);
        free(fields);
    }
    bool ok = LLVMABISizeOfType(g->td, ty) == agg->size && LLVMABIAlignmentOfType(g->td, ty) == agg->align;
    for (uint32_t i = 0; ok && !agg->is_union && i < agg->nfields; i++)
        ok = LLVMOffsetOfElement(g->td, ty, i) == agg->fields[i].offset;
    if (!ok) nc_ice("codegen", "the LLVM layout of an aggregate differs from the computed layout");
    return ty;
}

static LLVMTypeRef llvm_type(cg *g, const nc_type *t)
{
    switch (t->kind) {
    case NC_TY_ARRAY: return LLVMArrayType2(llvm_type(g, t->elem), t->len);
    case NC_TY_STRUCT:
    case NC_TY_UNION: return aggregate_type(g, t->agg);
    case NC_TY_ENUM: return llvm_type(g, t->en->underlying);
    case NC_TY_PTR:
    case NC_TY_REF:
    case NC_TY_FN: return g->ptr_ty;
    case NC_TY_SLICE: { /* { ptr, len } (NOVAC_ABI.md §4) */
        LLVMTypeRef f[2] = {g->ptr_ty, g->i64_ty};
        return LLVMStructTypeInContext(g->ctx, f, 2, 0);
    }
    case NC_TY_OPTIONAL: { /* the niche: T; else { T, i1 } (D-058) */
        if (nc_ty_opt_niche(t)) return llvm_type(g, t->elem);
        LLVMTypeRef f[2] = {llvm_type(g, t->elem), LLVMInt1TypeInContext(g->ctx)};
        return LLVMStructTypeInContext(g->ctx, f, 2, 0);
    }
    case NC_TY_RESULT: { /* { [n x iA] union of T and E, i1 is_err } */
        uint64_t a = nc_ty_align(t), off = nc_ty_tag_offset(t);
        LLVMTypeRef f[2] = {LLVMArrayType2(LLVMIntTypeInContext(g->ctx, (unsigned)(a * 8)), off / a),
                            LLVMInt1TypeInContext(g->ctx)};
        LLVMTypeRef ty = LLVMStructTypeInContext(g->ctx, f, 2, 0);
        if (LLVMABISizeOfType(g->td, ty) != nc_ty_size(t) || LLVMOffsetOfElement(g->td, ty, 1) != off)
            nc_ice("codegen", "the LLVM layout of a result differs from the computed layout");
        return ty;
    }
    case NC_TY_PRIM: break;
    default: nc_ice("codegen", "unexpected type");
    }
    switch (t->prim) {
    case NC_PRIM_I8: case NC_PRIM_U8: return LLVMInt8TypeInContext(g->ctx);
    case NC_PRIM_I16: case NC_PRIM_U16: return LLVMInt16TypeInContext(g->ctx);
    case NC_PRIM_I32: case NC_PRIM_U32: return LLVMInt32TypeInContext(g->ctx);
    case NC_PRIM_I64: case NC_PRIM_U64: case NC_PRIM_ISIZE: case NC_PRIM_USIZE: return LLVMInt64TypeInContext(g->ctx);
    case NC_PRIM_I128: case NC_PRIM_U128: return LLVMInt128TypeInContext(g->ctx);
    case NC_PRIM_F32: return LLVMFloatTypeInContext(g->ctx);
    case NC_PRIM_F64: return LLVMDoubleTypeInContext(g->ctx);
    case NC_PRIM_BOOL: return LLVMInt1TypeInContext(g->ctx);
    case NC_PRIM_VOID: return LLVMVoidTypeInContext(g->ctx);
    default: nc_ice("codegen", "unexpected type");
    }
}

/* NOVAC_ABI.md §7: _NC <module path> M <item>, each component length-prefixed. */
static void mangle_in(cg *g, const nc_path *mod, nc_sym name, char *buf, size_t n)
{
    if (!mod) mod = &g->m->name;
    size_t k = (size_t)snprintf(buf, n, "_NC");
    for (uint32_t i = 0; i < mod->count && k < n; i++) {
        const char *p = nc_sym_str(&g->s->strtab, mod->parts[i]);
        k += (size_t)snprintf(buf + k, n - k, "%zu%s", strlen(p), p);
    }
    if (k < n) {
        const char *p = nc_sym_str(&g->s->strtab, name);
        snprintf(buf + k, n - k, "M%zu%s", strlen(p), p);
    }
}

static void mangle(cg *g, nc_sym name, char *buf, size_t n)
{
    mangle_in(g, NULL, name, buf, n);
}

static void add_attr(cg *g, LLVMValueRef fn, const char *name)
{
    unsigned kind = LLVMGetEnumAttributeKindForName(name, strlen(name));
    LLVMAddAttributeAtIndex(fn, LLVMAttributeFunctionIndex, LLVMCreateEnumAttribute(g->ctx, kind, 0));
}

/* uwtable(async): call-frame information that is exact at every
 * instruction, as C's -fasynchronous-unwind-tables gives (D-098). */
static void add_uwtable(cg *g, LLVMValueRef fn)
{
    if (!g->o->unwind_tables) return;
    unsigned kind = LLVMGetEnumAttributeKindForName("uwtable", 7);
    LLVMAddAttributeAtIndex(fn, LLVMAttributeFunctionIndex, LLVMCreateEnumAttribute(g->ctx, kind, 2));
}

static void common_fn_attrs(cg *g, LLVMValueRef fn)
{
    add_attr(g, fn, "nounwind"); /* panics never unwind (D-015) */
    add_uwtable(g, fn);
    const nc_target *t = g->o->target;
    if (t->kernel || (nc_target_freestanding(t) && strncmp(t->name, "x86_64", 6) == 0)) {
        /* Interrupts push onto the kernel stack, so the 128 bytes below rsp
         * are not free (NOVAC_ABI.md §10.2, D-068). */
        add_attr(g, fn, "noredzone");
    }
    if (nc_target_freestanding(t)) {
        /* A loop must never become a call to the program's own memcpy
         * (NOVAC_ABI.md §9, §10.2). */
        LLVMAddAttributeAtIndex(fn, LLVMAttributeFunctionIndex,
                                LLVMCreateStringAttribute(g->ctx, "no-builtins", 11, "", 0));
    }
    if (g->o->stack_probes) /* touch each page of a large frame in order (NOVAC_ABI.md §9.3) */
        LLVMAddAttributeAtIndex(fn, LLVMAttributeFunctionIndex,
                                LLVMCreateStringAttribute(g->ctx, "probe-stack", 11, "inline-asm", 10));
    if (g->o->stack_sizes || g->o->max_stack) /* every frame above 0 bytes is reported to diag_handler */
        LLVMAddAttributeAtIndex(fn, LLVMAttributeFunctionIndex,
                                LLVMCreateStringAttribute(g->ctx, "warn-stack-size", 15, "0", 1));
    if (strncmp(g->o->target->name, "aarch64", 7) == 0) {
        /* Keep AArch64 frame records for interoperable stack walking (NOVAC_ABI.md §3). */
        LLVMAttributeRef a = LLVMCreateStringAttribute(g->ctx, "frame-pointer", 13, "non-leaf", 8);
        LLVMAddAttributeAtIndex(fn, LLVMAttributeFunctionIndex, a);
    }
}

/* ---- constants and panic support ---------------------------------------------------- */

static LLVMValueRef global_string(cg *g, const char *s, size_t len, const char *name)
{
    LLVMValueRef init = LLVMConstStringInContext(g->ctx, s, (unsigned)len, 0); /* NUL-terminated */
    LLVMValueRef gv = LLVMAddGlobal(g->mod, LLVMTypeOf(init), name);
    LLVMSetInitializer(gv, init);
    LLVMSetGlobalConstant(gv, 1);
    LLVMSetLinkage(gv, LLVMPrivateLinkage);
    LLVMSetUnnamedAddress(gv, LLVMGlobalUnnamedAddr);
    return gv;
}

/* Hosted default panic handler (D-039): weak, so a program may replace it.
 *   void __nova_panic(const __nova_panic_info *info) {
 *       dprintf(2, "%.*s:%u:%u: panic: %.*s\n", file_len, file, line, column, msg_len, msg);
 *       abort();
 *   } */
static void define_default_panic(cg *g)
{
    LLVMValueRef fn = g->panic_fn;
    LLVMSetLinkage(fn, LLVMWeakAnyLinkage);
    LLVMBasicBlockRef bb = LLVMAppendBasicBlockInContext(g->ctx, fn, "entry");
    LLVMPositionBuilderAtEnd(g->b, bb);
    LLVMSetCurrentDebugLocation2(g->b, NULL);
    LLVMValueRef info = LLVMGetParam(fn, 0);
    LLVMValueRef field[6];
    LLVMTypeRef ftypes[6] = {g->ptr_ty, g->i64_ty, g->ptr_ty, g->i64_ty, g->i32_ty, g->i32_ty};
    for (unsigned i = 0; i < 6; i++) {
        LLVMValueRef p = LLVMBuildStructGEP2(g->b, g->info_ty, info, i, "");
        field[i] = LLVMBuildLoad2(g->b, ftypes[i], p, "");
    }
    LLVMTypeRef dprintf_params[2] = {g->i32_ty, g->ptr_ty};
    LLVMTypeRef dprintf_ty = LLVMFunctionType(g->i32_ty, dprintf_params, 2, 1);
    LLVMValueRef dprintf_fn = LLVMGetNamedFunction(g->mod, "dprintf");
    if (!dprintf_fn) dprintf_fn = LLVMAddFunction(g->mod, "dprintf", dprintf_ty);
    LLVMTypeRef abort_ty = LLVMFunctionType(LLVMVoidTypeInContext(g->ctx), NULL, 0, 0);
    LLVMValueRef abort_fn = LLVMGetNamedFunction(g->mod, "abort");
    if (!abort_fn) abort_fn = LLVMAddFunction(g->mod, "abort", abort_ty);
    add_attr(g, abort_fn, "noreturn");

    const char *fmt = "%.*s:%u:%u: panic: %.*s\n";
    LLVMValueRef fmt_g = global_string(g, fmt, strlen(fmt), "nova.panic.fmt");
    LLVMValueRef args[8] = {
        LLVMConstInt(g->i32_ty, 2, 0),
        fmt_g,
        LLVMBuildTrunc(g->b, field[3], g->i32_ty, ""), field[2], /* file */
        field[4], field[5],                                     /* line, column */
        LLVMBuildTrunc(g->b, field[1], g->i32_ty, ""), field[0], /* message */
    };
    /* abort() does not flush stdio: without this, what the program printed
     * to a pipe or file before panicking would be lost. */
    LLVMTypeRef fflush_ty = LLVMFunctionType(g->i32_ty, &g->ptr_ty, 1, 0);
    LLVMValueRef fflush_fn = LLVMGetNamedFunction(g->mod, "fflush");
    if (!fflush_fn) fflush_fn = LLVMAddFunction(g->mod, "fflush", fflush_ty);
    LLVMValueRef all_streams = LLVMConstPointerNull(g->ptr_ty);
    LLVMBuildCall2(g->b, fflush_ty, fflush_fn, &all_streams, 1, "");
    LLVMBuildCall2(g->b, dprintf_ty, dprintf_fn, args, 8, "");
    LLVMBuildCall2(g->b, abort_ty, abort_fn, NULL, 0, "");
    LLVMBuildUnreachable(g->b);
}

/* The index of the module's @panic_handler function, or UINT32_MAX. */
static uint32_t panic_handler_index(cg *g)
{
    for (uint32_t i = 0; i < g->m->nfns; i++)
        if (g->m->fns[i]->info && g->m->fns[i]->info->panic_handler) return i;
    return UINT32_MAX;
}

/* With a @panic_handler h (NOVAC_ABI.md §9.1):
 *   void __nova_panic(const __nova_panic_info *info) {
 *       h(info->msg, info->msg_len, info->file, info->file_len, info->line, info->column);
 *       for (;;) {}   // a handler that returns halts here
 *   } */
static void define_handler_panic(cg *g, uint32_t idx)
{
    LLVMValueRef fn = g->panic_fn;
    common_fn_attrs(g, fn);
    LLVMBasicBlockRef bb = LLVMAppendBasicBlockInContext(g->ctx, fn, "entry");
    LLVMBasicBlockRef halt = LLVMAppendBasicBlockInContext(g->ctx, fn, "halt");
    LLVMPositionBuilderAtEnd(g->b, bb);
    LLVMSetCurrentDebugLocation2(g->b, NULL);
    LLVMValueRef info = LLVMGetParam(fn, 0);
    LLVMValueRef field[6];
    LLVMTypeRef ftypes[6] = {g->ptr_ty, g->i64_ty, g->ptr_ty, g->i64_ty, g->i32_ty, g->i32_ty};
    for (unsigned i = 0; i < 6; i++) {
        LLVMValueRef p = LLVMBuildStructGEP2(g->b, g->info_ty, info, i, "");
        field[i] = LLVMBuildLoad2(g->b, ftypes[i], p, "");
    }
    LLVMBuildCall2(g->b, g->fn_tys[idx], g->fn_vals[idx], field, 6, "");
    LLVMBuildBr(g->b, halt);
    LLVMPositionBuilderAtEnd(g->b, halt);
    LLVMBuildBr(g->b, halt);
}

static void declare_panic(cg *g)
{
    LLVMTypeRef fields[6] = {g->ptr_ty, g->i64_ty, g->ptr_ty, g->i64_ty, g->i32_ty, g->i32_ty};
    g->info_ty = LLVMStructTypeInContext(g->ctx, fields, 6, 0);
    g->panic_ty = LLVMFunctionType(LLVMVoidTypeInContext(g->ctx), &g->ptr_ty, 1, 0);
    g->panic_fn = LLVMAddFunction(g->mod, "__nova_panic", g->panic_ty);
    add_attr(g, g->panic_fn, "noreturn");
    add_attr(g, g->panic_fn, "cold");
    add_attr(g, g->panic_fn, "nounwind");
    add_uwtable(g, g->panic_fn);
    /* Hosted targets get a weak default handler (D-039); a freestanding
     * program, or a @panic_handler function, defines its own. */
    if (!nc_target_freestanding(g->o->target) && panic_handler_index(g) == UINT32_MAX) define_default_panic(g);

    const char *file = nc_source_get(&g->s->sources, g->m->file)->name;
    g->file_len = strlen(file);
    g->file_str = global_string(g, file, g->file_len, "nova.panic.file");
}

/* The static description of one panic site (NOVAC_ABI.md §9.1). */
static LLVMValueRef panic_info(cg *g, const char *msg, nc_span span)
{
    uint32_t line = 0, col = 0;
    nc_source_line_col(&g->s->sources, span.file, span.lo, &line, &col);
    LLVMValueRef null = LLVMConstNull(g->ptr_ty);
    LLVMValueRef vals[6];
    if (g->o->panic_minimal) {
        vals[0] = null;
        vals[1] = LLVMConstInt(g->i64_ty, 0, 0);
        vals[2] = null;
        vals[3] = LLVMConstInt(g->i64_ty, 0, 0);
    } else {
        size_t len = strlen(msg);
        vals[0] = global_string(g, msg, len, "nova.panic.msg");
        vals[1] = LLVMConstInt(g->i64_ty, len, 0);
        vals[2] = g->file_str;
        vals[3] = LLVMConstInt(g->i64_ty, g->file_len, 0);
        if (span.file != g->m->file && span.file != NC_NO_FILE) {
            /* Code from another file: a generic instantiated here (D-063). */
            const char *file = nc_source_get(&g->s->sources, span.file)->name;
            vals[2] = global_string(g, file, strlen(file), "nova.panic.file");
            vals[3] = LLVMConstInt(g->i64_ty, strlen(file), 0);
        }
    }
    vals[4] = LLVMConstInt(g->i32_ty, line, 0);
    vals[5] = LLVMConstInt(g->i32_ty, col, 0);
    LLVMValueRef init = LLVMConstNamedStruct(g->info_ty, vals, 6);
    LLVMValueRef gv = LLVMAddGlobal(g->mod, g->info_ty, "nova.panic.site");
    LLVMSetInitializer(gv, init);
    LLVMSetGlobalConstant(gv, 1);
    LLVMSetLinkage(gv, LLVMPrivateLinkage);
    return gv;
}

/* ---- debug info -------------------------------------------------------------------- */

static void set_loc(cg *g, nc_span span)
{
    if (!g->di || !g->di_scope) return;
    uint32_t line = 0, col = 0;
    if (span.file != NC_NO_FILE) nc_source_line_col(&g->s->sources, span.file, span.lo, &line, &col);
    LLVMMetadataRef loc = LLVMDIBuilderCreateDebugLocation(g->ctx, line, col, g->di_scope, NULL);
    LLVMSetCurrentDebugLocation2(g->b, loc);
}

static void init_debug(cg *g)
{
    const char *path = nc_source_get(&g->s->sources, g->m->file)->name;
    char *a = strdup(path), *b2 = strdup(path);
    if (!a || !b2) nc_ice("codegen", "out of memory");
    const char *base = basename(a), *dir = dirname(b2);
    g->di = LLVMCreateDIBuilder(g->mod);
    g->di_file = LLVMDIBuilderCreateFile(g->di, base, strlen(base), dir, strlen(dir));
    const char *producer = "ncc (NovaC)";
    /* Until DWARF has a language code for NovaC, C11 lets debuggers show values (D-035). */
    g->di_cu = LLVMDIBuilderCreateCompileUnit(g->di, LLVMDWARFSourceLanguageC11, g->di_file, producer, strlen(producer),
                                              g->o->opt != '0', "", 0, 0, "", 0, LLVMDWARFEmissionLineTablesOnly, 0, 0, 0,
                                              "", 0, "", 0);
    LLVMAddModuleFlag(g->mod, LLVMModuleFlagBehaviorWarning, "Dwarf Version", 13,
                      LLVMValueAsMetadata(LLVMConstInt(g->i32_ty, 5, 0)));
    LLVMAddModuleFlag(g->mod, LLVMModuleFlagBehaviorWarning, "Debug Info Version", 18,
                      LLVMValueAsMetadata(LLVMConstInt(g->i32_ty, LLVMDebugMetadataVersion(), 0)));
    free(a);
    free(b2);
}

/* ---- function bodies ---------------------------------------------------------------- */

static LLVMValueRef const_value(cg *g, nc_cval v, const nc_type *t)
{
    LLVMTypeRef ty = llvm_type(g, t);
    if (nc_ty_is_bool(t)) return LLVMConstInt(ty, v.kind == NC_CV_BOOL ? v.b : v.mag != 0, 0);
    if (nc_ty_is_float(t)) return LLVMConstReal(ty, nc_cv_to_double(v));
    nc_u128 bits = v.neg ? (nc_u128)0 - v.mag : v.mag;
    if (nc_ty_bits(t) <= 64) return LLVMConstInt(ty, (uint64_t)bits, 0);
    uint64_t words[2] = {(uint64_t)bits, (uint64_t)(bits >> 64)}; /* least significant first */
    return LLVMConstIntOfArbitraryPrecision(ty, 2, words);
}

/* c"...": a private NUL-terminated constant. */
static LLVMValueRef cstring(cg *g, nc_sym str)
{
    return global_string(g, nc_sym_str(&g->s->strtab, str), nc_sym_len(&g->s->strtab, str), "nova.cstr");
}

/* The address of a place (NIR projections become GEPs). Sets *misaligned
 * if the place lies inside a @packed struct, where its natural alignment
 * cannot be assumed. */
/* Field i of a slice, optional or result at addr (nc_ty_builtin_field). */
static LLVMValueRef builtin_field_addr(cg *g, const nc_type *t, LLVMValueRef addr, uint32_t i)
{
    if (nc_ty_opt_niche(t)) return addr;                         /* the value is the whole */
    if (nc_ty_is_result(t)) {
        if (i < 2) return addr;                                  /* ok and err share offset 0 */
        return LLVMBuildStructGEP2(g->b, llvm_type(g, t), addr, 1, "");
    }
    return LLVMBuildStructGEP2(g->b, llvm_type(g, t), addr, i, "");
}

static LLVMValueRef place_addr(cg *g, const nc_place *p, bool *misaligned)
{
    *misaligned = false;
    LLVMValueRef addr = p->base == NC_PLACE_LOCAL ? g->allocas[p->id] : g->static_vals[p->id];
    const nc_type *t = nc_nir_place_base_type(g->m, g->f, p);
    for (uint32_t i = 0; i < p->nprojs; i++) {
        const nc_proj *pr = &p->projs[i];
        if (pr->kind == NC_PROJ_DEREF) {
            /* Load the pointer; its pointee is assumed aligned (NOVAC_MEMORY_MODEL.md §6.2). */
            LLVMValueRef ld = LLVMBuildLoad2(g->b, g->ptr_ty, addr, "");
            if (*misaligned) LLVMSetAlignment(ld, 1);
            addr = ld;
            *misaligned = false;
        } else if (pr->kind == NC_PROJ_FIELD) {
            if (nc_ty_is_struct(t) && t->agg->packed) *misaligned = true;
            if (nc_ty_is_struct(t)) addr = LLVMBuildStructGEP2(g->b, llvm_type(g, t), addr, pr->field, "");
            else if (nc_ty_builtin_nfields(t)) addr = builtin_field_addr(g, t, addr, pr->field);
            /* a union's fields all start at its address */
        } else {
            LLVMValueRef idx[2] = {LLVMConstInt(g->i64_ty, 0, 0),
                                   pr->index_is_const ? LLVMConstInt(g->i64_ty, pr->index, 0)
                                                      : LLVMBuildLoad2(g->b, g->i64_ty, g->allocas[pr->index_local], "")};
            /* inbounds: the index was checked against the length */
            addr = LLVMBuildInBoundsGEP2(g->b, llvm_type(g, t), addr, idx, 2, "");
        }
        t = pr->type;
    }
    return addr;
}

static uint32_t fn_index(cg *g, const nc_nir_fn *f)
{
    for (uint32_t i = 0; i < g->m->nfns; i++)
        if (g->m->fns[i] == f) return i;
    nc_ice("codegen", "function without NIR");
}

static LLVMValueRef operand(cg *g, const nc_operand *o)
{
    switch (o->kind) {
    case NC_OP_CONST: return const_value(g, o->cval, o->type);
    case NC_OP_ZERO: return LLVMConstNull(llvm_type(g, o->type));
    case NC_OP_UNDEF: return LLVMGetUndef(llvm_type(g, o->type));
    case NC_OP_CSTRING: return cstring(g, o->str);
    case NC_OP_FNADDR: return g->fn_vals[fn_index(g, o->fn)];
    case NC_OP_COPY: break;
    }
    bool misaligned;
    LLVMValueRef addr = place_addr(g, &o->place, &misaligned);
    LLVMValueRef v = LLVMBuildLoad2(g->b, llvm_type(g, o->type), addr, "");
    if (misaligned) LLVMSetAlignment(v, 1);
    return v;
}

/* NovaC's internal calling convention passes struct, union and array
 * values indirectly (NOVAC_ABI.md §6): an argument is the address of the
 * value, which the callee copies on entry, and a result is written through
 * a hidden first parameter. First-class aggregate arguments would make
 * LLVM expand large arrays element by element. */
static bool indirect(const nc_type *t)
{
    return nc_ty_is_aggregate(t);
}

/* The address of operand `o` (an aggregate): its place, or a temporary. */
static LLVMValueRef operand_addr(cg *g, const nc_operand *o);

/* Store operand `o` of type t at addr. Aggregates are copied with memcpy
 * and zeroed with memset: LLVM expands first-class aggregate loads and
 * stores element by element, which is slow for large arrays. */
static void store_operand(cg *g, const nc_operand *o, LLVMValueRef addr, bool misaligned, const nc_type *t)
{
    if (o->kind == NC_OP_UNDEF) return; /* `uninit`: leave the storage as it is */
    if (nc_ty_is_aggregate(t) && o->kind != NC_OP_CONST) {
        unsigned align = misaligned ? 1 : (unsigned)nc_ty_align(t);
        LLVMValueRef size = LLVMConstInt(g->i64_ty, nc_ty_size(t), 0);
        if (o->kind == NC_OP_ZERO) {
            LLVMBuildMemSet(g->b, addr, LLVMConstInt(LLVMInt8TypeInContext(g->ctx), 0, 0), size, align);
        } else {
            /* Places of one type are equal or disjoint, as llvm.memcpy requires. */
            bool src_misaligned;
            LLVMValueRef src = place_addr(g, &o->place, &src_misaligned);
            LLVMBuildMemCpy(g->b, addr, align, src, src_misaligned ? 1 : (unsigned)nc_ty_align(t), size);
        }
        return;
    }
    LLVMValueRef st = LLVMBuildStore(g->b, operand(g, o), addr);
    if (misaligned) LLVMSetAlignment(st, 1);
}

static LLVMValueRef operand_addr(cg *g, const nc_operand *o)
{
    if (o->kind == NC_OP_COPY) {
        bool misaligned;
        return place_addr(g, &o->place, &misaligned);
    }
    LLVMValueRef tmp = LLVMBuildAlloca(g->entry_b, llvm_type(g, o->type), "");
    store_operand(g, o, tmp, false, o->type);
    return tmp;
}

/* An aggregate rvalue: zero the destination, then store each member that
 * is not zero. */
static void store_aggregate(cg *g, const nc_rvalue *rv, LLVMValueRef addr, bool misaligned, const nc_type *t)
{
    nc_operand zero = {0};
    zero.kind = NC_OP_ZERO;
    zero.type = t;
    store_operand(g, &zero, addr, misaligned, t);
    for (uint32_t i = 0; i < rv->nelems; i++) {
        const nc_operand *m = &rv->elems[i];
        if (m->kind == NC_OP_ZERO) continue;
        LLVMValueRef ma = addr;
        bool mm = misaligned;
        if (nc_ty_is_array(t)) {
            LLVMValueRef idx[2] = {LLVMConstInt(g->i64_ty, 0, 0), LLVMConstInt(g->i64_ty, i, 0)};
            ma = LLVMBuildInBoundsGEP2(g->b, llvm_type(g, t), addr, idx, 2, "");
        } else if (nc_ty_is_struct(t)) {
            ma = LLVMBuildStructGEP2(g->b, llvm_type(g, t), addr, i, "");
            mm = mm || t->agg->packed;
        } else if (nc_ty_builtin_nfields(t)) {
            ma = builtin_field_addr(g, t, addr, i);
        }
        store_operand(g, m, ma, mm, m->type);
    }
}

/* -Ofast (D-040): flags that may change floating-point results but never
 * create poison. `nnan` and `ninf` are excluded: under them an operation
 * producing NaN or infinity yields poison, and a check that branches on it
 * is undefined behaviour, which safe code must never reach (D-016). */
static LLVMValueRef fast(cg *g, LLVMValueRef v)
{
    if (g->o->fast_math && LLVMCanValueUseFastMathFlags(v))
        LLVMSetFastMathFlags(v, LLVMFastMathAllowReassoc | LLVMFastMathNoSignedZeros | LLVMFastMathAllowReciprocal |
                                    LLVMFastMathAllowContract | LLVMFastMathApproxFunc);
    return v;
}

static LLVMValueRef binary(cg *g, nc_nir_binop op, const nc_operand *oa, const nc_operand *ob)
{
    LLVMValueRef a = operand(g, oa), b = operand(g, ob);
    const nc_type *t = oa->type;
    bool flt = nc_ty_is_float(t), sgn = nc_ty_is_signed(t);
    LLVMBuilderRef B = g->b;
    if (flt) {
        switch (op) {
        case NC_NB_ADD: return fast(g, LLVMBuildFAdd(B, a, b, ""));
        case NC_NB_SUB: return fast(g, LLVMBuildFSub(B, a, b, ""));
        case NC_NB_MUL: return fast(g, LLVMBuildFMul(B, a, b, ""));
        case NC_NB_DIV: return fast(g, LLVMBuildFDiv(B, a, b, ""));
        /* Ordered comparisons are false when either operand is NaN; `!=` is true. */
        case NC_NB_EQ: return fast(g, LLVMBuildFCmp(B, LLVMRealOEQ, a, b, ""));
        case NC_NB_NE: return fast(g, LLVMBuildFCmp(B, LLVMRealUNE, a, b, ""));
        case NC_NB_LT: return fast(g, LLVMBuildFCmp(B, LLVMRealOLT, a, b, ""));
        case NC_NB_LE: return fast(g, LLVMBuildFCmp(B, LLVMRealOLE, a, b, ""));
        case NC_NB_GT: return fast(g, LLVMBuildFCmp(B, LLVMRealOGT, a, b, ""));
        case NC_NB_GE: return fast(g, LLVMBuildFCmp(B, LLVMRealOGE, a, b, ""));
        default: nc_ice("codegen", "invalid floating-point operation");
        }
    }
    switch (op) {
    case NC_NB_ADD: return LLVMBuildAdd(B, a, b, "");
    case NC_NB_SUB: return LLVMBuildSub(B, a, b, "");
    case NC_NB_MUL: return LLVMBuildMul(B, a, b, "");
    case NC_NB_DIV: return sgn ? LLVMBuildSDiv(B, a, b, "") : LLVMBuildUDiv(B, a, b, "");
    case NC_NB_REM: return sgn ? LLVMBuildSRem(B, a, b, "") : LLVMBuildURem(B, a, b, "");
    case NC_NB_SHL: return LLVMBuildShl(B, a, b, "");
    case NC_NB_SHR: return sgn ? LLVMBuildAShr(B, a, b, "") : LLVMBuildLShr(B, a, b, "");
    case NC_NB_AND: return LLVMBuildAnd(B, a, b, "");
    case NC_NB_OR: return LLVMBuildOr(B, a, b, "");
    case NC_NB_XOR: return LLVMBuildXor(B, a, b, "");
    case NC_NB_EQ: return LLVMBuildICmp(B, LLVMIntEQ, a, b, "");
    case NC_NB_NE: return LLVMBuildICmp(B, LLVMIntNE, a, b, "");
    case NC_NB_LT: return LLVMBuildICmp(B, sgn ? LLVMIntSLT : LLVMIntULT, a, b, "");
    case NC_NB_LE: return LLVMBuildICmp(B, sgn ? LLVMIntSLE : LLVMIntULE, a, b, "");
    case NC_NB_GT: return LLVMBuildICmp(B, sgn ? LLVMIntSGT : LLVMIntUGT, a, b, "");
    case NC_NB_GE: return LLVMBuildICmp(B, sgn ? LLVMIntSGE : LLVMIntUGE, a, b, "");
    }
    nc_ice("codegen", "invalid integer operation");
}

static LLVMValueRef cast(cg *g, nc_cast_kind k, const nc_operand *oa, const nc_type *to)
{
    LLVMValueRef a = operand(g, oa);
    const nc_type *from = oa->type;
    LLVMTypeRef ty = llvm_type(g, to);
    switch (k) {
    case NC_CAST_INT_RESIZE: {
        unsigned fb = nc_ty_bits(from), tb = nc_ty_bits(to);
        if (fb == tb) return a;
        if (tb < fb) return LLVMBuildTrunc(g->b, a, ty, "");
        return nc_ty_is_signed(from) ? LLVMBuildSExt(g->b, a, ty, "") : LLVMBuildZExt(g->b, a, ty, "");
    }
    case NC_CAST_INT_TO_FLOAT:
        return nc_ty_is_signed(from) ? LLVMBuildSIToFP(g->b, a, ty, "") : LLVMBuildUIToFP(g->b, a, ty, "");
    case NC_CAST_FLOAT_TO_INT: /* the range was checked: no poison */
        return nc_ty_is_signed(to) ? LLVMBuildFPToSI(g->b, a, ty, "") : LLVMBuildFPToUI(g->b, a, ty, "");
    case NC_CAST_FLOAT_RESIZE:
        if (from == to) return a;
        return to->prim == NC_PRIM_F64 ? LLVMBuildFPExt(g->b, a, ty, "") : LLVMBuildFPTrunc(g->b, a, ty, "");
    case NC_CAST_BOOL_TO_INT: return LLVMBuildZExt(g->b, a, ty, "");
    case NC_CAST_NOP: return a;
    case NC_CAST_PTR_TO_INT: return LLVMBuildPtrToInt(g->b, a, ty, "");
    case NC_CAST_INT_TO_PTR: return LLVMBuildIntToPtr(g->b, a, ty, "");
    case NC_CAST_BITCAST: return LLVMBuildBitCast(g->b, a, ty, "");
    }
    nc_ice("codegen", "invalid cast");
}

static LLVMValueRef overflow_intrinsic(cg *g, nc_nir_binop op, const nc_type *t, LLVMTypeRef *fty)
{
    const char *name = nc_ty_is_signed(t)
                           ? (op == NC_NB_ADD ? "llvm.sadd.with.overflow" : op == NC_NB_SUB ? "llvm.ssub.with.overflow" : "llvm.smul.with.overflow")
                           : (op == NC_NB_ADD ? "llvm.uadd.with.overflow" : op == NC_NB_SUB ? "llvm.usub.with.overflow" : "llvm.umul.with.overflow");
    unsigned id = LLVMLookupIntrinsicID(name, strlen(name));
    LLVMTypeRef it = llvm_type(g, t);
    *fty = LLVMIntrinsicGetType(g->ctx, id, &it, 1);
    return LLVMGetIntrinsicDeclaration(g->mod, id, &it, 1);
}

/* Checked i128 multiplication without llvm.smul.with.overflow.i128, which
 * LLVM 18 lowers to compiler-rt's __muloti4 on AArch64 and RISC-V, a routine
 * libgcc lacks (D-076). The magnitudes are multiplied with the unsigned
 * intrinsic (expanded inline, or __multi3 on RISC-V, as a plain i128
 * multiplication is); the product overflows when that does or when it
 * exceeds 2^127 - 1, or 2^127 for a negative result. */
static LLVMValueRef checked_smul128(cg *g, LLVMValueRef a, LLVMValueRef b, LLVMValueRef *overflow)
{
    LLVMTypeRef it = LLVMInt128TypeInContext(g->ctx);
    LLVMValueRef zero = LLVMConstInt(it, 0, 0);
    LLVMValueRef na = LLVMBuildICmp(g->b, LLVMIntSLT, a, zero, "");
    LLVMValueRef nb = LLVMBuildICmp(g->b, LLVMIntSLT, b, zero, "");
    LLVMValueRef ua = LLVMBuildSelect(g->b, na, LLVMBuildSub(g->b, zero, a, ""), a, "");
    LLVMValueRef ub = LLVMBuildSelect(g->b, nb, LLVMBuildSub(g->b, zero, b, ""), b, "");
    const char *name = "llvm.umul.with.overflow";
    unsigned id = LLVMLookupIntrinsicID(name, strlen(name));
    LLVMTypeRef fty = LLVMIntrinsicGetType(g->ctx, id, &it, 1);
    LLVMValueRef fn = LLVMGetIntrinsicDeclaration(g->mod, id, &it, 1);
    LLVMValueRef args[2] = {ua, ub};
    LLVMValueRef pair = LLVMBuildCall2(g->b, fty, fn, args, 2, "");
    LLVMValueRef mag = LLVMBuildExtractValue(g->b, pair, 0, "");
    LLVMValueRef neg = LLVMBuildXor(g->b, na, nb, "");
    uint64_t max_pos[2] = {UINT64_MAX, INT64_MAX}, min_mag[2] = {0, (uint64_t)1 << 63};
    LLVMValueRef limit = LLVMBuildSelect(g->b, neg, LLVMConstIntOfArbitraryPrecision(it, 2, min_mag),
                                         LLVMConstIntOfArbitraryPrecision(it, 2, max_pos), "");
    LLVMValueRef too_big = LLVMBuildICmp(g->b, LLVMIntUGT, mag, limit, "");
    *overflow = LLVMBuildOr(g->b, LLVMBuildExtractValue(g->b, pair, 1, ""), too_big, "");
    return LLVMBuildMul(g->b, a, b, "");
}

static unsigned attr_kind(const char *name)
{
    return LLVMGetEnumAttributeKindForName(name, strlen(name));
}

/* ---- inline assembly (D-028) ---------------------------------------------------------- */

typedef struct strbuf {
    char *p;
    size_t len, cap;
} strbuf;

static void sb_putc(strbuf *b, char c)
{
    if (b->len + 2 > b->cap) {
        b->cap = b->cap ? b->cap * 2 : 128;
        b->p = nc_xrealloc(b->p, b->cap);
    }
    b->p[b->len++] = c;
    b->p[b->len] = '\0';
}

static void sb_puts(strbuf *b, const char *s)
{
    while (*s) sb_putc(b, *s++);
}

/* A GCC constraint body (after '=' or '+') in LLVM's spelling. */
/* GCC constraint -> LLVM: x86's register letters become `{ax}` etc.; an
 * explicit `{reg}` (any target) is copied as written. */
static void sb_constraint(strbuf *b, const char *c, bool x86)
{
    for (; *c; c++) {
        if (*c == '{') {
            const char *end = strchr(c, '}');
            if (!end) end = c + strlen(c) - 1;
            for (; c <= end; c++) sb_putc(b, *c);
            c--;
            continue;
        }
        if (!x86) {
            sb_putc(b, *c);
            continue;
        }
        switch (*c) {
        case 'a': sb_puts(b, "{ax}"); break;
        case 'b': sb_puts(b, "{bx}"); break;
        case 'c': sb_puts(b, "{cx}"); break;
        case 'd': sb_puts(b, "{dx}"); break;
        case 'S': sb_puts(b, "{si}"); break;
        case 'D': sb_puts(b, "{di}"); break;
        default: sb_putc(b, *c); break;
        }
    }
}

/* GCC template -> LLVM: %N -> $N, %[name] -> $K, %kN -> ${N:k}, %% -> %,
 * %= -> ${:uid}, and a literal '$' doubled. */
static void sb_template(strbuf *b, const nc_nir_asm *a, nc_session *s)
{
    for (const char *q = a->tmpl; *q; q++) {
        if (*q == '$') {
            sb_puts(b, "$$");
            continue;
        }
        if (*q != '%') {
            sb_putc(b, *q);
            continue;
        }
        q++;
        if (*q == '%') {
            sb_putc(b, '%');
            continue;
        }
        if (*q == '=') {
            sb_puts(b, "${:uid}");
            continue;
        }
        char mod = 0;
        if (*q && strchr("bhwkqcnPaVHlz", *q) && ((q[1] >= '0' && q[1] <= '9') || q[1] == '[')) mod = *q++;
        unsigned long k = 0;
        if (*q == '[') {
            const char *end = strchr(q, ']');
            nc_sym name = nc_intern(&s->strtab, q + 1, (size_t)(end - q - 1));
            for (uint32_t i = 0; i < a->nouts; i++)
                if (a->out_names[i] == name) k = i;
            for (uint32_t i = 0; i < a->nins; i++)
                if (a->in_names[i] == name) k = a->nouts + i;
            q = end;
        } else {
            k = strtoul(q, (char **)&q, 10);
            q--;
        }
        char tmp[32];
        if (mod) snprintf(tmp, sizeof tmp, "${%lu:%c}", k, mod);
        else snprintf(tmp, sizeof tmp, "$%lu", k);
        sb_puts(b, tmp);
    }
}

static void gen_asm(cg *g, const nc_nir_asm *a)
{
    bool x86 = strncmp(g->o->target->name, "x86_64", 6) == 0;
    strbuf cons = {0}, tmpl = {0};
    unsigned cap = a->nouts * 2 + a->nins + 2;
    LLVMValueRef *args = nc_xcalloc(cap, sizeof *args);
    LLVMTypeRef *arg_tys = nc_xcalloc(cap, sizeof *arg_tys);
    LLVMTypeRef *elem_tys = nc_xcalloc(cap, sizeof *elem_tys); /* indirect ("*m") arguments */
    LLVMTypeRef *out_tys = nc_xcalloc(a->nouts + 1, sizeof *out_tys);
    int *out_reg = nc_xcalloc(a->nouts + 1, sizeof *out_reg);
    unsigned nargs = 0, nreg = 0;
    bool misaligned;
    for (uint32_t k = 0; k < a->nouts; k++) {
        const char *c = a->out_cons[k] + 1;
        if (cons.len) sb_putc(&cons, ',');
        if (strchr(c, 'm')) { /* memory output: by address */
            sb_puts(&cons, "=*");
            sb_constraint(&cons, c, x86);
            args[nargs] = place_addr(g, &a->outs[k], &misaligned);
            arg_tys[nargs] = g->ptr_ty;
            elem_tys[nargs++] = llvm_type(g, a->outs[k].type);
            out_reg[k] = -1;
        } else {
            sb_putc(&cons, '=');
            sb_constraint(&cons, c, x86);
            out_reg[k] = (int)nreg;
            out_tys[nreg++] = llvm_type(g, a->outs[k].type);
        }
    }
    for (uint32_t i = 0; i < a->nins; i++) {
        const char *c = a->in_cons[i];
        if (cons.len) sb_putc(&cons, ',');
        if (strchr(c, 'm')) {
            sb_putc(&cons, '*');
            sb_constraint(&cons, c, x86);
            args[nargs] = place_addr(g, &a->ins[i].place, &misaligned);
            arg_tys[nargs] = g->ptr_ty;
            elem_tys[nargs++] = llvm_type(g, a->ins[i].type);
        } else {
            sb_constraint(&cons, c, x86);
            args[nargs] = operand(g, &a->ins[i]);
            arg_tys[nargs] = LLVMTypeOf(args[nargs]);
            nargs++;
        }
    }
    for (uint32_t k = 0; k < a->nouts; k++) { /* "+r": an input tied to output k */
        if (a->out_cons[k][0] != '+' || out_reg[k] < 0) continue;
        char tie[16];
        snprintf(tie, sizeof tie, ",%u", k);
        sb_puts(&cons, tie);
        args[nargs] = LLVMBuildLoad2(g->b, out_tys[out_reg[k]], place_addr(g, &a->outs[k], &misaligned), "");
        arg_tys[nargs++] = out_tys[out_reg[k]];
    }
    for (uint32_t i = 0; i < a->nclobbers; i++) {
        const char *cl = a->clobbers[i];
        /* x86: the flags are always clobbered below; RISC-V has no flags. */
        if (strcmp(cl, "cc") == 0 && strncmp(g->o->target->name, "aarch64", 7) != 0) continue;
        if (cons.len) sb_putc(&cons, ',');
        sb_puts(&cons, "~{");
        sb_puts(&cons, cl);
        sb_putc(&cons, '}');
    }
    if (x86) sb_puts(&cons, cons.len ? ",~{dirflag},~{fpsr},~{flags}" : "~{dirflag},~{fpsr},~{flags}");
    sb_template(&tmpl, a, g->s);
    if (!tmpl.p) sb_puts(&tmpl, "");
    LLVMTypeRef ret = nreg == 0 ? LLVMVoidTypeInContext(g->ctx)
                      : nreg == 1 ? out_tys[0]
                                  : LLVMStructTypeInContext(g->ctx, out_tys, nreg, 0);
    LLVMTypeRef fty = LLVMFunctionType(ret, arg_tys, nargs, 0);
    /* GCC treats an asm without outputs as volatile. */
    LLVMValueRef asmv = LLVMGetInlineAsm(fty, tmpl.p, tmpl.len, cons.p, cons.len, a->is_volatile || nreg == 0, 0,
                                         LLVMInlineAsmDialectATT, 0);
    LLVMValueRef call = LLVMBuildCall2(g->b, fty, asmv, args, nargs, "");
    for (unsigned i = 0; i < nargs; i++)
        if (elem_tys[i])
            LLVMAddCallSiteAttribute(call, i + 1, LLVMCreateTypeAttribute(g->ctx, attr_kind("elementtype"), elem_tys[i]));
    for (uint32_t k = 0; k < a->nouts; k++) {
        if (out_reg[k] < 0) continue;
        LLVMValueRef v = nreg == 1 ? call : LLVMBuildExtractValue(g->b, call, (unsigned)out_reg[k], "");
        LLVMValueRef st = LLVMBuildStore(g->b, v, place_addr(g, &a->outs[k], &misaligned));
        if (misaligned) LLVMSetAlignment(st, 1);
    }
    free(args);
    free(arg_tys);
    free(elem_tys);
    free(out_tys);
    free(out_reg);
    free(cons.p);
    free(tmpl.p);
}

/* The atomic operations (D-070; NOVAC_MEMORY_MODEL.md §8.1). Every access
 * is naturally aligned: the pointer must be aligned to the type's size. */
static LLVMAtomicOrdering llvm_ordering(uint8_t o)
{
    switch ((nc_ordering)o) {
    case NC_ORD_RELAXED: return LLVMAtomicOrderingMonotonic;
    case NC_ORD_ACQUIRE: return LLVMAtomicOrderingAcquire;
    case NC_ORD_RELEASE: return LLVMAtomicOrderingRelease;
    case NC_ORD_ACQ_REL: return LLVMAtomicOrderingAcquireRelease;
    case NC_ORD_SEQ_CST: return LLVMAtomicOrderingSequentiallyConsistent;
    }
    nc_ice("codegen", "invalid memory ordering");
}

static void gen_atomic(cg *g, const nc_nir_stmt *st)
{
    bool unused;
    LLVMAtomicOrdering ord = llvm_ordering(st->order);
    switch ((nc_nir_atomic)st->atomic) {
    case NC_AT_FENCE:
    case NC_AT_COMPILER_FENCE:
        LLVMBuildFence(g->b, ord, st->atomic == NC_AT_COMPILER_FENCE, "");
        return;
    case NC_AT_STORE: {
        const nc_type *t = st->dest.type;
        LLVMValueRef s = LLVMBuildStore(g->b, operand(g, &st->rv.a), place_addr(g, &st->dest, &unused));
        LLVMSetOrdering(s, ord);
        LLVMSetAlignment(s, (unsigned)nc_ty_size(t));
        return;
    }
    case NC_AT_LOAD:
    case NC_AT_RMW:
    case NC_AT_CAS: break;
    default: nc_ice("codegen", "invalid atomic operation");
    }
    const nc_type *t = st->rv.a.type;
    unsigned align = (unsigned)nc_ty_size(t);
    LLVMValueRef addr = place_addr(g, &st->rv.a.place, &unused);
    LLVMValueRef v;
    if (st->atomic == NC_AT_LOAD) {
        v = LLVMBuildLoad2(g->b, llvm_type(g, t), addr, "");
        LLVMSetOrdering(v, ord);
        LLVMSetAlignment(v, align);
    } else if (st->atomic == NC_AT_RMW) {
        static const LLVMAtomicRMWBinOp ops[] = {LLVMAtomicRMWBinOpXchg, LLVMAtomicRMWBinOpAdd, LLVMAtomicRMWBinOpSub,
                                                 LLVMAtomicRMWBinOpAnd,  LLVMAtomicRMWBinOpOr,  LLVMAtomicRMWBinOpXor};
        v = LLVMBuildAtomicRMW(g->b, ops[st->rmw], addr, operand(g, &st->rv.b), ord, 0);
        LLVMSetAlignment(v, align);
    } else {
        LLVMValueRef pair = LLVMBuildAtomicCmpXchg(g->b, addr, operand(g, &st->rv.b), operand(g, &st->rv.elems[0]), ord,
                                                   llvm_ordering(st->order2), 0);
        LLVMSetAlignment(pair, align);
        v = LLVMBuildExtractValue(g->b, pair, 0, "");
    }
    LLVMBuildStore(g->b, v, place_addr(g, &st->dest, &unused));
}

static void gen_stmt(cg *g, const nc_nir_stmt *st)
{
    if (st->kind == NC_ST_ASM) {
        set_loc(g, st->span);
        gen_asm(g, st->asm_);
        return;
    }
    if (st->kind == NC_ST_DROP) nc_ice("codegen", "a drop reached code generation without elaboration");
    set_loc(g, st->span);
    if (st->atomic) {
        gen_atomic(g, st);
        return;
    }
    const nc_type *dt = st->dest.type;
    LLVMValueRef v;
    if (st->kind == NC_ST_CHECKED) {
        LLVMTypeRef fty;
        LLVMValueRef args[2] = {operand(g, &st->rv.a), operand(g, &st->rv.b)};
        if (st->op == NC_NB_MUL && nc_ty_is_signed(dt) && nc_ty_bits(dt) == 128) {
            LLVMValueRef ovf;
            v = checked_smul128(g, args[0], args[1], &ovf);
            LLVMBuildStore(g->b, ovf, g->allocas[st->flag]);
        } else {
            LLVMValueRef fn = overflow_intrinsic(g, st->op, dt, &fty);
            LLVMValueRef pair = LLVMBuildCall2(g->b, fty, fn, args, 2, "");
            LLVMBuildStore(g->b, LLVMBuildExtractValue(g->b, pair, 1, ""), g->allocas[st->flag]);
            v = LLVMBuildExtractValue(g->b, pair, 0, "");
        }
    } else {
        switch (st->rv.kind) {
        case NC_RV_USE:
            if (nc_ty_is_aggregate(dt)) {
                bool misaligned;
                LLVMValueRef addr = place_addr(g, &st->dest, &misaligned);
                store_operand(g, &st->rv.a, addr, misaligned, dt);
                return;
            }
            if (st->rv.a.kind == NC_OP_UNDEF) return;
            v = operand(g, &st->rv.a);
            if (st->is_volatile && st->rv.a.kind == NC_OP_COPY && st->rv.a.place.nprojs && LLVMIsALoadInst(v))
                LLVMSetVolatile(v, 1); /* volatile_load */
            break;
        case NC_RV_BINARY: v = binary(g, st->rv.binop, &st->rv.a, &st->rv.b); break;
        case NC_RV_UNARY: {
            LLVMValueRef a = operand(g, &st->rv.a);
            if (st->rv.unop == NC_NU_NEG_FLOAT) v = fast(g, LLVMBuildFNeg(g->b, a, ""));
            else v = LLVMBuildXor(g->b, a, LLVMConstAllOnes(LLVMTypeOf(a)), ""); /* ! on i1, ~ on iN */
            break;
        }
        case NC_RV_CAST: v = cast(g, st->rv.cast, &st->rv.a, dt); break;
        case NC_RV_ADDR: {
            bool unused;
            v = place_addr(g, &st->rv.a.place, &unused);
            break;
        }
        case NC_RV_PTR_OFFSET: {
            /* Plain (wrapping) GEP: no inbounds assumption is made. */
            LLVMValueRef p = operand(g, &st->rv.a), n = operand(g, &st->rv.b);
            if (st->rv.binop == NC_NB_SUB) n = LLVMBuildNeg(g->b, n, "");
            v = LLVMBuildGEP2(g->b, llvm_type(g, st->rv.a.type->elem), p, &n, 1, "");
            break;
        }
        case NC_RV_PTR_DIFF: {
            /* Not LLVMBuildPtrDiff2, whose exact division is poison for a
             * difference that is not a multiple of the element size. */
            LLVMValueRef a = LLVMBuildPtrToInt(g->b, operand(g, &st->rv.a), g->i64_ty, "");
            LLVMValueRef b = LLVMBuildPtrToInt(g->b, operand(g, &st->rv.b), g->i64_ty, "");
            LLVMValueRef size = LLVMConstInt(g->i64_ty, nc_ty_size(st->rv.a.type->elem), 0);
            v = LLVMBuildSDiv(g->b, LLVMBuildSub(g->b, a, b, ""), size, "");
            break;
        }
        case NC_RV_AGGREGATE: {
            bool misaligned;
            LLVMValueRef addr = place_addr(g, &st->dest, &misaligned);
            store_aggregate(g, &st->rv, addr, misaligned, dt);
            return;
        }
        default: nc_ice("codegen", "invalid rvalue");
        }
    }
    bool misaligned;
    LLVMValueRef st_i = LLVMBuildStore(g->b, v, place_addr(g, &st->dest, &misaligned));
    if (misaligned) LLVMSetAlignment(st_i, 1);
    if (st->is_volatile && st->dest.nprojs) LLVMSetVolatile(st_i, 1); /* volatile_store */
}

/* ---- the C calling convention (NOVAC_ABI.md §5, target/abi.h) ---------------------------- */

static LLVMTypeRef piece_type(cg *g, const nc_abi_piece *pc)
{
    switch (pc->kind) {
    case NC_PIECE_INT: return LLVMIntTypeInContext(g->ctx, pc->size * 8);
    case NC_PIECE_F32: return LLVMFloatTypeInContext(g->ctx);
    case NC_PIECE_F64: return LLVMDoubleTypeInContext(g->ctx);
    case NC_PIECE_F32X2: return LLVMVectorType(LLVMFloatTypeInContext(g->ctx), 2);
    }
    nc_ice("codegen", "invalid ABI piece");
}

/* The single LLVM value a COERCE argument or result is (1 piece, an array,
 * or for results a literal struct); NULL when the pieces are separate
 * arguments. */
static LLVMTypeRef coerce_type(cg *g, const nc_abi_arg *a, bool is_ret)
{
    if (a->npieces == 1) return piece_type(g, &a->pieces[0]);
    if (a->as_array) return LLVMArrayType2(piece_type(g, &a->pieces[0]), a->npieces);
    if (!is_ret) return NULL;
    LLVMTypeRef ts[4];
    for (unsigned i = 0; i < a->npieces; i++) ts[i] = piece_type(g, &a->pieces[i]);
    return LLVMStructTypeInContext(g->ctx, ts, a->npieces, 0);
}


typedef struct c_sig {
    LLVMTypeRef ty;
    /* LLVM parameter index of NovaC parameter i (its first one when split) */
    unsigned *first;
} c_sig;

static void add_ext(cg *g, LLVMValueRef fn_or_call, bool call, unsigned idx, nc_abi_ext ext)
{
    if (ext == NC_EXT_NONE) return;
    LLVMAttributeRef at = LLVMCreateEnumAttribute(g->ctx, attr_kind(ext == NC_EXT_SIGN ? "signext" : "zeroext"), 0);
    if (call) LLVMAddCallSiteAttribute(fn_or_call, idx, at);
    else LLVMAddAttributeAtIndex(fn_or_call, idx, at);
}

/* The signature of a function or function pointer: what the C ABI helpers need. */
typedef struct fn_shape {
    const nc_type *ret;
    const nc_type *const *params;
    uint32_t nparams;
    bool variadic;
} fn_shape;

static fn_shape shape_of_fn(const nc_nir_fn *f)
{
    fn_shape sh = {f->ret, (const nc_type *const *)f->info->params, f->nparams, f->info->variadic};
    return sh;
}

static fn_shape shape_of_type(const nc_type *ft)
{
    fn_shape sh = {ft->elem, ft->params, ft->nparams, ft->fn_variadic};
    return sh;
}

/* The LLVM type of a NovaC-convention function: an aggregate result is
 * written through a leading pointer, aggregate parameters are passed by
 * address. */
static LLVMTypeRef nova_fn_type(cg *g, const fn_shape *f)
{
    bool sret = indirect(f->ret);
    LLVMTypeRef *ps = nc_xcalloc(f->nparams + 1, sizeof *ps);
    if (sret) ps[0] = g->ptr_ty;
    for (uint32_t p = 0; p < f->nparams; p++)
        ps[p + sret] = indirect(f->params[p]) ? g->ptr_ty : llvm_type(g, f->params[p]);
    LLVMTypeRef ty = LLVMFunctionType(sret ? LLVMVoidTypeInContext(g->ctx) : llvm_type(g, f->ret), ps, f->nparams + sret, 0);
    free(ps);
    return ty;
}

/* What the borrow rules let LLVM assume of a reference parameter of a
 * NovaC-convention function, for the duration of the call (D-074;
 * NOVAC_MEMORY_MODEL.md §4.1, §6.2): it is non-null, aligned and
 * dereferenceable; an exclusive `T&` is the only way the callee reaches its
 * place (`noalias`); a shared `const T&` place is not written by anyone
 * (`noalias readonly`) unless its type is interior-mutable (D-070), whose
 * place other threads and other references may write. */
static void ref_param_attrs(cg *g, LLVMValueRef fn, const fn_shape *f)
{
    unsigned base = indirect(f->ret) ? 2 : 1;
    for (uint32_t p = 0; p < f->nparams; p++) {
        const nc_type *t = f->params[p];
        if (!nc_ty_is_ref(t)) continue;
        unsigned idx = base + p;
        const nc_type *e = t->elem;
        LLVMAddAttributeAtIndex(fn, idx, LLVMCreateEnumAttribute(g->ctx, attr_kind("nonnull"), 0));
        bool laid_out = nc_ty_is_sized(e) && !((nc_ty_is_struct(e) || nc_ty_is_union(e)) && e->agg->opaque);
        if (laid_out) {
            LLVMAddAttributeAtIndex(fn, idx, LLVMCreateEnumAttribute(g->ctx, attr_kind("align"), nc_ty_align(e)));
            uint64_t size = nc_ty_size(e);
            if (size)
                LLVMAddAttributeAtIndex(fn, idx, LLVMCreateEnumAttribute(g->ctx, attr_kind("dereferenceable"), size));
        }
        if (t->pointee_const && nc_ty_is_interior(e)) continue;
        LLVMAddAttributeAtIndex(fn, idx, LLVMCreateEnumAttribute(g->ctx, attr_kind("noalias"), 0));
        if (t->pointee_const)
            LLVMAddAttributeAtIndex(fn, idx, LLVMCreateEnumAttribute(g->ctx, attr_kind("readonly"), 0));
    }
}

/* Attributes of a C function, on its declaration or on a call. */
static void c_attrs(cg *g, const fn_shape *f, const nc_abi_fn *abi, const unsigned *first, LLVMValueRef v, bool call)
{
    void (*add)(LLVMValueRef, LLVMAttributeIndex, LLVMAttributeRef) = call ? LLVMAddCallSiteAttribute : LLVMAddAttributeAtIndex;
    if (abi->ret.kind == NC_ABI_DIRECT) add_ext(g, v, call, LLVMAttributeReturnIndex, abi->ret.ext);
    if (abi->ret.kind == NC_ABI_INDIRECT)
        add(v, 1, LLVMCreateTypeAttribute(g->ctx, attr_kind("sret"), llvm_type(g, f->ret)));
    for (unsigned i = 0; i < abi->nparams; i++) {
        const nc_abi_arg *a = &abi->params[i];
        unsigned idx = first[i] + 1;
        const nc_type *pt = f->params[i];
        if (a->kind == NC_ABI_DIRECT) add_ext(g, v, call, idx, a->ext);
        if (a->kind == NC_ABI_INDIRECT && a->byval) {
            add(v, idx, LLVMCreateTypeAttribute(g->ctx, attr_kind("byval"), llvm_type(g, pt)));
            add(v, idx, LLVMCreateEnumAttribute(g->ctx, attr_kind("align"), nc_ty_align(pt) > 8 ? nc_ty_align(pt) : 8));
        }
        if (a->kind == NC_ABI_COERCE && a->align_stack)
            add(v, idx, LLVMCreateEnumAttribute(g->ctx, attr_kind("alignstack"), a->align_stack));
    }
}

static c_sig c_signature(cg *g, const fn_shape *f, nc_abi_fn *abi)
{
    c_sig sig;
    unsigned cap = f->nparams * 4 + 2;
    LLVMTypeRef *ps = nc_xcalloc(cap, sizeof *ps);
    sig.first = nc_xcalloc(f->nparams + 1, sizeof *sig.first);
    unsigned n = 0;
    LLVMTypeRef ret;
    switch (abi->ret.kind) {
    case NC_ABI_VOID: ret = LLVMVoidTypeInContext(g->ctx); break;
    case NC_ABI_DIRECT: ret = llvm_type(g, f->ret); break;
    case NC_ABI_COERCE: ret = coerce_type(g, &abi->ret, true); break;
    case NC_ABI_INDIRECT:
    default:
        ret = LLVMVoidTypeInContext(g->ctx);
        ps[n++] = g->ptr_ty;
        break;
    }
    for (unsigned i = 0; i < f->nparams; i++) {
        const nc_abi_arg *a = &abi->params[i];
        sig.first[i] = n;
        switch (a->kind) {
        case NC_ABI_DIRECT: ps[n++] = llvm_type(g, f->params[i]); break;
        case NC_ABI_INDIRECT: ps[n++] = g->ptr_ty; break;
        case NC_ABI_COERCE: {
            LLVMTypeRef one = coerce_type(g, a, false);
            if (one) ps[n++] = one;
            else
                for (unsigned k = 0; k < a->npieces; k++) ps[n++] = piece_type(g, &a->pieces[k]);
            break;
        }
        default: break;
        }
    }
    sig.ty = LLVMFunctionType(ret, ps, n, f->variadic);
    free(ps);
    return sig;
}

/* An 8-aligned scratch slot for moving an aggregate of type t between its
 * memory form and its pieces. Pieces may extend past a small aggregate
 * (a 3-byte struct passed as i64), and an AArch64 HFA may be 32 bytes. */
static unsigned slot_words(const nc_type *t, const nc_abi_arg *a)
{
    uint64_t bytes = nc_ty_size(t);
    for (unsigned k = 0; k < a->npieces; k++)
        if (a->pieces[k].offset + 8u > bytes) bytes = a->pieces[k].offset + 8u;
    return (unsigned)((bytes + 7) / 8);
}

static LLVMValueRef coerce_slot(cg *g, LLVMBuilderRef b, const nc_type *t, const nc_abi_arg *a)
{
    LLVMValueRef slot = LLVMBuildAlloca(b, LLVMArrayType2(g->i64_ty, slot_words(t, a)), "abi.tmp");
    LLVMSetAlignment(slot, 8);
    return slot;
}

static void zero_slot(cg *g, LLVMValueRef slot, const nc_type *t, const nc_abi_arg *a)
{
    LLVMBuildStore(g->b, LLVMConstNull(LLVMArrayType2(g->i64_ty, slot_words(t, a))), slot);
}

static LLVMValueRef at_offset(cg *g, LLVMValueRef base, unsigned off)
{
    if (!off) return base;
    LLVMValueRef idx = LLVMConstInt(g->i64_ty, off, 0);
    return LLVMBuildGEP2(g->b, LLVMInt8TypeInContext(g->ctx), base, &idx, 1, "");
}

/* Load the pieces of the aggregate at `slot` into args (n of them, or one
 * when `one` is non-NULL). */
static unsigned load_pieces(cg *g, const nc_abi_arg *a, LLVMValueRef slot, LLVMTypeRef one, LLVMValueRef *args)
{
    if (one) {
        args[0] = LLVMBuildLoad2(g->b, one, slot, "");
        LLVMSetAlignment(args[0], 8);
        return 1;
    }
    for (unsigned k = 0; k < a->npieces; k++) {
        args[k] = LLVMBuildLoad2(g->b, piece_type(g, &a->pieces[k]), at_offset(g, slot, a->pieces[k].offset), "");
        LLVMSetAlignment(args[k], a->pieces[k].offset % 8 ? 4 : 8);
    }
    return a->npieces;
}

/* A call to a C function: fv of LLVM type fty, with signature callee. */
static void gen_c_call(cg *g, const nc_terminator *t, const fn_shape *callee, const nc_abi_fn *abi, LLVMTypeRef fty,
                       LLVMValueRef fv)
{
    unsigned cap = t->nargs * 4 + 2, n = 0;
    LLVMValueRef *args = nc_xcalloc(cap, sizeof *args);
    unsigned *first = nc_xcalloc(t->nargs + 1, sizeof *first);
    nc_abi_arg *vabi = nc_xcalloc(t->nargs + 1, sizeof *vabi);
    if (abi->ret.kind == NC_ABI_INDIRECT) args[n++] = g->allocas[t->dest];
    for (uint32_t i = 0; i < t->nargs; i++) {
        const nc_operand *o = &t->args[i];
        first[i] = n;
        if (i >= callee->nparams) { /* variadic: scalars only (sema, E7033) */
            vabi[i] = nc_abi_classify_variadic(g->o->target, o->type);
            args[n++] = operand(g, o);
            continue;
        }
        const nc_abi_arg *a = &abi->params[i];
        if (a->kind == NC_ABI_DIRECT) {
            args[n++] = operand(g, o);
        } else if (a->kind == NC_ABI_INDIRECT) {
            /* byval: the callee gets its own copy; otherwise the caller makes it */
            LLVMValueRef src = operand_addr(g, o);
            if (a->byval) {
                args[n++] = src;
            } else {
                LLVMValueRef copy = LLVMBuildAlloca(g->entry_b, llvm_type(g, o->type), "abi.copy");
                LLVMBuildMemCpy(g->b, copy, (unsigned)nc_ty_align(o->type), src, (unsigned)nc_ty_align(o->type),
                                LLVMConstInt(g->i64_ty, nc_ty_size(o->type), 0));
                args[n++] = copy;
            }
        } else {
            LLVMValueRef slot = coerce_slot(g, g->entry_b, o->type, a);
            zero_slot(g, slot, o->type, a);
            LLVMBuildMemCpy(g->b, slot, 8, operand_addr(g, o), (unsigned)nc_ty_align(o->type),
                            LLVMConstInt(g->i64_ty, nc_ty_size(o->type), 0));
            n += load_pieces(g, a, slot, coerce_type(g, a, false), args + n);
        }
    }
    LLVMValueRef r = LLVMBuildCall2(g->b, fty, fv, args, n, "");
    c_attrs(g, callee, abi, first, r, true);
    for (uint32_t i = callee->nparams; i < t->nargs; i++) add_ext(g, r, true, first[i] + 1, vabi[i].ext);
    if (t->dest != UINT32_MAX) {
        if (abi->ret.kind == NC_ABI_DIRECT) {
            LLVMBuildStore(g->b, r, g->allocas[t->dest]);
        } else if (abi->ret.kind == NC_ABI_COERCE) {
            LLVMValueRef slot = coerce_slot(g, g->entry_b, callee->ret, &abi->ret);
            LLVMValueRef st;
            if (abi->ret.npieces == 1 || abi->ret.as_array) {
                st = LLVMBuildStore(g->b, r, slot);
                LLVMSetAlignment(st, 8);
            } else {
                for (unsigned k = 0; k < abi->ret.npieces; k++) {
                    st = LLVMBuildStore(g->b, LLVMBuildExtractValue(g->b, r, k, ""),
                                        at_offset(g, slot, abi->ret.pieces[k].offset));
                    LLVMSetAlignment(st, abi->ret.pieces[k].offset % 8 ? 4 : 8);
                }
            }
            const nc_type *rt = callee->ret;
            LLVMBuildMemCpy(g->b, g->allocas[t->dest], (unsigned)nc_ty_align(rt), slot, 8,
                            LLVMConstInt(g->i64_ty, nc_ty_size(rt), 0));
        }
    }
    free(args);
    free(first);
    free(vabi);
}

/* The prologue of a C-callable function: its parameters into locals. */
static void c_prologue(cg *g, uint32_t idx)
{
    const nc_nir_fn *f = g->f;
    const nc_abi_fn *abi = &g->abis[idx];
    unsigned n = abi->ret.kind == NC_ABI_INDIRECT ? 1 : 0;
    for (uint32_t p = 0; p < f->nparams; p++) {
        const nc_abi_arg *a = &abi->params[p];
        const nc_type *pt = f->info->params[p];
        LLVMValueRef size = LLVMConstInt(g->i64_ty, nc_ty_size(pt), 0);
        if (a->kind == NC_ABI_DIRECT) {
            LLVMBuildStore(g->b, LLVMGetParam(g->fv, n++), g->allocas[p]);
        } else if (a->kind == NC_ABI_INDIRECT) {
            LLVMBuildMemCpy(g->b, g->allocas[p], (unsigned)nc_ty_align(pt), LLVMGetParam(g->fv, n++), 8, size);
        } else {
            LLVMValueRef slot = coerce_slot(g, g->b, pt, a);
            if (coerce_type(g, a, false)) {
                LLVMValueRef st = LLVMBuildStore(g->b, LLVMGetParam(g->fv, n++), slot);
                LLVMSetAlignment(st, 8);
            } else {
                for (unsigned k = 0; k < a->npieces; k++) {
                    LLVMValueRef st = LLVMBuildStore(g->b, LLVMGetParam(g->fv, n++), at_offset(g, slot, a->pieces[k].offset));
                    LLVMSetAlignment(st, a->pieces[k].offset % 8 ? 4 : 8);
                }
            }
            LLVMBuildMemCpy(g->b, g->allocas[p], (unsigned)nc_ty_align(pt), slot, 8, size);
        }
    }
}

/* `return v` from a C-callable function. */
static void c_return(cg *g, const nc_terminator *t)
{
    const nc_abi_fn *abi = g->cur_abi;
    if (!t->has_value || abi->ret.kind == NC_ABI_VOID) {
        LLVMBuildRetVoid(g->b);
        return;
    }
    const nc_type *rt = t->value.type;
    switch (abi->ret.kind) {
    case NC_ABI_DIRECT: LLVMBuildRet(g->b, operand(g, &t->value)); return;
    case NC_ABI_INDIRECT:
        store_operand(g, &t->value, LLVMGetParam(g->fv, 0), false, rt);
        LLVMBuildRetVoid(g->b);
        return;
    default: break;
    }
    LLVMValueRef slot = coerce_slot(g, g->entry_b, rt, &abi->ret);
    zero_slot(g, slot, rt, &abi->ret);
    LLVMBuildMemCpy(g->b, slot, 8, operand_addr(g, &t->value), (unsigned)nc_ty_align(rt),
                    LLVMConstInt(g->i64_ty, nc_ty_size(rt), 0));
    const nc_abi_arg *a = &abi->ret;
    LLVMTypeRef one = a->npieces == 1 || a->as_array ? coerce_type(g, a, true) : NULL;
    LLVMValueRef parts[4];
    load_pieces(g, a, slot, one, parts);
    if (one) {
        LLVMBuildRet(g->b, parts[0]);
        return;
    }
    LLVMTypeRef st = coerce_type(g, a, true);
    LLVMValueRef v = LLVMGetUndef(st);
    for (unsigned k = 0; k < a->npieces; k++) v = LLVMBuildInsertValue(g->b, v, parts[k], k, "");
    LLVMBuildRet(g->b, v);
}

static void gen_term(cg *g, const nc_terminator *t)
{
    set_loc(g, t->span);
    LLVMBuilderRef B = g->b;
    switch (t->kind) {
    case NC_TERM_GOTO: LLVMBuildBr(B, g->bbs[t->target]); break;
    case NC_TERM_BRANCH: LLVMBuildCondBr(B, operand(g, &t->cond), g->bbs[t->target], g->bbs[t->other]); break;
    case NC_TERM_RETURN:
        if (g->f->is_c) {
            c_return(g, t);
        } else if (t->has_value && indirect(t->value.type)) {
            store_operand(g, &t->value, LLVMGetParam(g->fv, 0), false, t->value.type);
            LLVMBuildRetVoid(B);
        } else if (t->has_value) {
            LLVMBuildRet(B, operand(g, &t->value));
        } else {
            LLVMBuildRetVoid(B);
        }
        break;
    case NC_TERM_UNREACHABLE: LLVMBuildUnreachable(B); break;
    case NC_TERM_SWITCH: {
        LLVMValueRef sw = LLVMBuildSwitch(B, operand(g, &t->cond), g->bbs[t->other], t->ncases);
        for (uint32_t c = 0; c < t->ncases; c++)
            LLVMAddCase(sw, const_value(g, t->case_values[c], t->cond.type), g->bbs[t->case_targets[c]]);
        break;
    }
    case NC_TERM_CALL: {
        LLVMTypeRef fty;
        LLVMValueRef fv;
        const nc_type *ret;
        if (t->callee) {
            uint32_t idx = fn_index(g, t->callee);
            if (t->callee->is_c) {
                fn_shape sh = shape_of_fn(t->callee);
                gen_c_call(g, t, &sh, &g->abis[idx], g->fn_tys[idx], g->fn_vals[idx]);
                LLVMBuildBr(B, g->bbs[t->target]);
                break;
            }
            fty = g->fn_tys[idx];
            fv = g->fn_vals[idx];
            ret = t->callee->ret;
        } else { /* through a function pointer (D-049) */
            const nc_type *ft = t->fnptr.type;
            fv = operand(g, &t->fnptr);
            fn_shape sh = shape_of_type(ft);
            if (ft->c_conv) {
                nc_abi_fn abi = {0};
                abi.params = nc_xcalloc(ft->nparams + 1, sizeof *abi.params);
                nc_abi_classify_fn(g->o->target, sh.ret, sh.params, sh.nparams, &abi);
                c_sig sig = c_signature(g, &sh, &abi);
                gen_c_call(g, t, &sh, &abi, sig.ty, fv);
                free(sig.first);
                free(abi.params);
                LLVMBuildBr(B, g->bbs[t->target]);
                break;
            }
            fty = nova_fn_type(g, &sh);
            ret = sh.ret;
        }
        bool sret = indirect(ret);
        uint32_t n = t->nargs + sret;
        LLVMValueRef *args = nc_xcalloc(n ? n : 1, sizeof *args);
        if (sret) args[0] = g->allocas[t->dest];
        for (uint32_t i = 0; i < t->nargs; i++)
            args[i + sret] = indirect(t->args[i].type) ? operand_addr(g, &t->args[i]) : operand(g, &t->args[i]);
        LLVMValueRef r = LLVMBuildCall2(B, fty, fv, args, n, "");
        free(args);
        if (t->dest != UINT32_MAX && !sret) LLVMBuildStore(B, r, g->allocas[t->dest]);
        LLVMBuildBr(B, g->bbs[t->target]);
        break;
    }
    case NC_TERM_ASSERT: {
        LLVMValueRef c = operand(g, &t->cond);
        LLVMBasicBlockRef fail = LLVMAppendBasicBlockInContext(g->ctx, g->fv, "panic");
        if (t->expected) LLVMBuildCondBr(B, c, g->bbs[t->target], fail);
        else LLVMBuildCondBr(B, c, fail, g->bbs[t->target]);
        LLVMPositionBuilderAtEnd(B, fail);
        LLVMValueRef info = panic_info(g, t->message, t->span);
        LLVMValueRef call = LLVMBuildCall2(B, g->panic_ty, g->panic_fn, &info, 1, "");
        LLVMSetInstructionCallConv(call, LLVMCCallConv);
        LLVMBuildUnreachable(B);
        break;
    }
    case NC_TERM_NONE: nc_ice("codegen", "unterminated block");
    }
}

static void gen_function(cg *g, uint32_t idx)
{
    const nc_nir_fn *f = g->m->fns[idx];
    g->f = f;
    g->fv = g->fn_vals[idx];
    g->di_scope = NULL;
    if (g->di) {
        uint32_t line = 0, col = 0;
        nc_source_line_col(&g->s->sources, f->span.file, f->span.lo, &line, &col);
        LLVMMetadataRef sub_ty = LLVMDIBuilderCreateSubroutineType(g->di, g->di_file, NULL, 0, LLVMDIFlagZero);
        const char *name = nc_sym_str(&g->s->strtab, f->name);
        size_t link_len;
        const char *link = LLVMGetValueName2(g->fv, &link_len);
        g->di_scope = LLVMDIBuilderCreateFunction(g->di, g->di_file, name, strlen(name), link, link_len, g->di_file, line,
                                                  sub_ty, !f->is_public, 1, line, LLVMDIFlagZero, g->o->opt != '0');
        LLVMSetSubprogram(g->fv, g->di_scope);
    }
    LLVMBasicBlockRef entry = LLVMAppendBasicBlockInContext(g->ctx, g->fv, "entry");
    if (f->info->naked) { /* only the assembly: no frame, no parameter copies (F-606) */
        LLVMPositionBuilderAtEnd(g->b, entry);
        set_loc(g, f->span);
        for (uint32_t b = 0; b < f->nblocks; b++)
            for (uint32_t k = 0; k < f->blocks[b].nstmts; k++)
                if (f->blocks[b].stmts[k].kind == NC_ST_ASM) gen_asm(g, f->blocks[b].stmts[k].asm_);
        LLVMBuildUnreachable(g->b);
        return;
    }
    g->bbs = nc_xcalloc(f->nblocks, sizeof *g->bbs);
    for (uint32_t b = 0; b < f->nblocks; b++) {
        char name[32];
        snprintf(name, sizeof name, "bb%u", b);
        g->bbs[b] = LLVMAppendBasicBlockInContext(g->ctx, g->fv, name);
    }
    LLVMPositionBuilderAtEnd(g->b, entry);
    set_loc(g, f->span);
    g->allocas = nc_xcalloc(f->nlocals ? f->nlocals : 1, sizeof *g->allocas);
    for (uint32_t l = 0; l < f->nlocals; l++) {
        char name[64];
        if (f->locals[l].name) snprintf(name, sizeof name, "%s", nc_sym_str(&g->s->strtab, f->locals[l].name));
        else snprintf(name, sizeof name, "_%u", l);
        g->allocas[l] = LLVMBuildAlloca(g->b, llvm_type(g, f->locals[l].type), name);
    }
    bool sret = indirect(f->ret);
    g->cur_abi = f->is_c ? &g->abis[idx] : NULL;
    if (f->is_c) c_prologue(g, idx);
    for (uint32_t p = 0; p < f->nparams && !f->is_c; p++) {
        const nc_type *pt = f->locals[p].type;
        LLVMValueRef arg = LLVMGetParam(g->fv, p + sret);
        if (indirect(pt))
            LLVMBuildMemCpy(g->b, g->allocas[p], (unsigned)nc_ty_align(pt), arg, (unsigned)nc_ty_align(pt),
                            LLVMConstInt(g->i64_ty, nc_ty_size(pt), 0));
        else
            LLVMBuildStore(g->b, arg, g->allocas[p]);
    }
    LLVMPositionBuilderBefore(g->entry_b, LLVMBuildBr(g->b, g->bbs[0]));
    for (uint32_t b = 0; b < f->nblocks; b++) {
        LLVMPositionBuilderAtEnd(g->b, g->bbs[b]);
        const nc_nir_block *blk = &f->blocks[b];
        for (uint32_t k = 0; k < blk->nstmts; k++) gen_stmt(g, &blk->stmts[k]);
        gen_term(g, &blk->term);
    }
    free(g->allocas);
    free(g->bbs);
    g->allocas = NULL;
    g->bbs = NULL;
}

/* ---- statics ------------------------------------------------------------------------- */

static bool has_union(const nc_type *t)
{
    if (nc_ty_is_union(t)) return true;
    if (nc_ty_is_array(t)) return has_union(t->elem);
    if (nc_ty_is_struct(t))
        for (uint32_t i = 0; i < t->agg->nfields; i++)
            if (has_union(t->agg->fields[i].type)) return true;
    return false;
}

/* The bytes of a constant (all version-1 targets are little-endian). */
static void const_bytes(const nc_expr *e, const nc_type *t, uint8_t *buf)
{
    if (!e || e->kind == NC_E_NULL) return; /* zero */
    if (e->cval.kind != NC_CV_NONE) {
        nc_u128 bits;
        nc_cval v = e->cval;
        if (nc_ty_is_float(t)) {
            if (t->prim == NC_PRIM_F32) {
                float f = (float)nc_cv_to_double(v);
                uint32_t u;
                memcpy(&u, &f, 4);
                bits = u;
            } else {
                double d = nc_cv_to_double(v);
                memcpy(&bits, &d, 8);
            }
        } else if (v.kind == NC_CV_BOOL) {
            bits = v.b;
        } else {
            bits = v.neg ? (nc_u128)0 - v.mag : v.mag;
        }
        for (uint64_t i = 0; i < nc_ty_size(t); i++) buf[i] = (uint8_t)(bits >> (8 * i));
        return;
    }
    if (e->kind == NC_E_IMPLICIT) {
        const_bytes(e->u.convert.operand, t, buf);
        return;
    }
    if (e->kind == NC_E_CSTRING) nc_ice("codegen", "a C string in a static union is not supported");
    if (e->kind != NC_E_AGGREGATE) nc_ice("codegen", "static initialiser is not constant");
    for (uint32_t i = 0; i < e->u.agg.nelems; i++) {
        if (nc_ty_is_array(t)) const_bytes(e->u.agg.elems[i], t->elem, buf + i * nc_ty_size(t->elem));
        else if (nc_ty_is_union(t)) const_bytes(e->u.agg.elems[i], t->agg->fields[e->u.agg.union_field].type, buf);
        else const_bytes(e->u.agg.elems[i], t->agg->fields[i].type, buf + t->agg->fields[i].offset);
    }
}

static LLVMValueRef const_init(cg *g, const nc_expr *e, const nc_type *t)
{
    LLVMTypeRef ty = llvm_type(g, t);
    if (!e || e->kind == NC_E_NULL) return LLVMConstNull(ty);
    if (e->kind == NC_E_CSTRING) return cstring(g, e->u.str);
    if (e->cval.kind != NC_CV_NONE) return const_value(g, e->cval, t);
    if (e->kind == NC_E_IMPLICIT) return const_init(g, e->u.convert.operand, t);
    if (e->kind == NC_E_NAME && e->binding_kind == NC_BIND_FN) { /* a function's address (D-049) */
        for (uint32_t i = 0; i < g->m->nfns; i++)
            if (g->m->fns[i]->info == e->binding) return g->fn_vals[i];
        nc_ice("codegen", "function without NIR in a static initialiser");
    }
    if (e->kind != NC_E_AGGREGATE) nc_ice("codegen", "static initialiser is not constant");
    if (e->u.agg.nelems == 0) return LLVMConstNull(ty);
    uint32_t n = e->u.agg.nelems;
    LLVMValueRef *vals = nc_xcalloc(n, sizeof *vals);
    for (uint32_t i = 0; i < n; i++)
        vals[i] = const_init(g, e->u.agg.elems[i], nc_ty_is_array(t) ? t->elem : t->agg->fields[i].type);
    LLVMValueRef c = nc_ty_is_array(t) ? LLVMConstArray2(llvm_type(g, t->elem), vals, n) : LLVMConstNamedStruct(ty, vals, n);
    free(vals);
    return c;
}

static void placement(cg *g, LLVMValueRef v, nc_sym section, bool used);
static void naked_attrs(cg *g, LLVMValueRef fn, bool naked);
static void interrupt_attrs(cg *g, LLVMValueRef fn, const nc_fn_info *info);

static void gen_statics(cg *g)
{
    g->static_vals = nc_xcalloc(g->m->nstatics ? g->m->nstatics : 1, sizeof *g->static_vals);
    for (uint32_t i = 0; i < g->m->nstatics; i++) {
        const nc_nir_static *st = &g->m->statics[i];
        if (st->is_import) {
            /* Defined in C (D-051) or in another module's object (D-063): an
             * external declaration, no initialiser. */
            char iname[512];
            if (st->symbol) snprintf(iname, sizeof iname, "%s", nc_sym_str(&g->s->strtab, st->symbol));
            else mangle_in(g, st->module, st->name, iname, sizeof iname);
            LLVMValueRef gv = LLVMAddGlobal(g->mod, llvm_type(g, st->type), iname);
            LLVMSetGlobalConstant(gv, st->is_const && !nc_ty_is_interior(st->type)); /* D-070 */
            LLVMSetLinkage(gv, LLVMExternalLinkage);
            LLVMSetAlignment(gv, (unsigned)nc_ty_align(st->type));
            g->static_vals[i] = gv;
            continue;
        }
        LLVMValueRef init;
        if (has_union(st->type)) {
            /* A union constant has no LLVM constant of the union's type;
             * emit its bytes. Accesses load and store typed values. */
            uint64_t size = nc_ty_size(st->type);
            uint8_t *buf = nc_xcalloc(size ? size : 1, 1);
            const_bytes(st->init, st->type, buf);
            init = LLVMConstStringInContext(g->ctx, (const char *)buf, (unsigned)size, 1);
            free(buf);
        } else {
            init = const_init(g, st->init, st->type);
        }
        char name[512];
        if (st->export_symbol) snprintf(name, sizeof name, "%s", nc_sym_str(&g->s->strtab, st->export_symbol));
        else mangle_in(g, st->module, st->name, name, sizeof name);
        LLVMValueRef gv = LLVMAddGlobal(g->mod, LLVMTypeOf(init), name);
        LLVMSetInitializer(gv, init);
        LLVMSetGlobalConstant(gv, st->is_const && !nc_ty_is_interior(st->type)); /* D-070 */
        LLVMSetLinkage(gv, st->is_public || st->hidden ? LLVMExternalLinkage : LLVMInternalLinkage);
        if (st->hidden) LLVMSetVisibility(gv, LLVMHiddenVisibility);
        placement(g, gv, st->section, st->used);
        if (st->thread_local) LLVMSetThreadLocal(gv, 1); /* D-092 */
        uint64_t align = nc_ty_align(st->type);
        if (st->align > align) align = st->align; /* @align(N) only raises it */
        LLVMSetAlignment(gv, (unsigned)align);
        g->static_vals[i] = gv;
    }
}

/* __nova_iface_<module path>_<hash>, or (has_hash false) __nova_module_<module
 * path> (NOVAC_ABI.md §7, D-064). */
static void iface_symbol(cg *g, const nc_path *mod, bool has_hash, uint64_t hash, char *buf, size_t n)
{
    size_t k = (size_t)snprintf(buf, n, has_hash ? "__nova_iface_" : "__nova_module_");
    for (uint32_t i = 0; i < mod->count && k < n; i++) {
        const char *p = nc_sym_str(&g->s->strtab, mod->parts[i]);
        k += (size_t)snprintf(buf + k, n - k, "%zu%s", strlen(p), p);
    }
    if (has_hash && k < n) snprintf(buf + k, n - k, "_%016llx", (unsigned long long)hash);
}

static LLVMValueRef iface_global(cg *g, const char *name, bool define)
{
    LLVMTypeRef i8 = LLVMInt8TypeInContext(g->ctx);
    LLVMValueRef gv = LLVMGetNamedGlobal(g->mod, name);
    if (!gv) {
        gv = LLVMAddGlobal(g->mod, i8, name);
        LLVMSetGlobalConstant(gv, 1);
        LLVMSetLinkage(gv, LLVMExternalLinkage);
    }
    if (define) {
        LLVMSetInitializer(gv, LLVMConstInt(i8, 0, 0));
        /* Weak: objects of two modules that share a path (two programs'
         * `main` stems) still link; only a missing symbol fails. */
        LLVMSetLinkage(gv, LLVMWeakAnyLinkage);
    }
    return gv;
}

/* The module's own interface symbol, and a reference that the linker must
 * resolve to each imported module's: an object compiled against another
 * version of an interface does not link (E8010). */
static void gen_iface_symbols(cg *g)
{
    if (!g->m->has_iface) return;
    char name[600];
    iface_symbol(g, &g->m->name, true, g->m->iface_hash, name, sizeof name);
    iface_global(g, name, true);
    iface_symbol(g, &g->m->name, false, 0, name, sizeof name);
    iface_global(g, name, true);
    if (!g->m->niface_refs) return;
    /* Both symbols of each import: when only the hash's is missing, the
     * module's object was compiled from another interface (E8010); when
     * both are, it was not linked. */
    uint32_t n = 2 * g->m->niface_refs;
    LLVMTypeRef ptr = LLVMPointerTypeInContext(g->ctx, 0);
    LLVMValueRef *refs = nc_xcalloc(n, sizeof *refs);
    for (uint32_t i = 0; i < g->m->niface_refs; i++) {
        const nc_nir_iface_ref *r = &g->m->iface_refs[i];
        iface_symbol(g, &r->module, true, r->hash, name, sizeof name);
        refs[2 * i] = iface_global(g, name, false);
        iface_symbol(g, &r->module, false, 0, name, sizeof name);
        refs[2 * i + 1] = iface_global(g, name, false);
    }
    /* Kept by llvm.used, so the relocations reach the object file. */
    LLVMValueRef holder = LLVMAddGlobal(g->mod, LLVMArrayType2(ptr, n), "nova.iface.refs");
    LLVMSetInitializer(holder, LLVMConstArray2(ptr, refs, n));
    LLVMSetGlobalConstant(holder, 1);
    LLVMSetLinkage(holder, LLVMPrivateLinkage);
    nc_vec_push(&g->used, holder);
    free(refs);
}

/* @section and @used on a function or static (NOVAC_SPEC.md §9). */
static void placement(cg *g, LLVMValueRef v, nc_sym section, bool used)
{
    if (section) LLVMSetSection(v, nc_sym_str(&g->s->strtab, section));
    if (used) nc_vec_push(&g->used, v);
}

/* @interrupt (F-603, NOVAC_ABI.md §6.1): x86_intrcc with the frame passed
 * byval, or RISC-V's "interrupt" attribute. */
static void interrupt_attrs(cg *g, LLVMValueRef fn, const nc_fn_info *info)
{
    if (info->interrupt == NC_INTR_X86) {
        LLVMSetFunctionCallConv(fn, LLVMX86INTRCallConv);
        LLVMTypeRef frame = llvm_type(g, info->params[0]->elem);
        LLVMAddAttributeAtIndex(fn, 1, LLVMCreateTypeAttribute(g->ctx, attr_kind("byval"), frame));
    } else if (info->interrupt != NC_INTR_NONE) {
        const char *level = info->interrupt == NC_INTR_RISCV_S ? "supervisor" : "machine";
        LLVMAddAttributeAtIndex(fn, LLVMAttributeFunctionIndex,
                                LLVMCreateStringAttribute(g->ctx, "interrupt", 9, level, (unsigned)strlen(level)));
    }
}

/* @naked (F-606): the body is the assembly alone, never inlined. */
static void naked_attrs(cg *g, LLVMValueRef fn, bool naked)
{
    if (!naked) return;
    add_attr(g, fn, "naked");
    add_attr(g, fn, "noinline");
}

/* Module-level asm (F-606), in declaration order, verbatim. */
static void emit_module_asm(cg *g)
{
    for (uint32_t i = 0; i < g->m->nasm; i++) {
        const char *text = nc_sym_str(&g->s->strtab, g->m->asm_text[i]);
        LLVMAppendModuleInlineAsm(g->mod, text, strlen(text));
    }
}

static void emit_llvm_used(cg *g)
{
    if (!g->used.len) return;
    LLVMTypeRef ptr = LLVMPointerTypeInContext(g->ctx, 0);
    LLVMValueRef used = LLVMAddGlobal(g->mod, LLVMArrayType2(ptr, g->used.len), "llvm.used");
    LLVMSetInitializer(used, LLVMConstArray2(ptr, g->used.data, g->used.len));
    LLVMSetLinkage(used, LLVMAppendingLinkage);
    LLVMSetSection(used, "llvm.metadata");
}

/* int main(int argc, char **argv, char **envp) { return <NovaC main>(); }
 * (NOVAC_ABI.md §7). */
static bool gen_main_wrapper(cg *g)
{
    if (nc_target_freestanding(g->o->target)) return true; /* the entry is the program's own (NOVAC_ABI.md §9.2) */
    for (uint32_t i = 0; i < g->m->nfns; i++) {
        const nc_nir_fn *f = g->m->fns[i];
        if (strcmp(nc_sym_str(&g->s->strtab, f->name), "main") != 0) continue;
        if (f->is_c) { /* extern "C" main is the C entry point itself */
            if (f->nparams == 0 && f->ret->kind == NC_TY_PRIM && f->ret->prim == NC_PRIM_I32) return true;
            nc_diag_error(&g->s->diag, f->span, "E8005", "`main` must be declared `i32 main()` (or `int main(void)`)");
            return false;
        }
        if (f->nparams != 0 || f->ret->kind != NC_TY_PRIM || f->ret->prim != NC_PRIM_I32) {
            nc_diag_error(&g->s->diag, f->span, "E8005", "`main` must be declared `i32 main()` (or `int main(void)`)");
            return false;
        }
        LLVMTypeRef params[3] = {g->i32_ty, g->ptr_ty, g->ptr_ty};
        LLVMTypeRef ty = LLVMFunctionType(g->i32_ty, params, 3, 0);
        LLVMValueRef w = LLVMAddFunction(g->mod, "main", ty);
        common_fn_attrs(g, w);
        LLVMBasicBlockRef bb = LLVMAppendBasicBlockInContext(g->ctx, w, "entry");
        LLVMPositionBuilderAtEnd(g->b, bb);
        LLVMSetCurrentDebugLocation2(g->b, NULL);
        /* The arguments, for std.env (D-090): weak, zero-initialised
         * definitions, so std.env links whether or not it is used. */
        const char *names[2] = {"__novac_argc", "__novac_argv"};
        LLVMTypeRef tys[2] = {g->i32_ty, g->ptr_ty};
        for (int k = 0; k < 2; k++) {
            LLVMValueRef gv = LLVMGetNamedGlobal(g->mod, names[k]);
            if (!gv) gv = LLVMAddGlobal(g->mod, tys[k], names[k]);
            if (LLVMIsDeclaration(gv)) LLVMSetInitializer(gv, LLVMConstNull(tys[k]));
            LLVMSetLinkage(gv, LLVMWeakAnyLinkage);
            LLVMBuildStore(g->b, LLVMGetParam(w, (unsigned)k), gv);
        }
        LLVMValueRef r = LLVMBuildCall2(g->b, g->fn_tys[i], g->fn_vals[i], NULL, 0, "");
        LLVMBuildRet(g->b, r);
    }
    return true;
}

/* ---- target machine, passes, emission ------------------------------------------------ */

static LLVMTargetMachineRef make_target_machine(cg *g, char **err)
{
    LLVMTargetRef target;
    if (LLVMGetTargetFromTriple(g->o->target->triple, &target, err)) return NULL;
    LLVMTargetMachineOptionsRef opts = LLVMCreateTargetMachineOptions();
    LLVMTargetMachineOptionsSetCPU(opts, g->o->cpu ? g->o->cpu : g->o->target->cpu);
    LLVMTargetMachineOptionsSetFeatures(opts, g->o->features ? g->o->features : g->o->target->features);
    if (g->o->target->abi[0]) LLVMTargetMachineOptionsSetABI(opts, g->o->target->abi);
    LLVMCodeGenOptLevel lvl = g->o->opt == '0' ? LLVMCodeGenLevelNone
                              : g->o->opt == '1' ? LLVMCodeGenLevelLess
                              : g->o->opt == '3' ? LLVMCodeGenLevelAggressive
                                                 : LLVMCodeGenLevelDefault;
    LLVMTargetMachineOptionsSetCodeGenOptLevel(opts, lvl);
    /* Hosted Linux links PIE by default; LibNovaC programs are static, non-PIE. */
    const nc_target *t = g->o->target;
    LLVMTargetMachineOptionsSetRelocMode(opts, t->libnovac || nc_target_freestanding(t) ? LLVMRelocStatic : LLVMRelocPIC);
    if (t->kernel) LLVMTargetMachineOptionsSetCodeModel(opts, LLVMCodeModelKernel);
    /* RISC-V RAM usually starts at 0x80000000, beyond medlow's reach: medany. */
    else if (nc_target_freestanding(t) && strncmp(t->name, "riscv64", 7) == 0)
        LLVMTargetMachineOptionsSetCodeModel(opts, LLVMCodeModelMedium);
    LLVMTargetMachineRef tm = LLVMCreateTargetMachineWithOptions(target, g->o->target->triple, opts);
    LLVMDisposeTargetMachineOptions(opts);
    if (!tm) *err = strdup("cannot create a target machine for this CPU and feature set");
    return tm;
}

static bool fail(cg *g, const char *what, char *msg)
{
    nc_diag_error(&g->s->diag, NC_NO_SPAN, "E8001", "%s: %s", what, msg ? msg : "unknown error");
    if (msg) LLVMDisposeMessage(msg);
    return false;
}

/* LLVM diagnostics while stack sizes are collected (F-804): "stack frame
 * size (N) exceeds limit (0) in function 'sym'" is recorded; anything else
 * is passed on as the default handler would print it. */
static void diag_handler(LLVMDiagnosticInfoRef di, void *ctx)
{
    cg *g = ctx;
    char *d = LLVMGetDiagInfoDescription(di);
    const char *size = strstr(d, "stack frame size (");
    const char *fn = strstr(d, "in function '");
    if (size && fn) {
        frame_size fs;
        fs.bytes = strtoull(size + 18, NULL, 10);
        fn += 13;
        const char *end = strrchr(fn, '\'');
        size_t n = end && end > fn ? (size_t)(end - fn) : strlen(fn);
        fs.name = nc_xcalloc(n + 1, 1);
        memcpy(fs.name, fn, n);
        nc_vec_push(&g->frames, fs);
    } else {
        /* Remarks (e.g. instruction counts) are dropped, as by default. */
        LLVMDiagnosticSeverity sev = LLVMGetDiagInfoSeverity(di);
        if (sev == LLVMDSError || sev == LLVMDSWarning)
            fprintf(stderr, "ncc: LLVM %s: %s\n", sev == LLVMDSError ? "error" : "warning", d);
    }
    LLVMDisposeMessage(d);
}

/* --emit-stack-sizes prints `file:line:col: name bytes` per function still
 * in the object (inlined-away ones are not); --max-stack reports E7050. */
static bool report_frames(cg *g, char **names)
{
    bool ok = true;
    for (uint32_t i = 0; i < g->m->nfns; i++) {
        const nc_nir_fn *f = g->m->fns[i];
        if (!names[i]) continue;
        LLVMValueRef fv = LLVMGetNamedFunction(g->mod, names[i]);
        if (!fv || LLVMCountBasicBlocks(fv) == 0) continue;
        unsigned long long bytes = 0;
        for (size_t k = 0; k < g->frames.len; k++)
            if (strcmp(g->frames.data[k].name, names[i]) == 0 && g->frames.data[k].bytes > bytes)
                bytes = g->frames.data[k].bytes;
        const char *name = nc_sym_str(&g->s->strtab, f->name);
        if (g->o->stack_sizes) {
            uint32_t line = 0, col = 0;
            nc_source_line_col(&g->s->sources, f->span.file, f->span.lo, &line, &col);
            printf("%s:%u:%u: %s %llu\n", nc_source_get(&g->s->sources, f->span.file)->name, line, col, name, bytes);
        }
        if (g->o->max_stack && bytes > g->o->max_stack) {
            nc_diag_error(&g->s->diag, f->span, "E7050", "the stack frame of '%s' is %llu bytes, more than --max-stack=%llu",
                          name, bytes, g->o->max_stack);
            nc_diag_help(&g->s->diag, "move large locals to a static or the heap, or raise the limit");
            ok = false;
        }
    }
    fflush(stdout);
    return ok;
}

/* The profile pgo-instr-use reads: LLVM takes it only as a command-line
 * option, set once per process. */
static void set_profile_file(const char *path)
{
    static char *arg; /* kept for the process: LLVM may hold the text */
    if (arg) return;
    arg = nc_xmalloc(strlen(path) + 32);
    sprintf(arg, "-pgo-test-profile-file=%s", path);
    const char *argv[] = {"ncc", arg};
    LLVMParseCommandLineOptions(2, argv, NULL);
}

/* Whether a definition may become internal under -flto: NovaC-mangled
 * symbols (`_NC...`) are reached only from NovaC code, all of which is in
 * the merged module. C-visible names (main, exports, __nova_panic) keep
 * their linkage. */
static bool lto_internalizable(LLVMValueRef v)
{
    if (LLVMIsDeclaration(v)) return false;
    size_t n;
    const char *name = LLVMGetValueName2(v, &n);
    if (n < 3 || strncmp(name, "_NC", 3) != 0) return false;
    LLVMLinkage l = LLVMGetLinkage(v);
    return l == LLVMExternalLinkage || l == LLVMWeakODRLinkage || l == LLVMLinkOnceODRLinkage ||
           l == LLVMWeakAnyLinkage || l == LLVMLinkOnceAnyLinkage;
}

static void lto_internalize(LLVMValueRef v)
{
    if (!lto_internalizable(v)) return;
    LLVMSetLinkage(v, LLVMInternalLinkage);
    LLVMSetVisibility(v, LLVMDefaultVisibility);
    LLVMSetComdat(v, NULL);
}

bool nc_codegen_lto(nc_session *s, const char *const *bitcode, int n, const nc_codegen_options *o, const char *out)
{
    nc_codegen_init();
    cg g;
    memset(&g, 0, sizeof g);
    g.s = s;
    g.o = o;
    g.ctx = LLVMContextCreate();
    LLVMModuleRef merged = NULL;
    char *err = NULL;
    bool ok = true;
    for (int i = 0; i < n && ok; i++) {
        LLVMMemoryBufferRef buf;
        LLVMModuleRef m;
        if (LLVMCreateMemoryBufferWithContentsOfFile(bitcode[i], &buf, &err)) {
            ok = fail(&g, "cannot read bitcode", err);
            break;
        }
        bool bad = LLVMParseBitcodeInContext2(g.ctx, buf, &m);
        LLVMDisposeMemoryBuffer(buf);
        if (bad) {
            nc_diag_error(&s->diag, NC_NO_SPAN, "E8001", "cannot parse bitcode '%s'", bitcode[i]);
            ok = false;
            break;
        }
        if (!merged) merged = m;
        else if (LLVMLinkModules2(merged, m)) { /* consumes m */
            nc_diag_error(&s->diag, NC_NO_SPAN, "E8001", "cannot link the modules for -flto");
            ok = false;
        }
    }
    LLVMTargetMachineRef tm = NULL;
    if (ok && merged) {
        for (LLVMValueRef f = LLVMGetFirstFunction(merged); f; f = LLVMGetNextFunction(f)) lto_internalize(f);
        for (LLVMValueRef v = LLVMGetFirstGlobal(merged); v; v = LLVMGetNextGlobal(v)) lto_internalize(v);
        tm = make_target_machine(&g, &err);
        if (!tm) ok = fail(&g, "cannot create the target machine", err);
    }
    if (ok && merged) {
        char pipeline[32];
        snprintf(pipeline, sizeof pipeline, o->opt == '0' ? "default<O0>" : "lto<O%c>", o->opt);
        LLVMPassBuilderOptionsRef pbo = LLVMCreatePassBuilderOptions();
        LLVMErrorRef e = LLVMRunPasses(merged, pipeline, tm, pbo);
        LLVMDisposePassBuilderOptions(pbo);
        if (e) ok = fail(&g, "whole-program optimisation failed", LLVMGetErrorMessage(e));
    }
    if (ok && merged) {
        char *p = strdup(out);
        if (LLVMTargetMachineEmitToFile(tm, merged, p, LLVMObjectFile, &err)) ok = fail(&g, "cannot emit machine code", err);
        free(p);
    }
    if (merged) LLVMDisposeModule(merged);
    if (tm) LLVMDisposeTargetMachine(tm);
    LLVMContextDispose(g.ctx);
    return ok;
}

bool nc_codegen(nc_session *s, const nc_nir_module *m, const nc_codegen_options *o, nc_output_kind kind, const char *path)
{
    nc_codegen_init();
    cg g;
    memset(&g, 0, sizeof g);
    g.s = s;
    g.m = m;
    g.o = o;
    g.ctx = LLVMContextCreate();
    bool want_frames = (o->stack_sizes || o->max_stack) && (kind == NC_OUT_ASM || kind == NC_OUT_OBJ);
    if (want_frames) LLVMContextSetDiagnosticHandler(g.ctx, diag_handler, &g);
    char **frame_names = NULL;
    char modname[256];
    mangle(&g, 0, modname, sizeof modname);
    g.mod = LLVMModuleCreateWithNameInContext(modname, g.ctx);
    const char *src = nc_source_get(&s->sources, m->file)->name;
    LLVMSetSourceFileName(g.mod, src, strlen(src));
    LLVMSetTarget(g.mod, o->target->triple);
    g.b = LLVMCreateBuilderInContext(g.ctx);
    g.entry_b = LLVMCreateBuilderInContext(g.ctx);
    g.ptr_ty = LLVMPointerTypeInContext(g.ctx, 0);
    g.i32_ty = LLVMInt32TypeInContext(g.ctx);
    g.i64_ty = LLVMInt64TypeInContext(g.ctx);

    bool ok = true;
    char *err = NULL;
    LLVMTargetMachineRef tm = make_target_machine(&g, &err);
    if (!tm) {
        ok = fail(&g, "cannot set up the target", err);
        goto done;
    }
    LLVMTargetDataRef td = LLVMCreateTargetDataLayout(tm);
    LLVMSetModuleDataLayout(g.mod, td);
    LLVMDisposeTargetData(td);
    g.td = LLVMGetModuleDataLayout(g.mod);
    if (o->target->abi[0]) {
        LLVMAddModuleFlag(g.mod, LLVMModuleFlagBehaviorError, "target-abi", 10,
                          LLVMMDStringInContext2(g.ctx, o->target->abi, strlen(o->target->abi)));
    }
    if (o->debug) init_debug(&g);

    declare_panic(&g);
    g.fn_vals = nc_xcalloc(m->nfns ? m->nfns : 1, sizeof *g.fn_vals);
    g.fn_tys = nc_xcalloc(m->nfns ? m->nfns : 1, sizeof *g.fn_tys);
    g.abis = nc_xcalloc(m->nfns ? m->nfns : 1, sizeof *g.abis);
    for (uint32_t i = 0; i < m->nfns; i++) {
        const nc_nir_fn *f = m->fns[i];
        if (f->is_c) {
            nc_abi_fn *abi = &g.abis[i];
            abi->params = nc_xcalloc(f->nparams + 1, sizeof *abi->params);
            nc_abi_classify_fn(o->target, f->ret, f->info->params, f->nparams, abi);
            fn_shape sh = shape_of_fn(f);
            c_sig sig = c_signature(&g, &sh, abi);
            g.fn_tys[i] = sig.ty;
            const char *sym = nc_sym_str(&s->strtab, f->info->symbol);
            /* An import may already be declared, e.g. by the panic handler (`abort`). */
            LLVMValueRef fv = f->is_import ? LLVMGetNamedFunction(g.mod, sym) : NULL;
            if (!fv) fv = LLVMAddFunction(g.mod, sym, sig.ty);
            g.fn_vals[i] = fv;
            LLVMSetLinkage(fv, LLVMExternalLinkage);
            if (!f->is_import) {
                common_fn_attrs(&g, fv);
                placement(&g, fv, f->info->section, f->info->used);
                naked_attrs(&g, fv, f->info->naked);
                interrupt_attrs(&g, fv, f->info);
            }
            else add_attr(&g, fv, "nounwind");
            if (f->info->noreturn) add_attr(&g, fv, "noreturn");
            c_attrs(&g, &sh, abi, sig.first, fv, false);
            free(sig.first);
            continue;
        }
        fn_shape sh = shape_of_fn(f);
        g.fn_tys[i] = nova_fn_type(&g, &sh);
        char name[512];
        mangle_in(&g, f->module, f->name, name, sizeof name);
        if (f->owner_code) { /* _NC<module>M<Type><method>: replace the item path after the 'M' */
            const char *meth = nc_sym_str(&s->strtab, f->name);
            char item[300];
            snprintf(item, sizeof item, "M%zu%s", strlen(meth), meth);
            size_t prefix = strlen(name) - strlen(item);
            snprintf(name + prefix, sizeof name - prefix, "M%s%zu%s", f->owner_code, strlen(meth), meth);
        }
        if (f->info->inst_code) { /* an instance of a generic function: _NC...M3maxI3i32E (D-061) */
            size_t k = strlen(name);
            snprintf(name + k, sizeof name - k, "%s", f->info->inst_code);
        }
        g.fn_vals[i] = LLVMAddFunction(g.mod, name, g.fn_tys[i]);
        LLVMSetLinkage(g.fn_vals[i], f->is_import                  ? LLVMExternalLinkage
                                     : f->odr && f->odr_keep       ? LLVMWeakODRLinkage
                                     : f->odr                      ? LLVMLinkOnceODRLinkage
                                     : f->is_public || f->hidden   ? LLVMExternalLinkage
                                                                   : LLVMInternalLinkage);
        if (f->odr && !f->is_import) {
            LLVMComdatRef cd = LLVMGetOrInsertComdat(g.mod, name);
            LLVMSetComdat(g.fn_vals[i], cd);
        }
        if (f->hidden) LLVMSetVisibility(g.fn_vals[i], LLVMHiddenVisibility);
        if (!f->is_import) placement(&g, g.fn_vals[i], f->info->section, f->info->used);
        common_fn_attrs(&g, g.fn_vals[i]);
        naked_attrs(&g, g.fn_vals[i], f->info->naked && !f->is_import);
        interrupt_attrs(&g, g.fn_vals[i], f->info);
        if (f->info->noreturn) add_attr(&g, g.fn_vals[i], "noreturn");
        if (!f->info->naked && f->info->interrupt == NC_INTR_NONE) ref_param_attrs(&g, g.fn_vals[i], &sh);
    }
    gen_statics(&g); /* after the functions: an initialiser may take one's address */
    gen_iface_symbols(&g);
    emit_llvm_used(&g);
    emit_module_asm(&g);
    for (uint32_t i = 0; i < m->nfns; i++)
        if (!m->fns[i]->is_import) gen_function(&g, i);
    if (want_frames) { /* by name: optimisation may delete a function */
        frame_names = nc_xcalloc(m->nfns ? m->nfns : 1, sizeof *frame_names);
        for (uint32_t i = 0; i < m->nfns; i++) {
            if (m->fns[i]->is_import) continue;
            size_t n;
            const char *nm = LLVMGetValueName2(g.fn_vals[i], &n);
            frame_names[i] = nc_xcalloc(n + 1, 1);
            memcpy(frame_names[i], nm, n);
        }
    }
    if (panic_handler_index(&g) != UINT32_MAX) define_handler_panic(&g, panic_handler_index(&g));
    if (!gen_main_wrapper(&g)) {
        ok = false;
        goto done;
    }
    if (g.di) LLVMDIBuilderFinalize(g.di);

    if (LLVMVerifyModule(g.mod, LLVMReturnStatusAction, &err)) {
        fprintf(stderr, "ncc: internal compiler error in codegen: invalid LLVM IR:\n%s\n", err);
        LLVMDisposeMessage(err);
        exit(3);
    }
    LLVMDisposeMessage(err);
    err = NULL;

    {
        char pipeline[96];
        /* -flto: what the whole-program pipeline expects of each module. */
        bool pre_link = o->lto && kind == NC_OUT_OBJ && o->opt != '0';
        /* PGO (D-073): instrumentation, or the profile's use, runs on the
         * unoptimised module, so that both see the same control flow. */
        const char *pgo = o->profile_gen ? "pgo-instr-gen,instrprof," : o->profile_use ? "pgo-instr-use," : "";
        if (o->profile_use) set_profile_file(o->profile_use);
        snprintf(pipeline, sizeof pipeline, pre_link ? "%slto-pre-link<O%c>" : "%sdefault<O%c>", pgo, o->opt);
        LLVMPassBuilderOptionsRef pbo = LLVMCreatePassBuilderOptions();
        LLVMErrorRef e = LLVMRunPasses(g.mod, pipeline, tm, pbo);
        LLVMDisposePassBuilderOptions(pbo);
        if (e) {
            ok = fail(&g, "optimisation failed", LLVMGetErrorMessage(e));
            goto done;
        }
    }

    switch (kind) {
    case NC_OUT_LLVM_IR:
        if (!path) {
            char *text = LLVMPrintModuleToString(g.mod);
            fputs(text, stdout);
            LLVMDisposeMessage(text);
        } else if (LLVMPrintModuleToFile(g.mod, path, &err)) {
            ok = fail(&g, "cannot write LLVM IR", err);
        }
        break;
    case NC_OUT_LLVM_BC:
        if (LLVMWriteBitcodeToFile(g.mod, path)) {
            nc_diag_error(&s->diag, NC_NO_SPAN, "E8001", "cannot write bitcode to '%s'", path);
            ok = false;
        }
        break;
    case NC_OUT_ASM:
    case NC_OUT_OBJ: {
        if (o->lto && kind == NC_OUT_OBJ) { /* bitcode for nc_codegen_lto */
            if (LLVMWriteBitcodeToFile(g.mod, path)) {
                nc_diag_error(&s->diag, NC_NO_SPAN, "E8001", "cannot write bitcode to '%s'", path);
                ok = false;
            }
            break;
        }
        char *p = strdup(path);
        if (LLVMTargetMachineEmitToFile(tm, g.mod, p, kind == NC_OUT_ASM ? LLVMAssemblyFile : LLVMObjectFile, &err))
            ok = fail(&g, "cannot emit machine code", err);
        else if (want_frames && frame_names)
            ok = report_frames(&g, frame_names);
        free(p);
        break;
    }
    }

done:
    for (uint32_t i = 0; frame_names && i < m->nfns; i++) free(frame_names[i]);
    free(frame_names);
    for (size_t k = 0; k < g.frames.len; k++) free(g.frames.data[k].name);
    nc_vec_free(&g.frames);
    nc_vec_free(&g.used);
    if (g.di) LLVMDisposeDIBuilder(g.di);
    free(g.fn_vals);
    free(g.fn_tys);
    free(g.static_vals);
    for (uint32_t i = 0; g.abis && i < m->nfns; i++) free(g.abis[i].params);
    free(g.abis);
    free(g.agg_keys);
    free(g.agg_types);
    LLVMDisposeBuilder(g.b);
    LLVMDisposeBuilder(g.entry_b);
    LLVMDisposeModule(g.mod);
    if (tm) LLVMDisposeTargetMachine(tm);
    LLVMContextDispose(g.ctx);
    return ok;
}
