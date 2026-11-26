// Root module of the cross-`-M` inlining probe, ordinary-function arm. `comp` and `leaf` have the
// same shape as in `root-zcall.zig` minus the suspension, so the pair separates "does the module
// boundary stop inlining" from "does the `zcall` lowering add something the inliner refuses".
//
//   ./zig build-exe --dep dep -OReleaseFast -fllvm \
//     -Mroot=tests-probe/cross-module-inline/root-ordinary.zig \
//     -Mdep=tests-probe/cross-module-inline/dep-ordinary.zig \
//     -femit-llvm-ir=work/tmp/scratch/cross-module-inline/cross-ordinary.ll -fno-emit-bin
//
// `-OReleaseFast` goes before `-Mroot`: `-M` snapshots the module options, so a trailing `-O`
// reaches no module and every arm compiles at Debug, where nothing is inlined.
//
const dep = @import("dep");

fn comp(v: u32) u32 {
    return dep.leaf(v) + 1;
}

export fn run(v: u32) u32 {
    return comp(v);
}

// `build-exe` demands a root `main`; the measurement rides on `run`: an exported symbol is the
// one reachability root that does not get folded away before codegen.
pub fn main() void {}
