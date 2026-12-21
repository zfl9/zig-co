const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// One cross-suspend value handed to two zcall sites in sequence. Each call site's setup must
// read the load the pass placed for that call site; reading the other site's load does not
// dominate this site, which the emitted-body verifier rejects before LLVM sees it. Expect 2.
zfn callee(v: u32) u32 {
    @yield();
    return v;
}

zfn worker(c: bool) u32 {
    const v = blk: {
        if (c) break :blk @as(u32, 1);
        break :blk @as(u32, 2);
    };
    const a = zcall callee(v);
    const b = zcall callee(v);
    return a + b;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{@as(bool, true)});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 2) return error.SnapshotViolation;
}
