// Dependency module of the cross-`-M` inlining probe, `zcall` arm. The body is one suspension and
// one multiply: inlining is visible as the disappearance of the call to this function's lowered
// entry, and the suspension keeps the lowered state machine small enough to read by eye.
pub zfn leaf(v: u32) u32 {
    _ = @yield();
    return v * 2;
}
