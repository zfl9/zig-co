// A function pointer as an inline-assembly operand. `&target` has runtime bits; the
// comptime-only function body value is rejected separately
// (`tests-reject/rej-asm-comptime-only-input-fn.zig`). Expect: 7.
fn target() callconv(.c) u32 {
    return 7;
}

fn run() u32 {
    asm volatile (""
        :
        : [f] "X" (&target),
    );
    return target();
}

pub fn main() void {
    const got = run();
    if (got != 7) @panic("asm-function-pointer: want 7");
}
