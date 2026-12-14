// Branch hints must survive lowering. `@branchHint` sits on the AIR `cond_br`/`switch_br` prongs;
// the pass lowers a `cond_br` to `z_cond_br` and re-emits a `switch_br` as `z_switch_br`, whose
// cases name the case-body labels directly. A hint dropped on either path is invisible at run time:
// the program still returns the right value and only the LLVM branch metadata is missing. This case runs every hinted
// shape, so the matrix still proves they are correct programs, and it is the pin the branch-hints
// gate compiles to read the pre-optimization IR: each lowered branch must carry the same `!prof`
// weights as its ordinary counterpart. A `cold` prong is not a weight -- it is an `llvm.assume` carrying
// the `cold` callsite attribute -- and the wide switch puts its eleventh case and its else prong
// past the first ten-prong hint bag, so both the packing boundary and the block-level marker are
// exercised. The cold switch pair pins that the marker stands in the block the switch names, not in
// a separate jump pad, and it holds one cold item prong and one cold range prong, because the two
// reach their block through different dispatch shapes (a switch case, and the range test's `br i1`).
// A flattened branch records the cold target label and marks that child body's entry,
// so the cold forms here pin the same marker on an `if` and on `try`/`try_cold`, where the try
// branch tests `is_non_err`, so the lowered edge is the ordinary one with its sides swapped.
// Two prongs that both ask for cold exercise the collapse rule (the then prong wins).
// The loop switch reuses `ordinary_switch`'s case list and hints; its own ordinary counterpart is the value
// control, because the backend's loop-switch jump table does not carry the case weights.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

fn ordinary_if(x: u32) u32 {
    if (x == 0) {
        @branchHint(.unlikely);
        return 1;
    }
    return 2;
}

zfn hinted_if(x: u32) u32 {
    @yield();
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
    @yield();
    if (x == 0) {
        @branchHint(.cold);
        return 300;
    }
    return 301;
}

// Both prongs ask for cold. One LLVM conditional edge carries one hint, so the collapse rule has to
// decide: the then prong wins, the same precedence an ordinary `cond_br` already applies. The
// lowered form marks the then prong's label, matching the ordinary collapse.
fn ordinary_both_cold_if(x: u32) u32 {
    if (x == 0) {
        @branchHint(.cold);
        return 400;
    } else {
        @branchHint(.cold);
        return 401;
    }
}

zfn hinted_both_cold_if(x: u32) u32 {
    @yield();
    if (x == 0) {
        @branchHint(.cold);
        return 400;
    } else {
        @branchHint(.cold);
        return 401;
    }
}

// A `try` and a `try_cold` pair. The ordinary counterpart lowers through the backend's own `lowerTry`,
// whose error edge is the unlikely prong of an `is_err` test; the lowered form branches on
// `is_non_err` instead, so its continuation is the then prong and its error edge the else one.
// Both shapes must carry the source edge; the cold counterpart marks the error body's label. These zfns
// return an error union while the file's `Result` is `u32`, so they are reached through `zcall`
// (the `Result` gate only constrains `@spawn` targets).
const Reject = error{Reject};

fn ordinary_fallible(x: u32) Reject!u32 {
    if (x == 0) return error.Reject;
    return x + 1;
}

fn ordinary_try(x: u32) Reject!u32 {
    return try ordinary_fallible(x);
}

zfn hinted_try(x: u32) Reject!u32 {
    @yield();
    return try ordinary_fallible(x);
}

fn ordinary_try_cold(x: u32) Reject!u32 {
    @branchHint(.cold);
    return try ordinary_fallible(x);
}

zfn hinted_try_cold(x: u32) Reject!u32 {
    @branchHint(.cold);
    @yield();
    return try ordinary_fallible(x);
}

// The payload is an aggregate, so the try reads it by reference: the pre-optimization IR shows
// where that read lands relative to the branch, which is what the payload-placement pin reads.
const TryAggregate = struct { a: u64, b: u64, c: u64, d: u64 };

noinline fn ordinary_fallible_aggregate(x: u32) Reject!TryAggregate {
    if (x == 0) return error.Reject;
    return .{ .a = x, .b = x + 1, .c = x + 2, .d = x + 3 };
}

