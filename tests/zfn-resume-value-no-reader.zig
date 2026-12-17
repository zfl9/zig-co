// A `@yield()` whose resume value has runtime bits but no emitted reader: the yield still parks and
// its result is still requested, but the body emits no task/state access, no `.resuming` payload
// pointer, no frame slot, no save and no load. `resume-value-placement` counts it direct because an
// empty reader set crosses no suspension, and `resume-value-load` emits no line for it. The
// `resume-value-load` gate reads this shape's pre-opt IR and requires neither a task-field pointer
// nor a `.resuming` payload pointer in the worker body.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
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
    @resume(t, 9);
    switch (t.state) {
        .done => |v| if (v != 5) return error.ValueMismatch,
        else => return error.NotDone,
    }
}
