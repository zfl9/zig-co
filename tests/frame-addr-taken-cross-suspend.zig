// Address-taken locals must not leave a stack address alive across a suspension. The four shapes
// publish the address through a bare pointer, a global holder, an ordinary-call argument, or an integer
// round trip. The bare pointer is caught by the later-segment read; the global, the ordinary call
// and the integer round trip are cross-segment uses of the address. Every read here runs after a
// suspension, so every local has to be in the frame; a stack local would dangle when the lowered
// zfn re-enters on resume.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

var holder: ?*u32 = null;

fn id(p: *u32) *u32 {
    return p;
}

zfn bare_ptr() u32 {
    var v: u32 = 5;
    const p: *u32 = &v;
    _ = @yield();
    return p.* + 1;
}

zfn global_holder() u32 {
    var v: u32 = 5;
    holder = &v;
    _ = @yield();
    return holder.?.* + 1;
}

zfn ordinary_call_arg() u32 {
    var v: u32 = 5;
    const p = id(&v);
    _ = @yield();
    return p.* + 1;
}

zfn int_launder() u32 {
    var v: u32 = 5;
    const i = @intFromPtr(&v);
    _ = @yield();
    const p: *u32 = @ptrFromInt(i);
    return p.* + 1;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();

    const t1 = try @spawn(gpa, bare_ptr, .{});
    defer t1.free(gpa);
    while (t1.state == .yielded) @resume(t1, .{});
    switch (t1.state) {
        .done => |rv| if (rv != 6) return error.BarePtrFlowBroke,
        else => return error.BarePtrNotDone,
    }

    const t2 = try @spawn(gpa, global_holder, .{});
    defer t2.free(gpa);
    while (t2.state == .yielded) @resume(t2, .{});
    switch (t2.state) {
        .done => |rv| if (rv != 6) return error.GlobalHolderFlowBroke,
        else => return error.GlobalHolderNotDone,
    }

    const t3 = try @spawn(gpa, ordinary_call_arg, .{});
    defer t3.free(gpa);
    while (t3.state == .yielded) @resume(t3, .{});
    switch (t3.state) {
        .done => |rv| if (rv != 6) return error.CallArgFlowBroke,
        else => return error.CallArgNotDone,
    }

    const t4 = try @spawn(gpa, int_launder, .{});
    defer t4.free(gpa);
    while (t4.state == .yielded) @resume(t4, .{});
    switch (t4.state) {
        .done => |rv| if (rv != 6) return error.IntLaunderFlowBroke,
        else => return error.IntLaunderNotDone,
    }
}
