const std = @import("std");
const Heap = @import("lib/Heap.zig");

// mode-scope: safety-only
//
// The drive guard (TaskDrive.emitSequence in src/z_lowering/TaskDrive.zig) admits only a `.yielded` task, so resuming a
// finished one is a use-after-terminal: the pass must turn it into a safety panic
// (`panic.reachedUnreachable`) in Debug/ReleaseSafe. This pins the positive path -- the panic
// has to actually fire, and only after `.done` was reached -- so a refactor that silently
// no-ops or restarts a finished task is caught. tests/resume-after-done.zig pins the supported
// side (drive only while `.yielded`), which is why plain re-entry is absent from the corpus.
//
// Why the scope: `emitDriveGuard` emits the panic call only when the optimize mode wants safety.
// ReleaseFast/ReleaseSmall get a bare `unreach` instead; LLVM may use that UB to fold the
// pre-redrive `state != .done` check into `error.NotDone`, so this case is Debug/ReleaseSafe-only
// (`z-spec.md` §4: repeated resume of a terminal task is UB, silently so in optimized modes).
//
// Why a custom handler: the engine judges a case by exit status, and an aborting process is
// indistinguishable from any other run failure. The handler translates "the guard's panic
// arrived at the intended spot" into exit status 0 and every other shape into a nonzero status.
pub const panic = std.debug.FullPanic(guardHandler);

var armed = false;

fn guardHandler(msg: []const u8, ret_addr: ?usize) noreturn {
    _ = ret_addr;
    if (!armed) std.process.exit(1); // panicked before the re-drive: wrong entry point
    if (!std.mem.eql(u8, msg, "reached unreachable code")) std.process.exit(2);
    std.process.exit(0);
}

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker() u32 {
    @yield();
    return 7;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state != .done) return error.NotDone;
    armed = true;
    @resume(task, {}); // must trip the drive guard, not silently re-run
    // The guard never returns; reaching this line means it did not fire.
    std.process.exit(3);
}
