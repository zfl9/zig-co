// Branch hints must survive lowering. `@branchHint` sits on the AIR `cond_br`/`switch_br` prongs;
// the pass lowers a `cond_br` to `z_cond_br` and re-emits a `switch_br` as a switch whose case
// bodies jump to labels. A hint dropped on either road is invisible at run time: the program still
// returns the right value and only the LLVM branch weights are missing. This case runs every
// hinted shape, so the matrix still proves they are correct programs, and it is the pin the
// branch-hints gate compiles to read the pre-optimization IR: each lowered branch must carry the
// same `!prof` weights as its plain twin.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

fn plain_if(x: u32) u32 {
    if (x == 0) {
        @branchHint(.unlikely);
        return 1;
    }
    return 2;
}

zfn hinted_if(x: u32) u32 {
    _ = @yield();
    if (x == 0) {
        @branchHint(.unlikely);
        return 1;
    }
    return 2;
}

fn plain_switch(x: u32) u32 {
    switch (x) {
        0, 5 => {
            @branchHint(.unlikely);
            return 1;
        },
        1 => return 2,
        2...4 => {
            @branchHint(.unlikely);
            return 3;
        },
        else => {
            @branchHint(.likely);
            return 4;
        },
    }
}

zfn hinted_switch(x: u32) u32 {
    _ = @yield();
    switch (x) {
        0, 5 => {
            @branchHint(.unlikely);
            return 1;
        },
        1 => return 2,
        2...4 => {
            @branchHint(.unlikely);
            return 3;
        },
        else => {
            @branchHint(.likely);
            return 4;
        },
    }
}

fn expectPlain(value: u32, want: u32) !void {
    if (value != want) return error.PlainResult;
}

fn expectTask(alloc: std.mem.Allocator, comptime f: anytype, arg: u32, want: u32) !void {
    const task = try @spawn(alloc, f, .{arg});
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != want) return error.HintedResult;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();

    // A mutated array keeps the operands out of comptime: the branch decision stays in the
    // function the gate reads, instead of being folded before the IR exists. One value is inside
    // the switch's range and one is the hinted case's second item, so both are exercised at run
    // time.
    var inputs = [_]u32{ 0, 1, 9, 3, 5 };
    inputs[0] +%= 0;
    inputs[3] +%= 0;
    const zero = inputs[0];
    const one = inputs[1];
    const other = inputs[2];
    const in_range = inputs[3];
    const five = inputs[4];

    try expectPlain(plain_if(zero), 1);
    try expectPlain(plain_if(one), 2);
    try expectPlain(plain_switch(zero), 1);
    try expectPlain(plain_switch(one), 2);
    try expectPlain(plain_switch(other), 4);
    try expectPlain(plain_switch(in_range), 3);
    try expectPlain(plain_switch(five), 1);

    try expectTask(alloc, hinted_if, zero, 1);
    try expectTask(alloc, hinted_if, one, 2);
    try expectTask(alloc, hinted_switch, zero, 1);
    try expectTask(alloc, hinted_switch, one, 2);
    try expectTask(alloc, hinted_switch, other, 4);
    try expectTask(alloc, hinted_switch, in_range, 3);
    try expectTask(alloc, hinted_switch, five, 1);
}
