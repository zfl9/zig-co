// minimal spill ring: a single straight-line suspend plus a scalar across the suspend (x
// defined before the yield and used after, going through a frame slot).
// Expect: PASS, RUN=0 (out == 5+1111, the same leaf-side semantics as loc1b; a single leaf here g:
// 0->1->11, x=5, out=16).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = void;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

zfn leaf(out: *u32) void {
    const x = g + 5; // seg0 def, surviving across the suspend
    _ = @yield();
    g = g + 10;
    out.* = x + g; // R use point: x reloaded through the frame
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    var out: u32 = 0;
    g = 0;
    const t = try @spawn(alloc, leaf, .{&out});
    defer settle_and_free(t, alloc);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    if (g != 0) return error.WrongSeg1;
    @resume(t, .{});
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
    // the head segment leaves g untouched (when x=g+5 with g=0 -> x=5); R segment g=10; out=5+10=15.
    if (out != 15) return error.BadVal;
    if (g != 10) return error.BadG;
}
