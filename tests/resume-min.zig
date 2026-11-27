// Minimal resume: void R plus an empty ResumeArg, one yield, should be done after resume.
// Expect: link succeeds, RUN=0; the first call leaves state == .yielded, and after resume state == .done.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const ResumeArg = struct {};
};

zfn leaf() void {
    _ = @yield();
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const t = try @spawn(gpa.allocator(), leaf, .{});
    defer t.free(gpa.allocator());
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, .{});
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
}
