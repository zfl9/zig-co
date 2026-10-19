// Staged probe: a valid program the pass declines today. The defer is cloned into the cancel
// drain of the `z_call`, and the drain copy of the `@task()` pseudo-instruction is a member of a
// body no container references, so the in-place rewrite over the main body never replaces it and
// the emitter stops on the leftover pseudo-instruction. Kept here until the drain-side collection
// is fixed; then it belongs in tests/ with its assertion.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v + 1;
}

// The `@task()` query in a defer body: the drain copy of the pseudo-instruction is a member of a
// body no container references, so the in-place rewrite that replaces every z_task never sees it.
z_fn worker(v: u32) u32 {
    defer {
        if (@task().canceling) {
            // observe only
        }
    }
    const r = z_call leaf(v);
    return r;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{5});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 6) return error.Want6;
}
