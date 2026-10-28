const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

// A body whose only z construct sits in a branch Sema prunes: it is lowered as a leaf with nothing
// to suspend at. The file uses it in both roles at once, because the callee role is the one that
// needs a frame *region*: a call is a call-site boundary, so the callee gets its own dispatch byte and
// its own spilled locals inside the caller's frame even though it never suspends itself.
const off = false;

z_fn pruned(g: std.mem.Allocator) u32 {
    _ = g;
    var n: u32 = 0;
    {
        // An ordinary defer, not a cancel drain: drains are cloned at z_call sites only, and this
        // body has none.
        defer n += 1;
        if (off) _ = @yield();
        n += 6;
    }
    return n;
}

// A compositor cannot also @yield (the front end bans the mix), so the call is its only z construct
// and the callee never suspends: the continuation after the call is straight-line code.
z_fn caller(g: std.mem.Allocator) u32 {
    const v = z_call pruned(g);
    return v + 0;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    { // root role: the drive the spawn performs takes the body straight to done, defer included
        const t = try @spawn(gpa, pruned, .{gpa});
        if (t.state != .done) return error.WantDoneAfterSpawn;
        if (t.state.done != 7) return error.WantSeven;
    }
    { // callee role: the compositor drives the call and the value crosses the call site
        const c = try @spawn(gpa, caller, .{gpa});
        while (c.state == .yielded) @resume(c, .{});
        if (c.state != .done) return error.WantDoneCaller;
        if (c.state.done != 7) return error.WantSevenCaller;
    }
    { // a body with no suspension point completes at spawn, so a cancel request is the API no-op
        const k = try @spawn(gpa, pruned, .{gpa});
        @cancel(k, .{});
        if (k.state != .done) return error.CancelChangedTerminal;
    }
    std.debug.print("ok: zcall into a body that never suspends\n", .{});
}
