// error: inline assembly input 'f' has type
fn target() callconv(.c) void {}

fn plain() void {
    asm volatile (""
        :
        : [f] "X" (target),
    );
}

pub fn main() void {
    plain();
}
