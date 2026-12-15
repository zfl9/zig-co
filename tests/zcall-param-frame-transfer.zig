// A direct `zcall` transfers its user parameters through the child frame: the caller stores them
// into the child frame's parameter section before the continuation label, and the callee's prologue reads
// them back from there. The call itself carries only the ABI's hidden quadruple (task, frame, result, params),
// so the caller must not reload the stored values to fill argument positions after the label. The
// `zcall-frame-transfer` gate asserts that shape on this case's pre-optimization IR, and the value
// below proves the frame transfer survives the callee's suspension.
//
// The `@as` is an identity coercion, so Sema folds it and the AIR site is still a direct return.
// At the source level it makes the site not the return's operand, which is what keeps this pin on
// the ordinary `zcall` path: the pure-tail merge belongs to the plain `return zcall ...` spelling,
// and a gate for the frame-transfer lowering must keep a call site to look at. A `noinline`
// callee would suppress the merge too, but it also forbids LLVM inlining; the identity `@as`
// gives up only the Sema-level merge.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn callee(a: u32, b: u32, c: u32) u32 {
    @yield();
    return a * 100 + b * 10 + c;
}

zfn caller(a: u32, b: u32, c: u32) u32 {
    return @as(u32, zcall callee(a, b, c));
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, caller, .{ 1, 2, 3 });
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 123) return error.Want123;
}
