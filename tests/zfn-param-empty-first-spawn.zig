// A declared runtime parameter whose type has exactly one possible value (`struct {}`) takes no
// frame slot: the callee's body binds it to its value and never reads a slot for it.
// Coverage: the `@spawn` frame prologue writes one slot per parameter that has more than one value,
// so the u32 behind the empty struct lands in slot 0 and the resumed body reads it back from there.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Empty = struct {};

zfn headEmpty(e: Empty, x: u32) u32 {
    _ = @yield();
    _ = e;
    return x + 1;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const a = gpa.allocator();
    const t = try @spawn(a, headEmpty, .{ Empty{}, 10 });
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != 11) return error.Want11;
}
