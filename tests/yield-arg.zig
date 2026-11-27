// Yield value materialization: @yield() returns the resume arg, used in the
// immediately following chunk.
// Expect: link succeeds, RUN=0; after resume(41) out == 41 and state == .done.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const ResumeArg = u32;
};

zfn leaf(out: *u32) void {
    const fd = @yield();
    out.* = fd;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    var out: u32 = 0;
    const t = try @spawn(heap.allocator(), leaf, .{&out});
    defer settle_and_free(t, heap.allocator());
    @resume(t, 41);
    if (out != 41) return error.BadArg;
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
}
