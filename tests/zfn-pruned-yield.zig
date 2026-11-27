const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

// A `@yield` that Sema prunes. AstGen judges the declaration on its source form, so this is a legal
// zfn whose AIR carries no z instruction at all; the pass used to fall through every route
// here (no frame type, no error) and the failure surfaced later from whatever spawned the function,
// as a generic spawn refusal at the declaration. The body now takes the suspension-free leaf path:
// nothing suspends, so the first drive runs it to its end.
const enabled = false;

zfn leaf() u32 {
    if (enabled) {
        _ = @yield();
    }
    return 7;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const alloc = gpa_state.allocator();
    const task = try @spawn(alloc, leaf, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state != .done) return error.WantDone;
    if (task.state.done != 7) return error.WantSeven;
}
