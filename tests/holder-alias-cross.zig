// A local whose address is stored in a holder that outlives the suspension must keep its frame
// slot. Nothing after the suspension mentions the local itself, so the escape is invisible to any
// use-based scan: the read through the holder is a fresh value that names neither the local nor its
// address, and a stack slot owned by a resume that already returned would answer with stale bytes.
// RUN=0 (done payload == 5, hand-computed; the holder is `const` because it is only ever read).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn compositor() u32 {
    var x: u32 = 5;
    const holder: *u32 = &x;
    @yield();
    return holder.*;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, compositor, .{});
    defer settle_and_free(t, alloc);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, {});
    switch (t.state) {
        .done => |v| {
            if (v != 5) return error.SnapshotViolation;
        },
        else => return error.NotDone,
    }
}
