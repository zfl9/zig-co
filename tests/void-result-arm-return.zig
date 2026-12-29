const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = void;
    pub const ResumeArg = void;
};
// A void-returning leaf; the callee's result type sets the container's result type here.
zfn leaf(v: u32) void {
    @yield();
    _ = v;
}
// The call site sits in the then-arm while the else-arm only returns. A void result has no
// payload, so the suspension-free path leaves through done rather than demanding a delivery
// constant it cannot have.
zfn worker(flag: bool) void {
    if (flag) {
        return zcall leaf(1);
    }
    return {};
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    // Drive both paths: the arm with the call site suspends once, the suspension-free arm finishes at once.
    const with_suspend = try @spawn(alloc, worker, .{true});
    defer with_suspend.free(alloc);
    while (with_suspend.state == .yielded) @resume(with_suspend, {});
    if (with_suspend.state != .done) return error.WantDone;
    const without_suspend = try @spawn(alloc, worker, .{false});
    defer without_suspend.free(alloc);
    while (without_suspend.state == .yielded) @resume(without_suspend, {});
    if (without_suspend.state != .done) return error.WantDone;
}
