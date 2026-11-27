// A non-void R leaf (with an argument plus @yield); the spawn first call yields and
// resumes to done.
// Expect: link succeeds, RUN=0; out == 99 (frame slot write), state.done == 7 (the result store
// writes back to the caller slot
// through the resume-triggered done path); plus a liveness z_depth regression pin.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn root(out: *u32) u32 {
    out.* = 99;
    @yield();
    return 7;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    var out: u32 = 0;
    const t = try @spawn(heap.allocator(), root, .{&out});
    defer settle_and_free(t, heap.allocator());
    if (out != 99) return error.BadOut;
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, {});
    switch (t.state) {
        .done => |v| {
            if (v != 7) return error.BadResult;
        },
        else => return error.NotDone,
    }
}
