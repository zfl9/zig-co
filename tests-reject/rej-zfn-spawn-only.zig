// error: zfn must contain zcall, zfor or @yield
// The drive primitives do not make a body a zfn. `@spawn`, `@resume` and `@cancel` execute
// synchronously inside the caller's drive and are legal in any body, but the shape scan looks only
// for a suspension-class element (`@yield`, `zcall` or `zfor`); this body owns all three drive
// primitives and still has none.
const std = @import("std");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn child() u32 {
    @yield();
    return 1;
}

zfn spawn_only() u32 {
    const t = @spawn(std.heap.page_allocator, child, .{}) catch return 0;
    defer t.free(std.heap.page_allocator);
    while (t.state == .yielded) @resume(t, {});
    @cancel(t, {});
    return 1;
}

pub fn main() void {}
