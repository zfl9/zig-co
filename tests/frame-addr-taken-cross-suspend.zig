// Address-taken locals always move into the frame, whatever shape publishes the address:
// through a bare pointer, through a global holder, as a plain-call argument, or laundered
// through an integer. Taking the address is itself the promotion condition
// (`address_outlives_run`, independent of segment) -- except for the bare pointer below, whose
// reads are uses of the local in a later segment and are caught by the segment test alone.
// So every read here -- all after a suspension -- sees the value the frame slot holds. A local
// left on the stack would dangle: the lowered zfn re-enters on resume and the old stack is gone.
const std = @import("std");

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

zfn plain_call_arg() u32 {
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
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();

    const t1 = try @spawn(gpa, bare_ptr, .{});
    while (t1.state == .yielded) @resume(t1, .{});
    switch (t1.state) {
        .done => |rv| if (rv != 6) return error.BarePtrFlowBroke,
        else => return error.BarePtrNotDone,
    }

    const t2 = try @spawn(gpa, global_holder, .{});
    while (t2.state == .yielded) @resume(t2, .{});
    switch (t2.state) {
        .done => |rv| if (rv != 6) return error.GlobalHolderFlowBroke,
        else => return error.GlobalHolderNotDone,
    }

    const t3 = try @spawn(gpa, plain_call_arg, .{});
    while (t3.state == .yielded) @resume(t3, .{});
    switch (t3.state) {
        .done => |rv| if (rv != 6) return error.CallArgFlowBroke,
        else => return error.CallArgNotDone,
    }

    const t4 = try @spawn(gpa, int_launder, .{});
    while (t4.state == .yielded) @resume(t4, .{});
    switch (t4.state) {
        .done => |rv| if (rv != 6) return error.IntLaunderFlowBroke,
        else => return error.IntLaunderNotDone,
    }
}
