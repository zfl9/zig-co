// A labeled switch whose operand is `u0` and whose one case is a range. Expect: 3. Both range
// endpoints are values of a type that has only one, so the case folds to a branch instead of a
// comparison, and the `continue :sw` back edge carries the three entries.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn worker() u32 {
    var n: u32 = 0;
    sw: switch (@as(u0, 0)) {
        0...0 => {
            n += 1;
            if (n < 3) continue :sw 0;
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
