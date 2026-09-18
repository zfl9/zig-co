const std = @import("std");
// struct field pointer aliasing write across a suspend: p=&s.x; p.*=9; @yield(); return s.x.
// Pointer fresh-read semantics: after the suspend s.x reads the frame slot's current value 9 (not a snapshot,
// since the writer is the user's own pointer); expect 9.
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
const Pair = struct { x: u32, y: u32 };

z_fn job() u32 {
    var s = Pair{ .x = 5, .y = 3 };
    const p = &s.x;
    p.* = 9;
    _ = @yield();
    const result = s.x;
    if (result != 9) @panic("ptr field store cross-suspend violated");
    return result;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 9) return error.WrongResult;
}
