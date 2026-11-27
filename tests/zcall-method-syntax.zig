const std = @import("std");
const Heap = @import("lib/Heap.zig");
// Pinned (2026-09-18): `zcall` accepts field syntax, which covers both the namespace-qualified
// form (`ns.helper(v)`) and real methods (`c.bump(5)`). AstGen cannot tell them apart -- that needs
// the resolved function's first parameter -- so such a site is emitted as a `.field_call` carrying
// `is_zcall`, and Sema turns it into a zcall site once `fieldCallBind` reports which form it is.
// The receiver is then an ordinary bound argument, so it must be accounted for both in the argument count
// check and in the z instruction's argument count. Field syntax was previously rejected
// outright, so this case replaces tests-reject/rej-zcall-method-syntax.zig.
// Hand-computed: ns.helper(40) = 41; Counter{}.bump(1) = 1 (pointer receiver, so c.n becomes 1);
// c.scaled(2) = 1 + 2 = 3 (value receiver); the bound `f = ns.helper` called with 9 gives 10; the
// root returns 41 + 1 + 3 + 10 = 55.
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const ns = struct {
    zfn helper(v: u32) u32 {
        _ = @yield();
        return v + 1;
    }
};

const Counter = struct {
    n: u32 = 0,

    zfn bump(self: *Counter, x: u32) u32 {
        _ = @yield();
        self.n += x;
        return self.n;
    }

    zfn scaled(self: Counter, x: u32) u32 {
        _ = @yield();
        return self.n + x;
    }
};

zfn root() u32 {
    const a = zcall ns.helper(40);
    var c = Counter{};
    const b = zcall c.bump(1);
    // Value receiver: with a copy there is no address to take, and upstream's binding rule still
    // passes it as argument 0 -- the same rule that decides a namespace-qualified function gets no
    // receiver at all.
    const e = zcall c.scaled(2);
    // The pre-relaxation workaround must keep working: binding makes the callee a direct identifier.
    const f = ns.helper;
    const d = zcall f(9);
    return a + b + e + d;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, root, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 55) return error.Want55;
    std.debug.print("ok zcall-method-syntax done={d}\n", .{task.state.done});
}
