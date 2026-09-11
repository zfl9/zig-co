//! Project anchor (placeholder): zig searches upward for build.zig, treating its
//! directory as the project root so the local cache lands under <project-root>/.zig-cache,
//! isolated from the system zig and other projects without --cache-dir; sharing a cache
//! between different compilers surfaces phantom compile errors. A deliberate no-op; the
//! matrix entries are the work/run-*.sh wrappers.
const std = @import("std");

pub fn build(_: *std.Build) void {}
