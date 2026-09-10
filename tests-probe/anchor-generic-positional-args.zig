// Upstream behavior anchor: comptime params must be passed positionally (unrelated to hidden params).
// `gen(1)` is rejected upstream as well; the z pre-check agrees.
fn gen(comptime T: type, v: T) void {
    _ = v;
}
pub fn main() void {
    gen(u32, 2);
}
