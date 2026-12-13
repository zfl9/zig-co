const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u64;
    pub const ResumeArg = void;
};

// The declaration's only z element sits in a branch Sema prunes, so the AIR reaching the pass has
// no suspend point at all. The frame is still laid out: the pc is byte-sized and only ever holds
// zero, the parameter section holds the three runtime parameters, the locals section holds the
// escaping `cell` (an address handed to an ordinary call is an `address_escape` promotion, which
// needs no suspension), and the child section is absent because no `zcall` site exists.
const off = false;

fn bump(p: *u32) void {
    p.* += 1;
}

zfn pruned(a: u32, b: u64, c: [2]u8) u64 {
    var cell: u32 = a;
    bump(&cell);
    const task = @task();
    if (task.canceling) return 0;
    if (off) {
        @yield();
    }
    return @as(u64, cell) + b + c[0] + c[1];
}

// The same suspension-free body in the callee role: the caller's child slot is written by the call
// setup and the callee enters through its pc dispatch, so both the argument copy and the one-case
// dispatch run without a suspension in either frame.
zfn caller() u64 {
    const v = zcall pruned(3, 4, .{ 5, 6 });
    return v + 0;
}

// A `zcall` in a branch Sema prunes: the source form makes the declaration a compositor, while the
// AIR has no `z_call` site and therefore no child slot. The body is lowered like any other
// suspension-free body, with only the escaping local promoted.
zfn child(v: u32) u64 {
    @yield();
    return v + 1;
}

zfn pruned_call(v: u32) u64 {
    var cell: u32 = v;
    bump(&cell);
    if (off) {
        _ = zcall child(cell);
    }
    return cell;
}

// A `zfor` in the same dead branch: its condition would emit implicit `z_call` sites, so a live
// loop gives the body a child slot, while the pruned loop leaves no site behind. The body is still
// lowered with an empty suspension set, and the loop's iterator local stays on the native stack.
const Counter = struct {
    at: u32 = 0,

    zfn next(self: *Counter) ?u32 {
        @yield();
        if (self.at == 2) return null;
        self.at += 1;
        return self.at;
    }
};

zfn pruned_zfor() u64 {
    var it = Counter{};
    if (off) {
        zfor (&it) |_| {}
    }
    it.at += 1;
    return it.at;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    {
        const t = try @spawn(alloc, pruned, .{ 3, 4, [2]u8{ 5, 6 } });
        defer t.free(alloc);
        // No suspension point means the spawn's first drive runs the body to its return.
        if (t.state != .done) return error.WantDoneAtSpawn;
        if (t.state.done != 19) return error.WantNineteen;
    }
    {
        const t = try @spawn(alloc, caller, .{});
        defer t.free(alloc);
        // The callee never suspends, so the caller's site returns done in the same drive.
        if (t.state != .done) return error.WantDoneCaller;
        if (t.state.done != 19) return error.WantNineteenCaller;
    }
    {
        const t = try @spawn(alloc, pruned_call, .{3});
        defer t.free(alloc);
        // The source zcall was pruned, so this body too completes in the spawn's first drive.
        if (t.state != .done) return error.WantDonePrunedCall;
        if (t.state.done != 4) return error.WantFour;
    }
    {
        const t = try @spawn(alloc, pruned_zfor, .{});
        defer t.free(alloc);
        // The zfor's implicit call sites were pruned with the loop.
        if (t.state != .done) return error.WantDonePrunedZfor;
        if (t.state.done != 1) return error.WantOne;
    }
}
