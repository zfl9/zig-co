// A zero-sized zcall result returned directly by the parent. Expect: .done with a zero-sized
// payload. The ret delivers nothing: the driver reads no bytes and the parent's reader takes the
// one value.
const std = @import("std");

const Empty = struct {};

pub const ZTaskContext = struct {
    pub const Result = Empty;
    pub const ResumeArg = struct {};
};

zfn child() Empty {
    _ = @yield();
    return .{};
}

zfn parent() Empty {
    return zcall child();
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    const t = try @spawn(a, parent, .{});
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (@sizeOf(@TypeOf(v)) != 0) return error.BadResult,
        else => return error.NotDone,
    }
}
