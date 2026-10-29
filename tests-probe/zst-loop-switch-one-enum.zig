// A loop switch whose operand is a one-variant enum. Expect: 3. The operand has no bits, but the
// switch still has an item and re-enters through continue; the lowering must not lose the back edge
// or compare a zero-width value.
const std = @import("std");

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
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{});
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 3) return error.BadResult,
        else => return error.NotDone,
    }
}
