// error: function is a zfn; call it with 'zcall'
zfn leaf() void {
    @yield();
}
pub fn main() void {
    leaf();
}
