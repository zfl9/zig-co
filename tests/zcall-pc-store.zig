// The caller's `pc` store belongs on a `zcall` site's yielded edge: a callee that finishes in this
// drive leaves the caller's `pc` unread, because the next drive either runs a later suspension
// point (which writes its own ordinal) or returns through the shared done exit. The
// `zcall-pc-store` gate reads this case's pre-optimization IR and asserts the store sits only in
// the block reached by the yielded edge. `tail` and `used` cover the two done tails: a pure return
// (guard elided) and a result read before returning (guard retained); both must still record the
// ordinal when the callee suspends.
//
// `tail`'s identity `@as` keeps the site on the ordinary `zcall` path while Sema still folds the
// coercion, so the AIR tail is the pure direct return this gate is about; a plain
// `return zcall callee(v)` would be merged at the source level and leave no site to inspect.
// `noinline` would suppress the merge too but also forbids LLVM inlining; `@as` gives up only the
// Sema-level merge.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn callee(v: u32) u32 {
    @yield();
    return v + 1;
}

zfn tail(v: u32) u32 {
    return @as(u32, zcall callee(v));
}

zfn used(v: u32) u32 {
    const result = zcall callee(v);
    return result + 1;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

    const tailed = try @spawn(alloc, tail, .{41});
    while (tailed.state == .yielded) @resume(tailed, {});
    switch (tailed.state) {
        .done => |value| if (value != 42) return error.Want42,
        else => return error.WantDone,
    }
    tailed.free(alloc);

    const consumed = try @spawn(alloc, used, .{41});
    while (consumed.state == .yielded) @resume(consumed, {});
    switch (consumed.state) {
        .done => |value| if (value != 43) return error.Want43,
        else => return error.WantDone,
    }
    consumed.free(alloc);
}
