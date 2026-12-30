# cross-module-inline -- inlining across `-M` modules

Four arms measure whether the optimizer inlines a `zcall` edge or an ordinary call across an `-M`
module boundary. The one-file probe runner cannot compile these two-module shapes, so run them from
the repository root with the commands below.

| arm | root file | dependency |
|---|---|---|
| cross-module `zcall` | `root-zcall.zig` | `dep-z.zig` through `-Mdep=dep` |
| same-module `zcall` | `import-file-zcall.zig` | `@import("dep-z.zig")` |
| cross-module ordinary | `root-ordinary.zig` | `dep-ordinary.zig` through `-Mdep=dep` |
| same-module ordinary | `import-file-ordinary.zig` | `@import("dep-ordinary.zig")` |

## Flag order decides the mode

`-O`, `-target`, `-mcpu` and the other module creation options are snapshotted by `-M`
(`handleModArg` copies `mod_opts.*` in `src/main.zig`). A `-OReleaseFast` placed after the last `-M`
reaches no module: everything compiles at Debug, where no inlining pipeline runs. Place the option
before the `-M` it should apply to; it then carries over to the modules that follow. A positional
source file is unaffected: it becomes the root module after argument parsing and uses the final
module options.

## Commands

```sh
# cross-module, zcall
./zig build-exe --dep dep -OReleaseFast -fllvm \
  -Mroot=tests-probe/cross-module-inline/root-zcall.zig \
  -Mdep=tests-probe/cross-module-inline/dep-z.zig \
  --cache-dir work/cache/local --global-cache-dir work/cache/global \
  -femit-llvm-ir=work/tmp/scratch/cross-module-inline/cross-zcall.ll -fno-emit-bin

# same-module, zcall
./zig build-exe -OReleaseFast -fllvm tests-probe/cross-module-inline/import-file-zcall.zig \
  --cache-dir work/cache/local --global-cache-dir work/cache/global \
  -femit-llvm-ir=work/tmp/scratch/cross-module-inline/import-zcall.ll -fno-emit-bin

# cross-module, ordinary
./zig build-exe --dep dep -OReleaseFast -fllvm \
  -Mroot=tests-probe/cross-module-inline/root-ordinary.zig \
  -Mdep=tests-probe/cross-module-inline/dep-ordinary.zig \
  --cache-dir work/cache/local --global-cache-dir work/cache/global \
  -femit-llvm-ir=work/tmp/scratch/cross-module-inline/cross-ordinary.ll -fno-emit-bin

# same-module, ordinary
./zig build-exe -OReleaseFast -fllvm tests-probe/cross-module-inline/import-file-ordinary.zig \
  --cache-dir work/cache/local --global-cache-dir work/cache/global \
  -femit-llvm-ir=work/tmp/scratch/cross-module-inline/import-ordinary.ll -fno-emit-bin
```

`-femit-llvm-ir` writes the optimized module and shows whether the call was inlined;
`--verbose-llvm-ir` writes the unoptimized module, which shows a call in every arm.

## Readings (2026-11-07, source stamp `9ea7b1d7`, compiler `0.15.2+co`)

| arm | optimized IR |
|---|---|
| cross-module `zcall` | no call to the child; its blocks appear inside `comp` (`dep-z.leaf.exit`), and `comp`'s body is line-for-line the same as the same-module arm (53 lines each, after normalizing symbol names and debug metadata) |
| same-module `zcall` | same body; the only remaining call is the driver's first drive of `comp`, which belongs to the spawn path; the `zcall` edge is inlined |
| cross-module ordinary | `run` holds only `shl nuw i32 %0, 1` and `or disjoint`, so both `comp` and `leaf` were inlined |
| same-module ordinary | same |

The two controls reproduce with the flag order swapped (`-OReleaseFast` after the last `-M`):
then both `zcall` arms keep `call fastcc i1 @...leaf`. The symptom follows the optimize mode; the
module boundary has no effect. Stock 0.15.2 gives the same pair of readings for the ordinary arm.

## `-M` modules share the LLVM object

All `-M` modules of one compilation share one `Zcu` and one LLVM object
(`Compilation.zcu`, `Zcu.llvm_object`). `-M` limits namespaces, the dependency graph and module
options; the optimizer sees the callee's body across the boundary. A separate compilation artifact
(another `Compile` step, a `.a` or `.so` input) is the boundary that needs LTO before the optimizer
can see the callee's body.
