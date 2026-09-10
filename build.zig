//! Project anchor (placeholder): zig searches upward for build.zig, treating its
//! directory as the project root so the local cache lands under <project-root>/.zig-cache,
//! isolated from the system zig and other projects without --cache-dir (V64 lesson:
//! cache collisions caused phantom compile errors). A deliberate no-op; the matrix entries are
//! work/run-tests.sh and work/run-reject.sh.
const std = @import("std");

pub fn build(_: *std.Build) void {}
