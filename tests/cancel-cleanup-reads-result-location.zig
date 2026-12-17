const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// What a cancel cleanup reads when it names the local a zcall assigns. Call results are delivered
// through a caller-side slot or the caller's hidden result location, never directly into a
// source-visible destination; the source store/copy that writes the local is caller tail code
// behind the site's cancel guard. So the cleanup always observes the last write before the call,
// regardless of whether the callee computes a value, forwards a leaf's result, or the site would
// have delegated to the caller's hidden result location. `tests/cancel-defer-unwind.zig` pins the
// tail cut; this case pins the local's value seen by the cleanup.
var g_forwarded: u32 = 0;
var g_computed: u32 = 0;
zfn leaf(v: u32) u32 {
    @yield();
    return v + 1;
}
// A compositor that hands its callee's result straight out: it delegates to its caller's hidden
// result location, which is the caller-side slot of this call, not the caller's local `x`.
zfn forwarded(v: u32) u32 {
    return zcall leaf(v);
}
zfn computed(v: u32) u32 {
    const r = zcall leaf(v);
    return r + 100;
}
zfn worker_forwarded(v: u32) u32 {
    var x: u32 = 7;
    defer g_forwarded += x;
    x = zcall forwarded(v);
    return x;
}
zfn worker_computed(v: u32) u32 {
    var x: u32 = 7;
    defer g_computed += x;
    x = zcall computed(v);
    return x;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    {
        const task = try @spawn(alloc, worker_forwarded, .{5});
        defer task.free(alloc);
        if (task.state != .yielded) return error.WantParkedForwarded;
        @cancel(task, {});
        while (task.state == .yielded) @resume(task, {});
        if (task.state != .canceled) return error.WantCanceledForwarded;
    }
    {
        const task = try @spawn(alloc, worker_computed, .{5});
        defer task.free(alloc);
        if (task.state != .yielded) return error.WantParkedComputed;
        @cancel(task, {});
        while (task.state == .yielded) @resume(task, {});
        if (task.state != .canceled) return error.WantCanceledComputed;
    }
    if (g_forwarded != 7) return error.ForwardedCleanupWrongValue;
    if (g_computed != 7) return error.ComputedCleanupWrongValue;
    std.debug.print("ok cancel-cleanup-reads-result-location: forwarded={d} computed={d}\n", .{
        g_forwarded, g_computed,
    });
}
