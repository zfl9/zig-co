// Yield value materialization (frame path): the first yield value is used after one more yield,
// and the intermediate resume rewrites the resuming payload, so the value must survive through a frame slot.
// Expect: link succeeds, RUN=0; after two resumes out == 41 (not the second resume's 7) and done.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const ResumeArg = u32;
};

zfn leaf(out: *u32) void {
    const a = @yield();
    _ = @yield();
    out.* = a;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    var out: u32 = 0;
    const t = try @spawn(heap.allocator(), leaf, .{&out});
    defer settle_and_free(t, heap.allocator());
    @resume(t, 41);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, 7);
    if (out != 41) return error.BadArg;
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
}
