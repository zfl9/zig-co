const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const State = enum { start, middle, done };

// Staged probe for the `switch ... continue :label` shape in a z_fn body: a state machine whose
// cases hand control to another case with a fresh operand. Legal Zig, and the pass declines the
// function today -- with wording that names this construct rather than a surviving
// pseudo-instruction. The ledger entry "`switch ... continue :label` in a z_fn body" tracks the
// lowering that must make this PASS with the assertion below.
z_fn machine(n: u32) u32 {
    var acc: u32 = n;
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
    const root = try @spawn(alloc, machine, .{21});
    while (root.state == .yielded) @resume(root, .{});
    // 21 (param) -> +1 -> 22 -> *2 -> 44.
    if (root.state.done != 44) return error.SnapshotViolation;
}
