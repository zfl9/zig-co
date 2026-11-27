// ZST payload inside an optional Result. ?Empty is not zero-sized (it carries a tag), but its
// payload is; this pins the result path that must store the tag while carrying zero payload bytes.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Empty = struct {};

pub const ZContext = struct {
    pub const Result = ?Empty;
    pub const ResumeArg = void;
};

zfn worker() ?Empty {
    @yield();
    return Empty{};
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, {});
    switch (t.state) {
        .done => |v| if (v == null) return error.BadResult,
        else => return error.NotDone,
    }
}
