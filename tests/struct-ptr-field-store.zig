const std = @import("std");
const Heap = @import("lib/Heap.zig");
// struct field pointer aliasing write across a suspend: p=&s.x; p.*=9; @yield(); return s.x.
// Pointer fresh-read semantics: after the suspend s.x reads the frame slot's current value 9 (not a snapshot,
// since the writer is the user's own pointer); expect 9.
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
const Pair = struct { x: u32, y: u32 };

zfn job() u32 {
    var s = Pair{ .x = 5, .y = 3 };
    const p = &s.x;
    p.* = 9;
    _ = @yield();
    const result = s.x;
    if (result != 9) @panic("ptr field store cross-suspend violated");
    return result;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 9) return error.WrongResult;
}
