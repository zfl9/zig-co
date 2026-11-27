// ZST return through @spawn: Result = [0]u8. Expect: the task reaches .done and the payload is a
// zero-sized empty array. This isolates the result leg from the parameter-slot defect.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = [0]u8;
    pub const ResumeArg = void;
};

zfn worker() [0]u8 {
    @yield();
    return .{};
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, {});
    switch (t.state) {
        .done => |v| {
            if (@sizeOf(@TypeOf(v)) != 0 or v.len != 0) return error.BadResult;
        },
        else => return error.NotDone,
    }
}
