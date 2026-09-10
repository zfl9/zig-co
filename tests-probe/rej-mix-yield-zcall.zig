// Expect: error: z_fn cannot mix z_call and @yield
z_fn inner() void {
    @yield();
}
z_fn mixed() void {
    z_call inner();
    @yield();
}
pub fn main() void {}
