// Expect: error: function is a z_fn; call it with 'z_call'
z_fn leaf() void {
    @yield();
}
pub fn main() void {
    leaf();
}
