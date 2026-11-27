const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

// A labeled switch whose operand is `void`: legal Zig, and the one shape where the re-dispatch
// carries no value at all. The head therefore opens no frame slot, stores nothing, and loads
// nothing to compare -- the case list is empty and control falls straight to the `else` body --
// while `continue :sw {}` only branches back to the head. Three entries into that body make the
// back edge observable: a lowering that lost it would fall out of the switch after the first one
// and return 1 instead of 3.
zfn machine() u32 {
    var n: u32 = 0;
    sw: switch (@as(void, {})) {
        else => {
            n += 1;
            if (n < 3) continue :sw {};
            break :sw;
        },
    }
    _ = @yield();
    return n;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, machine, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 3) return error.WantThreeRedispatchRounds;
}
