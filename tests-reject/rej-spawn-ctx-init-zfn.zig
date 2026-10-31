// error: ZTaskContext.init must be an ordinary function, not a zfn
// The spawn site calls the constructor hook directly, with `&task.ctx` and the arguments the spawn
// passes, while a zfn's machine signature appends the three hidden zfn parameters and returns
// DriveStatus. Checked before the argument-count checks, which count those hidden parameters and would report
// the hook's own declaration as a stray-argument mismatch.
const std = @import("std");

pub const ZTaskContext = struct {
    value: u32,
    pub const Result = u32;
    pub const ResumeArg = struct {};

    pub zfn init(self: *@This()) void {
        self.value = 0;
        _ = @yield();
    }
};

zfn leaf() u32 {
    _ = @yield();
    return @task().ctx.value;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, leaf, .{});
    while (rt.state == .yielded) @resume(rt, .{});
}
