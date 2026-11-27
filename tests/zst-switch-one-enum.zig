// A plain switch whose operand is a one-variant enum and whose case list has an item. Expect: 30.
// The operand has no bits; the case comparison must not lower a zero-width integer or lose the
// case arm.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const One = enum { only };

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn worker(flag: bool) u32 {
    var e: One = .only;
    if (flag) e = .only;
    switch (e) {
        .only => {
            _ = @yield();
            return 30;
        },
    }
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{true});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 30) return error.BadResult,
        else => return error.NotDone,
    }
}
