// A compositor `next`: an incomplete frame triggers a `zcall` to an I/O leaf, so one logical
// call to `next` spans several drives. The parse position must stay in `next`'s own frame.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

var g_reads: u32 = 0;

const MsgIter = struct {
    buf: [1]u8 = undefined,
    end: usize = 0,

    zfn next(self: *MsgIter) ?u8 {
        while (self.end == 0) {
            const n = zcall readMore(self);
            if (n == 0) return null;
            self.end = n;
        }
        self.end -= 1;
        return self.buf[0];
    }
};

zfn readMore(self: *MsgIter) usize {
    g_reads += 1;
    // Two payload reads, then end of stream.
    if (g_reads > 2) return 0;
    _ = @yield();
    self.buf[0] = @intCast(g_reads * 10);
    return 1;
}

zfn sum() u32 {
    var it = MsgIter{};
    var total: u32 = 0;
    zfor (&it) |value| {
        total += value;
    }
    return total;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const alloc = gpa.allocator();

    const task = try @spawn(alloc, sum, .{});
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 10 + 20) return error.WrongSum;
    // Two payload reads plus the read that reports end of stream.
    if (g_reads != 3) return error.WrongReadCount;
    task.free(alloc);
}
