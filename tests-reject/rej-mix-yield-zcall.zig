// error: zfn cannot mix zcall and @yield
zfn inner() void {
    @yield();
}
zfn mixed() void {
    zcall inner();
    @yield();
}
pub fn main() void {}
