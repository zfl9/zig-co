// A normal call can return the address it was given. The pointee has to survive the suspension;
// the pointer result itself is a value and is placed by the regular value/spill machinery.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

fn identity(p: *u32) *u32 {
    return p;
}

zfn caller() u32 {
    var value: u32 = 7;
    const p = identity(&value);
    _ = @yield();
    return p.*;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const alloc = gpa_state.allocator();
    const t = try @spawn(alloc, caller, .{});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |value| if (value != 7) @panic("call-returned address"),
        else => @panic("task did not finish"),
    }
}
