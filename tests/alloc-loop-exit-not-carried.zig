// A loop that leaves right after its suspension does not carry anything around: nothing reads the
// storage again, so it may stay on the native stack. A loop that comes back around does, and the
// storage has to be in the frame. The two shapes differ by one statement and the placement counts
// are the observable -- a frame-placed value would also print the right number.
//
// The `back_edge` control is the second half of the pin: a rule that kept both on the stack would
// pass on the first zfn alone, and would be wrong here.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

/// One read, then the suspension, then the loop leaves. Nothing touches the array afterwards.
zfn exit_after_suspend() u32 {
    var values: [2]u32 = .{ 1, 1 };
    var captured: u32 = 0;
    var rounds: u32 = 0;
    while (rounds < 1) : (rounds += 1) {
        const slot = &values[1];
        slot.* += 3;
        captured = values[0] + slot.*;
        _ = @yield();
        break;
    }
    return captured;
}

/// Control: the read lands in the round after the suspension, so the storage has to survive it.
zfn back_edge() u32 {
    var values: [2]u32 = .{ 1, 1 };
    var captured: u32 = 0;
    var rounds: u32 = 0;
    while (rounds < 2) : (rounds += 1) {
        const slot = &values[1];
        slot.* += 3;
        if (rounds == 1) captured = values[0] + slot.*;
        _ = @yield();
    }
    return captured;
}

fn run(comptime f: anytype) !u32 {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const alloc = gpa_state.allocator();
    const t = try @spawn(alloc, f, .{});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, .{});
    return switch (t.state) {
        .done => |value| value,
        else => @panic("task did not finish"),
    };
}

pub fn main() !void {
    if (try run(exit_after_suspend) != 5) return error.WantExitShape;
    if (try run(back_edge) != 8) return error.WantBackEdge;
}
