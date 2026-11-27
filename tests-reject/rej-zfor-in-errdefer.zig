// error: zfor is not allowed in a defer or errdefer
// Companion to rej-zfor-in-defer.zig: the gate is one depth counter (`z_defer_depth`) and one
// check in `noteZFor`, so both defer families must be rejected by it. `errdefer` is the one whose
// body may never be analyzed at exit when the function has no static error path, which is why the
// check cannot live in Sema.
const std = @import("std");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

const Counter = struct {
    at: u32 = 0,

    zfn next(self: *Counter) ?u32 {
        _ = @yield();
        if (self.at == 3) return null;
        self.at += 1;
        return self.at;
    }
};

zfn worker() !void {
    var it = Counter{};
    errdefer {
        zfor (&it) |_| {}
    }
    return error.Boom;
}

pub fn main() void {}
