//! 项目锚点（占位）：zig 会向上搜索 build.zig 并把所在目录视为项目根，
//! 使本地缓存默认落在 <项目根>/.zig-cache —— 即使忘记传 --cache-dir 也
//! 与系统标准 zig / 其他项目隔离（V64 教训：缓存撞键导致假编译错）。
//! 本文件刻意保持空操作；真正的测试矩阵入口是 work/run-all.sh。
const std = @import("std");

pub fn build(_: *std.Build) void {}
