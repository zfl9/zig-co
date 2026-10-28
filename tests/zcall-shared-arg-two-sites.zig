const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// One cross-suspend value handed to two z_call sites in sequence. Each call site's setup must
// read the load the pass placed for that call site; a shared plan-copy rewrite made the second
// setup read the first call site's load, which does not dominate it, and the flat emitter handed
// LLVM a module that aborted with "Instruction does not dominate all uses". Expect 2.
z_fn child(v: u32) u32 {
    _ = @yield();
    return v;
}

z_fn worker(c: bool) u32 {
    const v = blk: {
        if (c) break :blk @as(u32, 1);
        break :blk @as(u32, 2);
    };
    const a = z_call child(v);
    const b = z_call child(v);
    return a + b;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{@as(bool, true)});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 2) return error.SnapshotViolation;
}
