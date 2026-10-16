// error: this function: `switch ... continue :label` in a z_fn body is not supported yet
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const State = enum { a, b, c };

/// The dispatch idiom a state machine uses: a switch inside a loop whose cases hand control to
/// another case with a fresh operand. Legal Zig, and the flat emitter has no shape for the jump
/// back to the switch head yet, so the pass declines the whole function -- with this wording, not
/// the name of a surviving pseudo-instruction.
z_fn machine(n: u32) u32 {
    var acc: u32 = n;
    sw: switch (@as(State, .a)) {
        .a => {
            acc +%= 1;
            continue :sw .b;
        },
        .b => {
            acc +%= 2;
            continue :sw .c;
        },
        .c => {},
    }
    _ = @yield();
    return acc;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, machine, .{21});
    while (root.state == .yielded) @resume(root, .{});
}
