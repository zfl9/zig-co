// Root module of the cross-`-M` inlining probe, `zcall` arm: `comp` is a `zfn` whose only call is a
// `zcall` into another `-M` module. The same source with the dependency imported by path is
// `import-file-zcall.zig`; the ordinary-function control is `root-ordinary.zig`.
//
// Reproduction (optimized IR is the only reading that answers "did it inline"; `--verbose-llvm-ir`
// is unoptimized and cannot):
//
//   ./zig build-exe --dep dep -OReleaseFast -fllvm \
//     -Mroot=tests-probe/cross-module-inline/root-zcall.zig \
//     -Mdep=tests-probe/cross-module-inline/dep-z.zig \
//     -femit-llvm-ir=work/tmp/scratch/cross-module-inline/cross-zcall.ll -fno-emit-bin
//
// `-OReleaseFast` goes before `-Mroot`: `-M` snapshots the module options, so a trailing `-O`
// reaches no module and every arm compiles at Debug, where nothing is inlined.
//
const std = @import("std");
const dep = @import("dep");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn comp(v: u32) u32 {
    const a = zcall dep.leaf(v);
    return a + 1;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, comp, .{21});
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != 43) return error.Want43;
}
