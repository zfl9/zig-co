// A field-syntax `zcall` site carries its own cancel cleanup range: AstGen writes the live plain
// defers into the `.z_field_call` payload instead of a separate cleanup instruction, and the range
// is read back by Sema from that same payload. Both field forms are pinned here -- a
// namespace-qualified call (`ns.helper(v)`) and a pointer-receiver method (`box.add(v)`) -- with a
// live plain defer at the site, on both the normal and the cancel path.
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var g_ns_cleanup: u32 = 0;
var g_method_cleanup: u32 = 0;

const ns = struct {
    zfn helper(v: u32) u32 {
        @yield();
        return v + 1;
    }
};

const Box = struct {
    base: u32,

    zfn add(self: *Box, v: u32) u32 {
        @yield();
        return self.base + v;
    }
};

zfn ns_worker(v: u32) u32 {
    defer g_ns_cleanup += 1;
    return zcall ns.helper(v);
}

zfn method_worker(v: u32) u32 {
    var box = Box{ .base = 100 };
    defer g_method_cleanup += 1;
    return zcall box.add(v);
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

    const ns_done = try @spawn(alloc, ns_worker, .{41});
    while (ns_done.state == .yielded) @resume(ns_done, {});
    switch (ns_done.state) {
        .done => |value| if (value != 42) return error.Want42,
        else => return error.WantDone,
    }
    if (g_ns_cleanup != 1) return error.NsCleanupNotRunOnDone;
    ns_done.free(alloc);

    g_ns_cleanup = 0;
    const ns_canceled = try @spawn(alloc, ns_worker, .{7});
    switch (ns_canceled.state) {
        .yielded => {},
        else => return error.WantYielded,
    }
    @cancel(ns_canceled, {});
    while (ns_canceled.state == .yielded) @resume(ns_canceled, {});
    switch (ns_canceled.state) {
        .canceled => {},
        else => return error.WantCanceled,
    }
    if (g_ns_cleanup != 1) return error.NsCleanupNotRunOnCancel;
    ns_canceled.free(alloc);

    const method_done = try @spawn(alloc, method_worker, .{5});
    while (method_done.state == .yielded) @resume(method_done, {});
    switch (method_done.state) {
        .done => |value| if (value != 105) return error.Want105,
        else => return error.WantDone,
    }
    if (g_method_cleanup != 1) return error.MethodCleanupNotRunOnDone;
    method_done.free(alloc);

    g_method_cleanup = 0;
    const method_canceled = try @spawn(alloc, method_worker, .{5});
    switch (method_canceled.state) {
        .yielded => {},
        else => return error.WantYielded,
    }
    @cancel(method_canceled, {});
    while (method_canceled.state == .yielded) @resume(method_canceled, {});
    switch (method_canceled.state) {
        .canceled => {},
        else => return error.WantCanceled,
    }
    if (g_method_cleanup != 1) return error.MethodCleanupNotRunOnCancel;
    method_canceled.free(alloc);
}
