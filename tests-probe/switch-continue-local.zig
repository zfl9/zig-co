const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const State = enum { start, middle, done };

// Same state machine as `switch-continue-param.zig`, with no user parameter: the local carries the
// running value instead, so the first rewrite walk to meet the dispatch is the one that redirects
// locals. Staged for the same lowering; must PASS with the assertion below once it lands.
z_fn machine() u32 {
    var acc: u32 = 21;
    sw: switch (@as(State, .start)) {
        .start => {
            acc +%= 1;
            continue :sw .middle;
        },
        .middle => {
            acc *%= 2;
            continue :sw .done;
        },
        .done => {},
    }
    _ = @yield();
    return acc;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, machine, .{});
    while (root.state == .yielded) @resume(root, .{});
    // 21 (local) -> +1 -> 22 -> *2 -> 44.
    if (root.state.done != 44) return error.SnapshotViolation;
}
