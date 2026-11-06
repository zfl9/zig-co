// error: inline assembly input 'v' has type
fn plain(v: void) void {
    asm volatile (""
        :
        : [v] "r" (v),
    );
}

pub fn main() void {
    plain({});
}
