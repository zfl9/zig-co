const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// One cross-suspend value handed to two zcall sites in sequence. Each call site's setup must
// read the load the pass placed for that call site; a shared plan-copy rewrite made the second
// setup read the first call site's load, which does not dominate it, and the flat emitter handed
// LLVM a module that aborted with "Instruction does not dominate all uses". Expect 2.
zfn callee(v: u32) u32 {
    _ = @yield();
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
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{@as(bool, true)});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 2) return error.SnapshotViolation;
}
