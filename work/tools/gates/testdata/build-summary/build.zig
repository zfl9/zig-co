//! Fixture for work/tools/gates/check-build-summary-default.sh.
//!
//! The gate measures what the build runner prints by default, so it needs a project that builds
//! and prints a summary while doing nothing else. It cannot use the repository root for that: the
//! root build.zig is upstream's, which builds the whole compiler (minutes, and not the subject of
//! this check). Kept as an empty project on purpose -- a step graph of its own would make the
//! gate's output depend on this file instead of on the runner.
const std = @import("std");

pub fn build(_: *std.Build) void {}
