// The flat control-flow boundary of a lowered zfn, exercised through the three switch shapes the
// emitter produces. The compile-time `assertZFnFlatControl` check is the pin: source containers,
// `br`, `repeat` and `switch_dispatch` must be gone from the laid-down body, and the entry dispatch,
// user switch and loop switch must all be `z_switch_br` over labels. The runtime results make each
// arm observable, including a resume that enters a continuation inside a case body.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

// The first drive suspends inside case 0 or the else arm, so the resume's entry dispatch has to
// land on a continuation label that lives inside a switch case.
zfn switch_resume(x: u32) u32 {
    switch (x) {
        0 => {
            @yield();
            return 10;
        },
        1...3 => return 20,
        else => {
            @yield();
            return 30;
        },
    }
}

// A labeled switch whose next operand is a `zcall` result. The result is loaded from its
// caller-side slot, then `switch_dispatch` stores the loaded phase into the loop-switch operand
// slot and jumps back to the head, which reloads and dispatches it.
const Phase = enum { first, second };

zfn next_phase() Phase {
    @yield();
    return .second;
}

zfn dispatch_filled() u32 {
    sw: switch (@as(Phase, .first)) {
        .first => continue :sw zcall next_phase(),
        .second => return 7,
    }
}

// A one-variant enum has no bits, so the head takes no slot and no load, and the case list folds to
// the one arm. The `continue` back edge makes the three entries observable.
const One = enum { only };

zfn zero_width_loop() u32 {
    var n: u32 = 0;
    sw: switch (@as(One, .only)) {
        .only => {
            n += 1;
            if (n < 3) continue :sw .only;
        },
    }
    @yield();
    return n;
}

const Settled = struct { value: u32, resumes: usize };

fn settle(alloc: std.mem.Allocator, comptime f: anytype, args: anytype) !Settled {
    const task = try @spawn(alloc, f, args);
    defer task.free(alloc);
    var resumes: usize = 0;
    while (task.state == .yielded) {
        @resume(task, {});
        resumes += 1;
        if (resumes > 100) return error.TooManyResumes;
    }
    return switch (task.state) {
        .done => |value| .{ .value = value, .resumes = resumes },
        else => error.NotDone,
    };
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

    // User switch: the item arm resumes inside the case, the range arm never suspends, and the
    // else arm resumes after its own yield.
    const case_value = try settle(alloc, switch_resume, .{@as(u32, 0)});
    if (case_value.value != 10 or case_value.resumes != 1) return error.CaseArmMismatch;
    const range_value = try settle(alloc, switch_resume, .{@as(u32, 2)});
    if (range_value.value != 20 or range_value.resumes != 0) return error.RangeArmMismatch;
    const else_value = try settle(alloc, switch_resume, .{@as(u32, 9)});
    if (else_value.value != 30 or else_value.resumes != 1) return error.ElseArmMismatch;

    // Loop switch: the first arm dispatches once more after the callee delivers the next phase.
    const filled = try settle(alloc, dispatch_filled, .{});
    if (filled.value != 7 or filled.resumes != 1) return error.DispatchFilledMismatch;

    // Zero-width loop switch: three passes through the folded only case.
    const folded = try settle(alloc, zero_width_loop, .{});
    if (folded.value != 3 or folded.resumes != 1) return error.ZeroWidthLoopMismatch;
}
