// `ResumeArg = void` keeps the yield's result in `resume_value_zero_width`: the yield still parks as
// usual, but no `.resuming` payload load, state/payload pointer, frame slot or placement entry
// exists for it. The `resume-value-load` gate reads this shape's pre-opt IR and requires no task
// field pointer or payload pointer in the worker body.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker() u32 {
    _ = @yield();
    return 5;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{});
    defer t.free(alloc);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, {});
    switch (t.state) {
        .done => |v| if (v != 5) return error.ValueMismatch,
        else => return error.NotDone,
    }
}
