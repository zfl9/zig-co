// A lowered zfn keeps the fuzz coverage points of its source branches and try error arms, so
// with `-ffuzz` it produces the same number of counters and PCs as its ordinary counterpart. The
// ordinary and lowered pairs cover an `if` (`cond_br` arm points), a `try` (the error body point)
// and a `catch` error switch (both exit points). The `zfn-coverage` gate compiles this case with
// `-ffuzz` and compares the pre-optimization IR; at run time each path still checks its value so
// the case remains a legal corpus case without fuzz instrumentation.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

const Reject = error{Reject};

fn ordinary_fallible(x: u32) Reject!u32 {
    if (x == 0) return error.Reject;
    return x + 1;
}

fn ordinary_if(x: u32) u32 {
    if (x == 0) return 1;
    return 2;
}

fn ordinary_try(x: u32) Reject!u32 {
    return try ordinary_fallible(x);
}

fn ordinary_catch(x: u32) u32 {
    const value = ordinary_fallible(x) catch |err| switch (err) {
        error.Reject => return 7,
    };
    return value;
}

zfn leaf(x: u32) u32 {
    @yield();
    return x + 1;
}

zfn zif(x: u32) u32 {
    if (x == 0) return zcall leaf(0);
    return zcall leaf(1);
}

zfn ztry(x: u32) Reject!u32 {
    @yield();
    return try ordinary_fallible(x);
}

zfn ztry_wrap(x: u32) u32 {
    const result = zcall ztry(x) catch return 9;
    return result;
}

zfn zcatch(x: u32) u32 {
    @yield();
    const value = ordinary_fallible(x) catch |err| switch (err) {
        error.Reject => return 7,
    };
    return value;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

    const task_if = try @spawn(alloc, zif, .{@as(u32, 0)});
    defer task_if.free(alloc);
    while (task_if.state == .yielded) @resume(task_if, {});
    if (task_if.state.done != 1) return error.WantDone1;

    const task_try = try @spawn(alloc, ztry_wrap, .{@as(u32, 0)});
    defer task_try.free(alloc);
    while (task_try.state == .yielded) @resume(task_try, {});
    if (task_try.state.done != 9) return error.WantDone9;

    const task_catch = try @spawn(alloc, zcatch, .{@as(u32, 0)});
    defer task_catch.free(alloc);
    while (task_catch.state == .yielded) @resume(task_catch, {});
    if (task_catch.state.done != 7) return error.WantDone7;

    if (ordinary_if(0) != 1) return error.WantOrdinaryIf;
    if ((ordinary_try(0) catch 9) != 9) return error.WantOrdinaryTry;
    if (ordinary_catch(0) != 7) return error.WantOrdinaryCatch;
}
