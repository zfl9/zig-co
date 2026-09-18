// A non-void R z_call result used in mid plus a second z_call plus comp's own non-void R: the zres slot
// is logically a union (leafA u32 result -> mid g=a*2) -> read before leafB's first drive overwrites it.
// Numeric: g=1 -> leafA tail 11 -> a=11, g=22 -> leafB head 122 yield -> tail 1122 done.
// Expect: link succeeds, RUN=0; done payload == 1122.
const std = @import("std");

pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};

var g: u32 = 0;

z_fn leafA() u32 {
    g = g + 1;
    _ = @yield();
    g = g + 10;
    return g;
}

z_fn leafB() void {
    g = g + 100;
    _ = @yield();
    g = g + 1000;
}

z_fn comp() u32 {
    const a = z_call leafA(); // non-void
    g = a * 2; // use in the segment right after mid(0)
    z_call leafB(); // second z_call (void)
    return g; // tail segment (R non-void: a tail store)
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    g = 0;
    const t = try @spawn(gpa.allocator(), comp, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    if (g != 1) return error.WrongSeg1;
    @resume(t, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    // leafA tail 11 -> a=11 -> g=22 -> leafB head 122
    if (g != 122) return error.WrongSeg2;
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            // leafB tail 1122 -> return g=1122
            if (v != 1122) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
