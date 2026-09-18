// comp non-void R: comp returns u32 (with a void z_call child actor). The spawn first drive yields ->
// after resume done carries payload == g+41. Verifies result-pointer pre-synthesis plus a store at
// each chain tail.
// Expect: link succeeds, RUN=0.
const std = @import("std");

pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};

var g: u32 = 0;

z_fn leafA() void {
    g = g + 1;
    _ = @yield();
    g = g + 10;
}

z_fn comp() u32 {
    z_call leafA();
    return g + 41;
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
        .done => |v| {
            if (v != 52) return error.BadRes; // 1+10+41
        },
        else => return error.NotDone,
    }
}
