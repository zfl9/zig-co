// A zero-sized zcall result returned directly by the caller. Expect: .done with a zero-sized
// payload. The ret delivers nothing: the driver reads no bytes and the caller's reader takes the
// one value.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Empty = struct {};

pub const ZContext = struct {
    pub const Result = Empty;
    pub const ResumeArg = void;
};

zfn callee() Empty {
    @yield();
    return .{};
}

zfn caller() Empty {
    return zcall callee();
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const a = heap.allocator();
    const t = try @spawn(a, caller, .{});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, {});
    switch (t.state) {
        .done => |v| if (@sizeOf(@TypeOf(v)) != 0) return error.BadResult,
        else => return error.NotDone,
    }
}
