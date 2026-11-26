// A `void` zfn stores a non-void zcall result into a local. This is a booked compiler ICE:
// `Emitter.callResultLocation` requires a function result location before it switches on the
// call-result target, so the `.store` target aborts inside a caller that has no result location.
// After the fix this case must compile, run, and observe 42; move it to tests/ with the same
// assertion and remove it from this booking directory.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = void;
    pub const ResumeArg = struct {};
};

zfn leaf() u32 {
    _ = @yield();
    return 42;
}

zfn caller() void {
    var x: u32 = 0;
    x = zcall leaf();
    if (x != 42) @panic("BadStore");
}

pub fn main() !void {
    var gpa: std.heap.GeneralPurposeAllocator(.{}) = .{};
    const task = try @spawn(gpa.allocator(), caller, .{});
    while (task.state == .yielded) @resume(task, .{});
    if (task.state != .done) return error.NotDone;
}
