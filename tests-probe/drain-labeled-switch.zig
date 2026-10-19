// Staged probe: a valid program the pass declines today. The defer is cloned into the cancel
// drain of the `z_call`, and the drain copy of the labeled switch is a member of a body no
// container references, so the main-body-rooted collection misses it and the emitter has no frame
// slot to hand it. Kept here until the drain-side collection is fixed; then it belongs in tests/
// with its assertion.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Phase = enum { a, b };

z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v + 1;
}

// A labeled switch inside a defer body. The defer is cloned into the cancel drain of the z_call
// below, so the drain's copy of the switch is a member of a body no container references.
z_fn worker(v: u32) u32 {
    defer {
        sw: switch (@as(Phase, .a)) {
            .a => continue :sw .b,
            .b => {},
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
