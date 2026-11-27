// in-loop switch shape: a switch inside the while body, with a suspend in a case arm (a
// common state-machine shape).
// Expect: PASS, RUN=0 (k=1 -> 3 resumes -> done(3); k=0 -> straight to done(3), no suspend).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn leaf(k: u32) u32 {
    var i: u32 = 0;
    while (i < 3) {
        switch (k) {
            1 => {
                _ = @yield();
                i += 1;
            },
            else => {
                i += 1;
            },
        }
    }
    return i;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, leaf, .{1});
    defer settle_and_free(t, alloc);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t, 0);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t, 0);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded3,
    }
    @resume(t, 0);
    switch (t.state) {
        .done => |rv| {
            if (rv != 3) return error.BadVal;
        },
        else => return error.NotDone,
    }
    const t2 = try @spawn(alloc, leaf, .{0});
    defer settle_and_free(t2, alloc);
    switch (t2.state) {
        .done => |rv| {
            if (rv != 3) return error.BadVal2;
        },
        else => return error.NotDone2,
    }
}
