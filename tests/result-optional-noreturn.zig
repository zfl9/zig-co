// `?noreturn` holds a value even though its payload is the no-value type: the only value is `null`,
// so it is a legal `Result` and the "must be able to hold a value" refusal must not reach it. This
// pins the boundary of that rule -- it is about types with no value at all, not about the `noreturn`
// token appearing in the declaration -- and the task here finishes normally: the completion path
// stores the `null` payload and the driver reads it back.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = ?noreturn;
    pub const ResumeArg = struct {};
};

comptime {
    if (@sizeOf(?noreturn) != 0) @compileError("this test must keep the payload single-valued");
}

zfn worker() ?noreturn {
    _ = @yield();
    return null;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const t = try @spawn(gpa_state.allocator(), worker, .{});
    defer settle_and_free(t, gpa_state.allocator());
    if (t.state != .yielded) return error.BadFirstDrive;
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (v != null) return error.BadPayload;
        },
        else => return error.NotDone,
    }
}
