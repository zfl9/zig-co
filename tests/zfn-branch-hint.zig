// Branch hints must survive lowering. `@branchHint` sits on the AIR `cond_br`/`switch_br` prongs;
// the pass lowers a `cond_br` to `z_cond_br` and re-emits a `switch_br` as a switch whose case
// bodies jump to labels. A hint dropped on either path is invisible at run time: the program still
// returns the right value and only the LLVM branch metadata is missing. This case runs every hinted
// shape, so the matrix still proves they are correct programs, and it is the pin the branch-hints
// gate compiles to read the pre-optimization IR: each lowered branch must carry the same `!prof`
// weights as its ordinary twin. A `cold` prong is not a weight -- it is an `llvm.assume` with a
// `"cold"` operand bundle -- and the wide switch puts its eleventh case and its else prong past the
// first ten-prong hint bag, so both the packing boundary and the block-level marker are exercised.
// The loop switch reuses `ordinary_switch`'s case list and hints; its own ordinary twin is the value
// control, because the backend's loop-switch jump table does not carry the case weights.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

fn ordinary_if(x: u32) u32 {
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

fn ordinary_cold_if(x: u32) u32 {
    if (x == 0) {
        @branchHint(.cold);
        return 300;
    }
    return 301;
}

zfn hinted_cold_if(x: u32) u32 {
    _ = @yield();
    if (x == 0) {
        @branchHint(.cold);
        return 300;
    }
    return 301;
}

fn ordinary_switch(x: u32) u32 {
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

// Eleven cases plus the else prong need two hint bags. The eleventh case's `.likely` and the
// else prong's `.cold` are the two prongs in the second bag: a writer that only fills (or a
// reader that only scans) the first word loses them, and only the IR shows it.
fn ordinary_wide_switch(x: u32) u32 {
    switch (x) {
        0 => {
            @branchHint(.unlikely);
            return 100;
        },
        1 => return 101,
        2 => return 102,
        3 => return 103,
        4 => return 104,
        5 => return 105,
        6 => return 106,
        7 => return 107,
        8 => return 108,
        9 => return 109,
        10 => {
            @branchHint(.likely);
            return 110;
        },
        else => {
            @branchHint(.cold);
            return 200;
        },
    }
}

zfn hinted_wide_switch(x: u32) u32 {
    _ = @yield();
    switch (x) {
        0 => {
            @branchHint(.unlikely);
            return 100;
        },
        1 => return 101,
        2 => return 102,
        3 => return 103,
        4 => return 104,
        5 => return 105,
        6 => return 106,
        7 => return 107,
        8 => return 108,
        9 => return 109,
        10 => {
            @branchHint(.likely);
            return 110;
        },
        else => {
            @branchHint(.cold);
            return 200;
        },
    }
}

fn ordinary_loop_switch(x: u32) u32 {
    var operand = x;
    var rounds: u32 = 0;
    sw: switch (operand) {
        0, 5 => {
            @branchHint(.unlikely);
            rounds += 1;
            operand = 1;
            if (rounds < 4) continue :sw operand;
        },
        1 => {
            rounds += 1;
            operand = 2;
            if (rounds < 4) continue :sw operand;
        },
        2...4 => {
            @branchHint(.unlikely);
            rounds += 1;
            operand = 5;
            if (rounds < 4) continue :sw operand;
        },
        else => {
            @branchHint(.likely);
            rounds += 1;
            operand = 1;
            if (rounds < 4) continue :sw operand;
        },
    }
    return rounds;
}

zfn hinted_loop_switch(x: u32) u32 {
    _ = @yield();
    var operand = x;
    var rounds: u32 = 0;
    sw: switch (operand) {
        0, 5 => {
            @branchHint(.unlikely);
            rounds += 1;
            operand = 1;
            if (rounds < 4) continue :sw operand;
        },
        1 => {
            rounds += 1;
            operand = 2;
            if (rounds < 4) continue :sw operand;
        },
        2...4 => {
            @branchHint(.unlikely);
            rounds += 1;
            operand = 5;
            if (rounds < 4) continue :sw operand;
        },
        else => {
            @branchHint(.likely);
            rounds += 1;
            operand = 1;
            if (rounds < 4) continue :sw operand;
        },
    }
    return rounds;
}

fn expectOrdinary(value: u32, want: u32) !void {
    if (value != want) return error.OrdinaryResult;
}

fn expectTask(alloc: std.mem.Allocator, comptime f: anytype, arg: u32, want: u32) !void {
    const task = try @spawn(alloc, f, .{arg});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != want) return error.HintedResult;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();

    // A mutated array keeps the operands out of comptime: the branch decision stays in the
    // function the gate reads, instead of being folded before the IR exists. One value is inside
    // the switch's range, one is the hinted case's second item, and the wide switch's last case
    // and else prong each get one, so every shape is exercised at run time.
    var inputs = [_]u32{ 0, 1, 9, 3, 5, 10, 7, 42 };
    inputs[0] +%= 0;
    inputs[3] +%= 0;
    inputs[5] +%= 0;
    inputs[6] +%= 0;
    inputs[7] +%= 0;
    const zero = inputs[0];
    const one = inputs[1];
    const other = inputs[2];
    const in_range = inputs[3];
    const five = inputs[4];
    const ten = inputs[5];
    const seven = inputs[6];
    const out_of_range = inputs[7];

    try expectOrdinary(ordinary_if(zero), 1);
    try expectOrdinary(ordinary_if(one), 2);
    try expectOrdinary(ordinary_cold_if(zero), 300);
    try expectOrdinary(ordinary_cold_if(one), 301);
    try expectOrdinary(ordinary_switch(zero), 1);
    try expectOrdinary(ordinary_switch(one), 2);
    try expectOrdinary(ordinary_switch(other), 4);
    try expectOrdinary(ordinary_switch(in_range), 3);
    try expectOrdinary(ordinary_switch(five), 1);
    try expectOrdinary(ordinary_loop_switch(zero), 4);
    try expectOrdinary(ordinary_loop_switch(one), 4);
    try expectOrdinary(ordinary_loop_switch(in_range), 4);
    try expectOrdinary(ordinary_loop_switch(out_of_range), 4);
    try expectOrdinary(ordinary_wide_switch(zero), 100);
    try expectOrdinary(ordinary_wide_switch(seven), 107);
    try expectOrdinary(ordinary_wide_switch(ten), 110);
    try expectOrdinary(ordinary_wide_switch(out_of_range), 200);

    try expectTask(alloc, hinted_if, zero, 1);
    try expectTask(alloc, hinted_if, one, 2);
    try expectTask(alloc, hinted_cold_if, zero, 300);
    try expectTask(alloc, hinted_cold_if, one, 301);
    try expectTask(alloc, hinted_switch, zero, 1);
    try expectTask(alloc, hinted_switch, one, 2);
    try expectTask(alloc, hinted_switch, other, 4);
    try expectTask(alloc, hinted_switch, in_range, 3);
    try expectTask(alloc, hinted_switch, five, 1);
    try expectTask(alloc, hinted_loop_switch, zero, 4);
    try expectTask(alloc, hinted_loop_switch, one, 4);
    try expectTask(alloc, hinted_loop_switch, in_range, 4);
    try expectTask(alloc, hinted_loop_switch, out_of_range, 4);
    try expectTask(alloc, hinted_wide_switch, zero, 100);
    try expectTask(alloc, hinted_wide_switch, seven, 107);
    try expectTask(alloc, hinted_wide_switch, ten, 110);
    try expectTask(alloc, hinted_wide_switch, out_of_range, 200);
}
