// Yield value materialization: @yield() returns the resume arg, used in the
// immediately following chunk.
// Expect: link succeeds, RUN=0; after resume(41) out == 41 and state == .done.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const ResumeArg = u32;
};

zfn leaf(out: *u32) void {
    const fd = @yield();
    out.* = fd;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    var out: u32 = 0;
    const t = try @spawn(gpa.allocator(), leaf, .{&out});
    defer t.free(gpa.allocator());
    @resume(t, 41);
    if (out != 41) return error.BadArg;
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
}
