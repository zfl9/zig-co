// A `zcall` result whose only consumer is a store into a `threadlocal var`: the child writes a
// caller-side slot and the store copies it. Expect: 42.
//
// `threadlocal` storage has a stable address per thread, not per task, and a driver may resume a task
// from a different thread, so the instantiation a resumed drive sees is not necessarily the one the
// destination was meant to name. The frontend's own lowering satisfies that rule: `Sema.analyzeNavRefInner`
// lowers a thread-local nav to a `runtime_nav_ptr` instruction instead of interning a constant, so this
// destination reaches `storeDeliveryDestination`'s instruction arm -- which admits a frame `alloc`
// and a parameter's `.arg` -- and is refused there: the same spelling as
// `tests/zcall-store-delivery-global-target.zig`, one keyword apart, with the opposite answer
// (`direct=0 stack=1`).
//
// The count line is the pin, in `check-placement-reach.py`: the completed path stores 42 under
// either answer, so its value cannot distinguish them.
//
// The refused shape also shows the other half of the cancel rule. The child's write lands in the
// slot, and the copy from that slot into `g` is caller code behind the guard, so a cancel cuts the
// copy and leaves the destination as it was -- untouched rather than overwritten with undef. The
// cancel phase is therefore the value assertion that does separate the answers: an admitted shape
// would have written `g` before the guard and left 42 there.
// Expect: 42.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

threadlocal var g: u32 = 0;

zfn idx(v: u32) u32 {
    _ = @yield();
    return v;
}

zfn store_threadlocal() u32 {
    g = zcall idx(42);
    return g;
}

pub fn main() !void {
    var gpa: std.heap.GeneralPurposeAllocator(.{}) = .{};
    {
        const t = try @spawn(gpa.allocator(), store_threadlocal, .{});
        while (t.state == .yielded) @resume(t, .{});
        if (t.state != .done) return error.NotDone;
        if (t.state.done != 42) return error.BadResult;
        if (g != 42) return error.BadStore;
    }
    // One keyword apart from the global case, with the opposite cancel answer: `idx` writes the
    // entry-zone slot and returns normally, but the store that would copy it into `g` sits after the
    // guard, so the cut skips it.
    g = 0;
    {
        const t = try @spawn(gpa.allocator(), store_threadlocal, .{});
        if (t.state != .yielded) return error.WantParked;
        @cancel(t, .{});
        while (t.state == .yielded) @resume(t, .{});
        if (t.state != .canceled) return error.WantCanceled;
        if (g != 0) return error.CanceledStoreLanded;
    }
}
