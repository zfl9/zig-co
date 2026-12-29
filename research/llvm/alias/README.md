# LLVM `noalias` on an ABI pointer: source extracts and probes

Material for `docs/discussions/2026-11-28-frame-noalias.md`. The rule lives in `docs/z-spec.md`
§4.1; this directory keeps the third-party text and the probes that measure it.

Provenance: `llvm-project` `release/20.x`, fetched 2026-11-28. The alias-analysis sources come from
a sparse clone (`llvm/lib/Analysis` et al.), the LangRef from the raw file of the same branch. The
host toolchain used for the probes is LLVM 20.1.8, the major version Zig 0.15.2 builds against;
the probe IR and readings come from the 2026-11-28 stage3 build.

## Files

- `LangRef-noalias-and-based-on.rst` — the parameter attribute's contract and the closed derivation
  rules for "based on", verbatim with line numbers.
- `AliasAnalysis-noalias-args.cpp` — the implementation: a `noalias` argument is an identified
  object, and `BasicAAResult::aliasCheck` returns NoAlias against anything not derived from it.
- `probe/t1.ll`, `t2.ll`, `t3.ll` — the minimal AA probes: does a store through another argument,
  a pointer loaded from memory, or a pointer handed to an opaque call stop a load from the
  `noalias` argument from being forwarded? LLVM 20 forwards in all three.
- `probe/escape_alias.zig`, `probe/self_link.zig` — the zfn shapes: a local whose address escapes
  through a global, and the documented self-referential local. Both are frame-resident, both read
  the frame slot again after a non-frame-derived write into it.

## The based-on definition

LangRef defines "based on" by a closed list: `getelementptr`, `bitcast`, `inttoptr` (transitive).
A `load` is not on the list. A pointer value stored into memory and read back is therefore *not*
based on the pointer that was stored there, even when the bits are the same address — and the
`noalias` contract is stated in exactly those terms:

> memory locations accessed via pointer values based on the argument ... are not also accessed,
> during the execution of the function, via pointer values not based on the argument

The implementation matches: `isIdentifiedObject` counts a `noalias` argument as identified, and the
two checks in `BasicAAResult::aliasCheck` return NoAlias both for an identified-object pair and for
an escape source (a load, an `inttoptr`, a call result) that is not captured before the access.
`t2.ll` shows the consequence directly:

```llvm
define i32 @f(ptr noalias %p, ptr %slot) {
  store i32 1, ptr %p, align 4
  %q = load ptr, ptr %slot, align 8     ; may be a copy of %p; not "based on" it
  store i32 2, ptr %q, align 4
  %v = load i32, ptr %p, align 4
  ret i32 %v
}
```

`opt-20 -passes=gvn,instcombine` turns the load into `ret i32 1`: the store through the reloaded
pointer is assumed not to touch `%p`.

## The zfn frame shape

`ValueRequests.classifyAllocs` (`src/z_lowering/ValueRequests.zig`) uses `PointerFlow` to classify
address-taken locals as `address_escape` and places them in the frame, and
`docs/discussions/2026-10-26-self-referential-locals-across-suspend.md` §3.3 rewrites `&node` uses
to frame slot addresses. So the frame is where pointer values that point into the frame itself are
stored and reloaded. The pre-optimization IR of `probe/self_link.zig`, trimmed to the lowered zfn (`%1` is the frame
parameter; `%6` is the `node` slot inside it). The GEPs and index arithmetic for the two copies are
elided; the `memset`/`memcpy` calls and the store through the reloaded pointer are verbatim:

```llvm
define internal fastcc i1 @self_link.self_link(ptr align 8 nonnull dereferenceable(24) %0, ptr align 8 nonnull dereferenceable(32) %1, ptr align 4 dereferenceable(4) %2) unnamed_addr #3 {
Entry:
  %5 = getelementptr inbounds { i8, [7 x i8], %self_link.Node }, ptr %1, i32 0, i32 0
  %6 = getelementptr inbounds { i8, [7 x i8], %self_link.Node }, ptr %1, i32 0, i32 2
  %7 = load i8, ptr %5, align 1
  switch i8 %7, label %Default [ i8 0, label %Case
                                 i8 1, label %Case1 ]
Case:
  br label %ZLabel
Case1:
  br label %ZLabel1
Default:
  unreachable
ZLabel:
  call void @llvm.memset.p0.i64(ptr align 8 %6, i8 undef, i64 24, i1 false)
  store ptr %6, ptr %6, align 8                  ; node.prev = &node
  %9 = getelementptr inbounds %self_link.Node, ptr %6, i32 0, i32 1
  store ptr %6, ptr %9, align 8                  ; node.next = &node
  store i32 5, ptr %10, align 4                  ; node.val = 5
  store i8 1, ptr %5, align 1                    ; frame.pc = 1
  ret i1 false
ZLabel1:
  call void @llvm.memcpy.p0.p0.i64(ptr align 8 %4, ptr align 8 %6, i64 24, i1 false)
  %12 = load i32, ptr %11, align 4               ; a = node.val (through a copy)
  %14 = load ptr, ptr %13, align 8               ; node.next, reloaded from the frame
  store i32 7, ptr %15, align 4                  ; node.val = 7 through that pointer
  call void @llvm.memcpy.p0.p0.i64(ptr align 8 %3, ptr align 8 %6, i64 24, i1 false)
  %17 = load i32, ptr %16, align 4               ; b = node.val (second copy)
  %19 = add nuw i32 %18, %17
  store i32 %19, ptr %2, align 4
  ret i1 true
}
```

