const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// A generic call inside a zfn body. Beyond the instantiation itself, this is the shape that
// exercises Sema's placeholder `.alloc`: `twice(u32, 21)` passes a runtime argument to a generic
// callee that is neither comptime-known nor inlined, so `instantiateGenericCall` appends a `.alloc`
// of the argument's type -- in no block, standing in for the parameter so later ones can refer to
// it. That instruction must never reach `ValueRequests.alloc_insts`, whose entries the promotion
// decision walks (`ValueRequests.classifyAllocs` through `PointerFlow.Flow.init` aborts for an
// instruction outside the emission order), and this case passing is what says it does not.
//
// A comptime-only argument such as a `type` does not reach that branch: `param_is_comptime` covers
// it and the argument is put into the map directly. So the runtime argument here is the one that
// creates placeholders, not the comptime one.
fn twice(comptime T: type, v: T) T {
    return v * 2;
}
zfn leaf(v: u32) u32 {
    @yield();
    return v;
}
zfn worker() u32 {
    const a = twice(u32, 21);
    const b = zcall leaf(a);
    const c = twice(u32, b);
    return c;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 84) return error.Want84;
}
