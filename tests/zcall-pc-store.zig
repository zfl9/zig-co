// The caller's `pc` store belongs on a `zcall` site's yielded edge: a callee that finishes in this
// drive leaves the caller's `pc` unread, because the next drive either runs a later suspension
// point (which writes its own ordinal) or returns through the shared done exit. The
// `zcall-pc-store` gate reads this case's pre-optimization IR and asserts the store sits only in
// the block reached by the yielded edge. `tail` and `used` cover the two done tails: a pure return
// (guard elided) and a result read before returning (guard retained); both must still record the
// ordinal when the callee suspends.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn callee(v: u32) u32 {
    _ = @yield();
    return v + 1;
}

zfn tail(v: u32) u32 {
    return zcall callee(v);
}

zfn used(v: u32) u32 {
    const result = zcall callee(v);
    return result + 1;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const alloc = gpa.allocator();

    const tailed = try @spawn(alloc, tail, .{41});
    while (tailed.state == .yielded) @resume(tailed, .{});
    switch (tailed.state) {
        .done => |value| if (value != 42) return error.Want42,
        else => return error.WantDone,
    }
    tailed.free(alloc);

    const consumed = try @spawn(alloc, used, .{41});
    while (consumed.state == .yielded) @resume(consumed, .{});
    switch (consumed.state) {
        .done => |value| if (value != 43) return error.Want43,
        else => return error.WantDone,
    }
    consumed.free(alloc);
}
