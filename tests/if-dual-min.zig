// Boundary 2b+: minimal suspend in both arms (empty head; zero demand; two ifs).
// Status (split frozen, A will finish): REJECT (multi-suspend gate).
// Target (A): PASS, RUN=0 (v=5: yield -> ret=7; v=0: yield -> ret=9).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn leaf(v: u32) u32 {
    if (v > 0) {
        @yield();
    } else {
        @yield();
    }
    if (v > 0) {
        return 7;
    } else {
        return 9;
    }
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t1 = try @spawn(alloc, leaf, .{5});
    defer settle_and_free(t1, alloc);
    switch (t1.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t1, {});
    switch (t1.state) {
        .done => |rv| {
            if (rv != 7) return error.BadTrue;
        },
        else => return error.NotDone1,
    }
    const t2 = try @spawn(alloc, leaf, .{0});
    defer settle_and_free(t2, alloc);
    switch (t2.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t2, {});
    switch (t2.state) {
        .done => |rv| {
            if (rv != 9) return error.BadFalse;
        },
        else => return error.NotDone2,
    }
}
