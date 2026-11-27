// A labeled switch whose operand is a one-variant enum. Expect: 3. The operand has no bits, so it
// takes no frame slot and the case list folds to its one matching case; the `continue :sw` back
// edge is what makes the three entries observable, and a lowering that lost it would return 1.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const One = enum { only };

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn worker() u32 {
    var n: u32 = 0;
    sw: switch (@as(One, .only)) {
        .only => {
            n += 1;
            if (n < 3) continue :sw .only;
            break :sw;
        },
    }
    _ = @yield();
    return n;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 3) return error.BadResult,
        else => return error.NotDone,
    }
}
