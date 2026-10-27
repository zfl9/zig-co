// tests/lib/epoll.zig -- a mock epoll event-loop scheduler (test library).
//
// Mirrors a real epoll event loop:
//   1. One z_fn task (handler) per connection, suspending once per stage (read -> process -> write).
//   2. The ready table (ReadySpec) = the kernel event arrival schedule (which round each fd fires on).
//   3. pollTasks() = epoll_wait + dispatch: scan the ready table each round,
//      and @resume every "ready but incomplete" connection (advancing its handler one stage).
//   4. cancelPending() = timeout eviction (cooperative @cancel).
//   5. shutdownAll() = graceful shutdown (bulk cancel, then resume each task to completion).
//
// Note: driving lives in the test mains (one small loop each) and the library keeps the schedule
// policy (ready table). That split is a readability choice, not a pass limitation: a drive also works
// from a generic body, an array element, or a function that never spawned the task
// (`tests/resume-cross-function.zig`, `tests/task-array-dynamic-index.zig`).
// Done-ness is tracked in the caller's sigs table (1 = complete), preserving the original
// convention; completion is done-or-canceled (both terminal).

const std = @import("std");

/// Mock kernel event kind (a placeholder only for now: @resume carries no event payload yet).
pub const Event = enum(u8) {
    readable,
    writable,
    timer,
    shutdown,

    pub fn label(self: Event) []const u8 {
        return switch (self) {
            .readable => "R",
            .writable => "W",
            .timer => "T",
            .shutdown => "S",
        };
    }
};

/// Ready-table entry: fd (= index into tasks) fires event on round (1-based).
pub const ReadySpec = struct {
    fd: u32,
    round: u32,
    event: Event,
};

pub fn isReady(ready: []const ReadySpec, fd: u32, round: u32) bool {
    // Event already arrived (scheduled round <= current clock) -> connection ready to run.
    for (ready) |rs| {
        if (rs.fd == fd and rs.round <= round) return true;
    }
    return false;
}

// Inline-driver contract: tasks stay individually named so the unrolled driver reads one block per
// task. A drive does not need the spawn in scope (`tests/resume-cross-function.zig`). Preserving the
// original round convention (the final all-done round counts):
//   var rounds: u32 = 0;
//   while (true) {
//       rounds += 1;
//       var pending = false;
//       if (sig[0] != 1) {
//           pending = true;
//           if (epoll.isReady(&plan, 0, rounds) and t0.state == .yielded) @resume(t0, .{});
//           if (t0.state == .done or t0.state == .canceled) sig[0] = 1;
//       }
//       ... one block per task ...
//       if (!pending) break;
//       if (rounds >= max_round) break;
//   }
