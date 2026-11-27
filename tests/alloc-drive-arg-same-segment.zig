// A pointer handed to @spawn is valid for the synchronous first drive, so a local whose storage is
// only accessed by that drive can stay on the stack.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn callee(p: *u32) u32 {
    const result = p.* + 1;
    @yield();
    return result;
}

zfn caller(alloc: std.mem.Allocator) u32 {
    var value: u32 = 41;
    const t = @spawn(alloc, callee, .{&value}) catch return 0;
    while (t.state == .yielded) @resume(t, {});
    const got = switch (t.state) {
        .done => |result| result,
        else => return 0,
    };
    t.free(alloc);
    const result = got + value;
    @yield();
    return result;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const alloc = gpa_state.allocator();
    const t = try @spawn(alloc, caller, .{alloc});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    switch (t.state) {
        .done => |value| if (value != 83) @panic("spawn drive argument"),
        else => @panic("task did not finish"),
    }
}
