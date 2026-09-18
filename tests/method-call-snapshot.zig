const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// V73 closeout (formerly tests-bug/struct-method-call-link-crash.zig): a struct method
// call snapshot read across a suspend.
//
// Evidence chain (proven with QDIAG instrumentation): the method call c.get() has the AstGen tag field_call
// (not .call) -- scanZCallPromotions collection, plainCallRetTy inference and replay short-circuiting
// (zReplayPromotedCall) were all written for .call -> method calls never entered pcalls -> promotion
// was absent -> the guard rejected -> z_fn body analysis failed -> a half-built NAV entered linking
// -> an empty-name symbol
// symtab assert crash. The fix is the three-part set:
//   - scanZCallPromotions collects .field_call (auto/never_tail/always_inline)
//   - fieldCallRetTy: obj value instruction -> struct -> field func / decl reverse lookup of the ret ty
//   - zirStructMethodRetTy: the method nav does not exist during scanning, so look up declaration
//   -> func ret_ty from the struct
//     declaration-time ZIR (the decls body of the struct_decl extra)
//
// Semantics: v = c.get() snapshots 5 (a promotion slot, kept fresh by boundary reloads); after c.inc() c.n=6;
// after the suspend return v*1000 + c.n -> 5006.
const Counter = struct {
    n: u32,
    fn inc(self: *Counter) void {
        self.n += 1;
    }
    fn get(self: Counter) u32 {
        return self.n;
    }
};

z_fn job() u32 {
    var c = Counter{ .n = 5 };
    const v = c.get();
    c.inc();
    _ = @yield();
    return v * 1000 + c.n;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 5006) {
        std.debug.print("FAIL method-call-snapshot: got {d} want 5006\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok method-call-snapshot: {d}\n", .{got});
}
