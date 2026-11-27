// minimal try slot shape: a suspend inside the try continuation (a void yield, no value
// across segments).
// Expect: PASS, RUN=0 (after resume g==10 and done).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = error{Zero}!void;
    pub const ResumeArg = u32;
};
var g: u32 = 0;

fn fallible(v: u32) !u32 {
    if (v == 0) return error.Zero;
    return v * 2;
}
zfn leaf(v: u32) error{Zero}!void {
    const a = try fallible(v);
    _ = @yield();
    g = a;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, leaf, .{5});
    defer settle_and_free(t, alloc);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, 0);
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
    if (g != 10) return error.BadVal;
    // Error path: on first entry it takes the try_body error return -> converges to DONE
    // (error.Zero), never suspends.
    const t2 = try @spawn(alloc, leaf, .{0});
    defer settle_and_free(t2, alloc);
    switch (t2.state) {
        .done => |rv| {
            if (rv != error.Zero) return error.BadErr;
        },
        else => return error.NotDone2,
    }
}