With `noalias` added to `%1` and nothing else changed, the O2 pipeline removes the second copy and
folds `a * 100 + b` into `a * 101` (`opt-20 -passes='default<O2>'`):

```llvm
define internal fastcc noundef i1 @self_link.self_link(ptr noalias nocapture nonnull readnone align 8 %0, ptr noalias nonnull align 8 dereferenceable(32) %1, ptr nocapture writeonly align 4 dereferenceable(4) %2) unnamed_addr #2 {
Entry:
  %3 = load i8, ptr %1, align 8
  %switch = icmp ne i8 %3, 0
  %4 = getelementptr inbounds nuw i8, ptr %1, i64 16
  br i1 %switch, label %ZLabel1, label %ZLabel
ZLabel:
  %5 = getelementptr inbounds nuw i8, ptr %1, i64 8
  store ptr %5, ptr %5, align 8
  store ptr %5, ptr %4, align 8
  %6 = getelementptr inbounds nuw i8, ptr %1, i64 24
  store i32 5, ptr %6, align 8
  store i8 1, ptr %1, align 8
  br label %common.ret
ZLabel1:
  %.sroa.1.0..sroa_idx = getelementptr inbounds nuw i8, ptr %1, i64 24
  %.sroa.1.0.copyload = load i32, ptr %.sroa.1.0..sroa_idx, align 8
  %7 = load ptr, ptr %4, align 8
  %8 = getelementptr inbounds nuw i8, ptr %7, i64 16
  store i32 7, ptr %8, align 4
  %9 = mul nuw i32 %.sroa.1.0.copyload, 101
  store i32 %9, ptr %2, align 4
  br label %common.ret
}
```

Run: control prints `ok` (507), the `noalias` build prints `got 505, want 507`.

## Reproduce

From the tree root:

```bash
# `lib` is the tests-probe convention (a symlink to tests/lib); it is not committed here.
ln -sfn ../../../../tests/lib research/llvm/alias/probe/lib
mkdir -p work/tmp/scratch

# self_link: insert `noalias` on the second hidden parameter only (the frame).
ZIG_LOCAL_CACHE_DIR=$PWD/work/cache/local ZIG_GLOBAL_CACHE_DIR=$PWD/work/cache/global \
  build/stage3/bin/zig build-exe research/llvm/alias/probe/self_link.zig -OReleaseFast \
    --verbose-llvm-ir=work/tmp/scratch/self_link.pre.ll -femit-bin=work/tmp/scratch/self_link
sed 's/@self_link.self_link(ptr align 8 nonnull dereferenceable(24) %0, ptr align 8 nonnull/@self_link.self_link(ptr align 8 nonnull dereferenceable(24) %0, ptr noalias align 8 nonnull/' \
  work/tmp/scratch/self_link.pre.ll > work/tmp/scratch/self_link.pre-noalias.ll

# escape_alias: same edit, its frame parameter is `ptr align 4 ... %1`.
ZIG_LOCAL_CACHE_DIR=$PWD/work/cache/local ZIG_GLOBAL_CACHE_DIR=$PWD/work/cache/global \
  build/stage3/bin/zig build-exe research/llvm/alias/probe/escape_alias.zig -OReleaseFast \
    --verbose-llvm-ir=work/tmp/scratch/escape_alias.pre.ll -femit-bin=work/tmp/scratch/escape_alias
sed 's/@escape_alias.escape_alias(ptr align 8 nonnull dereferenceable(24) %0, ptr align 4 nonnull/@escape_alias.escape_alias(ptr align 8 nonnull dereferenceable(24) %0, ptr noalias align 4 nonnull/' \
  work/tmp/scratch/escape_alias.pre.ll > work/tmp/scratch/escape_alias.pre-noalias.ll

# The module defines its own `_start`, so link without the C runtime start files.
for p in self_link escape_alias; do
  clang -O2 -nostartfiles -no-pie work/tmp/scratch/$p.pre.ll -o work/tmp/scratch/$p.ctrl
  clang -O2 -nostartfiles -no-pie work/tmp/scratch/$p.pre-noalias.ll -o work/tmp/scratch/$p.bad
  work/tmp/scratch/$p.ctrl; work/tmp/scratch/$p.bad
done
```

The attribute has to be added by hand because the compiler does not emit it: `addZfnHiddenParamAttrs`
(`src/codegen/llvm.zig`) declares alignment and extent for the hidden parameters, and no
`noalias`.
