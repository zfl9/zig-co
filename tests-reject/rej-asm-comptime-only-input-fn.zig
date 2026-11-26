// error: inline assembly input 'f' has type
fn target() callconv(.c) void {}

fn ordinary_fn() void {
    asm volatile (""
        :
        : [f] "X" (target),
    );
}

pub fn main() void {
    ordinary_fn();
}