fn ordinary_try_aggregate(x: u32) Reject!u64 {
    const payload = try ordinary_fallible_aggregate(x);
    return payload.a +% payload.d;
}

zfn hinted_try_aggregate(x: u32) Reject!u64 {
    @yield();
    const payload = try ordinary_fallible_aggregate(x);
    return payload.a +% payload.d;
}

zfn hinted_try_sum(x: u32) u32 {
    var sum: u32 = 0;
    sum +%= zcall hinted_try(x) catch 1000;
    sum +%= zcall hinted_try_cold(x) catch 1000;
    sum +%= @truncate(zcall hinted_try_aggregate(x) catch 1000);
    return sum;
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
    @yield();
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

// A cold switch case and a cold range case. The marker is block-scoped, so a direct `z_switch_br`
// must name the case body's label as the marker's block; a jump pad or a shared label would either
// move the assume or apply it to a block the normal path enters. The range prong is tested in the
// range block, so its target is a conditional-branch destination rather than a switch case; the
// pair covers both families. The ordinary counterpart is the positive control for the marker.
fn ordinary_cold_switch(x: u32) u32 {
    switch (x) {
        0 => return 10,
        1 => {
            @branchHint(.cold);
            return 11;
        },
        2...3 => {
            @branchHint(.cold);
            return 12;
        },
        else => return 13,
    }
}

zfn hinted_cold_switch(x: u32) u32 {
    @yield();
    switch (x) {
        0 => return 10,
        1 => {
            @branchHint(.cold);
            return 11;
        },
        2...3 => {
            @branchHint(.cold);
            return 12;
        },
        else => return 13,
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
    @yield();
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
    @yield();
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
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != want) return error.HintedResult;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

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
    try expectOrdinary(ordinary_both_cold_if(zero), 400);
    try expectOrdinary(ordinary_both_cold_if(one), 401);
    try expectOrdinary(ordinary_try(one) catch 900, 2);
    try expectOrdinary(ordinary_try_cold(one) catch 900, 2);
    try expectOrdinary(@intCast(ordinary_try_aggregate(one) catch 900), 5);
    try expectOrdinary(ordinary_switch(zero), 1);
    try expectOrdinary(ordinary_switch(one), 2);
    try expectOrdinary(ordinary_switch(other), 4);
    try expectOrdinary(ordinary_switch(in_range), 3);
    try expectOrdinary(ordinary_switch(five), 1);
    try expectOrdinary(ordinary_cold_switch(zero), 10);
    try expectOrdinary(ordinary_cold_switch(one), 11);
    try expectOrdinary(ordinary_cold_switch(in_range), 12);
    try expectOrdinary(ordinary_cold_switch(other), 13);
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
    try expectTask(alloc, hinted_both_cold_if, zero, 400);
    try expectTask(alloc, hinted_both_cold_if, one, 401);
    try expectTask(alloc, hinted_try_sum, one, 9);
    try expectTask(alloc, hinted_try_sum, zero, 3000);
    try expectTask(alloc, hinted_switch, zero, 1);
    try expectTask(alloc, hinted_switch, one, 2);
    try expectTask(alloc, hinted_switch, other, 4);
    try expectTask(alloc, hinted_switch, in_range, 3);
    try expectTask(alloc, hinted_switch, five, 1);
    try expectTask(alloc, hinted_cold_switch, zero, 10);
    try expectTask(alloc, hinted_cold_switch, one, 11);
    try expectTask(alloc, hinted_cold_switch, in_range, 12);
    try expectTask(alloc, hinted_cold_switch, other, 13);
    try expectTask(alloc, hinted_loop_switch, zero, 4);
    try expectTask(alloc, hinted_loop_switch, one, 4);
    try expectTask(alloc, hinted_loop_switch, in_range, 4);
    try expectTask(alloc, hinted_loop_switch, out_of_range, 4);
    try expectTask(alloc, hinted_wide_switch, zero, 100);
    try expectTask(alloc, hinted_wide_switch, seven, 107);
    try expectTask(alloc, hinted_wide_switch, ten, 110);
    try expectTask(alloc, hinted_wide_switch, out_of_range, 200);
}
