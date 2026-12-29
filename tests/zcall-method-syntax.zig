const std = @import("std");
const Heap = @import("lib/Heap.zig");
// `zcall` accepts field syntax for both namespace-qualified functions (`ns.helper(v)`) and methods
// (`c.bump(5)`). AstGen emits `.z_field_call` and Sema resolves it to a zcall site; the receiver is
// an ordinary bound argument and counts in both the argument-count check and the z instruction.
// Values: ns.helper(40) = 41; Counter{}.bump(1) = 1; scaled(2) = 3; bound `f = ns.helper` with 9
// gives 10; root returns 41 + 1 + 3 + 10 = 55.
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

const ns = struct {
    zfn helper(v: u32) u32 {
        @yield();
        return v + 1;
    }
};

const Counter = struct {
    n: u32 = 0,

    zfn bump(self: *Counter, x: u32) u32 {
        @yield();
        self.n += x;
        return self.n;
    }

    zfn scaled(self: Counter, x: u32) u32 {
        @yield();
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
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, root, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 55) return error.Want55;
    std.debug.print("ok zcall-method-syntax done={d}\n", .{task.state.done});
}
