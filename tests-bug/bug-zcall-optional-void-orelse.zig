// Booked bug: a `zcall` whose callee returns `?void` and whose result is consumed by
// `orelse` in the caller makes z_lowering abort with an ICE:
//   z_lowering ICE: z_br to void label N must carry .void_value
// The source is accepted by Sema and the same pattern with `if (res == null)` works.
//
// Reproduce with the stage3 binary at source stamp
// 83a166eeb610bc9e36798bcaa0f2bb18975885a031ad8604ec5825af402ebc9a:
//   ./zig build-exe -fno-emit-bin -O Debug \
//     tests-bug/bug-zcall-optional-void-orelse.zig
// rc=134 (panic in EmittedBody.verify, src/z_lowering/EmittedBody.zig:530).
// Replace the `orelse foo()` line with `if (res == null) foo();` and it compiles.
//
// Repair route: optional-payload joining for zero-width `?void` results must use a void
// branch argument / void merge label; or lower `a orelse b` over `?void` zcall results
// without the non-void branch arg.
const std = @import("std");

pub const ZContext = struct {
    pub const Result = void;
    pub const ResumeArg = union(enum) { task_cancel, req_done: u32 };
};

zfn leaf() ?void {
    switch (@yield()) {
        .req_done => {},
        .task_cancel => return null,
    }
    return {};
}

fn foo() void {}

zfn root() void {
    while (true) {
        const res = zcall leaf();
        res orelse foo();
    }
}

pub fn main() void {
    const t = @spawn(std.heap.page_allocator, root, .{}) catch unreachable;
    while (t.state == .yielded) @resume(t, .{ .req_done = 0 });
    t.free(std.heap.page_allocator);
}
