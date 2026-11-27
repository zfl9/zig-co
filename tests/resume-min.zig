// Minimal resume: void R plus an empty ResumeArg, one yield, should be done after resume.
// Expect: link succeeds, RUN=0; the first call leaves state == .yielded, and after resume state == .done.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const ResumeArg = void;
};

zfn leaf() void {
    @yield();
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const t = try @spawn(heap.allocator(), leaf, .{});
    defer settle_and_free(t, heap.allocator());
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, {});
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
}
