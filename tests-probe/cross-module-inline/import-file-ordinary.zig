// Same-module control for `root-ordinary.zig`: one module, dependency in another file of it.
const dep = @import("dep-ordinary.zig");

fn comp(v: u32) u32 {
    return dep.leaf(v) + 1;
}

export fn run(v: u32) u32 {
    return comp(v);
}

pub fn main() void {}
