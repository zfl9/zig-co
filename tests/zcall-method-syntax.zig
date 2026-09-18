const std = @import("std");
// Pinned (2026-09-18): `z_call` accepts field syntax, which covers both the namespace-qualified
// form (`ns.helper(v)`) and real methods (`c.bump(5)`). AstGen cannot tell them apart -- that needs
// the resolved function's first parameter -- so such a site is emitted as a `.field_call` carrying
// `is_z_call`, and Sema turns it into a z_call site once `fieldCallBind` reports which form it is.
// The receiver is then an ordinary bound argument, so it must be accounted for both in the arity
// check and in the marker's argument count. Field syntax was previously rejected outright, so this
// case replaces tests-reject/rej-zcall-method-syntax.zig.
// Hand-computed: ns.helper(40) = 41; Counter{}.bump(1) = 1; the bound `f = ns.helper` called with 9
// gives 10; the root returns 41 + 1 + 10 = 52.
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};

const ns = struct {
    z_fn helper(v: u32) u32 {
        _ = @yield();
        return v + 1;
    }
};

const Counter = struct {
    n: u32 = 0,

    z_fn bump(self: *Counter, x: u32) u32 {
        _ = @yield();
        self.n += x;
        return self.n;
    }
};

z_fn root() u32 {
    const a = z_call ns.helper(40);
    var c = Counter{};
    const b = z_call c.bump(1);
    // The pre-relaxation workaround must keep working: binding makes the callee a direct identifier.
    const f = ns.helper;
    const d = z_call f(9);
    return a + b + d;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, root, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 52) return error.Want52;
    std.debug.print("ok zcall-method-syntax done={d}\n", .{rt.state.done});
}
