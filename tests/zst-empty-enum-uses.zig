// Empty enum (`enum {}`) reaching the lowering pass from every consumer shape: an ordinary-call
// argument, a `==` comparison, a `switch` operand, a spawn parameter, a `ResumeArg`, a `Result`,
// and a discarded `zcall`. The type has one possible value, its `u0` tag, which no consumer lowers
// (a call argument is reported `.no_bits` by the callee's parameter iteration, Sema folds the
// comparison, the pass folds the switch, and a store of it never reaches AIR). Expect: every body
// lowers, the argument after the empty-enum parameter keeps its value, and each folded answer
// holds.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Empty = enum {};

pub const ZTaskContext = struct {
    pub const Result = Empty;
    pub const ResumeArg = Empty;
};

var taken: u32 = 0;

zfn yieldsEmpty() Empty {
    _ = @yield();
    return undefined;
}

fn takeEmpty(e: Empty) void {
    _ = e;
    taken += 1;
}

// A call argument: the constant is handed to the ordinary call and skipped there.
zfn passesCall() Empty {
    takeEmpty(zcall yieldsEmpty());
    if (taken != 1) @panic("empty enum argument did not reach the call");
    return undefined;
}

// A comparison with a runtime operand: its answer is fixed by the type, not by the value.
zfn comparesCall() Empty {
    const e = zcall yieldsEmpty();
    if (!(e == e)) @panic("empty enum compared unequal to itself");
    return undefined;
}

// A switch operand: the case list folds, so the constant is never loaded.
zfn switchesCall() Empty {
    switch (zcall yieldsEmpty()) {}
    return undefined;
}

// A discarded zcall result: no reader, so the call still drives and nothing is named.
zfn discardsCall() Empty {
    _ = zcall yieldsEmpty();
    return undefined;
}

// A parameter with no slot: the runtime parameter after it must not shift.
zfn takesEmpty(e: Empty, x: u32) Empty {
    _ = e;
    if (x != 7) @panic("parameter after the empty enum was misread");
    _ = @yield();
    return undefined;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();

    inline for (.{ passesCall, comparesCall, switchesCall, discardsCall }) |f| {
        const t = try @spawn(a, f, .{});
        defer t.free(a);
        while (t.state == .yielded) @resume(t, undefined);
        switch (t.state) {
            .done => {},
            else => return error.NotDone,
        }
    }

    const t = try @spawn(a, takesEmpty, .{ undefined, 7 });
    defer t.free(a);
    while (t.state == .yielded) @resume(t, undefined);
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
}
