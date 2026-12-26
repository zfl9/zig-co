// error: expected type 'error{ZTaskCanceled}', found 'error{Other}'
// In the cancel cleanup expansion of a live errdefer, the capture's error set is the singleton
// `error{ZTaskCanceled}`. A switch case naming an error outside that set is rejected by the same
// case-item coercion every ordinary error exit applies.
const std = @import("std");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
zfn leaf() u32 {
    @yield();
    return 1;
}
zfn worker() u32 {
    errdefer |err| {
        switch (err) {
            error.Other => {},
            else => {},
        }
    }
    return zcall leaf();
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    _ = task;
}
