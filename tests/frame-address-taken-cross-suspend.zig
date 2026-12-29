// Address-taken locals must not leave a stack address alive across a suspension. The four shapes
// publish the address through a bare pointer, a global holder, an ordinary-call argument, or an integer
// round trip. The bare pointer is caught by the later-segment read; the global, the ordinary call
// and the integer round trip are cross-segment uses of the address. Every read here runs after a
// suspension, so every local has to be in the frame; a stack local would dangle when the lowered
// zfn re-enters on resume.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var holder: ?*u32 = null;

fn id(p: *u32) *u32 {
    return p;
}

zfn bare_ptr() u32 {
    var v: u32 = 5;
    const p: *u32 = &v;
    @yield();
    return p.* + 1;
}

zfn global_holder() u32 {
    var v: u32 = 5;
    holder = &v;
    @yield();
    return holder.?.* + 1;
}

zfn ordinary_call_arg() u32 {
    var v: u32 = 5;
    const p = id(&v);
    @yield();
    return p.* + 1;
}

zfn int_launder() u32 {
    var v: u32 = 5;
    const i = @intFromPtr(&v);
    @yield();
    const p: *u32 = @ptrFromInt(i);
    return p.* + 1;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

    const t1 = try @spawn(alloc, bare_ptr, .{});
    defer t1.free(alloc);
    while (t1.state == .yielded) @resume(t1, {});
    switch (t1.state) {
        .done => |rv| if (rv != 6) return error.BarePtrFlowBroke,
        else => return error.BarePtrNotDone,
    }

    const t2 = try @spawn(alloc, global_holder, .{});
    defer t2.free(alloc);
    while (t2.state == .yielded) @resume(t2, {});
    switch (t2.state) {
        .done => |rv| if (rv != 6) return error.GlobalHolderFlowBroke,
        else => return error.GlobalHolderNotDone,
    }

    const t3 = try @spawn(alloc, ordinary_call_arg, .{});
    defer t3.free(alloc);
    while (t3.state == .yielded) @resume(t3, {});
    switch (t3.state) {
        .done => |rv| if (rv != 6) return error.CallArgFlowBroke,
        else => return error.CallArgNotDone,
    }

    const t4 = try @spawn(alloc, int_launder, .{});
    defer t4.free(alloc);
    while (t4.state == .yielded) @resume(t4, {});
    switch (t4.state) {
        .done => |rv| if (rv != 6) return error.IntLaunderFlowBroke,
        else => return error.IntLaunderNotDone,
    }
}
