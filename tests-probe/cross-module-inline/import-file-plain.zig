// Same-module control for `root-plain.zig`: one module, dependency in another file of it.
const dep = @import("dep-plain.zig");

fn comp(v: u32) u32 {
    return dep.leaf(v) + 1;
}

export fn run(v: u32) u32 {
    return comp(v);
}

pub fn main() void {}
